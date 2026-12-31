#!/usr/bin/env bash
# derive-inputs.sh - derive every input of the image build from ONE version, the openccu-lite version.
#
#   build/scripts/derive-inputs.sh <openccu-lite-version> [OUTPUT-FILE]
#
# Reads the tag v<version> of openccu-lite and resolves the rest from it (docs/building.md, "How the inputs are derived"):
#   lite commit        tag v<version> (peeled)
#   OpenCCU-Base       BASE= of LITE-VERSION -> upstream tag and commit, the sha256 of the four eQ-3 jars at that commit
#   occulited          the commit of package/occulited/occulited.mk, the Go toolchain image from its go.mod (minor line)
#   Azul Zulu JRE     package/java-azul/java-azul.mk, the sha256 from Azul's metadata API
#   detect_radio_module the fork tag of package/detect_radio_module, mapped to the piVCCU commit with an identical tree
#   Homematic Manager  the newest stable release whose openccu-lite add-on manifest does not require a newer openccu-lite
#                      (requires.lite, see docs/building.md), the newest stable release when none declares a requirement
#   s6-overlay         the latest release
# The lighttpd patch, the Debian base and the Debian packages are not versions of this list: the patch comes from the lite tag inside
# the build, the Debian side moves (docs/building.md, "Moving base").
#
# Output: KEY=VALUE lines (the build-arg names of the Dockerfile, see build/lib/build-args.sh) to OUTPUT-FILE or stdout. A table of
# every resolved version and commit goes to stderr and to $GITHUB_STEP_SUMMARY. Nothing is cached; the same input gives the same
# output until an upstream changes (the Manager and s6-overlay "latest" and the Go image minor line move with their releases).
#
# Environment (all optional; tests and mirrors): LITE_REPO, EQ3_BASE_REPO, EQ3_RAW_BASE, PIVCCU_REPO, OCCULITED_REPO, DRM_FORK_REPO,
#   HMM_REPO (owner/name), HMM_RAW_BASE, HMM_DOWNLOAD_BASE, S6_REPO (owner/name), S6_DOWNLOAD_BASE, GITHUB_API, AZUL_API,
#   AZUL_BASE_URL, DOCKERHUB_API, GITHUB_TOKEN (sent as bearer to api.github.com), RETRY_SLEEP.
#
# Exit codes: 0 done, 2 usage, 3 network failure (three tries, URL named), 4 an upstream tag, file or release is missing (named),
#   5 no Homematic Manager release is compatible, 6 inconsistent upstream (for example a different version in LITE-VERSION, or no
#   piVCCU commit with the tree of the fork tag).
# shellcheck disable=SC2034  # the values are written by name (${!k}) in emit()
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=../lib/derive.sh
source "$here/../lib/derive.sh"
# shellcheck source=../lib/lib-pins.sh
source "$here/../lib/lib-pins.sh"

