#!/usr/bin/env bash
# Unit test for the release scripts: plan-release-tags.sh, parse-release-tag.sh, decide-latest.sh, refresh-versions.sh
# (no network, no engine). Run: tests/test_release_tags.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
scripts=$here/../build/scripts
fail=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }
check() { # name, expected, actual
    if [[ $2 == "$3" ]]; then ok "$1"; else bad "$1: want '$2' got '$3'"; fi
}
tags=(3.0.1-r1 3.0.1-r2 3.0.2-dev-r1 3.0.2-dev-r7 3.0.2-r1 3.0.2-r2 3.0.2-r10 3.0.3-dev-r1 3.1.0-beta.1-dev-r2 3.0.2 3.0.2.1 3.0.20-r4 latest)

# --- plan-release-tags.sh: helpers ------------------------------------------------------------------------------------------------
# shellcheck source=../build/scripts/plan-release-tags.sh
CHECK_LIB=1 source "$scripts/plan-release-tags.sh"
set +e +o pipefail   # the sourced script sets -e
check "signal_version 3.0.2" 3.0.2 "$(signal_version 3.0.2)"
check "signal_version 3.0.2.1" 3.0.2 "$(signal_version 3.0.2.1)"
for s in 3.0 3.0.2-r1 3.0.2-dev-r1 v3.0.2 3.0.2.1.1 3.0.2-beta.1 "" abc 3.0.2.; do
    if signal_version "$s" >/dev/null 2>&1; then bad "signal_version accepts '$s'"; else ok "signal_version rejects '$s'"; fi
done
check "highest release revision (numeric, 10 > 2; dev tags and other versions ignored)" 10 "$(highest_release_rev 3.0.2 "${tags[@]}")"
check "highest release revision of a version with dev tags only" 0 "$(highest_release_rev 3.0.3 "${tags[@]}")"
check "3.0.2 does not match 3.0.20" 4 "$(highest_release_rev 3.0.20 "${tags[@]}")"
check "the dots of the version are literal" 0 "$(highest_release_rev 3.0.2 3x0y2-r5)"
check "next release tag" 3.0.2-r11 "$(next_release_tag 3.0.2 "${tags[@]}")"
check "next release tag without any tag is r1" 3.0.3-r1 "$(next_release_tag 3.0.3 "${tags[@]}")"
check "next release tag after a leading zero revision" 3.0.2-r8 "$(next_release_tag 3.0.2 3.0.2-r07)"
# --- plan-release-tags.sh: the script ---------------------------------------------------------------------------------------------
check "signal 3.0.2 plans r11" 3.0.2-r11 "$("$scripts/plan-release-tags.sh" 3.0.2 "${tags[@]}" 2>/dev/null)"
check "signal 3.0.2.1 plans the same version" 3.0.2-r11 "$("$scripts/plan-release-tags.sh" 3.0.2.1 "${tags[@]}" 2>/dev/null)"
check "signal 3.0.3 (dev tags only) plans r1" 3.0.3-r1 "$("$scripts/plan-release-tags.sh" 3.0.3 "${tags[@]}" 2>/dev/null)"
check "signal without any tag plans r1" 4.0.0-r1 "$("$scripts/plan-release-tags.sh" 4.0.0 2>/dev/null)"
"$scripts/plan-release-tags.sh" 3.0.2-r1 "${tags[@]}" >/dev/null 2>&1; check "a release tag is not a signal (exit 1)" 1 $?
"$scripts/plan-release-tags.sh" >/dev/null 2>&1; check "no argument (exit 1)" 1 $?

# --- parse-release-tag.sh -------------------------------------------------------------------------------------------------------
parse() { "$scripts/parse-release-tag.sh" "$1" 2>/dev/null | tr '\n' ' '; }
check "release tag" "release_tag=3.0.2-r3 release_version=3.0.2 is_dev=false lite_version=3.0.2 " "$(parse 3.0.2-r3)"
check "dev tag" "release_tag=3.0.2-dev-r2 release_version= is_dev=true lite_version=3.0.2 " "$(parse 3.0.2-dev-r2)"
check "dev tag of a pre-release version" "release_tag=3.1.0-beta.1-dev-r1 release_version= is_dev=true lite_version=3.1.0-beta.1 " "$(parse 3.1.0-beta.1-dev-r1)"
check "release tag with a two digit revision" "release_tag=10.20.30-r12 release_version=10.20.30 is_dev=false lite_version=10.20.30 " "$(parse 10.20.30-r12)"
for t in 3.1.0-beta.1-r1 3.0.2 3.0.2.1 v3.0.2-r1 3.0.2-r 3.0.2-dev-r 3.0-r1 latest main 3.0.2-r1x 3.0.2-dev-rx; do
    out=$("$scripts/parse-release-tag.sh" "$t" 2>&1 >/dev/null); rc=$?
    if [[ $rc -eq 1 && $out == *"$t"* ]]; then ok "'$t' is refused and named"; else bad "'$t': rc $rc, '$out'"; fi
done
msg=$("$scripts/parse-release-tag.sh" 3.0.2 2>&1)
if grep -q 'release signal' <<<"$msg"; then ok "a signal is explained"; else bad "signal message"; fi
msg=$("$scripts/parse-release-tag.sh" 3.1.0-beta.1-r1 2>&1)
if grep -q 'dev-only' <<<"$msg"; then ok "a pre-release release tag is explained"; else bad "pre-release message"; fi
msg=$(GITHUB_ACTIONS=true "$scripts/parse-release-tag.sh" 3.0.2 2>&1)
if grep -q '^::error title=Release signal::' <<<"$msg"; then ok "annotation under GITHUB_ACTIONS"; else bad "annotation"; fi

