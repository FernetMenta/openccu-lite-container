#!/usr/bin/env bash
# parse-release-tag.sh - classify a pushed git tag of the build workflow and print what the build needs, as KEY=VALUE lines
# (append them to $GITHUB_OUTPUT).
#
#   build/scripts/parse-release-tag.sh <tag>
#
# Buildable tags (no `v` prefix; docs/building.md, "Versioning and release tags"):
#   <version>-r<n>      release build, e.g. 3.0.2-r3: immutable tag plus the alias <version> and `latest`
#   <version>-dev-r<n>  dev build, e.g. 3.0.2-dev-r2 or 3.1.0-beta.1-dev-r1: the immutable tag only
# <version> is the openccu-lite version. Pre-release versions (3.1.0-beta.1) are dev-only.
# Not buildable: a plain <version> or <version>.<n> (release signals, handled by release-promote.yml), a release tag of a pre-release
# version, anything else. They exit 1 with a message that says why.
#
# Output (stdout): release_tag, release_version (empty for a dev tag), is_dev, lite_version (the openccu-lite version to derive from).
# Exit codes: 0 buildable, 1 not buildable (the message is on stderr; under GITHUB_ACTIONS also as ::error).
set -euo pipefail
err() {
    echo "parse-release-tag: $1" >&2
    [[ -z ${GITHUB_ACTIONS:-} ]] || echo "::error title=$2::$1" >&2
    exit 1
}
[[ $# -eq 1 ]] || { echo "usage: $0 <tag>" >&2; exit 1; }
name=$1
if [[ $name =~ ^([0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?)-dev-r[0-9]+$ ]]; then
    printf 'release_tag=%s\nrelease_version=\nis_dev=true\nlite_version=%s\n' "$name" "${BASH_REMATCH[1]}"
elif [[ $name =~ ^([0-9]+\.[0-9]+\.[0-9]+)-r[0-9]+$ ]]; then
    printf 'release_tag=%s\nrelease_version=%s\nis_dev=false\nlite_version=%s\n' "$name" "${BASH_REMATCH[1]}" "${BASH_REMATCH[1]}"
elif [[ $name =~ ^[0-9]+\.[0-9]+\.[0-9]+-[0-9A-Za-z.-]+-r[0-9]+$ ]]; then
    err "Tag '$name' is a release tag of a pre-release version. Pre-release versions are dev-only; use <version>-dev-r<n> (for example 3.1.0-beta.1-dev-r1)." "Pre-release release tag"
elif [[ $name =~ ^[0-9]+\.[0-9]+\.[0-9]+(\.[0-9]+)?$ ]]; then
    err "Tag '$name' is a release signal, not a buildable tag. release-promote.yml turns it into <version>-r<n>." "Release signal"
else
    err "Tag '$name' is not a buildable image tag. Expected <version>-r<n> (for example 3.0.2-r3) or <version>-dev-r<n> (for example 3.0.2-dev-r2)." "Bad tag"
fi