[[ $# -ge 1 && $# -le 2 ]] || { sed -n '2,5p' "$0" >&2; exit 2; }
V=$1
OUT=${2:-}
if [[ ! $V =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$ ]]; then
    echo "derive-inputs: '$V' is not an openccu-lite version (expected X.Y.Z, for example 3.0.2)" >&2
    exit 2
fi
for tool in git curl jq sha256sum; do
    command -v "$tool" >/dev/null 2>&1 || { echo "derive-inputs: '$tool' is required but not on PATH" >&2; exit 2; }
done

LITE_REPO=${LITE_REPO:-https://git.openccu-lite.de/openccu-lite/openccu-lite.git}
EQ3_BASE_REPO=${EQ3_BASE_REPO:-https://github.com/OpenCCU/OpenCCU-Base.git}
EQ3_RAW_BASE=${EQ3_RAW_BASE:-https://raw.githubusercontent.com/OpenCCU/OpenCCU-Base}
PIVCCU_REPO=${PIVCCU_REPO:-https://github.com/alexreinert/piVCCU.git}
HMM_REPO=${HMM_REPO:-hobbyquaker/homematic-manager}
HMM_RAW_BASE=${HMM_RAW_BASE:-https://raw.githubusercontent.com/$HMM_REPO}
HMM_DOWNLOAD_BASE=${HMM_DOWNLOAD_BASE:-https://github.com/$HMM_REPO/releases/download}
S6_REPO=${S6_REPO:-just-containers/s6-overlay}
S6_DOWNLOAD_BASE=${S6_DOWNLOAD_BASE:-https://github.com/$S6_REPO/releases/download}
AZUL_BASE_URL=${AZUL_BASE_URL:-https://cdn.azul.com/zulu/bin}
DOCKERHUB_API=${DOCKERHUB_API:-https://hub.docker.com/v2}
HMM_MANIFEST_PATH=apps/ccu-addon/files/openccu-lite.json

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
declare -a rows=()
note() { rows+=("$1|$2|$3"); }

# rc_die WHAT RC DETAIL: turn the return code of a helper into the error message.
rc_die() {
    case $2 in
        "$E_MISSING") die "$E_MISSING" "$1: not found: $3" ;;
        *) die "$E_NET" "$1: network failure: $3" ;;
    esac
}
# tag_commit WHAT REPO TAG
tag_commit() {
    local out rc=0 err; err=$work/err
    out=$(git_tag_commit "$2" "$3" 2>"$err") || rc=$?
    [[ $rc -eq 0 ]] || rc_die "$1" "$rc" "$(cat "$err")"
    printf '%s\n' "$out"
}
# clone_tag REPO TAG DIR: shallow clone of a tag
clone_tag() {
    retry git clone -q --depth 1 --branch "$2" "$1" "$3" 2>"$work/err" || die "$E_NET" "git clone of $1 (tag $2) failed: $(tr '\n' ' ' <"$work/err")"
}
# show_at REPO COMMIT PATH: a file of a commit (shallow fetch of the commit)
show_at() {
    local d=$work/at-$2
    if [[ ! -d $d ]]; then
        git init -q "$d"
        if ! retry git -C "$d" fetch -q --depth 1 "$1" "$2" 2>"$work/err"; then
            if git ls-remote "$1" >/dev/null 2>&1; then die "$E_MISSING" "commit $2 is not in $1"; fi
            die "$E_NET" "git fetch of $1 failed: $(tr '\n' ' ' <"$work/err")"
        fi
    fi
    git -C "$d" show "FETCH_HEAD:$3" 2>/dev/null || die "$E_MISSING" "$3 is not in commit $2 of $1"
}

# --- openccu-lite ---------------------------------------------------------------------------------------------------------------
LITE_COMMIT=$(tag_commit "openccu-lite tag v$V" "$LITE_REPO" "v$V")
clone_tag "$LITE_REPO" "v$V" "$work/lite"
[[ $(git -C "$work/lite" rev-parse HEAD) == "$LITE_COMMIT" ]] || die "$E_INCONSISTENT" "the clone of $LITE_REPO v$V is not commit $LITE_COMMIT"
lv=$(lite_version_field "$work/lite/LITE-VERSION" VERSION)
BASE=$(lite_version_field "$work/lite/LITE-VERSION" BASE)
[[ -n $BASE ]] || die "$E_MISSING" "LITE-VERSION of openccu-lite v$V has no BASE="
[[ $lv == "$(lite_track "$V")" ]] || die "$E_INCONSISTENT" "LITE-VERSION of tag v$V says VERSION=$lv"
note "openccu-lite" "$V" "$LITE_COMMIT"
pkg=$work/lite/buildroot-external/package

# --- OpenCCU-Base ---------------------------------------------------------------------------------------------------------------
compat=$(mk_value "$pkg/openccu-base/openccu-base.mk" OPENCCU_BASE_COMPAT_VERSION)
[[ -z $compat || $compat == "$BASE" ]] || die "$E_INCONSISTENT" "openccu-lite v$V: LITE-VERSION BASE=$BASE but openccu-base.mk says $compat"
EQ3_BASE_COMMIT=$(tag_commit "OpenCCU-Base tag $BASE" "$EQ3_BASE_REPO" "$BASE")
jar() { sha256_of_url "OpenCCU-Base $BASE: $1" "$EQ3_RAW_BASE/$EQ3_BASE_COMMIT/$1"; }
EQ3_JAR_SHA256_HMIPSERVER=$(jar opt/HMServer/HMIPServer.jar)
EQ3_JAR_SHA256_HMSERVER=$(jar opt/HMServer/HMServer.jar)
EQ3_JAR_SHA256_ESHBRIDGE=$(jar opt/HMServer/coupling/ESHBridge.jar)
EQ3_JAR_SHA256_HMIP_COPRO_UPDATE=$(jar opt/HmIP/hmip-copro-update.jar)
note "OpenCCU-Base" "$BASE" "$EQ3_BASE_COMMIT"

# --- occulited and the Go toolchain ---------------------------------------------------------------------------------------------
mk=$pkg/occulited/occulited.mk
OCCULITED_COMMIT=$(mk_value "$mk" OCCULITED_VERSION)
[[ $OCCULITED_COMMIT =~ ^[0-9a-f]{40}$ ]] || die "$E_MISSING" "package/occulited/occulited.mk of openccu-lite v$V has no 40 character commit in OCCULITED_VERSION (got '$OCCULITED_COMMIT')"
OCCULITED_REPO=${OCCULITED_REPO:-$(mk_value "$mk" OCCULITED_SITE)}
[[ -n $OCCULITED_REPO ]] || die "$E_MISSING" "package/occulited/occulited.mk of openccu-lite v$V has no OCCULITED_SITE"
printf '%s\n' "$(show_at "$OCCULITED_REPO" "$OCCULITED_COMMIT" go.mod)" >"$work/go.mod"
GO_MINOR=$(go_minor_from_gomod "$work/go.mod")
[[ -n $GO_MINOR ]] || die "$E_MISSING" "go.mod of occulited $OCCULITED_COMMIT has no go directive"
GO_TAG="$GO_MINOR-trixie"
code=$(curl -sS -o /dev/null -w '%{http_code}' "$DOCKERHUB_API/repositories/library/golang/tags/$GO_TAG" 2>/dev/null) || code=000
case $code in
    200) ;;
    404) die "$E_MISSING" "Docker Hub has no image golang:$GO_TAG (occulited needs go $GO_MINOR)" ;;
    *) die "$E_NET" "Docker Hub tag lookup of golang:$GO_TAG failed (HTTP $code, $DOCKERHUB_API)" ;;
esac
OCCULITED_GO_IMAGE=docker.io/library/golang:$GO_TAG
note "occulited" "$V" "$OCCULITED_COMMIT"
note "Go toolchain" "golang:$GO_TAG" "go.mod: go $GO_MINOR"

# --- Azul Zulu JRE --------------------------------------------------------------------------------------------------------------
azul=$(mk_value "$pkg/java-azul/java-azul.mk" JAVA_AZUL_VERSION)
read -r JAVA_ZULU_BUILD JAVA_VERSION < <(java_parts "$azul") || die "$E_MISSING" "package/java-azul/java-azul.mk of openccu-lite v$V: cannot read JAVA_AZUL_VERSION ('$azul')"
JAVA_SHA256_X86_64=$(azul_sha256 "zulu$azul-linux_x64.tar.gz" x64)
JAVA_SHA256_AARCH64=$(azul_sha256 "zulu$azul-linux_aarch64.tar.gz" aarch64)
note "Azul Zulu JRE" "$azul" "sha256 x64 ${JAVA_SHA256_X86_64:0:12}, aarch64 ${JAVA_SHA256_AARCH64:0:12}"

# --- detect_radio_module --------------------------------------------------------------------------------------------------------
dmk=$pkg/detect_radio_module/detect_radio_module.mk
DRM_FORK_TAG=$(mk_value "$dmk" DETECT_RADIO_MODULE_VERSION)
DRM_FORK_REPO=${DRM_FORK_REPO:-$(mk_value "$dmk" DETECT_RADIO_MODULE_SITE)}
[[ -n $DRM_FORK_TAG && -n $DRM_FORK_REPO ]] || die "$E_MISSING" "package/detect_radio_module/detect_radio_module.mk of openccu-lite v$V has no VERSION or SITE"
DRM_FORK_COMMIT=$(tag_commit "detect_radio_module fork tag $DRM_FORK_TAG" "$DRM_FORK_REPO" "$DRM_FORK_TAG")
clone_tag "$DRM_FORK_REPO" "$DRM_FORK_TAG" "$work/drm-fork"
PIVCCU_DRM_TREE=$(git -C "$work/drm-fork" rev-parse HEAD:detect_radio_module 2>/dev/null) || die "$E_MISSING" "tag $DRM_FORK_TAG of $DRM_FORK_REPO has no detect_radio_module/"
retry git clone -q --no-checkout --filter=blob:none "$PIVCCU_REPO" "$work/pivccu" 2>"$work/err" || die "$E_NET" "git clone of $PIVCCU_REPO failed: $(tr '\n' ' ' <"$work/err")"
PIVCCU_COMMIT=$(map_drm_commit "$work/pivccu" "$PIVCCU_DRM_TREE") ||
    die "$E_INCONSISTENT" "no commit of $PIVCCU_REPO has detect_radio_module/ with tree $PIVCCU_DRM_TREE (fork tag $DRM_FORK_TAG, commit $DRM_FORK_COMMIT); the build must not fall back to the fork"
note "detect_radio_module" "fork $DRM_FORK_TAG" "piVCCU $PIVCCU_COMMIT (tree $PIVCCU_DRM_TREE)"

# --- Homematic Manager ----------------------------------------------------------------------------------------------------------
mapfile -t hmm_tags < <(github_stable_tags "$HMM_REPO")
[[ ${#hmm_tags[@]} -gt 0 ]] || die "$E_MISSING" "$HMM_REPO has no stable release"
hmm_list=
for t in "${hmm_tags[@]}"; do
    rc=0
    man=$(fetch "$HMM_RAW_BASE/$t/$HMM_MANIFEST_PATH" 2>"$work/err") || rc=$?
    case $rc in
        0) req=$(jq -r '.requires.lite // "-"' <<<"$man" 2>/dev/null) || req=- ;;
        "$E_MISSING") req=- ;;
        *) die "$E_NET" "Homematic Manager $t: manifest: network failure: $(cat "$work/err")" ;;
    esac
    hmm_list+="$t $req"$'\n'
done
rc=0
HMM_TAG=$(pick_hmm_release "$V" <<<"$hmm_list") || rc=$?
[[ $rc -ne $E_NO_HMM ]] || die "$E_NO_HMM" "no Homematic Manager release is compatible with openccu-lite $V (every release's requires.lite is newer): $(tr '\n' ';' <<<"$hmm_list")"
HMM_VERSION=${HMM_TAG#v}
hmm_req=$(awk -v t="$HMM_TAG" '$1 == t { print $2 }' <<<"$hmm_list")
HMM_SHA256_X86_64=$(sha256_from_sumfile "Homematic Manager $HMM_TAG" "$HMM_DOWNLOAD_BASE/$HMM_TAG/hmm-ccu-x86_64-$HMM_VERSION.tar.gz.sha256")
HMM_SHA256_AARCH64=$(sha256_from_sumfile "Homematic Manager $HMM_TAG" "$HMM_DOWNLOAD_BASE/$HMM_TAG/hmm-ccu-aarch64-$HMM_VERSION.tar.gz.sha256")
if [[ $HMM_TAG == "${hmm_tags[0]}" ]]; then why="latest release"; else why="newest release with requires.lite <= $V"; fi
note "Homematic Manager" "$HMM_VERSION" "$why (requires.lite: ${hmm_req:--})"

# --- s6-overlay -----------------------------------------------------------------------------------------------------------------
s6json=$(fetch_or_die "s6-overlay latest release" "${GITHUB_API:-https://api.github.com}/repos/$S6_REPO/releases/latest")
S6_TAG=$(jq -r '.tag_name // empty' <<<"$s6json")
[[ -n $S6_TAG ]] || die "$E_MISSING" "$S6_REPO: the latest release has no tag_name"
S6_OVERLAY_VERSION=${S6_TAG#v}
s6sum() { sha256_from_sumfile "s6-overlay $S6_TAG" "$S6_DOWNLOAD_BASE/$S6_TAG/s6-overlay-$1.tar.xz.sha256"; }
S6_OVERLAY_SHA256_NOARCH=$(s6sum noarch)
S6_OVERLAY_SHA256_X86_64=$(s6sum x86_64)
S6_OVERLAY_SHA256_AARCH64=$(s6sum aarch64)
note "s6-overlay" "$S6_OVERLAY_VERSION" "latest release"

# --- output ---------------------------------------------------------------------------------------------------------------------
emit() {
    local k
    for k in OPENCCU_LITE_VERSION LITE_REPO LITE_COMMIT \
        EQ3_BASE_REPO EQ3_BASE_VERSION EQ3_BASE_COMMIT EQ3_JAR_SHA256_HMIPSERVER EQ3_JAR_SHA256_HMSERVER EQ3_JAR_SHA256_ESHBRIDGE \
        EQ3_JAR_SHA256_HMIP_COPRO_UPDATE \
        OCCULITED_REPO OCCULITED_COMMIT OCCULITED_VERSION OCCULITED_GO_IMAGE \
        JAVA_BASE_URL JAVA_ZULU_BUILD JAVA_VERSION JAVA_SHA256_X86_64 JAVA_SHA256_AARCH64 \
        PIVCCU_REPO PIVCCU_COMMIT PIVCCU_DRM_TREE DRM_FORK_REPO DRM_FORK_TAG DRM_FORK_COMMIT \
        HMM_BASE_URL HMM_VERSION HMM_SHA256_X86_64 HMM_SHA256_AARCH64 \
        S6_OVERLAY_BASE_URL S6_OVERLAY_VERSION S6_OVERLAY_SHA256_NOARCH S6_OVERLAY_SHA256_X86_64 S6_OVERLAY_SHA256_AARCH64; do
        printf '%s=%s\n' "$k" "${!k}"
    done
}
OPENCCU_LITE_VERSION=$V
EQ3_BASE_VERSION=$BASE
OCCULITED_VERSION=$V
JAVA_BASE_URL=$AZUL_BASE_URL
HMM_BASE_URL=$HMM_DOWNLOAD_BASE
S6_OVERLAY_BASE_URL=$S6_DOWNLOAD_BASE
if [[ -n $OUT ]]; then
    mkdir -p "$(dirname "$OUT")"
    emit >"$OUT.tmp"
    mv "$OUT.tmp" "$OUT"
else
    emit
fi
table() {
    printf '| Component | Version | Source commit or detail |\n| --- | --- | --- |\n'
    local r
    for r in "${rows[@]}"; do IFS='|' read -r a b c <<<"$r"; printf '| %s | %s | %s |\n' "$a" "$b" "$c"; done
}
{ echo "derive-inputs: inputs derived from openccu-lite $V"; table; } >&2
if [[ -n ${GITHUB_STEP_SUMMARY:-} ]]; then { echo "### Inputs derived from openccu-lite $V"; table; } >>"$GITHUB_STEP_SUMMARY"; fi
