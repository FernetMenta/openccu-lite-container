#!/usr/bin/env bash
# 16 KiB page size VM test for the arm64 image, without the Pi (.kiro/specs/openccu-lite-container/designs/design-debian-userland.md section 11).
#   tests/vm16k/run.sh [-l LEVEL] [-t SECONDS] [-w SECONDS] [arm64]   (-t: QEMU time limit, -w: level 2 wait for the API)
# Level 1 (default): boots the Debian 16 KiB kernel under QEMU TCG with the image as an ext4 disk, runs the image's programs as
#   uid 1000 in a chroot and checks a marker per program, KernelPageSize 16 kB and that a control binary with 0x1000 aligned
#   segments segfaults. Then the same with the 4 KiB kernel: the same programs run, the control binary runs too.
# Level 2 (best effort): the entrypoint with OPENCCU_RADIO=none, waits up to 15 minutes for GET /api/meta/v1/version (16 KiB kernel).
# Needs Podman (ENGINE=docker also works) and .cache/out-arm64/image-rootfs.tar (make export ARCH=arm64). Run as a normal user.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
# shellcheck source=../../versions.env
source "$root/versions.env"
# shellcheck source=../../build/lib/lib.sh
source "$root/build/lib/lib.sh"
ENGINE=${ENGINE:-podman}
level=1 limit="" wait=900
while getopts "l:t:w:" o; do
    case $o in
        l) level=$OPTARG ;;
        t) limit=$OPTARG ;;
        w) wait=$OPTARG ;;
        *) echo "usage: $0 [-l 1|2] [-t SECONDS] [-w SECONDS] [arm64]" >&2; exit 2 ;;
    esac
done
shift $((OPTIND - 1))
arch=${1:-arm64}
[[ $arch == arm64 ]] || { echo "the VM test needs ARCH=arm64 (got '$arch')" >&2; exit 2; }
[[ $level == 1 || $level == 2 ]] || { echo "level must be 1 or 2" >&2; exit 2; }
[[ -n $limit ]] || { if [[ $level == 1 ]]; then limit=1200; else limit=1500; fi; }
tarball=$root/.cache/out-$arch/image-rootfs.tar
[[ -f $tarball ]] || { echo "missing $tarball (run: make export ARCH=$arch)" >&2; exit 1; }
cache=$root/.cache/vm16k work=$root/.cache/vm16k-work-$arch
mkdir -p "$cache" "$work"
# the pinned kernel and busybox packages (snapshot URL, sha256)
fetch() { # NAME (VM16K_<NAME>_DEB, VM16K_<NAME>_SHA256) -> $cache/<file>
    local d=VM16K_$1_DEB s=VM16K_$1_SHA256 f
    f=$cache/$(basename "${!d}")
    if [[ ! -f $f ]]; then
        curl -fsSL --retry 3 -o "$f.tmp" "$VM16K_SNAPSHOT_URL/${!d}"
        mv "$f.tmp" "$f"
    fi
    verify_pinned_sha256 "$f" "${!s}"
}
fetch KERNEL16K; fetch KERNEL4K; fetch BUSYBOX
k16=$cache/$(basename "$VM16K_KERNEL16K_DEB") k4=$cache/$(basename "$VM16K_KERNEL4K_DEB") bb=$cache/$(basename "$VM16K_BUSYBOX_DEB")
tools=localhost/occ-vm16k-tools:latest
export REGISTRY_AUTH_FILE=${REGISTRY_AUTH_FILE:-}
echo ">> building the tools image"
"$ENGINE" build -q -t "$tools" --build-arg "BUILD_IMAGE=$VM16K_BUILD_IMAGE" --build-arg "APT_SNAPSHOT=$VM16K_APT_SNAPSHOT" \
    -f "$here/Containerfile" "$here" >/dev/null
tool() { # tool.sh arguments; the cache and the image tar are mounted read-only
    "$ENGINE" run --rm --security-opt label=disable -v "$work:/work" -v "$cache:/cache:ro" -v "$tarball:/in/image.tar:ro" \
        "$tools" /vm16k/tool.sh "$@"
}
echo ">> root disk from $tarball"
tool root /in/image.tar /work
tool kernel 16k "/cache/$(basename "$k16")" "/cache/$(basename "$bb")" /work
tool kernel 4k "/cache/$(basename "$k4")" "/cache/$(basename "$bb")" /work
fail=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }
programs="rfd multimacd hs485d crypttool eq3configcmd lighttpd-tt java occulited rfbridge node s6-svscan dlopen-NRJavaSerial dlopen-jSerialComm"
run_vm() { # kernel name, expected page size text, control expectation (segfault|runs)
    local name=$1 want=$2 ctl=$3 log=$work/$1/serial-1.log p
    echo ">> level 1 on the $name kernel (limit ${limit}s)"
    tool qemu "$name" 1 /work "$limit"
    tr -d '\r' <"$log" >"$log.txt"; log=$log.txt
    grep -E '^VM16K-' "$log" | sed 's/^/     /'
    if grep -q '^VM16K-DONE' "$log"; then ok "$name: guest init ran to the end"; else bad "$name: guest init did not finish (see $log)"; fi
    if grep -q "^VM16K-INFO kernel .*KernelPageSize: *$want\$" "$log" && grep -q "^VM16K-PAGESIZE KernelPageSize: *$want\$" "$log"; then
        ok "$name: KernelPageSize: $want"
    else
        bad "$name: KernelPageSize is not $want"
    fi
    for p in $programs; do
        if grep -q "^VM16K-OK $p\$" "$log"; then ok "$name: $p"; else bad "$name: $p"; fi
    done
    if [[ $ctl == segfault ]]; then
        if grep -q '^VM16K-CONTROL rc=139' "$log"; then ok "$name: control binary (0x1000 alignment) segfaults"; else bad "$name: control binary did not segfault"; fi
    else
        if grep -q '^VM16K-CONTROL rc=0 ctl: ran' "$log"; then ok "$name: control binary runs"; else bad "$name: control binary did not run"; fi
    fi
}
if [[ $level == 1 ]]; then
    run_vm 16k "16 kB" segfault
    run_vm 4k "4 kB" runs
else
    log=$work/16k/serial-2.log
    echo ">> level 2 on the 16 KiB kernel (limit ${limit}s)"
    tool qemu 16k 2 /work "$limit" "$wait"
    tr -d '\r' <"$log" >"$log.txt"; log=$log.txt
    grep -E '^VM16K-|entrypoint|hmipserver|lighttpd' "$log" | tail -60 | sed 's/^/     /' || true
    if grep -q '^VM16K-OK api-meta-version' "$log"; then ok "level 2: GET /api/meta/v1/version answers"; else bad "level 2: no answer (too slow under TCG or a fault: see $log)"; fi
    if grep -q '^VM16K-OK serial-library-line' "$log"; then ok "level 2: serial library line seen"; else echo "info level 2: serial library line not seen (radio is none)"; fi
fi
if [[ $fail -ne 0 ]]; then echo "FAILED"; exit 1; fi
echo "PASSED"
