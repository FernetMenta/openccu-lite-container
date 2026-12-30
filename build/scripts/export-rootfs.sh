#!/usr/bin/env bash
# Export the file system of the runtime stage as a tar, for the tests on a rootfs (tests/image-static.sh, tests/vm16k) and for the
# comparison with an earlier build (build/scripts/compare-rootfs.sh).
#
#   build/scripts/export-rootfs.sh [amd64|arm64]
#
# Builds the Dockerfile stage rootfs-tar for the architecture (default: the host's) and writes .cache/out-<arch>/image-rootfs.tar
# (members ./..., as `tar -C rootfs .` makes them) and .cache/out-<arch>/debian-base.tar (the pinned Debian root, the base of the image).
# Environment: CONTAINER_ENGINE (docker, default), INPUTS_FILE (default .cache/inputs.env, written by build-local.sh), IMAGE_VERSION_TAG (the
# baked image tag, default local; use the value of the build that is tested so the layers are reused). A builder that builds for the
# architecture is needed (BUILDX_BUILDER).
set -euo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/../.." >/dev/null 2>&1 && pwd)"
CONTAINER_ENGINE="${CONTAINER_ENGINE:-docker}"
case "$(uname -m)" in
  x86_64|amd64) host_arch=amd64 ;;
  aarch64|arm64) host_arch=arm64 ;;
  *) host_arch="" ;;
esac
arch="${1:-${host_arch}}"
case "${arch}" in
  amd64|arm64) ;;
  *)
    echo "export-rootfs: unsupported architecture '${arch}' (amd64|arm64)." >&2
    exit 2
    ;;
esac
if ! ARGS_OUT="$("${REPO_ROOT}/build/lib/build-args.sh" "${REPO_ROOT}/Dockerfile" "${INPUTS_FILE:-${REPO_ROOT}/.cache/inputs.env}")"; then
  echo "export-rootfs: could not read the build args from the inputs file (run build/scripts/build-local.sh or derive-inputs.sh first; INPUTS_FILE overrides .cache/inputs.env)." >&2
  exit 1
fi
version_args=()
while read -r flag kv; do
  [[ -n "${flag}" ]] && version_args+=("${flag}" "${kv}")
done <<<"${ARGS_OUT}"
version_args+=(--build-arg "IMAGE_TAG=${IMAGE_VERSION_TAG:-local}")
dest="${REPO_ROOT}/.cache/out-${arch}"
rm -rf "${dest}"
mkdir -p "${dest}"
echo "export-rootfs: ${CONTAINER_ENGINE} buildx build --target rootfs-tar --platform linux/${arch} -> ${dest}" >&2
"${CONTAINER_ENGINE}" buildx build -f "${REPO_ROOT}/Dockerfile" "${version_args[@]}" \
  --pull --platform "linux/${arch}" --target rootfs-tar --output "type=local,dest=${dest}" "${REPO_ROOT}"
ls -l "${dest}" >&2
