#!/usr/bin/env bash
# Closure test: every path and command in tests/required-paths.txt exists in the assembled image tar
# with the right type (links inside the image are followed), and every shared library that an ELF file of the tar
# names as NEEDED is somewhere in the tar (by file name: a package missing from the explicit list shows here). Needs no engine.
# Run: IMAGE_TAR=... tests/image-paths.sh [amd64|arm64]
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
arch=${1:-amd64}
tarball=${IMAGE_TAR:-}
[[ -n $tarball && -f $tarball ]] || { echo "missing IMAGE_TAR=${tarball:-<unset>} (the image file system tar; run: make export ARCH=$arch)" >&2; exit 1; }
exec python3 - "$tarball" "$here/required-paths.txt" <<'PY'
import sys, tarfile
tarball, listfile = sys.argv[1:3]
PATH = ["/command", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
members = {}
with tarfile.open(tarball) as t:
    for m in t:
        n = m.name[1:] if m.name.startswith("./") else m.name
        members["/" + n.strip("/") if n.strip("/") else "/"] = m
def resolve(path, depth=0):
    """Follow links of the image; return the final member or None."""
    if depth > 20:
        return None
    parts = [p for p in path.split("/") if p]
    cur = ""
    for i, p in enumerate(parts):
        nxt = cur + "/" + p
        m = members.get(nxt)
        if m is None:
            return None
        if m.issym():
            tgt = m.linkname if m.linkname.startswith("/") else (cur + "/" + m.linkname)
            norm = []
            for q in tgt.split("/"):
                if q == "..":
                    if norm:
                        norm.pop()
                elif q and q != ".":
                    norm.append(q)
            return resolve("/" + "/".join(norm + parts[i + 1:]), depth + 1)
        cur = nxt
    return members.get(cur or "/")
def check(kind, p):
    if kind == "l":
        m = members.get(p)
        return m is not None and m.issym()
    if kind == "c":
        return any(is_exec(resolve(d + "/" + p)) for d in PATH)
    m = resolve(p)
    if m is None:
        return False
    if kind == "d":
        return m.isdir()
    if kind == "f":
        return m.isreg()
    if kind == "x":
        return is_exec(m)
    raise SystemExit("unknown kind " + kind)
def is_exec(m):
    return m is not None and m.isreg() and bool(m.mode & 0o111)
bad = 0
n = 0
allowed_missing = set()
for line in open(listfile):
    line = line.strip()
    if not line or line.startswith("#"):
        continue
    kind, p = line.split(None, 1)
    if kind == "n":
        allowed_missing.add(p.split()[0])
        continue
    n += 1
    if check(kind, p):
        print("ok   %s %s" % (kind, p))
    else:
        print("FAIL %s %s" % (kind, p))
        bad = 1
print("image-paths: %d entries, %s" % (n, "FAIL" if bad else "all present"))
# --- NEEDED libraries (kind n in the list: a library that may be missing) of every ELF file (outside jars) exist in the tar by name
import struct
names = {p.rsplit("/", 1)[-1] for p in members}
PT_LOAD, PT_DYNAMIC, DT_NEEDED, DT_STRTAB = 1, 2, 1, 5
missing = {}
elfs = 0
with tarfile.open(tarball) as t:
    for m in t:
        if not m.isreg() or m.size < 64:
            continue
        f = t.extractfile(m)
        head = f.read(64)
        if head[:4] != b"\x7fELF" or head[4] != 2 or head[5] != 1:
            continue
        data = head + f.read()
        elfs += 1
        phoff, = struct.unpack_from("<Q", data, 32)
        phentsize, phnum = struct.unpack_from("<HH", data, 54)
        loads, dyn = [], None
        for i in range(phnum):
            o = phoff + i * phentsize
            p_type, _, p_off, p_vaddr, _, p_filesz = struct.unpack_from("<IIQQQQ", data, o)
            if p_type == PT_LOAD:
                loads.append((p_vaddr, p_off, p_filesz))
            elif p_type == PT_DYNAMIC:
                dyn = (p_off, p_filesz)
        if dyn is None:
            continue
        needed, strtab = [], None
        for o in range(dyn[0], dyn[0] + dyn[1], 16):
            tag, val = struct.unpack_from("<qQ", data, o)
            if tag == 0:
                break
            if tag == DT_NEEDED:
                needed.append(val)
            elif tag == DT_STRTAB:
                strtab = val
        if strtab is None:
            continue
        off = next((po + strtab - va for va, po, fs in loads if va <= strtab < va + fs), None)
        if off is None:
            continue
        for n in needed:
            end = data.index(b"\0", off + n)
            lib = data[off + n:end].decode()
            if lib not in names and lib not in allowed_missing:
                missing.setdefault(lib, []).append(m.name)
for lib in sorted(missing):
    print("FAIL needed %s (%d files, e.g. %s)" % (lib, len(missing[lib]), missing[lib][0]))
    bad = 1
print("image-paths: NEEDED libraries of %d ELF files: %s" % (elfs, "%d missing" % len(missing) if missing else "all present"))
sys.exit(bad)
PY
