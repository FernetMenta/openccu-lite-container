#!/usr/bin/env bash
# Unit test for build/lib/assemble-rootfs.sh with a synthetic runtime-base root and synthetic overlay directories.
# Run: tests/test_assemble.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
fail=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
mkfile() { mkdir -p "$(dirname "$1")"; printf '%s' "${2-}" >"$1"; }
# the root of runtime-base: merged /usr, the links it makes, a package file list, a 1777 var and a 0750 directory
r=$tmp/root
mkdir -p "$r/usr/bin" "$r/usr/lib64" "$r/usr/libexec" "$r/etc/ssl" "$r/etc/lighttpd" "$r/var/lib/dpkg/info" "$r/www" "$r/opt/secret" "$r/data"
for n in bin sbin lib lib64; do ln -s "usr/$n" "$r/$n"; done
mkfile "$r/usr/bin/owned" "debian-owned"
mkfile "$r/etc/lighttpd/lighttpd.conf" "debian conf"
printf '/.\n/usr\n/usr/bin\n/usr/bin/owned\n/etc/lighttpd/lighttpd.conf\n/usr/share/licenses/debian/PACKAGES.txt\n' >"$r/var/lib/dpkg/info/base.list"
ln -s /data "$r/usr/local"; ln -s /var/etc/ssl/certs "$r/etc/ssl/certs"; ln -s ../usr/local/etc/config "$r/etc/config"
ln -s config/shadow "$r/etc/shadow"; ln -s config/localtime "$r/etc/localtime"; ln -s config/timezone "$r/etc/timezone"
ln -s /etc/config/addons/www "$r/www/addons"
chmod 1777 "$r/var"; chmod 0750 "$r/opt/secret"
python3 - "$tmp" <<'PY'
import io, sys, tarfile
tmp = sys.argv[1]
def add(t, name, mode=0o644, data=b""):
    ti = tarfile.TarInfo(name)
    ti.mode, ti.size = mode, len(data)
    t.addfile(ti, io.BytesIO(data))
for name in ("noarch", "x86_64"):
    with tarfile.open("%s/s6-overlay-%s-9.9.tar.xz" % (tmp, name), "w:xz") as t:
        add(t, "./init" if name == "noarch" else "./command/s6-suexec", mode=0o4755, data=b"x")
PY
# eq3 data and lite glue: the same path in both, lite wins
e=$tmp/eq3data
mkfile "$e/etc/config_templates/log4j2.xml" "eq3-data copy"
mkfile "$e/etc/config_templates/crypttool.cfg" "eq3 crypttool"
l=$tmp/lite
mkfile "$l/etc/config_templates/log4j2.xml" "lite copy"
mkfile "$l/etc/lighttpd/lighttpd.conf" "lite conf"
mkfile "$l/etc/lighttpd/conf-enabled/10-ssl.conf" "x"
mkfile "$l/etc/init.d/S01" "#!/bin/sh"
mkfile "$l/bin/restoreBackup.sh" "#!/bin/bash"; chmod +x "$l/bin/restoreBackup.sh"
mkfile "$l/usr/local/etc/x" "under the usr/local link"
w=$tmp/www
mkfile "$w/www/index.html" "index"
mkfile "$w/www/addons/x" "under the www/addons link"
x=$tmp/extra
mkfile "$x/usr/libexec/openccu-container/rfbridge" "$(printf '\177ELF')"; chmod 4755 "$x/usr/libexec/openccu-container/rfbridge"
mkfile "$x/usr/share/licenses/rfbridge/LICENSE" "GNU GENERAL PUBLIC LICENSE"
mkfile "$x/usr/bin/createBackup.sh" "release-script"
mkfile "$x/opt/secret/f" "in a 0750 directory"
o=$tmp/occ
mkfile "$o/usr/bin/occulited" "$(printf '\177ELFsource-built')"; chmod 755 "$o/usr/bin/occulited"
mkdir -p "$o/opt"; ln -s java-azul "$o/opt/java"
img=$tmp/image
mkfile "$img/etc/foo/a.conf" "conf"
mkfile "$img/usr/libexec/run.sh" "#!/bin/sh"; chmod +x "$img/usr/libexec/run.sh"
ln -s /etc/foo "$img/etc/link"
mkfile "$img/usr/bin/createBackup.sh" "#!/bin/bash
# image copy"
chmod +x "$img/usr/bin/createBackup.sh"
mkfile "$img/etc/passwd.add" "svc:x:8100:8100:service:/:/bin/false
"
mkfile "$img/etc/group.add" "svc:x:8100:
"
mkfile "$img/var/x" "a file under var"
# the script reads the inputs file (.cache/inputs.env); give it matching s6 file names through a copy of the tree
mkdir -p "$tmp/repo/build/lib"
cp "$here/../build/lib/assemble-rootfs.sh" "$here/../build/lib/lib.sh" "$tmp/repo/build/lib/"
mkdir -p "$tmp/repo/.cache"
printf 'OPENCCU_LITE_VERSION=3.0.2\nEQ3_BASE_VERSION=3.89.16\nS6_OVERLAY_VERSION=9.9\n' >"$tmp/repo/.cache/inputs.env"
asm=$tmp/repo/build/lib/assemble-rootfs.sh
if ! "$asm" -a amd64 -R "$r" -s "$tmp" -i "$img" -x "$e" -x "$l" -x "$w" -x "$x" -x "$o" -o "$tmp/out.tar" >"$tmp/log" 2>&1; then
    bad "assembler ran"; cat "$tmp/log"; exit 1
