#!/usr/bin/env bash
# Unit test for build/lib/lite-glue.sh and build/lib/lib-pins.sh with a synthetic openccu-lite archive (no network,
# no engine, no git: the bashism scan is skipped). Run: tests/test_lite_glue.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
fail=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
commit=0123456789abcdef0123456789abcdef01234567
# make_archive DIR [RESTORE_SHEBANG] [BASE] -> DIR/lite-src.tar
make_archive() {
    local dir=$1 shebang=${2:-#!/bin/sh} base=${3:-1.2.3}
    python3 - "$dir/lite-src.tar" "$shebang" "$base" <<'PY'
import io, sys, tarfile
path, shebang, base = sys.argv[1:4]
O = "buildroot-external/overlay/"
def add(t, name, data=b"", typ=tarfile.REGTYPE, mode=0o644, link=""):
    ti = tarfile.TarInfo(name)
    ti.type, ti.mode, ti.linkname = typ, mode, link
    ti.size = len(data) if typ == tarfile.REGTYPE else 0
    t.addfile(ti, io.BytesIO(data) if typ == tarfile.REGTYPE else None)
with tarfile.open(path, "w") as t:
    add(t, "LITE-VERSION", ("# comment\nVERSION=9.9.9\nBASE=%s\n" % base).encode())
    add(t, "buildroot-external/package/openccu-base/openccu-base.mk", ("OPENCCU_BASE_COMPAT_VERSION = %s\n" % base).encode())
    add(t, O + "base/etc/lighttpd/", typ=tarfile.DIRTYPE, mode=0o755)
    add(t, O + "base/etc/lighttpd/lighttpd.conf", b"base-conf\n")
    add(t, O + "base/etc/lighttpd/modules.conf", b"base-modules\n")
    add(t, O + "lite/etc/lighttpd/modules.conf", b"lite-modules\n")
    add(t, O + "lite/etc/lighttpd/extra.lua", b"lite-lua\n")
    add(t, O + "base/etc/ld.so.cache", b"appliance\n")
    add(t, O + "base/etc/ssh/ssh_host_key", b"secret\n")
    add(t, O + "base/etc/init.d/S01", b"appliance\n", mode=0o755)
    add(t, O + "RFD/etc/crRFD.conf", typ=tarfile.SYMTYPE, mode=0o777, link="/var/etc/crRFD.conf")
    add(t, O + "base-openccu/bin/restoreBackup.sh", (shebang + "\n[[ -n $1 ]] && echo restore\n(cd d && /usr/bin/sha256sum -s -c signature.sha256)\n").encode(), mode=0o755)
    add(t, O + "base-openccu/bin/cronBackup.sh", b"#!/bin/sh\n[[ -n $1 ]] && echo cron\n", mode=0o755)
    add(t, O + "base-openccu/bin/createBackup.sh", b"#!/bin/sh\nappliance\n", mode=0o755)
    add(t, O + "base-openccu/bin/triggerAlarm.tcl", b"#!/bin/tclsh\n", mode=0o755)
    add(t, O + "lite/usr/libexec/occu/lite-ca-certificates", b"#!/bin/sh\n:\n", mode=0o755)
PY
}
glue_lines='base:etc/lighttpd/
lite:etc/lighttpd/
RFD:etc/crRFD.conf
base-openccu:bin/restoreBackup.sh
base-openccu:bin/cronBackup.sh
lite:usr/libexec/occu/lite-ca-certificates'
# new_repo NAME [EQ3_BASE_VERSION] [SHEBANG] [GLUE] -> $tmp/NAME, a copy of the script and lib with a synthetic archive
new_repo() {
    local r=$tmp/$1 eq3=${2:-1.2.3} shebang=${3:-#!/bin/sh} glue=${4:-$glue_lines}
    mkdir -p "$r/build/lib"
    cp "$here/../build/lib/lite-glue.sh" "$here/../build/lib/lib.sh" "$here/../build/lib/lib-pins.sh" "$r/build/lib/"
    printf 'LITE_COMMIT=%s\nOPENCCU_LITE_VERSION=9.9.9\nEQ3_BASE_VERSION=%s\n' "$commit" "$eq3" >"$r/inputs.env"
    printf '%s\n' "$glue" >"$r/build/lib/lite-glue-paths.txt"
    make_archive "$r" "$shebang"
}
run() { # repo -> runs lite-glue.sh, output in $tmp/<repo>.log
    LITE_SKIP_BASHISMS=1 "$tmp/$1/build/lib/lite-glue.sh" "$tmp/$1/lite-src.tar" "$tmp/$1/out" >"$tmp/$1.log" 2>&1
}
# pin_check REPO -> the pin agreement check of the stage lite-src (build/lib/lib-pins.sh) on the archive of REPO
pin_check() {
    (
        # shellcheck source=/dev/null
        source "$tmp/$1/inputs.env"
        # shellcheck source=../build/lib/lib-pins.sh
        source "$tmp/$1/build/lib/lib-pins.sh"
        tar -xOf "$tmp/$1/lite-src.tar" LITE-VERSION >"$tmp/$1/LITE-VERSION"
        tar -xOf "$tmp/$1/lite-src.tar" buildroot-external/package/openccu-base/openccu-base.mk >"$tmp/$1/openccu-base.mk"
        check_pins "$tmp/$1/LITE-VERSION" "$tmp/$1/openccu-base.mk"
    ) >"$tmp/$1.pin.log" 2>&1
}

new_repo good
if run good; then ok "lite-glue.sh runs on a synthetic archive"; else bad "lite-glue.sh runs on a synthetic archive"; cat "$tmp/good.log"; fi
st=$tmp/good/out/lite-stage
if [[ -f $st/etc/lighttpd/lighttpd.conf ]]; then ok "base file taken"; else bad "base file taken"; fi
if [[ $(cat "$st/etc/lighttpd/modules.conf" 2>/dev/null) == lite-modules ]]; then ok "later overlay dir wins (lite over base)"; else bad "later overlay dir wins (lite over base)"; fi
if [[ -f $st/etc/lighttpd/extra.lua ]]; then ok "file only in the later dir is taken"; else bad "file only in the later dir is taken"; fi
if [[ -L $st/etc/crRFD.conf && $(readlink "$st/etc/crRFD.conf") == /var/etc/crRFD.conf ]]; then ok "link stays a link"; else bad "link stays a link"; fi
absent=1
for p in etc/ld.so.cache etc/ssh etc/init.d bin/createBackup.sh bin/triggerAlarm.tcl; do
    if [[ -e $st/$p || -L $st/$p ]]; then bad "appliance file absent: $p"; absent=0; fi
done
if [[ $absent == 1 ]]; then ok "appliance files absent (ld.so.cache, ssh, init.d, createBackup.sh, triggerAlarm.tcl)"; fi
for s in restoreBackup.sh cronBackup.sh; do
    if [[ $(head -n 1 "$st/bin/$s" 2>/dev/null) == '#!/bin/bash' ]]; then ok "$s line 1 rewritten to #!/bin/bash"; else bad "$s line 1 rewritten to #!/bin/bash"; fi
done
# shellcheck disable=SC2016  # the script text is literal
if [[ $(sed -n 2p "$st/bin/restoreBackup.sh") == '[[ -n $1 ]] && echo restore' ]]; then ok "rest of the script unchanged"; else bad "rest of the script unchanged"; fi
if [[ $(sed -n 3p "$st/bin/restoreBackup.sh") == '(cd d && /usr/bin/sha256sum --status -c signature.sha256)' ]]; then ok "restoreBackup.sh: sha256sum -s -c becomes --status"; else bad "restoreBackup.sh: sha256sum rewrite"; fi
if [[ $(head -n 1 "$st/usr/libexec/occu/lite-ca-certificates") == '#!/bin/sh' ]]; then ok "other scripts keep #!/bin/sh"; else bad "other scripts keep #!/bin/sh"; fi
if run good; then ok "second run (output exists) succeeds"; else bad "second run (output exists) succeeds"; cat "$tmp/good.log"; fi

if pin_check good; then ok "pin check passes for matching pins"; else bad "pin check passes for matching pins"; cat "$tmp/good.pin.log"; fi
new_repo pin 1.2.4
if pin_check pin; then bad "pin mismatch fails"; else
    if grep -q 'error: openccu-lite 9.9.9 uses OpenCCU-Base 1.2.3, the derived inputs say 1.2.4' "$tmp/pin.pin.log"; then ok "pin mismatch (EQ3_BASE_VERSION differs from BASE) fails with the message"; else bad "pin mismatch message"; cat "$tmp/pin.pin.log"; fi
fi

new_repo unmatched 1.2.3 '#!/bin/sh' "$glue_lines
lite:etc/does-not-exist"
if run unmatched; then bad "glue line that matches nothing fails"; else
    if grep -q "lite:etc/does-not-exist' matches nothing" "$tmp/unmatched.log"; then ok "glue line that matches nothing fails"; else bad "unmatched message"; cat "$tmp/unmatched.log"; fi
fi

new_repo shebang
make_archive "$tmp/shebang" '#!/usr/bin/env bash'
if run shebang; then bad "other shebang fails"; else
    if grep -q "line 1 of bin/restoreBackup.sh is '#!/usr/bin/env bash'" "$tmp/shebang.log"; then ok "other shebang fails"; else bad "other shebang message"; cat "$tmp/shebang.log"; fi
fi

new_repo missing 1.2.3 '#!/bin/sh' 'base:etc/lighttpd/'
if run missing; then bad "stage without restoreBackup.sh fails"; else ok "stage without restoreBackup.sh fails"; fi

new_repo badline 1.2.3 '#!/bin/sh' 'nowhere:etc/x'
if run badline; then bad "unknown overlay dir fails"; else ok "unknown overlay dir fails"; fi

exit $fail
