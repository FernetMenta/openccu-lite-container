#!/usr/bin/env python3
"""Apply openccu-lite's openccu-base-paths.txt to a OpenCCU-Base tree (see .kiro/specs/openccu-lite-container/designs/design-debian-userland.md, section 2).

    eq3_paths.py PATHS_FILE BASE_TAR OUT_SRC_TAR OUT_STAGE

PATHS_FILE   buildroot-external/package/openccu-base/openccu-base-paths.txt of the pinned openccu-lite commit
BASE_TAR     git archive of the pinned OpenCCU-Base tag
OUT_SRC_TAR  the selected files of CMakeLists.txt, cmake/, build-tools/, licenses/ and src/ (the build input)
OUT_STAGE    directory that receives the selected files of etc/, firmware/ and opt/ (non-ELF parts, any architecture)

Format of PATHS_FILE (as in lite's prune_source.py): one path per line, a path matches itself and everything below it
(a trailing slash is allowed), a line that starts with "regex:" is a Python regular expression matched at the start of
the path, blank lines and lines that start with # are ignored.

Two things differ from lite's file, by decision (user, 2026-12-28, HB devices): the look-ahead that excludes the
homebrew devices (hb-*, hb_*, hbw-*, hbw_*) is removed, and the removal must hit exactly four lines with one match
each, otherwise lite changed its filter and this script fails. A line that names nothing in the tree fails.
"""
import io
import os
import re
import stat
import sys
import tarfile

# the HB look-ahead, with or without the leading "devicetypes/" inside the group (line 37 has it)
HB_LOOKAHEAD = re.compile(r"\(\?!(?:devicetypes/)?\(\?:\[\^/\]\+/\)\*\(\?i:hbw\?\)\[-_\]\[\^/\]\*\$\)")
HB_LINES = 4
SRC_ROOTS = ("CMakeLists.txt", "cmake", "build-tools", "licenses", "src")
STAGE_ROOTS = ("etc", "firmware", "opt")


def read_rules(path):
    """Returns [(line number, rule text)] with the HB look-ahead removed from the regex lines."""
    rules = []
    hb = []
    with open(path, encoding="utf-8") as f:
        for n, line in enumerate(f, 1):
            line = line.rstrip("\n")
            if not line.strip() or line.lstrip().startswith("#"):
                continue
            if line.startswith("regex:"):
                line, count = HB_LOOKAHEAD.subn("", line)
                if count > 1:
                    sys.exit("error: %s line %d: the HB look-ahead occurs %d times, expected once per line" % (path, n, count))
                if count == 1:
                    hb.append(n)
            rules.append((n, line.strip()))
    if len(hb) != HB_LINES:
        sys.exit("error: %s: the HB look-ahead was found on %d lines (%s), expected exactly %d; "
                 "openccu-lite changed its filter, review the HB device decision in the design"
                 % (path, len(hb), ", ".join(map(str, hb)) or "none", HB_LINES))
    return rules


def compile_rule(path, n, rule):
    if rule.startswith("regex:"):
        try:
            rx = re.compile(rule[len("regex:"):])
        except re.error as e:
            sys.exit("error: %s line %d: bad regular expression: %s" % (path, n, e))
        return lambda name: rx.match(name) is not None
    p = rule.strip("/")
    if not p or ".." in p.split("/"):
        sys.exit("error: %s line %d: '%s' is not a usable path" % (path, n, rule))
    return lambda name: name == p or name.startswith(p + "/")


def main(argv):
    if len(argv) != 5:
        sys.exit(__doc__)
    paths_file, base_tar, out_tar, out_stage = argv[1:]
    rules = [(n, rule, compile_rule(paths_file, n, rule)) for n, rule in read_rules(paths_file)]
    hit = {n: 0 for n, _, _ in rules}
    selected = []
    with tarfile.open(base_tar) as t:
        for m in t:
            if m.isdir():
                continue
            name = m.name
            matched = False
            for n, _, fn in rules:
                if fn(name):
                    hit[n] += 1
                    matched = True
            if matched:
                if not (m.isreg() or m.issym()):
                    sys.exit("error: %s has an unsupported type (only files and symlinks are taken)" % name)
                selected.append((m, t.extractfile(m).read() if m.isreg() else None))
    bad = False
    for n, rule, _ in rules:
        if hit[n] == 0:
            print("error: %s line %d: '%s' matches nothing in the OpenCCU-Base tree" % (paths_file, n, rule), file=sys.stderr)
            bad = True
    if bad:
        sys.exit(1)
    selected.sort(key=lambda s: s[0].name)
    nsrc = nstage = 0
    os.makedirs(out_stage)
    with tarfile.open(out_tar, "w", format=tarfile.GNU_FORMAT) as out:
        for m, data in selected:
            root = m.name.split("/", 1)[0]
            if root in SRC_ROOTS:
                m.uid = m.gid = 0
                m.uname = m.gname = ""
                out.addfile(m, None if data is None else io.BytesIO(data))
                nsrc += 1
            elif root in STAGE_ROOTS:
                dest = os.path.join(out_stage, m.name)
                os.makedirs(os.path.dirname(dest), exist_ok=True)
                if m.issym():
                    os.symlink(m.linkname, dest)
                else:
                    with open(dest, "wb") as f:
                        f.write(data)
                    os.chmod(dest, 0o755 if stat.S_IMODE(m.mode) & 0o111 else 0o644)
                nstage += 1
            else:
                sys.exit("error: %s is selected by the paths file but belongs to neither the build input nor the stage" % m.name)
    print(">> eq3_paths: %d files in %s, %d files in %s" % (nsrc, out_tar, nstage, out_stage))


if __name__ == "__main__":
    main(sys.argv)
