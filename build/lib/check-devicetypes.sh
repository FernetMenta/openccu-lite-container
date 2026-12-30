#!/usr/bin/env bash
# Byte comparison of the committed device types with the generator output (design section 2, "Generated device types").
# openccu-lite builds with -DBUILD_DEVICETYPES=ON, which runs build-tools/bidcos-devicetype-strip over
# src/devicetypes/{rftypes,hs485types}/*.xml and writes firmware/. We take the committed firmware/ of the Base tag instead,
# which is allowed only if both are equal.
#
#   build/lib/check-devicetypes.sh EQ3_SRC_TAR STAGE_DIR
#
# EQ3_SRC_TAR is the eq3-src.tar of the Dockerfile stage eq3-split, STAGE_DIR is its data/stage. Exit 0 when every generated file equals the
# file of firmware/ and both directories hold the same *.xml names; otherwise the differences are listed and the exit code
# is 1 (then switch the Dockerfile stage eq3 to -DBUILD_DEVICETYPES=ON and take firmware/ from the build output).
set -euo pipefail
[[ $# -eq 2 ]] || { sed -n '2,12p' "$0"; exit 2; }
tarball=$1 stage=$2
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
tar -xf "$tarball" -C "$tmp" build-tools/bidcos-devicetype-strip src/devicetypes/rftypes src/devicetypes/hs485types
diffs=0 n=0
for fam in rftypes hs485types; do
    mkdir -p "$tmp/gen/$fam"
    for f in "$tmp/src/devicetypes/$fam"/*.xml; do
        b=$(basename "$f")
        n=$((n + 1))
        if ! bash "$tmp/build-tools/bidcos-devicetype-strip" "$f" -o "$tmp/gen/$fam/$b"; then
            echo "DIFF $fam/$b: the generator failed"; diffs=$((diffs + 1)); continue
        fi
        if [[ ! -f $stage/firmware/$fam/$b ]]; then
            echo "DIFF $fam/$b: not in firmware/"; diffs=$((diffs + 1))
        elif ! cmp -s "$tmp/gen/$fam/$b" "$stage/firmware/$fam/$b"; then
            echo "DIFF $fam/$b: differs from the generator output"; diffs=$((diffs + 1))
        fi
    done
    while IFS= read -r b; do
        [[ -f $tmp/src/devicetypes/$fam/$b ]] || { echo "DIFF $fam/$b: in firmware/ but no source file"; diffs=$((diffs + 1)); }
    done < <(cd "$stage/firmware/$fam" && find . -maxdepth 1 -name '*.xml' -printf '%f\n' | sort)
done
if [[ $diffs -ne 0 ]]; then
    echo "error: $diffs device type differences; enable -DBUILD_DEVICETYPES=ON in the Dockerfile stage eq3 and take firmware/ from the build" >&2
    exit 1
fi
echo ">> device types: $n generated files are byte-equal to firmware/"
