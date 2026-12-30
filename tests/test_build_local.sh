#!/usr/bin/env bash
# Unit test for the parameter handling of build/scripts/build-local.sh: the openccu-lite version is required and has no default, the
# check comes before anything else (no engine, no network), and the script does not change versions.env. Run: tests/test_build_local.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
root=$here/..
script=$root/build/scripts/build-local.sh
fail=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
# a PATH with bash and dirname only: no docker, no podman, no git, no curl
mkdir "$tmp/bin"
for t in bash dirname; do ln -s "$(command -v "$t")" "$tmp/bin/$t"; done
run() { PATH=$tmp/bin "$tmp/bin/bash" "$script" "$@" >"$tmp/out" 2>&1; rc=$?; }
sum_before=$(sha256sum "$root/versions.env")
for args in "" "single" "multi" "single 3.x" "single v3.0.2" "single 3.0" "single 3.0.2.1.1" "multi abc" "bogus"; do
    # shellcheck disable=SC2086  # the words are the arguments
    run $args
    if [[ $rc -eq 1 ]] && grep -q 'the openccu-lite version is required (and has no default)' "$tmp/out"; then ok "'$args' is refused (exit 1, says the version is required)"; else bad "'$args': exit $rc: $(cat "$tmp/out")"; fi
done
# a good version passes the check and reaches the engine check (no docker on the PATH of this test)
for args in "single 3.0.2" "3.0.2" "multi 3.0.2" "single 3.1.0-beta.1"; do
    # shellcheck disable=SC2086
    run $args
    if [[ $rc -eq 1 ]] && grep -q "'docker' not found on PATH" "$tmp/out"; then ok "'$args' is accepted and reaches the engine check"; else bad "'$args': exit $rc: $(cat "$tmp/out")"; fi
done
CONTAINER_ENGINE=nonsense run single 3.0.2
if [[ $rc -eq 1 ]] && grep -q "unknown CONTAINER_ENGINE 'nonsense'" "$tmp/out"; then ok "an unknown engine is refused"; else bad "engine: exit $rc: $(cat "$tmp/out")"; fi
if [[ $sum_before == "$(sha256sum "$root/versions.env")" ]]; then ok "versions.env is unchanged"; else bad "versions.env changed"; fi
exit $fail
