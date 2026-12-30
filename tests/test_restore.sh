#!/usr/bin/env bash
# Unit test for image/usr/libexec/openccu-container/restore.sh on a temporary tree (OPENCCU_ROOT).
# Run: tests/test_restore.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
script=$here/../image/usr/libexec/openccu-container/restore.sh
lib=$here/../image/usr/libexec/openccu-container
fail=0
check() { # name, expected, actual
    if [[ $2 == "$3" ]]; then echo "ok   $1"; else echo "FAIL $1: want '$2' got '$3'"; fail=1; fi
}
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
# run_restore ROOT -> output; the script sources lib.sh from the image path, so run a copy that
# points at this checkout's lib.sh
sed "s|^here=.*|here=$lib|" "$script" >"$tmp/restore-test.sh"
run_restore() { OPENCCU_ROOT=$1 sh "$tmp/restore-test.sh" 2>&1; }
new_root() { # name -> $root: /data with a /usr/local symlink to it
    root=$tmp/$1
    mkdir -p "$root/data/tmp" "$root/usr"
    ln -s "$root/data" "$root/usr/local"
}
# make_archive ROOT FILE-LIST... : archive of usr/local/<files> built from a scratch tree
make_archive() {
    local out=$1; shift
    local src=$tmp/src.$$
    rm -rf "$src"; mkdir -p "$src/usr/local/etc/config"
    for f in "$@"; do mkdir -p "$src/usr/local/$(dirname "$f")"; echo "restored $f" >"$src/usr/local/$f"; done
    tar -C "$src" -czf "$out" usr/local
}
# 1. no marker: silent, nothing touched
new_root none
echo keep >"$root/data/old"
check "no marker: no output" "" "$(run_restore "$root")"
check "no marker: data untouched" keep "$(cat "$root/data/old")"
# 2. marker with an archive: old data goes, tagged trees stay, archive content arrives
new_root ok
mkdir -p "$root/data/etc/config" "$root/data/addons/a/keep" "$root/data/logs" "$root/data/lost+found"
echo old >"$root/data/etc/config/old.conf"
echo old >"$root/data/gone"
: >"$root/data/logs/.nobackup"; echo log >"$root/data/logs/x.log"
: >"$root/data/addons/a/keep/.nobackup"; echo prog >"$root/data/addons/a/keep/prog"; echo sibling >"$root/data/addons/a/sibling"
: >"$root/data/.doBackupRestore"
make_archive "$root/data/tmp/usr_local.tar.gz" etc/config/new.conf etc/occulite/occulited.json
out=$(run_restore "$root"); rc=$?
check "restore: rc 0" 0 "$rc"
case $out in *"restore: done"*) check "restore: logs done" ok ok ;; *) check "restore: logs done" ok "$out" ;; esac
check "restore: new file" "restored etc/config/new.conf" "$(cat "$root/data/etc/config/new.conf")"
check "restore: old config removed" "no" "$([[ -e $root/data/etc/config/old.conf ]] && echo yes || echo no)"
check "restore: old top file removed" "no" "$([[ -e $root/data/gone ]] && echo yes || echo no)"
check "restore: tagged logs kept" "log" "$(cat "$root/data/logs/x.log")"
check "restore: tagged addon tree kept" "prog" "$(cat "$root/data/addons/a/keep/prog")"
check "restore: untagged sibling removed" "no" "$([[ -e $root/data/addons/a/sibling ]] && echo yes || echo no)"
check "restore: tmp kept" "yes" "$([[ -d $root/data/tmp ]] && echo yes || echo no)"
check "restore: marker removed" "no" "$([[ -e $root/data/.doBackupRestore ]] && echo yes || echo no)"
check "restore: /usr/local is still the link" "$root/data" "$(readlink "$root/usr/local")"
# 2b. members named ./usr/local/...
new_root dot
: >"$root/data/.doBackupRestore"
mkdir -p "$tmp/dotsrc2/usr/local/etc"; echo dotted >"$tmp/dotsrc2/usr/local/etc/a"
tar -C "$tmp/dotsrc2" -czf "$root/data/tmp/usr_local.tar.gz" ./usr/local
out=$(run_restore "$root"); rc=$?
check "./usr/local archive: rc 0" 0 "$rc"
check "./usr/local archive: file restored" dotted "$(cat "$root/data/etc/a")"
# 3. marker without archive: marker removed, data kept
new_root noarch
echo keep >"$root/data/old"; : >"$root/data/.doBackupRestore"
out=$(run_restore "$root"); rc=$?
check "no archive: rc 0" 0 "$rc"
check "no archive: data kept" keep "$(cat "$root/data/old")"
check "no archive: marker removed" "no" "$([[ -e $root/data/.doBackupRestore ]] && echo yes || echo no)"
# 4. archive with a member outside usr/local: refused, nothing removed
new_root evil
echo keep >"$root/data/old"; : >"$root/data/.doBackupRestore"
mkdir -p "$tmp/evilsrc/etc" "$tmp/evilsrc/usr/local"
echo x >"$tmp/evilsrc/etc/passwd"; echo y >"$tmp/evilsrc/usr/local/f"
tar -C "$tmp/evilsrc" -czf "$root/data/tmp/usr_local.tar.gz" usr/local etc
out=$(run_restore "$root"); rc=$?
check "outside member: rc 1" 1 "$rc"
check "outside member: data kept" keep "$(cat "$root/data/old")"
check "outside member: marker kept" "yes" "$([[ -e $root/data/.doBackupRestore ]] && echo yes || echo no)"
case $out in *"outside usr/local"*) check "outside member: message" ok ok ;; *) check "outside member: message" ok "$out" ;; esac
# 5. a '..' path is refused
new_root dots
echo keep >"$root/data/old"; : >"$root/data/.doBackupRestore"
mkdir -p "$tmp/dotsrc/usr/local"
tar -C "$tmp/dotsrc" -czf "$root/data/tmp/usr_local.tar.gz" --transform 's|^|usr/local/../|' usr/local 2>/dev/null
out=$(run_restore "$root"); rc=$?
check "dotdot member: rc 1" 1 "$rc"
check "dotdot member: data kept" keep "$(cat "$root/data/old")"
# 6. /usr/local not resolving to /data is refused
root=$tmp/notdata; mkdir -p "$root/data/tmp" "$root/usr/local/tmp"
: >"$root/usr/local/.doBackupRestore"; echo keep >"$root/usr/local/old"
make_archive "$root/usr/local/tmp/usr_local.tar.gz" etc/config/new.conf
out=$(run_restore "$root"); rc=$?
check "not /data: rc 1" 1 "$rc"
check "not /data: data kept" keep "$(cat "$root/usr/local/old")"
# 7. unreadable archive: refused, marker kept
new_root junk
echo keep >"$root/data/old"; : >"$root/data/.doBackupRestore"; echo junk >"$root/data/tmp/usr_local.tar.gz"
out=$(run_restore "$root"); rc=$?
check "junk archive: rc 1" 1 "$rc"
check "junk archive: data kept" keep "$(cat "$root/data/old")"
exit $fail
