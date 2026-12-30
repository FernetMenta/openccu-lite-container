#!/usr/bin/env bash
# Assemble the tree that the Dockerfile stage runtime copies onto runtime-base (the pinned debian:trixie-slim of the target with the
# Debian userland installed): s6-overlay, the overlay directories of the build stages and the files under image/, as one tar.
# Runs in the Dockerfile stage assemble; no engine, no network, nothing of the target runs.
#
#   build/lib/assemble-rootfs.sh [-a amd64|arm64] -R ROOTDIR -s S6DIR [-i IMAGEDIR] -x DIR... -o OUTTAR
#
# ROOTDIR is the root of runtime-base (mounted, read only), S6DIR holds s6-overlay-noarch-<version>.tar.xz and
# s6-overlay-<x86_64|aarch64>-<version>.tar.xz, IMAGEDIR (default: image/ of the repository, overlaid last) the files of the image,
# OUTTAR the result (members ./...). -R, -s, -x and -o are required. -x DIR is repeatable; each DIR is an overlay directory (a stage
# tree) and the later one wins. The Dockerfile passes, in this order: eq3, eq3-data, lite-stage, www, java, rfbridge, occulited, drm,
# hmm, and then IMAGEDIR is overlaid.
#
# What the tar holds and what it checks (runtime-base has made the links, the 1777 directories and the users already):
#   /VERSION; s6-overlay; the overlay files (an overlay path under bin, sbin, lib or lib64 is written under usr/ where ROOTDIR has
#   that merged-usr link); every member owned by root, no setuid or setgid bit (s6-overlay-suexec ships setuid root, see
#   docs/adr/0002-supervisor.md); a directory that exists in ROOTDIR gets ROOTDIR's mode, owner and group (COPY would replace them).
#   Not carried: dev/, etc/init.d, etc/lighttpd/conf-enabled and conf-available, image/etc/passwd.add and group.add (runtime-base
#   reads them), and anything at or under the links of runtime-base (usr/local, etc/ssl/certs, etc/config, etc/shadow, etc/localtime,
#   etc/timezone, www/addons), which must exist in ROOTDIR as those links. Fails: an overlay file that replaces a file a Debian
#   package of ROOTDIR owns (var/lib/dpkg/info/*.list) and is not on the allowlist in this script; a member whose parent is a
#   symlink in ROOTDIR or that would replace a directory of ROOTDIR by a file; an ELF of another architecture.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
# shellcheck source=lib.sh
source "$here/lib.sh"
# the derived inputs (OPENCCU_LITE_VERSION, EQ3_BASE_VERSION, S6_OVERLAY_VERSION): .cache/inputs.env, INPUTS_FILE overrides
# shellcheck source=/dev/null
source "${INPUTS_FILE:-$root/.cache/inputs.env}"
arch=$(to_docker_arch "$(uname -m)")
rootdir=
s6dir=
imagedir=$root/image
overlays=()
out=
while getopts "a:R:s:i:x:o:h" opt; do
    case $opt in
        a) arch=$OPTARG ;;
        R) rootdir=$OPTARG ;;
        s) s6dir=$OPTARG ;;
        i) imagedir=$OPTARG ;;
        x) overlays+=("$OPTARG") ;;
        o) out=$OPTARG ;;
        *) sed -n '2,11p' "$0"; exit 2 ;;
    esac
