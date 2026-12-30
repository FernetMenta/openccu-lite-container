#!/bin/busybox sh
# shellcheck shell=sh
# Guest init of the 16 KiB page size VM test (tests/vm16k). Runs as pid 1 in the initramfs: loads the modules for the root disk,
# mounts the image read-only, then runs the image's programs through /runas as uid 1000 in a chroot. Every result is a line
# starting with VM16K-OK or VM16K-FAIL; the host (run.sh) reads them from the serial log.
B=/bin/busybox
$B mount -t proc proc /proc
$B mount -t devtmpfs dev /dev
level=1
wait=900
for a in $($B cat /proc/cmdline); do
    case $a in
        vm16k_level=*) level=${a#vm16k_level=} ;;
        vm16k_wait=*) wait=${a#vm16k_wait=} ;;
    esac
done
echo "VM16K-INFO kernel $($B uname -r) page size $($B grep -m1 KernelPageSize /proc/self/smaps)"
for m in crc16 mbcache crc32c_generic libcrc32c jbd2 ext4 virtio_blk; do
    $B insmod /lib/modules/$m.ko 2>&1 || echo "VM16K-INFO insmod $m failed (may be built in)"
done
i=0
while [ ! -b /dev/vda ] && [ $i -lt 100 ]; do $B sleep 0.1; i=$((i + 1)); done
$B mount -t ext4 -o ro /dev/vda /mnt || { echo "VM16K-FAIL mount root disk"; $B poweroff -f; }
# writable /run (exec), /var, /tmp and /data: the root disk is mounted read-only here (no engine, no writable layer), so tmpfs
# stands in for the container's writable layer and its /data volume
$B mount -t proc proc /mnt/proc
$B mount -t devtmpfs dev /mnt/dev
# what an engine provides in /dev of a container
$B ln -s /proc/self/fd /mnt/dev/fd; $B ln -s /proc/self/fd/0 /mnt/dev/stdin; $B ln -s /proc/self/fd/1 /mnt/dev/stdout; $B ln -s /proc/self/fd/2 /mnt/dev/stderr
$B chmod 666 /mnt/dev/null /mnt/dev/zero /mnt/dev/full /mnt/dev/random /mnt/dev/urandom /mnt/dev/tty
$B mount -t tmpfs -o mode=1777 tmpfs /mnt/run
$B mount -t tmpfs -o mode=1777 tmpfs /mnt/var
$B mount -t tmpfs -o mode=1777 tmpfs /mnt/tmp
$B mount -t tmpfs -o mode=1777 tmpfs /mnt/data
$B ifconfig lo 127.0.0.1 up
export PATH=/command:/usr/bin:/bin:/usr/sbin:/sbin HOME=/tmp
# the control binary: 0x1000 aligned segments; segfault expected on a 16 KiB kernel, runs on a 4 KiB kernel
out=$(/ctl 2>&1); rc=$?
echo "VM16K-CONTROL rc=$rc $out"
# check NAME PATTERN COMMAND [ARG...]: ok when the output holds PATTERN
check() {
    n=$1 p=$2; shift 2
    out=$($B timeout 600 /runas /mnt 1000 1000 "$@" 2>&1); rc=$?
    case $out in
        *"$p"*) echo "VM16K-OK $n" ;;
        *) echo "VM16K-FAIL $n rc=$rc: $(echo "$out" | $B head -3)" ;;
    esac
}
if [ "$level" = 1 ]; then
    # the page size as seen by a process of the image (grep of the image, uid 1000)
    echo "VM16K-PAGESIZE $(/runas /mnt 1000 1000 grep -m1 KernelPageSize /proc/self/smaps 2>&1)"
    $B chown 1000:1000 /mnt/data
    check rfd RFD rfd -h
    check multimacd multimacd multimacd -h
    check hs485d HS485D hs485d -h
    check crypttool crypttool crypttool -h
    check eq3configcmd "Supported commands" eq3configcmd help
    # the files that prepare.sh writes and the lighttpd configuration includes (see prepare.sh): ports, auth, classic RPC sockets (off here)
    check lighttpd-tt lighttpd-config-ok sh -c 'mkdir -p /run/lighttpd /var/etc && printf "var.http_socket = \":8080\"\nvar.http_port = 8080\n" >/run/lighttpd/ports.conf && : >/var/etc/lighttpd_auth.conf && : >/var/etc/lighttpd_webui_remoteapi.conf && lighttpd -tt -f /etc/lighttpd-container/main.conf && echo lighttpd-config-ok'
    check java "Zulu" /opt/java-azul/bin/java -version
    check occulited "occulited " occulited --version
    check rfbridge "usage: rfbridge" /usr/libexec/openccu-container/rfbridge -h
    check node "v" /opt/hmm/bin/node --version
    check s6-svscan "s6-svscan" s6-svscan -h
    check dlopen-NRJavaSerial "dlopen OK" /vm16k/dlopen-test /vm16k/lib/libNRJavaSerialv8.so
    check dlopen-jSerialComm "dlopen OK" /vm16k/dlopen-test /vm16k/lib/libjSerialComm.so
    echo "VM16K-DONE"
else
    # level 2: the entrypoint with no radio, up to $wait seconds (default 900) for the API
    $B chown 1000:1000 /mnt/data
    # the log file is opened again through /dev/stderr by uid 1000 (lighttpd), so it must be writable by that uid
    : >/mnt/tmp/entry.log; $B chmod 666 /mnt/tmp/entry.log
    ( OPENCCU_RADIO=none S6_READ_ONLY_ROOT=1 S6_BEHAVIOUR_IF_STAGE2_FAILS=2 S6_KILL_GRACETIME=3000 S6_VERBOSITY=1 \
        OPENCCU_HTTP_PORT=8080 OPENCCU_CLASSIC_RPC=on \
        $B unshare -p -f /runas /mnt 1000 1000 /usr/libexec/openccu-container/entrypoint.sh >/mnt/tmp/entry.log 2>&1 ) &
    t=0; got=
    while [ "$t" -lt "$wait" ]; do
        got=$($B wget -q -T 5 -O - http://127.0.0.1:8080/api/meta/v1/version 2>/dev/null)
        case $got in *'"api":"meta"'*) break ;; esac
        got=; $B sleep 5; t=$((t + 5))
    done
    if [ -n "$got" ]; then echo "VM16K-OK api-meta-version after ${t}s: $got"; else echo "VM16K-FAIL api-meta-version within ${wait} s"; fi
    if $B grep -qE 'libNRJavaSerialv8|libjSerialComm' /mnt/tmp/entry.log /mnt/var/log/* 2>/dev/null; then
        echo "VM16K-OK serial-library-line: $($B grep -hE 'libNRJavaSerialv8|libjSerialComm' /mnt/tmp/entry.log /mnt/var/log/* 2>/dev/null | $B head -2)"
    else
        echo "VM16K-INFO serial-library-line not seen in the entrypoint output"
    fi
    echo "VM16K-INFO entrypoint output:"; $B tail -40 /mnt/tmp/entry.log
    echo "VM16K-INFO processes:"; $B ps -o pid,user,args | $B grep -v " \["
    echo "VM16K-INFO listening sockets (hex port):"
    # shellcheck disable=SC2016  # awk program, not shell expansion
    $B awk '$4 == "0A" { print $2 }' /proc/net/tcp /proc/net/tcp6
    echo "VM16K-DONE"
fi
$B poweroff -f
