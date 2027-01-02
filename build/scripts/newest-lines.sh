#!/usr/bin/env bash
# newest-lines.sh - the one definition of "the newest <count> minor lines": the newest version of each of the newest <count> minor
# lines (X.Y), oldest first. The weekly refresh (refresh-versions.sh) and the CI builds (lite-versions.sh) both use it.
#
#   build/scripts/newest-lines.sh <count> <version>...
#
# A version is X.Y.Z or X.Y.Z-<pre-release> (3.1.0-rc.2); anything else is ignored. A pre-release counts only when it is newer than the
# newest stable version (so 3.1.0-rc.2 counts while 3.1.0 is not out, and is dropped after it, and a pre-release of an older line
# never counts). Example with count 2 and 3.0.2, 3.0.3, 3.1.0-rc.2: prints 3.0.3 and 3.1.0-rc.2. Exit code 0; 1 for a bad count.
set -euo pipefail
[[ $# -ge 1 && $1 =~ ^[1-9][0-9]*$ ]] || { echo "usage: $0 <count> <version>..." >&2; exit 1; }
count=$1
shift
# sort key: "~" sorts before the end of the string, so 3.1.0~rc.2 is older than 3.1.0 (GNU sort -V)
sorted=$(printf '%s\n' "$@" | grep -E '^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$' | tr - '~' | sort -u -V || true)
[[ -n $sorted ]] || exit 0
stable=$(grep -v '~' <<<"$sorted" | tail -n 1 || true)
# keep the stable versions and the pre-releases that sort after the newest stable one
awk -v stable="$stable" 'BEGIN { seen = (stable == "") } /~/ { if (seen) print; next } { print; if ($0 == stable) seen = 1 }' <<<"$sorted" |
    awk -F. '{ latest[$1 "." $2] = $0 } END { for (k in latest) print latest[k] }' | sort -V | tail -n "$count" | tr '~' '-'
