#!/usr/bin/env bash
# decide-latest.sh - decide whether a release build also gets the `latest` tag.
#
#   build/scripts/decide-latest.sh <is_dev> <pushed-version> <tag>...
#
# <is_dev> is true for a dev build, <pushed-version> the openccu-lite version of the pushed release tag (empty for a dev build),
# <tag>... all git tags (typically `git tag --list`). A dev build never gets `latest`. A release build gets it when its version is not
# older than the highest version that has a release tag `<version>-r<n>` (version order, sort -V), so the rebuild of an old version
# does not take `latest` away from a newer one.
# Output: `latest` or nothing. Exit code 0.
set -euo pipefail
[[ $# -ge 2 ]] || { echo "usage: $0 <is_dev> <pushed-version> <tag>..." >&2; exit 1; }
is_dev=$1 pushed=$2
shift 2
if [[ $is_dev == true || -z $pushed ]]; then
    echo "decide-latest: dev build (or no release version): no latest." >&2
    exit 0
fi
highest=$(printf '%s\n' "$@" | grep -E '^[0-9]+\.[0-9]+\.[0-9]+-r[0-9]+$' | sed -E 's/-r[0-9]+$//' | sort -u -V | tail -n 1 || true)
if [[ -z $highest ]]; then
    echo "decide-latest: no release tag yet; $pushed is the highest: latest." >&2
    echo latest
    exit 0
fi
max=$(printf '%s\n%s\n' "$pushed" "$highest" | sort -V | tail -n 1)
if [[ $max == "$pushed" ]]; then
    echo "decide-latest: $pushed >= highest release version $highest: latest." >&2
    echo latest
else
    echo "decide-latest: $pushed is older than the highest release version $highest: no latest." >&2
fi
