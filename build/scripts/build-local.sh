#!/usr/bin/env bash
# build-local.sh - the local build path of openccu-lite-container, the same Dockerfile and build args as CI.
# Same scheme as ioBroker.container-image/build/scripts/build-local.sh.
#
# The only version input is the openccu-lite version, a required parameter without a default. build/scripts/derive-inputs.sh resolves
# everything else from the tag v<version> of openccu-lite (docs/building.md, "How the inputs are derived") into .cache/inputs.env, and
# build/lib/build-args.sh turns that file into --build-arg (an ARG of the Dockerfile without a value fails the build before any buildx
# step). A local build never changes a file of the repository. The loadable build targets the shippable `runtime` stage. There is no
# verify stage: the static checks of the image (tests/image-static.sh, tests/image-paths.sh, the ELF page-size check) run on the
# exported file system with `make test-image`; the /www check runs inside the build (stage www).
#
# Modes:
#   single (default) - build the runtime stage for one platform and load it into the local image store (`--load`). The platform is
#                      PLATFORM (default: the host platform).
#   multi            - build PLATFORMS (default linux/amd64,linux/arm64). buildx cannot --load a multi-platform
#                      result, so this validates both architectures and produces no local image. Needs a builder that can build
#                      for two platforms (e.g. BUILDX_BUILDER=mybuilder, a docker-container builder). The stage runtime-base runs
#                      code of the target architecture, so the other architecture needs QEMU (binfmt_misc) on the host.
#
# The base image is the moving tag debian:trixie-slim; --pull makes the build take the current one, not a stale local copy.
# This script NEVER pushes. Publishing is CI's job.
#
# Usage:
#   build/scripts/build-local.sh [single|multi] <openccu-lite-version>      e.g. build/scripts/build-local.sh single 3.0.2
#
# Environment overrides:
#   CONTAINER_ENGINE   `docker` (default) or `podman`. The Dockerfile uses BuildKit heredocs (`RUN <<'EOF'`); Podman builds with
#                      buildah and has not been tried (see docs/building.md, "Building with Podman").
#   IMAGE_REF          Reference of the loaded image (default: openccu-lite-container:local).
#   IMAGE_VERSION_TAG  The image tag baked into the image (file, label org.opencontainers.image.version, first line of the container
#                      log). Default `local`. CI passes the pushed git tag, for example 3.0.2-r1.
#   INPUTS_FILE        An inputs file of derive-inputs.sh to use as it is (no network). Default: derive into .cache/inputs.env.
#   BUILD_TARGET       Dockerfile stage to build (default: runtime).
#   PLATFORM           single mode: platform, e.g. linux/arm64 (default: host).
#   PLATFORMS          multi mode: platform list (default: linux/amd64,linux/arm64).
#
# Exit codes: 0 build succeeded, 1 a prerequisite, the version parameter or a build step failed; the codes of derive-inputs.sh
# (3 network, 4 missing upstream tag or file, 5 no compatible Homematic Manager, 6 inconsistent upstream) when the derivation fails.
set -euo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/../.." >/dev/null 2>&1 && pwd)"
BUILD_LIB_DIR="${REPO_ROOT}/build/lib"
case "${1:-}" in
  single|multi) MODE="$1"; shift ;;
  *) MODE=single ;;
esac
LITE_VERSION="${1:-}"
CONTAINER_ENGINE="${CONTAINER_ENGINE:-docker}"
IMAGE_REF="${IMAGE_REF:-openccu-lite-container:local}"
IMAGE_VERSION_TAG="${IMAGE_VERSION_TAG:-local}"
BUILD_TARGET="${BUILD_TARGET:-runtime}"
PLATFORM="${PLATFORM:-}"
PLATFORMS="${PLATFORMS:-linux/amd64,linux/arm64}"
if [[ -z "${LITE_VERSION}" || ! "${LITE_VERSION}" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$ ]]; then
  echo "build-local: the openccu-lite version is required (and has no default), for example: build/scripts/build-local.sh single 3.0.2 (got '${LITE_VERSION}')." >&2
  exit 1
