#!/command/with-contenv sh
# shellcheck shell=sh
# The s6-log process of one service (the <service>-log longrun of s6-overlay's logging pipeline):
# reads what the service writes, prefixes every line with a UTC timestamp, keeps it in
# /log/<service> (rotated by size, a bounded number of files) and copies it to stdout, which is
# what `podman logs` shows. When /log is not writable by this uid (a bind mount of another owner)
# it only copies to stdout and says so once.
umask 077
here=/usr/libexec/openccu-container
# shellcheck source=lib.sh
. "$here/lib.sh"
svc=${1:?service name}
# multimacd and rfd run in the shared radio mode only: no log directory without it
case $svc in
    multimacd | rfd) [ "${OPENCCU_RADIO_MODE:-hmip}" = shared ] || exec s6-svc -Od . ;;
esac
dir=/log/$svc
if { mkdir -p "$dir" && [ -w "$dir" ]; } 2>/dev/null; then
    rot=$svc
    [ "$svc" != radio-bridge ] || rot=bridge
    # shellcheck disable=SC2046  # log_rotation prints "nN sSIZE"
    exec s6-log -b $(log_rotation "$rot") T 1 T "$dir"
fi
echo "openccu: /log is not writable by uid $(id -u): $svc logs go to the container output only. Mount a volume that this uid may write to at /log."
exec s6-log -b T 1
