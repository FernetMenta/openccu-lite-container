#!/usr/bin/env bash
# Rewrite tests/www-manifest.txt (the sha256 of the release's /www files), by hand at a refresh of the OpenCCU-Base or openccu-lite pin.
# Builds the Dockerfile stage www-ref (the /www tree generated without the homebrew devices, plus www/index.html of the lite glue) and
# writes "sha256  www/<path>" lines sorted by path. Review the diff before you keep it: the build stage www compares every later build
# with this file.
#
#   build/scripts/www-manifest.sh
#
# Environment: CONTAINER_ENGINE (docker, default), INPUTS_FILE (default .cache/inputs.env, written by build-local.sh).
set -euo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/../.." >/dev/null 2>&1 && pwd)"
CONTAINER_ENGINE="${CONTAINER_ENGINE:-docker}"
if ! ARGS_OUT="$("${REPO_ROOT}/build/lib/build-args.sh" "${REPO_ROOT}/Dockerfile" "${INPUTS_FILE:-${REPO_ROOT}/.cache/inputs.env}")"; then
  echo "www-manifest: could not read the build args from the inputs file (run build/scripts/build-local.sh or derive-inputs.sh first; INPUTS_FILE overrides .cache/inputs.env)." >&2
  exit 1
fi
version_args=()
while read -r flag kv; do
  [[ -n "${flag}" ]] && version_args+=("${flag}" "${kv}")
done <<<"${ARGS_OUT}"
dest="${REPO_ROOT}/.cache/www-ref"
manifest="${REPO_ROOT}/tests/www-manifest.txt"
rm -rf "${dest}"
mkdir -p "${dest}"
"${CONTAINER_ENGINE}" buildx build -f "${REPO_ROOT}/Dockerfile" "${version_args[@]}" \
  --pull --target www-ref --output "type=local,dest=${dest}" "${REPO_ROOT}"
listing() { # DIR -> "sha256  www/<path>" sorted by path in the C locale
  (cd "$1" && find www -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum)
}
{ listing "${dest}/ref"; (cd "${dest}/lite" && sha256sum www/index.html); } | LC_ALL=C sort -k2 >"${manifest}.tmp"
mv "${manifest}.tmp" "${manifest}"
echo "www-manifest: wrote ${manifest} ($(wc -l <"${manifest}") files); review it with git diff" >&2
