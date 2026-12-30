#!/usr/bin/env bash
# check-lite-tag.sh - succeed when the openccu-lite tag v<version> exists. release-promote.yml uses it to refuse a release signal for a
# version that openccu-lite does not have, before any release tag is created.
#
#   build/scripts/check-lite-tag.sh <openccu-lite-version>
#
# Environment: LITE_REPO (default https://git.openccu-lite.de/openccu-lite/openccu-lite.git), RETRY_SLEEP.
# Exit codes: 0 the tag exists (its commit is printed), 2 usage, 3 the repository cannot be listed, 4 there is no such tag.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=../lib/derive.sh
source "$here/../lib/derive.sh"
[[ $# -eq 1 && $1 =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$ ]] || { echo "usage: $0 <openccu-lite-version, for example 3.0.2>" >&2; exit 2; }
repo=${LITE_REPO:-https://git.openccu-lite.de/openccu-lite/openccu-lite.git}
rc=0
commit=$(git_tag_commit "$repo" "v$1" 2>"${TMPDIR:-/tmp}/check-lite-tag.$$") || rc=$?
detail=$(cat "${TMPDIR:-/tmp}/check-lite-tag.$$"); rm -f "${TMPDIR:-/tmp}/check-lite-tag.$$"
case $rc in
    0) printf '%s\n' "$commit" ;;
    "$E_MISSING") die "$E_MISSING" "openccu-lite has no version $1: not found: $detail" ;;
    *) die "$E_NET" "openccu-lite tag v$1: network failure: $detail" ;;
esac
