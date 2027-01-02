#!/usr/bin/env bash
# tagged-version.sh - print the openccu-lite version that CI builds for a push or a pull request: the highest version among this
# repository's own image tags, release tags <version>-r<n> and dev tags <version>-dev-r<n> alike (so a new upstream version is only
# built once someone tagged it, for example as a dev tag to evaluate it). Dev tags count while no release exists (user, 2027-01-02).
#
#   build/scripts/tagged-version.sh [tag...]      (no arguments: the tags of the git checkout, `git tag -l`)
#
# Exit codes: 0 printed, 4 no image tag found.
set -euo pipefail
if [[ $# -gt 0 ]]; then tags=("$@"); else mapfile -t tags < <(git tag -l); fi
versions=()
for t in "${tags[@]}"; do
    [[ $t =~ ^([0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?)-(dev-)?r[0-9]+$ ]] || continue
    v=${BASH_REMATCH[1]}
    [[ $v == *-dev ]] && continue
    versions+=("$v")
done
[[ ${#versions[@]} -gt 0 ]] || { echo "tagged-version: ERROR no image tag <version>-r<n> or <version>-dev-r<n>" >&2; exit 4; }
# the highest version, pre-releases sorted before their release (3.1.0-rc.2 < 3.1.0)
printf '%s\n' "${versions[@]}" | tr - '~' | sort -u -V | tail -n 1 | tr '~' '-'