fi
ok "assembler ran"
listing=$(tar -tvf "$tmp/out.tar")
has() { if grep -qE "$2" <<<"$listing"; then ok "$1"; else bad "$1"; fi; }
lacks() { if grep -qE "$2" <<<"$listing"; then bad "$1"; else ok "$1"; fi; }
text() { tar -xOf "$tmp/out.tar" "$1" 2>/dev/null; }
modes=$(awk '{print substr($1, 1, 10)}' <<<"$listing")
if grep -qE '^.{3}[sS]|^.{6}[sS]' <<<"$modes"; then bad "no setuid or setgid member"; else ok "no setuid or setgid member"; fi
has "s6 noarch member present" '\./init$'
has "s6 arch member present" '\./command/s6-suexec$'
has "image file present" '\./etc/foo/a\.conf$'
has "image script executable" '^-rwxr-xr-x .* \./usr/libexec/run\.sh$'
has "image symlink kept" '^l.* \./etc/link -> /etc/foo$'
has "overlay binary executable, setuid stripped" '^-rwxr-xr-x 0/0 .* \./usr/libexec/openccu-container/rfbridge$'
has "overlay licence not executable" '^-rw-r--r-- 0/0 .* \./usr/share/licenses/rfbridge/LICENSE$'
has "overlay symlink to a directory kept" '^l.* \./opt/java -> java-azul$'
has "usrmerge: bin/ overlay path is written under usr/bin" '^-rwxr-xr-x .* \./usr/bin/restoreBackup\.sh$'
lacks "usrmerge: no bin member is created" '\./bin(/|$)'
own="$(id -u)/$(id -g)"   # the synthetic root belongs to the user running the test
has "a directory of the root keeps its mode and owner (var 1777)" "^drwxrwxrwt $own .* \\./var/\$"
has "a directory of the root keeps its mode and owner (opt/secret 0750)" "^drwxr-x--- $own .* \\./opt/secret/\$"
has "a new directory is 0755" '^drwxr-xr-x 0/0 .* \./etc/foo/$'
if [[ $(text ./etc/config_templates/log4j2.xml) == "lite copy" ]]; then ok "a file in lite-stage wins over the same path in eq3-data"; else bad "lite-stage does not win over eq3-data"; fi
n=$(grep -cE ' \./etc/config_templates/log4j2\.xml$' <<<"$listing")
if [[ $n -eq 1 ]]; then ok "log4j2.xml is one member"; else bad "log4j2.xml members: $n"; fi
if [[ $(text ./etc/config_templates/crypttool.cfg) == "eq3 crypttool" ]]; then ok "eq3-data only file kept"; else bad "eq3-data only file missing"; fi
if [[ $(text ./etc/lighttpd/lighttpd.conf) == "lite conf" ]]; then ok "lite lighttpd.conf replaces the Debian one (allowlisted)"; else bad "lighttpd.conf is not lite's"; fi
lacks "etc/lighttpd/conf-enabled not carried" 'etc/lighttpd/conf-(available|enabled)'
lacks "etc/init.d not carried" 'etc/init\.d'
lacks "nothing under the link usr/local" '\./usr/local'
lacks "nothing under the link www/addons" '\./www/addons'
n=$(grep -cE ' \./usr/bin/createBackup\.sh$' <<<"$listing")
if [[ $n -eq 1 && $(text ./usr/bin/createBackup.sh) == *"image copy"* ]]; then ok "image/ wins over an earlier overlay of the same name"; else bad "createBackup.sh members: $n"; fi
if [[ $(text ./VERSION) == "VERSION=3.89.16
PRODUCT=ova
PLATFORM=ova
VARIANT=lite
LITE=3.0.2" ]]; then ok "/VERSION content"; else bad "/VERSION content: $(text ./VERSION)"; fi
lacks "passwd.add and group.add are not members" 'etc/(passwd|group)\.add'
# failures (exit 1, no output tar)
expect_fail() { # description, expected message part, command...
    local desc=$1 msg=$2 rc=0
    shift 2
    rm -f "$tmp/x.tar" "$tmp/x.tar.tmp"
    "$@" >"$tmp/flog" 2>&1 || rc=$?
    if [[ $rc -eq 1 && ! -e $tmp/x.tar && $(cat "$tmp/flog") == *"$msg"* ]]; then ok "$desc"; else bad "$desc (exit $rc: $(head -c 300 "$tmp/flog"))"; fi
}
# shellcheck disable=SC2329  # runs through expect_fail
run() { "$asm" -a amd64 -R "$r" -s "$tmp" -o "$tmp/x.tar" "$@"; }
expect_fail "missing overlay directory fails" "missing input directory" run -i "$img" -x "$e" -x "$tmp/none"
expect_fail "missing root fails" "missing input directory" "$asm" -a amd64 -R "$tmp/none" -s "$tmp" -i "$img" -x "$e" -o "$tmp/x.tar"
# shadow guard: an overlay replaces a file a package's info/*.list names (through the merged /usr)
g=$tmp/guard; mkfile "$g/bin/owned" "overlay"
expect_fail "shadow guard fails on a replaced Debian file" "replaces a file a Debian package owns" run -i "$img" -x "$g"
g2=$tmp/guard2; mkfile "$g2/usr/share/licenses/debian/PACKAGES.txt" "overlay"
expect_fail "shadow guard fails on a replaced file of an added package" "replaces a file a Debian package owns" run -i "$img" -x "$g2"
# a file where the root has a directory, a path under a symlink of the root that is not one of the links
g3=$tmp/guard3; mkfile "$g3/usr/libexec" "a file"
expect_fail "a file replacing a directory of the root fails" "replace a directory" run -i "$img" -x "$g3"
ln -s /tmp "$r/opt/tmplink"
g4=$tmp/guard4; mkfile "$g4/opt/tmplink/f" "x"
expect_fail "a path under a symlink of the root fails" "is a symlink in the root" run -i "$img" -x "$g4"
rm "$r/opt/tmplink"
# the root lacks one of the links runtime-base makes
rm "$r/etc/timezone"
expect_fail "missing link in the root fails" "etc/timezone is not the link" run -i "$img" -x "$e"
ln -s config/timezone "$r/etc/timezone"
# foreign architecture ELF
f=$tmp/foreign
mkdir -p "$f/usr/lib"
python3 -c "import struct,sys; sys.stdout.buffer.write(b'\x7fELF'+bytes(14)+struct.pack('<H',0xB7)+bytes(8))" >"$f/usr/lib/libarm.so"
expect_fail "foreign-architecture ELF fails" "another architecture" run -i "$img" -x "$f"
exit $fail
