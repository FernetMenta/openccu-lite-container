#!/usr/bin/env bash
# check-base-refresh.sh - decide whether a published image revision should be
# rebuilt because a NEWER base image now exists, and if so print the next
# `<version>-r<n>` tag to create.
#
# This is the decision core behind the scheduled "auto base-image refresh"
# workflow (.github/workflows/base-refresh.yml). Given ONE openccu-lite
# `<version>` (e.g. `3.0.2`) and the set of existing git tags, it:
#
#   1. Finds the highest existing revision for that version among the passed
#      tags, e.g. `3.0.2-r5` -> current revision 5.
#   2. Resolves the BASE image that revision was built on from the published
#      image's OCI labels (`org.opencontainers.image.base.name`, e.g.
#      `debian:trixie-slim`). This is the SAME base the Dockerfile records, so
#      the check tracks whatever Debian base the image actually shipped with —
#      no second source of truth to keep in sync.
#   3. Compares the base image's current `created` timestamp against the
#      published revision image's own `created` timestamp. If the base image is
#      NEWER than our published image, a fresh base exists since we last built,
#      so a rebuild is warranted.
#   4. Also compares the "latest" inputs the published image records in its
#      labels (Homematic Manager, s6-overlay, Go image) with what
#      `derive-inputs.sh <version>` resolves today; a difference warrants a
#      rebuild too. derive-inputs.sh is taken from the tag of the published
#      revision (the rebuild runs that commit's scripts, so the next check sees
#      the same result). The pins that follow the openccu-lite tag v<version>
#      (lite, OpenCCU-Base, occulited, Azul JRE, detect_radio_module) are not
#      compared: they do not change for a released version. The Go image is
#      derived from the go.mod of that pinned occulited commit, so it moves only
#      if the derivation itself changes; it is compared because it is cheap.
#   5. When a rebuild is warranted, prints the next tag (`<version>-r<n+1>`,
#      e.g. `3.0.2-r6`) on stdout and the reasons on stderr (and to the file
#      named by REASON_FILE, when set). When no rebuild is needed (nothing newer
#      or changed, or the published image cannot be resolved), prints nothing.
#
# Why compare `created` timestamps rather than base digests: the shipped image
# records the base image NAME (`debian:trixie-slim`) but not the digest it was
# built against, so there is no recorded base digest to diff. The image config's
# `created` timestamp is always present in the registry for both the base and
# our published image, needs no extra state, and answers exactly the question
# asked: "is there a base image newer than the one we shipped?".
#
# Everything is read from the registry via
#   docker buildx imagetools inspect <ref> --format '{{json .Image}}'
# which resolves a multi-arch manifest list to its image config(s) WITHOUT
# pulling the image, and works for public images on GHCR and Docker Hub. It
# requires a reasonably recent buildx (the GitHub `ubuntu-latest` runner via
# docker/setup-buildx-action has one) and `jq`.
#
# Usage:
#   build/scripts/check-base-refresh.sh <image> <version> <tag>...
#
#     <image>    Published image ref WITHOUT tag, e.g. ghcr.io/owner/openccu-lite-container
#     <version>  openccu-lite version to consider, e.g. 3.0.2
#     <tag>...   All candidate git tags (the script filters to <version>-r<n>).
#                Typically the full `git tag` list is passed.
#
# Output:
#   - On stdout: the next tag to create (`<version>-r<n+1>`) IFF a newer base
#     image exists; otherwise nothing.
#   - Human-readable progress and the reasons on stderr.
#
# Environment (optional): REASON_FILE (the reasons, one per line), DERIVE_INPUTS
# (a derive-inputs.sh to use instead of the one from the revision's tag; tests).
#
# Exit codes:
#   0  decision made successfully (whether or not a rebuild is warranted)
#   1  usage error or a hard failure (missing jq/docker, unparseable input)
# shellcheck disable=SC2016,SC2317  # sed patterns in single quotes; "return 0 || exit 0" is the source guard
set -euo pipefail

log() { echo "check-base-refresh: $*" >&2; }

# ---------------------------------------------------------------------------
# Pure helpers (no network). Kept as small functions so they can be unit-tested
# by sourcing this file with CHECK_BASE_REFRESH_LIB=1 set (which skips main).
# ---------------------------------------------------------------------------

