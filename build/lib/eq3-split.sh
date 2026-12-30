#!/usr/bin/env bash
# Split the pinned OpenCCU-Base tree with the path list of the pinned openccu-lite (build/lib/eq3_paths.py, design section 2) into
#   OUTDIR/eq3-src.tar     the build input of the Dockerfile stage eq3 (CMakeLists.txt, cmake/, build-tools/, licenses/, src/)
#   OUTDIR/data/stage/     the non-ELF parts, any architecture: opt/HMServer/{HMIPServer.jar,HMServer.jar,coupling,groups},
#                          opt/HmIP, firmware/ (with the HB device types), etc/config_templates (crRFD.conf patched)
#
#   build/lib/eq3-split.sh LITE_SRC_TAR EQ3_GIT_TAR OUTDIR
#
# LITE_SRC_TAR is the lite-src.tar of the stage lite-src, EQ3_GIT_TAR the git archive of the pinned OpenCCU-Base commit (made by the
# stage eq3-split, which has checked the commit). The pin check of build/lib/lib-pins.sh is repeated here. The jars are verified
# against the derived sha256 (the variables are in the environment), the crRFD.conf patch and its guard must succeed, and
# the committed firmware/ must equal the device type generator output (build/lib/check-devicetypes.sh). The patch file is
# patches/eq3-config/0001-crrfd-no-remove-unreachable-clients.patch, found in PATCH_DIR (default: ../../patches/eq3-config).
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib.sh
source "$here/lib.sh"
# shellcheck source=lib-pins.sh
source "$here/lib-pins.sh"
# shellcheck source=lib-eq3.sh
source "$here/lib-eq3.sh"
[[ $# -eq 3 ]] || { sed -n '2,15p' "$0"; exit 2; }
litetar=$1
basetar=$2
outdir=$3
patch_dir=${PATCH_DIR:-$here/../../patches/eq3-config}
for f in "$litetar" "$basetar"; do
    [[ -f $f ]] || { echo "missing input: $f" >&2; exit 1; }
done
command -v patch >/dev/null || { echo "missing tool: patch" >&2; exit 1; }
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
tar -xOf "$litetar" LITE-VERSION >"$tmp/LITE-VERSION" || { echo "error: LITE-VERSION is not in $litetar" >&2; exit 1; }
tar -xOf "$litetar" buildroot-external/package/openccu-base/openccu-base.mk >"$tmp/openccu-base.mk" ||
    { echo "error: openccu-base.mk is not in $litetar" >&2; exit 1; }
check_pins "$tmp/LITE-VERSION" "$tmp/openccu-base.mk"
tar -xOf "$litetar" buildroot-external/package/openccu-base/openccu-base-paths.txt >"$tmp/paths.txt" ||
    { echo "error: openccu-base-paths.txt is not in $litetar" >&2; exit 1; }
rm -rf "$outdir/data.tmp" "$outdir/eq3-src.tar.tmp"
mkdir -p "$outdir/data.tmp"
new=$outdir/data.tmp/stage
python3 "$here/eq3_paths.py" "$tmp/paths.txt" "$basetar" "$outdir/eq3-src.tar.tmp" "$new"
check_jars "$new"
patch_crrfd "$new" "$patch_dir/0001-crrfd-no-remove-unreachable-clients.patch"
"$here/check-devicetypes.sh" "$outdir/eq3-src.tar.tmp" "$new"
if ! ls "$new"/firmware/rftypes/hb-*.xml >/dev/null 2>&1; then
    echo "error: firmware/rftypes holds no hb-*.xml, the HB look-ahead removal did not take effect" >&2
    exit 1
fi
rm -rf "$outdir/data"
mv "$outdir/data.tmp" "$outdir/data"
mv -f "$outdir/eq3-src.tar.tmp" "$outdir/eq3-src.tar"
echo ">> wrote $outdir/eq3-src.tar and $outdir/data/stage"
