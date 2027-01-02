#!/usr/bin/env bash
# refresh-versions.sh - the versions that the weekly base refresh looks at: the highest released version of each of the newest
# <count> minor lines (X.Y), oldest first (the definition of newest-lines.sh).
#
#   build/scripts/refresh-versions.sh <count> <tag>...
#
# Only release tags `<version>-r<n>` count (dev tags and signal tags do not). Example with count 2 and releases 3.0.1, 3.0.2, 3.1.0:
# prints 3.0.2 and 3.1.0. Prints nothing when there is no release tag. Exit code 0; 1 for a bad count.
set -euo pipefail
[[ $# -ge 1 && $1 =~ ^[1-9][0-9]*$ ]] || { echo "usage: $0 <count> <tag>..." >&2; exit 1; }
count=$1
shift
printf '%s\n' "$@" | grep -E '^[0-9]+\.[0-9]+\.[0-9]+-r[0-9]+$' | sed -E 's/-r[0-9]+$//' |
    xargs -r "$(dirname "$0")/newest-lines.sh" "$count" || true