# highest_revision <version> <tag>...
# Print "<n> <tag>" for the highest `<version>-r<n>` RELEASE tag among the tags,
# or nothing. Dev tags (`<version>-dev-r<n>`) are EXCLUDED: the pattern requires
# a literal `-r` immediately after the version, which `-dev-r<n>` does not
# satisfy, so base-refresh never acts on dev revisions.
highest_revision() {
  local version="$1"; shift
  local esc re t rev best=-1 best_tag=""
  # Escape regex metacharacters in the version so `3.0.2` matches literally.
  esc="$(printf '%s' "${version}" | sed 's/[.[\*^$()+?{}|]/\\&/g')"
  re="^${esc}-r([0-9]+)\$"
  for t in "$@"; do
    if [[ "${t}" =~ ${re} ]]; then
      rev=$((10#${BASH_REMATCH[1]}))
      if (( rev > best )); then best="${rev}"; best_tag="${t}"; fi
    fi
  done
  if (( best >= 0 )); then printf '%s %s\n' "${best}" "${best_tag}"; fi
}

# image_created_epoch_from_json  (reads `{{json .Image}}` output on stdin)
# The `.Image` field is either the image config object (single-arch) OR a map
# keyed by platform (multi-arch), each value being an image config with a
# `.created` ISO-8601 field. Print the NEWEST `.created` across all entries as
# epoch seconds, or nothing when none is present.
image_created_epoch_from_json() {
  local iso
  iso="$(jq -r '
    def created_of: .created // empty;
    if type == "object" and has("created") then created_of
    elif type == "object" then ([.[] | created_of] | map(select(. != null)) | sort | last // empty)
    else empty end
  ' 2>/dev/null || true)"
  [[ -n "${iso}" ]] || return 0
  date -u -d "${iso}" +%s 2>/dev/null || true
}

# image_base_label_from_json  (reads `{{json .Image}}` output on stdin)
# Print the `org.opencontainers.image.base.name` label from the image config
# (handles both the single-config and per-platform-map shapes), or nothing.
image_base_label_from_json() {
  jq -r '
    def label_of: (.config.Labels["org.opencontainers.image.base.name"] // empty);
    if type == "object" and has("config") then label_of
    elif type == "object" then ([.[] | label_of] | map(select(. != null and . != "")) | first // empty)
    else empty end
  ' 2>/dev/null || true
}

# image_label_from_json <label>  (reads `{{json .Image}}` output on stdin)
# Print a label of the image config (single-config or per-platform map), or nothing.
image_label_from_json() {
  jq -r --arg l "$1" '
    def label_of: (.config.Labels[$l] // empty);
    if type == "object" and has("config") then label_of
    elif type == "object" then ([.[] | label_of] | map(select(. != null and . != "")) | first // empty)
    else empty end
  ' 2>/dev/null || true
}
# input_changes <inputs.env>  (reads the published `{{json .Image}}` on stdin)
# Print one line "<what> <recorded> -> <derived today>" for each of Homematic Manager, s6-overlay and the Go image whose label differs
# from the KEY=VALUE in the derive-inputs output. A label the published image does not have (older image) is skipped.
input_changes() {
  local env_file="$1" json what label key rec now
  json="$(cat)"
  while read -r what label key; do
    rec="$(printf '%s' "${json}" | image_label_from_json "${label}")"
    now="$(sed -n "s/^${key}=//p" "${env_file}" | head -n 1)"
    if [[ -z "${rec}" || -z "${now}" ]]; then continue; fi
    if [[ "${rec}" != "${now}" ]]; then printf '%s %s -> %s\n' "${what}" "${rec}" "${now}"; fi
  done <<'LIST'
Homematic-Manager openccu-container.homematic-manager.version HMM_VERSION
s6-overlay openccu-container.s6-overlay.version S6_OVERLAY_VERSION
Go-image openccu-container.go.image OCCULITED_GO_IMAGE
LIST
}
# normalize_base_ref <base-name>
# Qualify a bare base image name so buildx addresses Docker Hub explicitly:
# `debian:trixie-slim` -> `docker.io/library/debian:trixie-slim`. Leaves an
# already-qualified ref (with a registry host or explicit namespace) untouched.
normalize_base_ref() {
  local ref="$1" first
  # Split on the first '/', if any, to inspect a potential registry host.
  first="${ref%%/*}"
  if [[ "${ref}" != */* ]]; then
    # Bare `name:tag` -> official library image.
    printf 'docker.io/library/%s\n' "${ref}"
  elif [[ "${first}" == *.* || "${first}" == *:* || "${first}" == "localhost" ]]; then
    # First path element looks like a registry host (has a dot/port) -> as-is.
    printf '%s\n' "${ref}"
  else
    # `namespace/name:tag` on Docker Hub.
    printf 'docker.io/%s\n' "${ref}"
  fi
}

# When sourced for unit tests, stop here (do not run the network flow).
if [[ -n "${CHECK_BASE_REFRESH_LIB:-}" ]]; then
  return 0 2>/dev/null || exit 0
fi

# ---------------------------------------------------------------------------
# Main flow (network).
# ---------------------------------------------------------------------------
if [[ $# -lt 3 ]]; then
  echo "usage: $0 <image> <version> <tag>..." >&2
  exit 1
fi

IMAGE="$1"
VERSION="$2"
shift 2

for tool in jq docker; do
  if ! command -v "${tool}" >/dev/null 2>&1; then
    log "ERROR: '${tool}' is required but not found on PATH."
    exit 1
  fi
done

# Read the image config JSON for a ref (resolves manifest lists). Prints the
# JSON on success, nothing on failure.
image_config_json() {
  docker buildx imagetools inspect "$1" --format '{{json .Image}}' 2>/dev/null || true
}

# --- 1. Highest existing revision for this version -------------------------
read -r highest_rev found_tag < <(highest_revision "${VERSION}" "$@") || true
if [[ -z "${found_tag:-}" ]]; then
  log "no existing '${VERSION}-r<n>' tag found; nothing to refresh for this version."
  exit 0
fi
log "highest existing revision for ${VERSION} is r${highest_rev} (tag '${found_tag}')."

# --- 2. Resolve the published revision image --------------------------------
published_ref="${IMAGE}:${found_tag}"
log "inspecting published image '${published_ref}'."
published_json="$(image_config_json "${published_ref}")"
if [[ -z "${published_json}" ]]; then
  log "could not resolve the published image '${published_ref}' (not published / not reachable); skipping ${VERSION}."
  exit 0
fi

reasons=()
published_epoch="$(printf '%s' "${published_json}" | image_created_epoch_from_json)"
# --- 3. The base image: is it newer than the published image? ---------------
base_newer() {
  local base_name base_ref base_json base_epoch
  [[ -n "${published_epoch}" ]] || { log "published image '${published_ref}' has no 'created' timestamp; base not compared."; return 0; }
  base_name="$(printf '%s' "${published_json}" | image_base_label_from_json)"
  [[ -n "${base_name}" ]] || { log "published image '${published_ref}' has no base-image label (org.opencontainers.image.base.name); base not compared."; return 0; }
  base_ref="$(normalize_base_ref "${base_name}")"
  log "revision r${highest_rev} was built on base image '${base_ref}'."
  base_json="$(image_config_json "${base_ref}")"
  [[ -n "${base_json}" ]] || { log "could not resolve base image '${base_ref}'; base not compared."; return 0; }
  base_epoch="$(printf '%s' "${base_json}" | image_created_epoch_from_json)"
  [[ -n "${base_epoch}" ]] || { log "base image '${base_ref}' has no 'created' timestamp; base not compared."; return 0; }
  log "published '${found_tag}' created @ ${published_epoch}; base '${base_ref}' created @ ${base_epoch}."
  if (( base_epoch > published_epoch )); then
    reasons+=("base image ${base_ref} is newer than the published ${found_tag}")
  fi
}
base_newer
# --- 4. The "latest" inputs: do they differ from what the image records? ----
inputs_changed() {
  local derive tmp changes line
  tmp="$(mktemp -d)"
  derive="${DERIVE_INPUTS:-}"
  if [[ -z "${derive}" ]]; then
    if ! git archive "refs/tags/${found_tag}" build/scripts build/lib 2>/dev/null | tar -x -C "${tmp}" 2>/dev/null; then
      log "WARNING: cannot read the scripts of tag '${found_tag}'; inputs not compared."; rm -rf "${tmp}"; return 0
    fi
    derive="${tmp}/build/scripts/derive-inputs.sh"
  fi
  if ! "${derive}" "${VERSION}" "${tmp}/inputs.env" 2>"${tmp}/derive.err"; then
    log "WARNING: derive-inputs.sh ${VERSION} failed; inputs not compared: $(tail -n 3 "${tmp}/derive.err" | tr '\n' ' ')"
    rm -rf "${tmp}"; return 0
  fi
  changes="$(printf '%s' "${published_json}" | input_changes "${tmp}/inputs.env")"
  rm -rf "${tmp}"
  [[ -n "${changes}" ]] || { log "the inputs derived today match the published image."; return 0; }
  while IFS= read -r line; do reasons+=("input changed: ${line}"); done <<<"${changes}"
}
inputs_changed
# --- 5. Decision ------------------------------------------------------------
if (( ${#reasons[@]} > 0 )); then
  next_tag="${VERSION}-r$(( highest_rev + 1 ))"
  log "rebuild as '${next_tag}':"
  for line in "${reasons[@]}"; do log "  - ${line}"; done
  if [[ -n "${REASON_FILE:-}" ]]; then printf '%s\n' "${reasons[@]}" >"${REASON_FILE}"; fi
  printf '%s\n' "${next_tag}"
else
  log "base image not newer and inputs unchanged -> no rebuild for ${VERSION}."
fi
