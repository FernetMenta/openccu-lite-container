#!/usr/bin/env bash
# Unit test for build/lib/eq3_paths.py, build/lib/lib-eq3.sh (crRFD.conf patch and guard) and the pin check of
# build/lib/eq3-split.sh, with synthetic input (no network, no engine). Run: tests/test_eq3_paths.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
root=$here/..
fail=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
# shellcheck source=../build/lib/lib.sh
source "$root/build/lib/lib.sh"
# shellcheck source=../build/lib/lib-eq3.sh
source "$root/build/lib/lib-eq3.sh"
# a synthetic OpenCCU-Base tree
python3 - "$tmp/base.tar" <<'PY'
import io, sys, tarfile
files = ["CMakeLists.txt", "cmake/a.cmake", "build-tools/bidcos-devicetype-strip", "licenses/licenses.md",
         "src/rfd/main.c", "src/devicetypes/rftypes/rf_a.xml", "src/devicetypes/rftypes/hb-x.xml",
         "src/devicetypes/hs485types/hbw_y.xml", "src/webui/www/other.js", "src/hss_led/led.c",
         "src/webui/www/config/img/devices/50/hb-pic.png", "src/webui/www/config/img/devices/50/pic.png",
         "src/webui/www_source/config/devdescr/hb-d.tcl", "src/webui/www_source/config/devdescr/d.tcl",
         "etc/config_templates/crRFD.conf", "firmware/rftypes/rf_a.xml", "firmware/rftypes/hb-x.xml",
         "opt/HmIP/x.jar", "opt/HMServer/pages/p.ftl", "README.md"]
with tarfile.open(sys.argv[1], "w") as t:
    for f in files:
        ti = tarfile.TarInfo(f)
        ti.size = 1
        t.addfile(ti, io.BytesIO(b"x"))
PY
hb4=$here/data/openccu-base-paths-hb-lines.txt
hb3=$here/data/openccu-base-paths-hb-lines-three.txt
extra='CMakeLists.txt
cmake/
build-tools/
licenses/
etc/
opt/HmIP/'
run_paths() { # NAME PATHS_FILE
    rm -rf "$tmp/$1-stage" "$tmp/$1.tar"
    python3 "$root/build/lib/eq3_paths.py" "$2" "$tmp/base.tar" "$tmp/$1.tar" "$tmp/$1-stage" >"$tmp/$1.log" 2>&1
}
cat "$hb4" >"$tmp/four.txt"; printf '%s\n' "$extra" >>"$tmp/four.txt"
if run_paths four "$tmp/four.txt"; then ok "four HB look-aheads: eq3_paths.py succeeds"; else bad "four HB look-aheads: eq3_paths.py succeeds"; cat "$tmp/four.log"; fi
members=$(tar -tf "$tmp/four.tar" 2>/dev/null)
for m in src/devicetypes/rftypes/hb-x.xml src/devicetypes/hs485types/hbw_y.xml src/webui/www/config/img/devices/50/hb-pic.png src/webui/www_source/config/devdescr/hb-d.tcl src/rfd/main.c; do
    if grep -qx "$m" <<<"$members"; then ok "build input holds $m"; else bad "build input holds $m"; fi
done
for m in src/webui/www/other.js src/hss_led/led.c README.md; do
    if grep -qx "$m" <<<"$members"; then bad "build input lacks $m"; else ok "build input lacks $m"; fi
done
if [[ -f $tmp/four-stage/firmware/rftypes/hb-x.xml && -f $tmp/four-stage/opt/HmIP/x.jar && -f $tmp/four-stage/etc/config_templates/crRFD.conf ]]; then
    ok "stage holds firmware/rftypes/hb-x.xml, opt/HmIP and etc/config_templates"
else bad "stage content"; fi
if [[ -e $tmp/four-stage/opt/HMServer/pages ]]; then bad "stage lacks opt/HMServer/pages"; else ok "stage lacks opt/HMServer/pages"; fi
cat "$hb3" >"$tmp/three.txt"; printf '%s\n' "$extra" >>"$tmp/three.txt"
if run_paths three "$tmp/three.txt"; then bad "three HB look-aheads: eq3_paths.py fails"; else
    if grep -q 'found on 3 lines' "$tmp/three.log"; then ok "three HB look-aheads: eq3_paths.py fails"; else bad "three lines: message"; cat "$tmp/three.log"; fi
fi
printf '%s\netc/does-not-exist\n' "$extra" | cat "$hb4" - >"$tmp/unmatched.txt"
if run_paths unmatched "$tmp/unmatched.txt"; then bad "a rule that names nothing fails"; else
    if grep -q "'etc/does-not-exist' matches nothing" "$tmp/unmatched.log"; then ok "a rule that names nothing fails"; else bad "unmatched: message"; cat "$tmp/unmatched.log"; fi
