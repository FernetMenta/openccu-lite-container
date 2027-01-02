#!/usr/bin/env bash
# lite-versions.sh - print the openccu-lite versions that CI builds without a release signal (push, pull request): the newest version of
# each of the newest two minor lines of the tags vX.Y.Z and vX.Y.Z-<pre-release> of the openccu-lite repository, oldest first
# (the definition of newest-lines.sh; a pre-release counts while it is newer than the newest stable version; -dev tags are no releases).
#
#   build/scripts/lite-versions.sh
#
# Environment: LITE_REPO (default https://git.openccu-lite.de/openccu-lite/openccu-lite.git), LINES (default 2).
# Exit codes: 0 printed, 3 the repository cannot be listed, 4 it has no version tag.
set -euo pipefail
repo=${LITE_REPO:-https://git.openccu-lite.de/openccu-lite/openccu-lite.git}
n=1
until out=$(git ls-remote --tags --refs "$repo" 'refs/tags/v*' 2>/dev/null); do
    [[ $n -lt 3 ]] || { echo "lite-versions: ERROR cannot list the tags of $repo" >&2; exit 3; }
    n=$((n + 1)); sleep "${RETRY_SLEEP:-2}"
done
mapfile -t all < <(sed -n 's|^[0-9a-f]*[[:space:]]refs/tags/v||p' <<<"$out" | grep -v -- '-dev' || true)
mapfile -t versions < <("$(dirname "$0")/newest-lines.sh" "${LINES:-2}" "${all[@]}")
[[ ${#versions[@]} -gt 0 ]] || { echo "lite-versions: ERROR $repo has no tag vX.Y.Z" >&2; exit 4; }
printf '%s\n' "${versions[@]}"
