#!/usr/bin/env bash
# Compare the generated /www (stage www-gen of the Dockerfile) with tests/www-manifest.txt, the sha256 of the 3.0.2 release's files.
#
#   build/lib/check-www.sh OUTDIR MANIFEST LITE_INDEX_HTML
#
# OUTDIR holds stage/www (the real tree) and ref/www (the same generation without the homebrew devices), LITE_INDEX_HTML is www/index.html
# of the lite-stage (it comes from openccu-lite's glue, not from the generation). Fails on anything not listed here:
#   1. the reference tree equals the manifest, apart from www/index.html, so the generation reproduces the release;
#   2. the real tree differs from the reference only by added HB files (basename hb-, hb_, hbw-, hbw_) and a changed DEVDB.tcl (the HB entries).
# The differences are written to OUTDIR/hb-differences.txt.
set -euo pipefail
[[ $# -eq 3 ]] || { sed -n '2,10p' "$0"; exit 2; }
out=$1
manifest=$2
index=$3
for f in "$manifest" "$index"; do
    [[ -f $f ]] || { echo "missing input: $f" >&2; exit 1; }
done
for d in "$out/stage/www" "$out/ref/www"; do
    [[ -d $d ]] || { echo "missing input directory: $d" >&2; exit 1; }
done
listing() { # DIR -> "sha256  www/<path>" sorted by path in the C locale
    (cd "$1" && find www -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum)
}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail=0
# the index.html of the glue must be the one of the manifest
want=$(grep '  www/index.html$' "$manifest" | cut -d' ' -f1)
got=$(sha256sum "$index" | cut -d' ' -f1)
if [[ $want != "$got" ]]; then
    echo "error: www/index.html of the glue is $got, $manifest has $want" >&2
    fail=1
fi
# 1. reference tree against the manifest
grep -v '  www/index.html$' "$manifest" >"$tmp/manifest"
listing "$out/ref" >"$tmp/ref"
if ! diff -u "$tmp/manifest" "$tmp/ref" >"$tmp/ref.diff"; then
    echo "error: the reference tree (no homebrew devices) differs from $manifest:" >&2
    head -30 "$tmp/ref.diff" >&2
    fail=1
fi
# 2. real tree against the reference tree
listing "$out/stage" >"$tmp/stage"
awk '{print $2}' "$tmp/ref" >"$tmp/ref.paths"
awk '{print $2}' "$tmp/stage" >"$tmp/stage.paths"
comm -13 "$tmp/ref.paths" "$tmp/stage.paths" >"$tmp/added"
comm -23 "$tmp/ref.paths" "$tmp/stage.paths" >"$tmp/removed"
awk 'NR==FNR { h[$2] = $1; next } ($2 in h) && h[$2] != $1 { print $2 }' "$tmp/ref" "$tmp/stage" >"$tmp/changed"
if [[ -s $tmp/removed ]]; then echo "error: files of the release are missing from the generated tree:" >&2; cat "$tmp/removed" >&2; fail=1; fi
nonhb=$(grep -viE '(^|/)hbw?[-_][^/]*$' "$tmp/added" || true)
if [[ -n $nonhb ]]; then echo "error: generated files that are neither in the release nor homebrew files:" >&2; echo "$nonhb" >&2; fail=1; fi
if [[ $(cat "$tmp/changed") != "www/config/devdescr/DEVDB.tcl" ]]; then
    echo "error: expected exactly DEVDB.tcl to differ from the reference, got:" >&2; cat "$tmp/changed" >&2; fail=1
fi
if ! grep -q 'HB-' "$out/stage/www/config/devdescr/DEVDB.tcl"; then echo "error: DEVDB.tcl has no HB- entry" >&2; fail=1; fi
if [[ -n $(find "$out/stage/www" \( -iname 'occu-logo*' -o -iname 'rssi-icon*' \)) ]]; then echo "error: occu-logo* or rssi-icon* in /www" >&2; fail=1; fi
{
    echo "# Differences of the generated /www to the 3.0.2 release (tests/www-manifest.txt), made by build/lib/check-www.sh"
    echo "# added: $(wc -l <"$tmp/added") files (homebrew devices); changed: $(wc -l <"$tmp/changed") (DEVDB.tcl); removed: $(wc -l <"$tmp/removed")"
    sed 's/^/added   /' "$tmp/added"
    sed 's/^/changed /' "$tmp/changed"
} >"$out/hb-differences.txt"
[[ $fail -eq 0 ]] || exit 1
echo ">> /www checked: $(wc -l <"$tmp/stage") files; equal to the release apart from $(wc -l <"$tmp/added") homebrew files and DEVDB.tcl (see $out/hb-differences.txt)"