fi
{ cat "$hb4"; echo 'regex:^nothing/'; } >"$tmp/unmatched-re.txt"
if run_paths unmatchedre "$tmp/unmatched-re.txt"; then bad "a regex rule that names nothing fails"; else ok "a regex rule that names nothing fails"; fi
# the crRFD.conf patch and the guard
conf_dir() { mkdir -p "$tmp/$1/etc/config_templates"; cat >"$tmp/$1/etc/config_templates/crRFD.conf"; }
patch_file=$root/patches/eq3-config/0001-crrfd-no-remove-unreachable-clients.patch
conf_dir nokey <<'CONF'
Legacy.Port=32010
CONF
if patch_crrfd "$tmp/nokey" "$patch_file" >"$tmp/nokey.log" 2>&1; then bad "patch that does not apply fails"; else ok "patch that does not apply fails"; fi
# build a template with the exact 20 lines of context of the real file so that the hunk header (line 18) matches
python3 - "$tmp/exact" <<'PY'
import os, sys
os.makedirs(sys.argv[1] + "/etc/config_templates")
lines = ["line%d" % i for i in range(1, 18)]
lines += ["Legacy.Parameter.Definition.File=/opt/HmIP/legacy-parameter-definition.config",
          "# keep a registered XML-RPC client after 3 failed calls in a row: ReGaHss does",
          "# not get any state of the HmIP devices any more once it is removed",
          "Legacy.RemoveUnreachableClients=false", "Legacy.AddressPrefix=3014F711A0", "Legacy.SwitchTypeAndSubtype=true",
          "Legacy.HandlersFilename=/var/LegacyService.handlers"]
open(sys.argv[1] + "/etc/config_templates/crRFD.conf", "w").write("\n".join(lines) + "\n")
PY
if patch_crrfd "$tmp/exact" "$patch_file" 2>"$tmp/exact.log"; then ok "crRFD.conf patch applies and the guard passes"; else bad "crRFD.conf patch applies and the guard passes"; cat "$tmp/exact.log"; fi
if grep -q '^#Legacy.RemoveUnreachableClients=false$' "$tmp/exact/etc/config_templates/crRFD.conf"; then ok "the setting is commented out"; else bad "the setting is commented out"; fi
mkdir -p "$tmp/sets/etc/config_templates"; cp "$here/data/crRFD-sets-key.conf" "$tmp/sets/etc/config_templates/crRFD.conf"
if guard_crrfd "$tmp/sets" 2>"$tmp/sets.log"; then bad "guard fails on a template that sets the key"; else
    if grep -q 'sets Legacy.RemoveUnreachableClients' "$tmp/sets.log"; then ok "guard fails on a template that sets the key"; else bad "guard message"; fi
fi
# the jar check
mkdir -p "$tmp/jars/opt/HMServer/coupling" "$tmp/jars/opt/HmIP"
for j in opt/HMServer/HMIPServer.jar opt/HMServer/HMServer.jar opt/HMServer/coupling/ESHBridge.jar opt/HmIP/hmip-copro-update.jar; do echo "$j" >"$tmp/jars/$j"; done
h() { sha256sum "$tmp/jars/$1" | cut -d' ' -f1; }
EQ3_JAR_SHA256_HMIPSERVER=$(h opt/HMServer/HMIPServer.jar) EQ3_JAR_SHA256_HMSERVER=$(h opt/HMServer/HMServer.jar)
EQ3_JAR_SHA256_ESHBRIDGE=$(h opt/HMServer/coupling/ESHBridge.jar) EQ3_JAR_SHA256_HMIP_COPRO_UPDATE=$(h opt/HmIP/hmip-copro-update.jar)
if check_jars "$tmp/jars" 2>/dev/null; then ok "jar check passes for matching sha256"; else bad "jar check passes for matching sha256"; fi
echo changed >"$tmp/jars/opt/HMServer/HMServer.jar"
if check_jars "$tmp/jars" 2>/dev/null; then bad "jar check fails for a changed jar"; else ok "jar check fails for a changed jar"; fi
# eq3-split.sh: refuses without the lite tar, fails on a pin mismatch before it touches the OpenCCU-Base tar
commit=0123456789abcdef0123456789abcdef01234567
make_lite() { # FILE BASE_IN_LITE
    python3 - "$1" "$2" <<'PY'
import io, sys, tarfile
path, base = sys.argv[1:3]
with tarfile.open(path, "w") as t:
    for name, data in (("LITE-VERSION", "VERSION=9.9.9\nBASE=%s\n" % base),
                       ("buildroot-external/package/openccu-base/openccu-base.mk", "OPENCCU_BASE_COMPAT_VERSION = %s\n" % base),
                       ("buildroot-external/package/openccu-base/openccu-base-paths.txt", "etc/\n")):
        ti = tarfile.TarInfo(name)
        ti.size = len(data)
        t.addfile(ti, io.BytesIO(data.encode()))
PY
}
split() { # LITE_TAR NAME -> runs eq3-split.sh with pins of a synthetic release 9.9.9 / OpenCCU-Base 1.2.3
    (
        export OPENCCU_LITE_VERSION=9.9.9 EQ3_BASE_VERSION=1.2.3 LITE_COMMIT=$commit
        "$root/build/lib/eq3-split.sh" "$1" "$tmp/base.tar" "$tmp/$2-out"
    ) >"$tmp/$2.log" 2>&1
}
if split "$tmp/none.tar" nolite; then bad "eq3-split.sh refuses without the lite tar"; else
    if grep -q 'missing input: .*none.tar' "$tmp/nolite.log"; then ok "eq3-split.sh refuses without the lite tar"; else bad "nolite: message"; cat "$tmp/nolite.log"; fi
fi
make_lite "$tmp/lite-124.tar" 1.2.4
if split "$tmp/lite-124.tar" pin; then bad "pin mismatch fails"; else
    if grep -q 'error: openccu-lite 9.9.9 uses OpenCCU-Base 1.2.4, the derived inputs say 1.2.3' "$tmp/pin.log" && [[ ! -e $tmp/pin-out/eq3-src.tar ]]; then
        ok "pin mismatch (EQ3_BASE_VERSION differs from BASE) fails before any output"
    else bad "pin mismatch: message or output"; cat "$tmp/pin.log"; fi
fi
exit $fail
