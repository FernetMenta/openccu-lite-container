#!/usr/bin/env python3
"""Check the ELF files of an image tar: machine type and, on arm64, PT_LOAD alignment.

    tests/elf-align.py <image-rootfs.tar> <amd64|arm64>

Every regular member outside a jar that starts with the ELF magic must be built for the target
machine. On arm64 every PT_LOAD of an executable or shared object must have p_align >= 0x4000
(16 KiB pages): below that fails, 0x4000 to 0xFFFF warns, and every file below 0x10000 is
listed. On amd64 only the machine type is checked.

A jar is not scanned as a whole (HMIPServer.jar carries native libraries for many systems).
Only members under the directories listed in JAR_DIRS for the target are checked with the same
rule. Other .so members are counted and printed as "not loadable on this architecture". A jar
that holds .so members but none under a listed directory fails: the library moved.
Exit status 0 when nothing failed, 1 otherwise, 2 for a usage error.
"""
import io
import struct
import sys
import tarfile
import zipfile

MACHINE = {"amd64": 0x3E, "arm64": 0xB7}
JAR_DIRS = {
    "arm64": ("native/linux/ARM_64/", "Linux/armv8_64/"),
    "amd64": ("native/linux/x86_64/", "Linux/x86_64/"),
}
PT_LOAD = 1
ET_EXEC, ET_DYN = 2, 3
FULL = 0x10000
MIN = 0x4000


def check_elf(label, data, arch, fails, warns, below_full):
    """data: the head of a file that starts with the ELF magic (at least the program headers)."""
    if len(data) < 20:
        return
    machine = struct.unpack_from("<H", data, 18)[0]
    if machine != MACHINE[arch]:
        fails.append("%s: machine 0x%x, expected 0x%x (%s)" % (label, machine, MACHINE[arch], arch))
        return
    if arch != "arm64":
        return
    if data[4] != 2 or data[5] != 1 or len(data) < 64:
        fails.append("%s: not a little-endian ELF64 file" % label)
        return
    e_type = struct.unpack_from("<H", data, 16)[0]
    if e_type not in (ET_EXEC, ET_DYN):
        return
    phoff, = struct.unpack_from("<Q", data, 32)
    phentsize, phnum = struct.unpack_from("<HH", data, 54)
    aligns = []
    for i in range(phnum):
        off = phoff + i * phentsize
        if off + 56 > len(data):
            fails.append("%s: program headers not readable" % label)
            return
        p_type = struct.unpack_from("<I", data, off)[0]
        if p_type == PT_LOAD:
            aligns.append(struct.unpack_from("<Q", data, off + 48)[0])
    if not aligns:
        return
    low = min(aligns)
    if low < MIN:
        fails.append("%s: PT_LOAD p_align 0x%x is below 0x%x" % (label, low, MIN))
    elif low < FULL:
        warns.append("%s: PT_LOAD p_align 0x%x" % (label, low))
    if low < FULL:
        below_full.append(label)


def head_size(head):
    """Bytes of the file needed to read all program headers (from the ELF header)."""
    if len(head) < 64 or head[4] != 2:
        return 64
    phoff, = struct.unpack_from("<Q", head, 32)
    phentsize, phnum = struct.unpack_from("<HH", head, 54)
    return phoff + phentsize * phnum


def read_head(fobj, size):
    first = fobj.read(64)
    if first[:4] != b"\x7fELF":
        return None
    need = head_size(first)
    return first + fobj.read(max(0, min(need, size) - 64))


def check_jar(label, data, arch, fails, warns, below_full, notes):
    dirs = JAR_DIRS[arch]
    try:
        zf = zipfile.ZipFile(io.BytesIO(data))
    except zipfile.BadZipFile:
        fails.append("%s: not a readable zip file" % label)
        return 0
    so_members = [n for n in zf.namelist() if n.endswith(".so") or ".so." in n.rsplit("/", 1)[-1]]
    if not so_members:
        return 0
    checked = 0
    for n in so_members:
        if n.startswith(dirs):
            checked += 1
            with zf.open(n) as f:
                head = read_head(f, 1 << 30)
            if head is None:
                fails.append("%s!%s: not an ELF file" % (label, n))
                continue
            check_elf("%s!%s" % (label, n), head, arch, fails, warns, below_full)
        else:
            notes.append("not loadable on this architecture: %s!%s" % (label, n))
    if checked == 0:
        fails.append("%s: has %d .so members but none under %s (the library moved?)" % (label, len(so_members), ", ".join(dirs)))
    return checked


def main(argv):
    if len(argv) != 3 or argv[2] not in MACHINE:
        print(__doc__.split("\n\n")[0], file=sys.stderr)
        return 2
    path, arch = argv[1], argv[2]
    fails, warns, below_full, notes = [], [], [], []
    elf = jar_elf = jars = 0
    with tarfile.open(path, "r:*") as t:
        for m in t:
            if not m.isreg() or m.size < 20:
                continue
            f = t.extractfile(m)
            name = m.name[2:] if m.name.startswith("./") else m.name
            if name.endswith(".jar"):
                jars += 1
                jar_elf += check_jar(name, f.read(), arch, fails, warns, below_full, notes)
                continue
            head = read_head(f, m.size)
            if head is None:
                continue
            elf += 1
            check_elf(name, head, arch, fails, warns, below_full)
    for line in notes:
        print(line)
    for line in warns:
        print("WARN " + line)
    if arch == "arm64":
        for label in below_full:
            print("below 0x10000: " + label)
    for line in fails:
        print("FAIL " + line)
    print("elf-align %s: %d ELF files, %d jars, %d jar libraries checked, %d not loadable here, %d below 0x10000, %d warnings, %d failures"
          % (arch, elf, jars, jar_elf, len(notes), len(below_full), len(warns), len(fails)))
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