done
s6arch=$(s6_asset "$arch")
[[ -n $rootdir && -n $s6dir && -n $out && ${#overlays[@]} -gt 0 ]] || { echo "assemble-rootfs: -R, -s, -x and -o are required" >&2; sed -n '2,11p' "$0" >&2; exit 2; }
s6noarch=$s6dir/s6-overlay-noarch-$S6_OVERLAY_VERSION.tar.xz
s6arch_tar=$s6dir/s6-overlay-$s6arch-$S6_OVERLAY_VERSION.tar.xz
for f in "$s6noarch" "$s6arch_tar"; do
    [[ -f $f ]] || { echo "missing input: $f" >&2; exit 1; }
done
for d in "$rootdir" "$imagedir"; do
    [[ -d $d ]] || { echo "missing input directory: $d" >&2; exit 1; }
done
for d in "${overlays[@]}"; do
    [[ -d $d ]] || { echo "missing input directory: $d" >&2; exit 1; }
done
command -v python3 >/dev/null || { echo "missing tool: python3" >&2; exit 1; }
mkdir -p "$(dirname "$out")"
version_file="VERSION=$EQ3_BASE_VERSION
PRODUCT=ova
PLATFORM=ova
VARIANT=lite
LITE=$OPENCCU_LITE_VERSION
"
python3 - "$arch" "$rootdir" "$s6noarch" "$s6arch_tar" "$imagedir" "$out.tmp" "$version_file" "${overlays[@]}" <<'PY'
import io, os, stat, struct, sys, tarfile
arch, rootdir, s6noarch, s6arch, imagedir, out, version_file = sys.argv[1:8]
overlay_dirs = sys.argv[8:] + [imagedir]
# the links runtime-base makes; nothing at or under them is carried
LINKS = {
    "usr/local": "/data",
    "etc/ssl/certs": "/var/etc/ssl/certs",
    "etc/config": "../usr/local/etc/config",
    "etc/shadow": "config/shadow",
    "etc/localtime": "config/localtime",
    "etc/timezone": "config/timezone",
    "www/addons": "/etc/config/addons/www",
}
# not carried from an overlay (whole path components)
NOT_CARRIED = ("dev", "etc/init.d", "etc/lighttpd/conf-enabled", "etc/lighttpd/conf-available")
# read by runtime-base, not members
CONSUMED = ("etc/passwd.add", "etc/group.add")
# an overlay may replace these although a Debian package owns them
ALLOW = {"etc/lighttpd/lighttpd.conf", "etc/lighttpd/modules.conf"}
MERGED = ("bin", "sbin", "lib", "lib64")
ELF_MACHINE = {"amd64": 0x3E, "arm64": 0xB7}
def fail(msg):
    print("assemble-rootfs: " + msg, file=sys.stderr)
    sys.exit(1)
def norm(name):
    name = name[2:] if name.startswith("./") else name
    return name.rstrip("/")
def under(name, prefixes):
    return any(name == p or name.startswith(p + "/") for p in prefixes)
def rpath(name):
    return os.path.join(rootdir, name)
# the root of runtime-base: merged-usr links, the links it made, the files its Debian packages own
base_links = {n for n in os.listdir(rootdir) if os.path.islink(rpath(n))}
for name, target in LINKS.items():
    if not os.path.islink(rpath(name)) or os.readlink(rpath(name)) != target:
        fail("%s is not the link -> %s in the root of runtime-base" % (name, target))
listed = set()
info = rpath("var/lib/dpkg/info")
if os.path.isdir(info):
    for f in sorted(os.listdir(info)):
        if f.endswith(".list"):
            for line in open(os.path.join(info, f), encoding="utf-8", errors="replace").read().splitlines():
                if line.startswith("/") and len(line) > 1:
                    listed.add(line[1:])
def usr_merge(name):
    top = name.split("/", 1)[0]
    if top in MERGED and top in base_links and "/" in name:
        return "usr/" + name
    return name
owned = {usr_merge(n) for n in listed}
# overlays: later wins; every replacement of a Debian-owned path must be allowlisted
entries = {}   # name -> ("link", target) | ("file", path, mode)
for d in overlay_dirs:
    for dirpath, dirnames, filenames in os.walk(d):
        dirnames.sort()
        rel = os.path.relpath(dirpath, d)
        links = [x for x in dirnames if os.path.islink(os.path.join(dirpath, x))]
        for fname in sorted(filenames) + links:
            full = os.path.join(dirpath, fname)
            name = usr_merge(fname if rel == "." else rel + "/" + fname)
            if under(name, NOT_CARRIED) or name in CONSUMED or name == "VERSION" or under(name, LINKS):
                continue
            if name in owned and name not in ALLOW:
                fail("%s (from %s) replaces a file a Debian package owns; add it to the allowlist only after review" % (name, d))
            if os.path.islink(full):
                entries[name] = ("link", os.readlink(full))
            else:
                entries[name] = ("file", full, 0o755 if os.stat(full).st_mode & stat.S_IXUSR else 0o644)
        dirnames[:] = [x for x in dirnames if x not in links]
seen = set()
def check_path(name, isdir):
    """COPY onto the root: no parent may be a symlink there, a directory there may not become a file."""
    parts = name.split("/")
    for i in range(1, len(parts)):
        if os.path.islink(rpath("/".join(parts[:i]))):
            fail("%s: its parent %s is a symlink in the root of runtime-base" % (name, "/".join(parts[:i])))
    p = rpath(name)
    if not isdir and os.path.isdir(p) and not os.path.islink(p):
        fail("%s would replace a directory of the root of runtime-base by a file" % name)
def dir_info(name, ti):
    p = rpath(name)
    if os.path.isdir(p) and not os.path.islink(p):
        st = os.lstat(p)
        ti.mode, ti.uid, ti.gid = stat.S_IMODE(st.st_mode), st.st_uid, st.st_gid
    return ti
def mk(name, typ, mode, linkname=""):
    ti = tarfile.TarInfo("./" + name)
    ti.type, ti.mode, ti.linkname = typ, mode, linkname
    ti.uid = ti.gid = 0
    ti.uname = ti.gname = ""
    ti.mtime = 0
    return ti
def emit(dst, ti, fileobj=None):
    name = norm(ti.name)
    check_path(name, ti.isdir())
    if ti.isdir():
        dir_info(name, ti)
    dst.addfile(ti, fileobj)
    seen.add(name)
def add_dirs(dst, name):
    parts = name.split("/")[:-1]
    for i in range(1, len(parts) + 1):
        d = "/".join(parts[:i])
        if d not in seen:
            emit(dst, mk(d, tarfile.DIRTYPE, 0o755))
def copy_tar(dst, src_path):
    with tarfile.open(src_path, "r:*") as src:
        for m in src:
            name = norm(m.name)
            if name in ("", "."):
                continue
            if m.isdir() and name in seen:
                continue
            add_dirs(dst, name)
            m.name = "./" + name
            m.mode &= ~0o6000
            m.uid = m.gid = 0
            m.uname = m.gname = ""
            fo = src.extractfile(m) if m.isreg() else None
            emit(dst, m, fo)
with tarfile.open(out, "w", format=tarfile.GNU_FORMAT) as dst:
    ti = mk("VERSION", tarfile.REGTYPE, 0o644)
    data = version_file.encode()
    ti.size = len(data)
    emit(dst, ti, io.BytesIO(data))
    copy_tar(dst, s6noarch)
    copy_tar(dst, s6arch)
    for name in sorted(entries):
        e = entries[name]
        add_dirs(dst, name)
        if e[0] == "link":
            emit(dst, mk(name, tarfile.SYMTYPE, 0o777, e[1]))
        else:
            ti = mk(name, tarfile.REGTYPE, e[2])
            ti.size = os.stat(e[1]).st_size
            with open(e[1], "rb") as fh:
                emit(dst, ti, fh)
# an ELF of another architecture in the finished tar fails the build
want = ELF_MACHINE[arch]
bad = []
with tarfile.open(out, "r") as t:
    for m in t:
        if not m.isreg() or m.size < 20:
            continue
        head = t.extractfile(m).read(20)
        if head[:4] == b"\x7fELF":
            machine = struct.unpack_from("<H", head, 18)[0]
            if machine != want:
                bad.append("%s (e_machine 0x%x)" % (m.name, machine))
if bad:
    os.unlink(out)
    fail("ELF files of another architecture than %s:\n  %s" % (arch, "\n  ".join(bad[:30])))
PY
mv -f "$out.tmp" "$out"
echo ">> assembled $out ($(stat -c %s "$out") bytes)"
