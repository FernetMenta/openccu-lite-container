#!/bin/bash
# Runs inside the tools image (tests/vm16k/Containerfile). Called by tests/vm16k/run.sh, not by hand.
#   tool.sh root IMAGE_TAR WORK              root.img: ext4 disk of the image tar plus /vm16k (test programs, serial libraries)
#   tool.sh kernel NAME KERNEL_DEB BUSYBOX_DEB WORK   WORK/NAME/{vmlinuz,initrd.gz}
#   tool.sh qemu NAME LEVEL WORK SECONDS     boots WORK/NAME with root.img, serial log WORK/NAME/serial-<LEVEL>.log
set -euo pipefail
cmd=${1:?}; shift
case $cmd in
root)
    tar_=$1 work=$2
    rm -rf "${work:?}/root" "${work:?}/root.img"
    mkdir -p "$work/root"
    tar -xf "$tar_" -C "$work/root" --no-same-owner --exclude='./dev/*'
    mkdir -p "$work/root/dev" "$work/root/vm16k/lib"
    cp /vm16k/dlopen-test "$work/root/vm16k/"
    # the two serial libraries the JVM can load from HMIPServer.jar (the directories of tests/elf-align.py)
    python3 - "$work/root" <<'PY'
import os, sys, zipfile
root = sys.argv[1]
dirs = ("native/linux/ARM_64/", "Linux/armv8_64/")
found = []
for base, _, files in os.walk(root):
    for f in files:
        p = os.path.join(base, f)
        if not f.endswith(".jar") or os.path.islink(p):
            continue
        with zipfile.ZipFile(p) as z:
            for n in z.namelist():
                if n.endswith(".so") and n.startswith(dirs):
                    out = os.path.join(root, "vm16k/lib", os.path.basename(n))
                    with open(out, "wb") as o:
                        o.write(z.read(n))
                    os.chmod(out, 0o755)
                    found.append(n)
print("serial libraries:", found)
if not found:
    sys.exit("no serial library found in any jar")
PY
    mb=$(du -sm "$work/root" | cut -f1)
    mke2fs -q -t ext4 -b 4096 -O ^has_journal -E root_owner=0:0 -d "$work/root" "$work/root.img" "$((mb * 12 / 10 + 64))M"
    ls -l "$work/root.img"
    rm -rf "${work:?}/root"
    ;;
kernel)
    name=$1 kdeb=$2 bdeb=$3 work=$4
    d=$work/$name
    rm -rf "$d"; mkdir -p "$d/k" "$d/b" "$d/rd/bin" "$d/rd/lib/modules" "$d/rd/proc" "$d/rd/dev" "$d/rd/mnt"
    dpkg-deb -x "$kdeb" "$d/k"
    dpkg-deb -x "$bdeb" "$d/b"
    cp "$d"/k/boot/vmlinuz-* "$d/vmlinuz"
    cp "$d/b/usr/bin/busybox" "$d/rd/bin/busybox" 2>/dev/null || cp "$d/b/bin/busybox" "$d/rd/bin/busybox"
    for m in crc16 mbcache crc32c_generic libcrc32c jbd2 ext4 virtio_blk; do
        f=$(find "$d/k" -name "$m.ko.xz" | head -1)
        [[ -n $f ]] || { echo "module $m not found in the kernel package" >&2; exit 1; }
        xz -dc "$f" >"$d/rd/lib/modules/$m.ko"
    done
    cp /vm16k/runas /vm16k/ctl "$d/rd/"
    cp /vm16k/init.sh "$d/rd/init"
    chmod 755 "$d/rd/init" "$d/rd/bin/busybox"
    (cd "$d/rd" && find . | cpio -o -H newc --quiet -R 0:0 | gzip -1 >"$d/initrd.gz")
    rm -rf "$d/k" "$d/b" "$d/rd"
    ls -l "$d"
    ;;
qemu)
    name=$1 level=$2 work=$3 secs=$4 wait=${5:-900}
    d=$work/$name
    mem=1536; smp=2
    if [[ $level == 2 ]]; then mem=3072; smp=4; fi
    : >"$d/serial-$level.log"
    rc=0
    timeout "$secs" qemu-system-aarch64 -M virt -cpu max -m "$mem" -smp "$smp" -display none -monitor none \
        -serial "file:$d/serial-$level.log" -nic none -no-reboot \
        -drive "file=$work/root.img,if=none,format=raw,id=d0,readonly=on" -device virtio-blk-pci,drive=d0 \
        -kernel "$d/vmlinuz" -initrd "$d/initrd.gz" \
        -append "console=ttyAMA0 panic=-1 rdinit=/init vm16k_level=$level vm16k_wait=$wait" || rc=$?
    echo "qemu exit status $rc"
    ;;
*) echo "unknown command '$cmd'" >&2; exit 2 ;;
esac