# --- decide-latest.sh -----------------------------------------------------------------------------------------------------------
dl() { "$scripts/decide-latest.sh" "$@" 2>/dev/null; }
check "dev build never gets latest" "" "$(dl true "" "${tags[@]}")"
check "no version never gets latest" "" "$(dl false "" "${tags[@]}")"
check "the highest version gets latest" latest "$(dl false 3.0.20 "${tags[@]}")"
check "a revision of the highest version gets latest (10th tag of 3.0.20 sorts as 3.0.20)" latest "$(dl false 3.0.20 3.0.20-r1 3.0.2-r10)"
check "an older version does not get latest (3.0.2 < 3.0.20)" "" "$(dl false 3.0.2 "${tags[@]}")"
check "version order is numeric, not alphabetic (3.0.10 > 3.0.9)" latest "$(dl false 3.0.10 3.0.9-r1 3.0.10-r1)"
check "no release tag at all gets latest" latest "$(dl false 3.0.2)"
check "dev and signal tags do not count" latest "$(dl false 3.0.2 4.0.0-dev-r1 4.0.0 4.0.0.1)"

# --- refresh-versions.sh --------------------------------------------------------------------------------------------------------
rv() { "$scripts/refresh-versions.sh" "$@" 2>/dev/null | tr '\n' ' '; }
check "latest version of each of the newest two minor lines" "3.0.20 3.1.0 " "$(rv 2 3.0.1-r1 3.0.2-r3 3.0.20-r4 3.1.0-r1 2.9.9-r1)"
check "one line only" "3.1.0 " "$(rv 1 3.0.1-r1 3.1.0-r1 3.0.9-r1)"
check "fewer lines than the count" "3.0.2 " "$(rv 2 3.0.1-r1 3.0.2-r3)"
check "dev and signal tags are ignored" "3.0.2 " "$(rv 2 3.0.2-r1 3.1.0-dev-r1 3.1.0 3.1.0.1)"
check "no release tag prints nothing" "" "$(rv 2 3.1.0-dev-r1 3.1.0)"
"$scripts/refresh-versions.sh" x 3.0.2-r1 >/dev/null 2>&1; check "a bad count exits 1" 1 $?

# --- newest-lines.sh: the definition of the newest minor lines, used by refresh-versions.sh ----------------
nl() { "$scripts/newest-lines.sh" "$@" 2>/dev/null | tr '\n' ' '; }
check "stable only: the newest of each of two lines" "3.0.3 3.1.2 " "$(nl 2 3.0.1 3.0.3 3.0.2 3.1.0 3.1.2 2.9.9)"
check "a pre-release newer than the newest stable counts" "3.0.3 3.1.0-rc.2 " "$(nl 2 3.0.2 3.0.3 3.1.0-rc.1 3.1.0-rc.2)"
check "pre-releases are ordered by number, not by text" "3.0.3 3.1.0-rc.10 " "$(nl 2 3.0.3 3.1.0-rc.2 3.1.0-rc.10)"
check "a pre-release older than its stable version is dropped" "3.0.3 3.1.0 " "$(nl 2 3.0.3 3.1.0-rc.2 3.1.0)"
check "a pre-release of an older line is ignored" "3.0.3 3.1.0 " "$(nl 2 3.0.3 3.0.4-rc.1 3.1.0 3.0.0-beta.1)"
check "only one line exists" "3.0.3 " "$(nl 2 3.0.2 3.0.3)"
check "count 1" "3.1.0-rc.2 " "$(nl 1 3.0.3 3.1.0-rc.2)"
check "only pre-releases" "3.1.0-rc.1 " "$(nl 2 3.1.0-rc.0 3.1.0-rc.1)"
check "malformed versions are ignored" "3.0.3 " "$(nl 2 3.0.3 3.1 v3.1.0 latest 3.1.0.1)"
check "no version prints nothing" "" "$(nl 2)"
"$scripts/newest-lines.sh" 0 3.0.3 >/dev/null 2>&1; check "a bad count exits 1" 1 $?
check "refresh-versions.sh ignores pre-release tags" "3.0.2 " "$(rv 2 3.0.2-r1 3.1.0-rc.2-r1)"
# --- tagged-version.sh: the version a push or pull request builds, from the repository's own image tags ----------------
tv() { "$scripts/tagged-version.sh" "$@" 2>/dev/null; }
check "dev tags count while there is no release" "3.1.0-rc.2" "$(tv 3.1.0-rc.0-dev-r4 3.1.0-rc.2-dev-r3 3.1.0-rc.2-dev-r1)"
check "the highest version of release and dev tags" "3.1.0" "$(tv 3.0.3-r2 3.1.0-rc.2-dev-r3 3.1.0-r1 3.0.3-dev-r9)"
check "a pre-release sorts before its release" "3.1.0" "$(tv 3.1.0-r1 3.1.0-rc.2-dev-r3)"
check "signal tags and other tags are ignored" "3.0.3" "$(tv 3.0.3-r1 3.1.0 3.1.0.1 latest v3.2.0-r1)"
"$scripts/tagged-version.sh" 3.1.0 x >/dev/null 2>&1; check "no image tag exits 4" 4 $?
exit $fail
