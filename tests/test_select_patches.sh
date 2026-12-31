#!/usr/bin/env bash
# Unit test for build/lib/select-patches.sh with synthetic patch directories (no network, no engine). Run: tests/test_select_patches.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
script=$here/../build/lib/select-patches.sh
fail=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
check() { # name, expected, actual
    if [[ $2 == "$3" ]]; then ok "$1"; else bad "$1: want '$2' got '$3'"; fi
}
mk() { # DIR file... (relative names; empty files)
    local d=$1 f; shift
    for f in "$@"; do mkdir -p "$d/$(dirname "$f")"; : >"$d/$f"; done
}
names() { sed -e "s|^$1/||"; } # DIR -> relative names, one per line
# series from the version, prerelease ignored
d=$tmp/series; mk "$d" 0001-a.patch 3.0.x/0002-b.patch 3.1.x/0002-c.patch 3.1.x/0003-d.patch 3.0.x/0003-e.patch
for v in 3.0.3 3.0.4 3.0.0-rc.1; do
    check "version $v selects series 3.0.x" "0001-a.patch 3.0.x/0002-b.patch 3.0.x/0003-e.patch" "$("$script" "$d" "$v" | names "$d" | xargs)"
done
for v in 3.1.0-rc.0 3.1.0 3.1.2+build5; do
    check "version $v selects series 3.1.x" "0001-a.patch 3.1.x/0002-c.patch 3.1.x/0003-d.patch" "$("$script" "$d" "$v" | names "$d" | xargs)"
done
if "$script" "$d" 3.1 >/dev/null 2>"$tmp/err"; then bad "a version without a patch level is accepted"; else ok "a malformed version fails"; fi
# merge order: by number, parent and series folder mixed
d=$tmp/order; mk "$d" 0001-a.patch 0003-c.patch 0005-e.patch 3.0.x/0002-b.patch 3.0.x/0004-d.patch 3.0.x/README.md README.md test-packages
check "merge order is the number order across both folders" "0001-a.patch 3.0.x/0002-b.patch 0003-c.patch 3.0.x/0004-d.patch 0005-e.patch" \
    "$("$script" "$d" 3.0.1 | names "$d" | xargs)"
# only the parent folder: no series folder needed
d=$tmp/plain; mk "$d" 0001-a.patch 0002-b.patch
check "no series folder when the parent has every number" "0001-a.patch 0002-b.patch" "$("$script" "$d" 4.7.0 | names "$d" | xargs)"
# a number in both places
d=$tmp/dup; mk "$d" 0001-a.patch 0002-b.patch 3.0.x/0002-c.patch
if out=$("$script" "$d" 3.0.3 2>&1 >/dev/null); then bad "duplicate number accepted"; elif [[ $out == *"0002 exists twice for series 3.0.x"* ]]; then ok "duplicate number fails and names the number and the series"; else bad "duplicate message: $out"; fi
check "the duplicate is only an error for its own series" "0001-a.patch 0002-b.patch" "$("$script" "$d" 3.1.0 2>/dev/null | names "$d" | xargs)"
# a gap in the numbers
d=$tmp/gap; mk "$d" 0001-a.patch 0003-c.patch
if out=$("$script" "$d" 3.0.3 2>&1 >/dev/null); then bad "gap accepted"; elif [[ $out == *"0002 is missing for series 3.0.x"* ]]; then ok "gap fails and names the number and the series"; else bad "gap message: $out"; fi
# a series folder is missing and its patch is required (another series has it)
d=$tmp/missing; mk "$d" 0001-a.patch 3.0.x/0002-b.patch
if out=$("$script" "$d" 3.2.0 2>&1 >/dev/null); then bad "series without its patch accepted"; elif [[ $out == *"0002 is missing for series 3.2.x"* ]]; then ok "series folder missing, patch required: fails with number and series"; else bad "missing series message: $out"; fi
check "the series that has the folder still works" "0001-a.patch 3.0.x/0002-b.patch" "$("$script" "$d" 3.0.9 | names "$d" | xargs)"
# a file that is not named like a patch
d=$tmp/name; mk "$d" 0001-a.patch x-b.patch
if "$script" "$d" 3.0.3 >/dev/null 2>&1; then bad "badly named patch accepted"; else ok "a patch without a number prefix fails"; fi
# the real directory: both series of today are complete
for v in 3.0.3 3.1.0-rc.0; do
    n=$("$script" "$here/../patches/occulited" "$v" 2>&1 | grep -c '\.patch$')
    check "patches/occulited has a complete set for $v" 15 "$n"
done
[[ $fail -eq 0 ]] && echo "all ok" || { echo "FAILED"; exit 1; }