fi
case "${CONTAINER_ENGINE}" in
  docker|podman) ;;
  *)
    echo "build-local: unknown CONTAINER_ENGINE '${CONTAINER_ENGINE}' (expected 'docker' or 'podman')." >&2
    exit 1
    ;;
esac
case "${MODE}" in
  single|multi) ;;
  *)
    echo "build-local: unknown mode '${MODE}' (expected 'single' or 'multi')." >&2
    exit 1
    ;;
esac
if ! command -v "${CONTAINER_ENGINE}" >/dev/null 2>&1; then
  echo "build-local: '${CONTAINER_ENGINE}' not found on PATH." >&2
  exit 1
fi
if ! "${CONTAINER_ENGINE}" buildx version >/dev/null 2>&1; then
  echo "build-local: '${CONTAINER_ENGINE} buildx' is not available; install/enable Buildx (Docker) or a recent Podman." >&2
  exit 1
fi
# --- Inputs: derived from the openccu-lite version (or INPUTS_FILE), then the build args (fail fast, before any build) --------------
if [[ -n "${INPUTS_FILE:-}" ]]; then
  INPUTS="${INPUTS_FILE}"
  echo "build-local: using the inputs file ${INPUTS} (no derivation)" >&2
else
  INPUTS="${REPO_ROOT}/.cache/inputs.env"
  "${SCRIPT_DIR}/derive-inputs.sh" "${LITE_VERSION}" "${INPUTS}" || exit $?
fi
if ! ARGS_OUT="$("${BUILD_LIB_DIR}/build-args.sh" "${REPO_ROOT}/Dockerfile" "${INPUTS}")"; then
  echo "build-local: could not derive the build args from ${INPUTS}." >&2
  exit 1
fi
version_args=()
while read -r flag kv; do
  [[ -n "${flag}" ]] && version_args+=("${flag}" "${kv}")
done <<<"${ARGS_OUT}"
version_args+=(--build-arg "IMAGE_TAG=${IMAGE_VERSION_TAG}")
echo "build-local: ${#version_args[@]} build-arg words read from ${INPUTS}, image tag ${IMAGE_VERSION_TAG}" >&2
# --- Resolve the build target stage ------------------------------------------
stage_exists() {
  grep -Eq "^[[:space:]]*FROM[[:space:]].+[[:space:]]+[Aa][Ss][[:space:]]+$1([[:space:]]|$)" "${REPO_ROOT}/Dockerfile"
}
if [[ -n "${BUILD_TARGET}" ]] && ! stage_exists "${BUILD_TARGET}"; then
  echo "build-local: WARNING target stage '${BUILD_TARGET}' not found in Dockerfile; falling back to 'runtime'." >&2
  BUILD_TARGET="runtime"
fi
platform_args=()
if [[ "${MODE}" == "multi" ]]; then
  platform_args=(--platform "${PLATFORMS}")
elif [[ -n "${PLATFORM}" ]]; then
  platform_args=(--platform "${PLATFORM}")
fi
echo "build-local: engine=${CONTAINER_ENGINE}, mode=${MODE}, target=${BUILD_TARGET}, image=${IMAGE_REF}, image tag=${IMAGE_VERSION_TAG}, platform=${platform_args[1]:-host}" >&2
# --- The image ---------------------------------------------------------------
build_args=(
  buildx build
  -f "${REPO_ROOT}/Dockerfile"
  "${version_args[@]}"
  "${platform_args[@]}"
  --target "${BUILD_TARGET}"
  --pull
  -t "${IMAGE_REF}"
)
# Docker needs --load to place a single-platform result into the local image store. Podman has no such flag.
if [[ "${MODE}" == "single" && "${CONTAINER_ENGINE}" == "docker" ]]; then
  build_args+=(--load)
fi
build_args+=("${REPO_ROOT}")
echo "build-local: running: ${CONTAINER_ENGINE} ${build_args[*]}" >&2
exec "${CONTAINER_ENGINE}" "${build_args[@]}"
