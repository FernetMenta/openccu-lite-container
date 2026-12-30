#!/usr/bin/env bash
# Unit test for tests/elf-align.py with synthetic ELF headers and jars.
# Run: tests/test_elf_align.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
fail=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
python3 - "$tmp" <<'PY'
import io, struct, sys, tarfile, zipfile
tmp = sys.argv[1]
def elf(machine, align, etype=3):
    ident = b"\x7fELF" + bytes([2, 1, 1, 0]) + bytes(8)
    hdr = ident + struct.pack("<HHIQQQIHHHHHH", etype, machine, 1, 0, 64, 0, 0, 64, 56, 1, 0, 0, 0)
    ph = struct.pack("<IIQQQQQQ", 1, 5, 0, 0, 0, 0x100, 0x100, align)
    return hdr + ph
A64, X86 = 0xB7, 0x3E
def tar(name, members):
    with tarfile.open("%s/%s.tar" % (tmp, name), "w") as t:
        for n, data in members.items():
            ti = tarfile.TarInfo(n); ti.size = len(data)
            t.addfile(ti, io.BytesIO(data))
def jar(members):
    b = io.BytesIO()
    with zipfile.ZipFile(b, "w") as z:
        for n, data in members.items():
            z.writestr(n, data)
    return b.getvalue()
tar("a1000", {"./usr/lib/liba.so": elf(A64, 0x1000)})
tar("a4000", {"./usr/lib/liba.so": elf(A64, 0x4000)})
tar("a10000", {"./usr/lib/liba.so": elf(A64, 0x10000), "./etc/x": b"text, not an ELF file at all"})
tar("x86in64", {"./usr/bin/x": elf(X86, 0x1000)})
tar("x86ok", {"./usr/bin/x": elf(X86, 0x1000)})
tar("jarok", {"./opt/a.jar": jar({"native/linux/x86_64/libx.so": elf(X86, 0x1000),
                                  "native/linux/ARM_64/libx.so": elf(A64, 0x10000),
                                  "native/linux/arm/libx.so": elf(0x28, 0x1000), "A.class": b"x" * 30})})
tar("jarbad", {"./opt/a.jar": jar({"native/linux/ARM_64/libx.so": elf(A64, 0x1000)})})
tar("jarnone", {"./opt/a.jar": jar({"native/linux/x86_64/libx.so": elf(X86, 0x1000)})})
tar("jarnoso", {"./opt/a.jar": jar({"A.class": b"x" * 30})})
tar("jaramd", {"./opt/a.jar": jar({"native/linux/x86_64/libx.so": elf(X86, 0x1000),
                                   "native/linux/ARM_64/libx.so": elf(A64, 0x1000)})})
PY
chk() { # description, tar, arch, expected exit, expected output part
    local out rc=0
    out=$(python3 "$here/elf-align.py" "$tmp/$2.tar" "$3" 2>&1) || rc=$?
    if [[ $rc -eq $4 && $out == *"$5"* ]]; then ok "$1"; else bad "$1 (exit $rc, want $4: $out)"; fi
}
chk "arm64: p_align 0x1000 fails" a1000 arm64 1 "FAIL usr/lib/liba.so"
chk "arm64: p_align 0x4000 passes with a warning" a4000 arm64 0 "WARN usr/lib/liba.so"
chk "arm64: 0x4000 is listed below 0x10000" a4000 arm64 0 "below 0x10000: usr/lib/liba.so"
chk "arm64: p_align 0x10000 passes" a10000 arm64 0 "0 warnings, 0 failures"
chk "arm64: x86-64 ELF fails" x86in64 arm64 1 "FAIL usr/bin/x: machine 0x3e"
chk "amd64: an aarch64 ELF fails" a10000 amd64 1 "FAIL usr/lib/liba.so: machine 0xb7"
chk "amd64: alignment is not checked" x86ok amd64 0 "0 failures"
chk "arm64 jar: x86 .so plus a good ARM_64 .so passes" jarok arm64 0 "1 jar libraries checked"
chk "arm64 jar: the x86 member is reported as not loadable" jarok arm64 0 "not loadable on this architecture: opt/a.jar!native/linux/x86_64/libx.so"
chk "arm64 jar: ARM_64 .so with 0x1000 fails" jarbad arm64 1 "FAIL opt/a.jar!native/linux/ARM_64/libx.so"
chk "arm64 jar: no listed member fails" jarnone arm64 1 "none under"
chk "arm64 jar: a jar without any .so is ignored" jarnoso arm64 0 "0 failures"
chk "amd64 jar: x86_64 .so is checked, ARM_64 is not loadable" jaramd amd64 0 "not loadable on this architecture: opt/a.jar!native/linux/ARM_64/libx.so"
rc=0; python3 "$here/elf-align.py" "$tmp/a1000.tar" sparc >/dev/null 2>&1 || rc=$?
if [[ $rc -eq 2 ]]; then ok "unknown architecture is a usage error"; else bad "unknown architecture: exit $rc"; fi
exit $fail
