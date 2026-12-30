#!/bin/sh
# shellcheck shell=sh
# First s6 stage (oneshot), runs as the container uid before init-prepare. POSIX sh port of the
# appliance's /etc/init.d/S05CheckBackupRestore.script: when occulited staged a restore
# (/usr/local/.doBackupRestore and /usr/local/tmp/usr_local.tar.gz) and the container then
# restarted, replace the user data with the archive. /usr/local is /data. OPENCCU_ROOT prefixes
# every path (the unit test runs this script on a temporary tree; the image leaves it unset).
set -eu
here=/usr/libexec/openccu-container
# shellcheck source=lib.sh
. "$here/lib.sh"
R=${OPENCCU_ROOT:-}
ul=$R/usr/local
marker=$ul/.doBackupRestore
archive=$ul/tmp/usr_local.tar.gz
# Remove everything in a directory but the directories tagged with a .nobackup file and the way
# to them. At the top ($2 = top) also keep tmp and lost+found. A backup carries a tagged
# directory and its tag but not its contents, so removing them would lose what no backup brings
# back. Paths are never word-split.
clear_userfs() {
    for entry in "$1"/* "$1"/.[!.]* "$1"/..?*; do
        [ -e "$entry" ] || [ -L "$entry" ] || continue
        if [ "${2:-}" = top ]; then
            case ${entry##*/} in
                tmp | lost+found) continue ;;
            esac
        fi
        if [ -d "$entry" ] && [ ! -L "$entry" ]; then
            if [ -e "$entry/.nobackup" ] || [ -L "$entry/.nobackup" ]; then
                continue
            fi
            if [ -n "$(find "$entry" -mindepth 2 -name .nobackup 2>/dev/null | head -n 1)" ]; then
                clear_userfs "$entry"
                continue
            fi
        fi
        rm -rf "$entry"
    done
}
[ -r "$marker" ] || exit 0
if [ ! -f "$archive" ]; then
    rm -f "$marker"
    log "restore: marker without an archive, nothing restored"
    exit 0
fi
# Only /data may be touched: /usr/local must resolve to it, and every archive member must be below usr/local.
if [ "$(readlink -f "$ul")" != "$(readlink -f "$R/data")" ]; then
    log "restore: /usr/local does not resolve to /data, nothing restored"
    exit 1
fi
if ! members=$(tar -tzf "$archive" 2>/dev/null); then
    log "restore: the archive cannot be read, nothing restored (marker kept)"
    exit 1
fi
bad=$(printf '%s\n' "$members" | sed 's|^\./||' | grep -v '^usr/local\(/\|$\)' | head -n 1 || true)
case $bad in
    '') ;;
    *)
        log "restore: the archive has a member outside usr/local ($bad), nothing restored (marker kept)"
        exit 1
        ;;
esac
if printf '%s\n' "$members" | grep -Eq '(^|/)\.\.(/|$)'; then
    log "restore: the archive has a '..' path, nothing restored (marker kept)"
    exit 1
fi
log "restore: restoring /data from the staged backup"
clear_userfs "$ul" top
# Extract straight into /data (usr/local is a symlink to it, and tar refuses to extract through one).
strip=2
case $members in ./*) strip=3 ;; esac
tar -C "$R/data" --strip-components=$strip --warning=no-timestamp --no-same-owner -xzf "$archive"
rm -f "$marker"
sync
log "restore: done"
