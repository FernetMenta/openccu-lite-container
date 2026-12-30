#!/usr/bin/env bash
# latest-lite-version.sh - print the newest stable openccu-lite version (the highest tag vX.Y.Z of the openccu-lite repository).
# CI builds without a release signal (push, pull request) use it as the version to derive the inputs from.
#
#   build/scripts/latest-lite-version.sh
#
# Environment: LITE_REPO (default https://git.openccu-lite.de/openccu-lite/openccu-lite.git).
# Exit codes: 0 printed, 3 the repository cannot be listed, 4 it has no stable version tag.
set -euo pipefail
repo=${LITE_REPO:-https://git.openccu-lite.de/openccu-lite/openccu-lite.git}
n=1
until out=$(git ls-remote --tags --refs "$repo" 'refs/tags/v*' 2>/dev/null); do
    [[ $n -lt 3 ]] || { echo "latest-lite-version: ERROR cannot list the tags of $repo" >&2; exit 3; }
    n=$((n + 1)); sleep "${RETRY_SLEEP:-2}"
done
latest=$(sed -n 's|^[0-9a-f]*[[:space:]]refs/tags/v\([0-9]\{1,\}\.[0-9]\{1,\}\.[0-9]\{1,\}\)$|\1|p' <<<"$out" | sort -V | tail -n 1)
[[ -n $latest ]] || { echo "latest-lite-version: ERROR $repo has no tag vX.Y.Z" >&2; exit 4; }
printf '%s\n' "$latest"
