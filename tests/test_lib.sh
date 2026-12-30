#!/usr/bin/env bash
# Unit tests for build/lib/lib.sh. Run: tests/test_lib.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=../build/lib/lib.sh
source "$here/../build/lib/lib.sh"

fail=0
check() { # name, expected, actual
    if [[ $2 == "$3" ]]; then echo "ok   $1"; else echo "FAIL $1: want '$2' got '$3'"; fail=1; fi
}
check_rc() { # name, expected rc, actual rc
    if [[ $2 -eq $3 ]]; then echo "ok   $1"; else echo "FAIL $1: want rc $2 got $3"; fail=1; fi
}

check "to_docker_arch x86_64" amd64 "$(to_docker_arch x86_64)"
check "to_docker_arch aarch64" arm64 "$(to_docker_arch aarch64)"

tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT


check "s6_asset amd64" x86_64 "$(s6_asset amd64)"
check "s6_asset arm64" aarch64 "$(s6_asset arm64)"
s6_asset riscv 2>/dev/null; check_rc "s6_asset bad arch" 2 $?
printf 'hello\n' >"$tmp/p.bin"
good=$(sha256sum "$tmp/p.bin" | awk '{print $1}')
verify_pinned_sha256 "$tmp/p.bin" "$good"; check_rc "pinned ok" 0 $?
verify_pinned_sha256 "$tmp/p.bin" deadbeef 2>/dev/null; check_rc "pinned mismatch" 1 $?
repo=$tmp/repo
git init -q "$repo" && git -C "$repo" -c user.name=t -c user.email=t@t commit -q --allow-empty -m x
head=$(git -C "$repo" rev-parse HEAD)
verify_git_commit "$repo" "$head"; check_rc "git commit matches" 0 $?
verify_git_commit "$repo" "$(printf '0%.0s' {1..40})" 2>/dev/null; check_rc "git commit other" 1 $?
verify_git_commit "$repo" "${head:0:7}" 2>/dev/null; check_rc "git commit short hash" 1 $?
verify_git_commit "$tmp" "$head" 2>/dev/null; check_rc "git commit not a repo" 1 $?
exit $fail
