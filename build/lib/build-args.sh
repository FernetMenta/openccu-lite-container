#!/usr/bin/env bash
# Print the --build-arg flags for the Dockerfile, one "--build-arg KEY=VALUE" per line (the value is the rest of the line, it may
# hold spaces). The keys are the `ARG KEY` lines of the Dockerfile that have no default; the values come from the env files, the
# inputs file that build/scripts/derive-inputs.sh writes (.cache/inputs.env) being the source of the versions. A key that no env file
# defines fails the script (exit 1, the key is named) before any build starts. The first file that defines a key wins.
# The platform arguments of BuildKit (TARGETARCH, BUILDPLATFORM, ...) are not passed.
#
#   build/lib/build-args.sh [DOCKERFILE [ENV_FILE...]]
#
# Defaults: Dockerfile of the repository, ${INPUTS_FILE:-.cache/inputs.env}. Nothing is printed when a key is missing. Use in a script:
#   out=$(build/lib/build-args.sh) || exit 1
#   args=(); while read -r flag kv; do args+=("$flag" "$kv"); done <<<"$out"
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
root=$(cd "$here/../.." && pwd)
dockerfile=${1:-$root/Dockerfile}
shift || true
if [[ $# -gt 0 ]]; then envfiles=("$@"); else envfiles=("${INPUTS_FILE:-$root/.cache/inputs.env}"); fi
for f in "$dockerfile" "${envfiles[@]}"; do
    [[ -f $f ]] || { echo "build-args: missing file $f" >&2; exit 1; }
done
predefined=" BUILDPLATFORM BUILDOS BUILDARCH BUILDVARIANT TARGETPLATFORM TARGETOS TARGETARCH TARGETVARIANT "
# the ARG keys of the Dockerfile that have no default
mapfile -t keys < <(grep -E '^ARG [A-Za-z_][A-Za-z0-9_]*$' "$dockerfile" | cut -d' ' -f2 | sort -u)
rc=0
lines=$(
    set -a
    for key in "${keys[@]}"; do
        [[ $predefined == *" $key "* ]] && continue
        found=
        for f in "${envfiles[@]}"; do
            grep -qE "^${key}=" "$f" || continue
            # shellcheck source=/dev/null
            ( source "$f"; printf -- '--build-arg %s=%s\n' "$key" "${!key}" ) && found=1
            break
        done
        if [[ -z $found ]]; then
            echo "build-args: the Dockerfile declares 'ARG $key' but ${envfiles[*]} does not define $key" >&2
            rc=1
        fi
    done
    set +a
    exit "$rc"
) || rc=$?
[[ $rc -eq 0 ]] || exit "$rc"
printf '%s\n' "$lines"
