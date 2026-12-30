#!/usr/bin/env bash
# Pure helper functions for the fetch scripts. No network, no side effects, so
# they can be tested (tests/test_lib.sh).

# to_docker_arch uname-style arch -> amd64|arm64
to_docker_arch() {
    case $1 in
        x86_64|amd64) echo amd64 ;;
        aarch64|arm64) echo arm64 ;;
        *) echo "to_docker_arch: unsupported '$1'" >&2; return 2 ;;
    esac
}
# s6_asset ARCH -> prints the s6-overlay architecture name (x86_64|aarch64).
s6_asset() {
    case $1 in
        amd64) echo x86_64 ;;
        arm64) echo aarch64 ;;
        *) echo "s6_asset: unsupported architecture '$1' (amd64|arm64)" >&2; return 2 ;;
    esac
}
# verify_pinned_sha256 FILE HEX -> 0 if the file's SHA256 equals HEX.
verify_pinned_sha256() {
    local file=$1 want=$2 got
    got=$(sha256sum "$file" | awk '{print $1}')
    if [[ $want != "$got" ]]; then
        echo "verify_pinned_sha256: MISMATCH for $(basename "$file"): want $want got $got" >&2
        return 1
    fi
}
# verify_git_commit DIR COMMIT -> 0 if COMMIT is 40 hex digits and HEAD of the repository in DIR is COMMIT.
verify_git_commit() {
    local dir=$1 want=$2 got
    if [[ ! $want =~ ^[0-9a-f]{40}$ ]]; then
        echo "verify_git_commit: '$want' is not a full 40-digit commit id" >&2
        return 1
    fi
    got=$(git -C "$dir" rev-parse HEAD 2>/dev/null) || { echo "verify_git_commit: $dir is not a git repository" >&2; return 1; }
    if [[ $want != "$got" ]]; then
        echo "verify_git_commit: MISMATCH in $dir: want $want got $got" >&2
        return 1
    fi
}
