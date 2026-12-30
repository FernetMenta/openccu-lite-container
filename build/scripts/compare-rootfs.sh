#!/usr/bin/env bash
# Compare two root file system tars member by member (no engine needed): type, mode, uid, gid, link target, size and sha256 of the
# content. A leading ./ of the names is ignored, mtimes are ignored, a hard link is compared as the file it points to.
# Optionally compare the image configuration of two `inspect` JSON files (Env, User, Entrypoint, Cmd, WorkingDir, Labels,
# ExposedPorts, Volumes).
#
#   build/scripts/compare-rootfs.sh OLD.tar NEW.tar [OLD_INSPECT.json NEW_INSPECT.json]
#
# Prints the added, removed and changed members and the differences of the configuration. Exit 0 when there is none, 1 otherwise.
set -euo pipefail
[[ $# -eq 2 || $# -eq 4 ]] || { sed -n '2,11p' "$0"; exit 2; }
exec python3 - "$@" <<'PY'
import hashlib, json, sys, tarfile

def norm(name):
    while name.startswith("./"):
        name = name[2:]
    return name.rstrip("/")

def load(path):
    members, links = {}, {}
    with tarfile.open(path, "r:*") as t:
        for m in t:
            name = norm(m.name)
            if name in ("", "."):
                continue
            if m.islnk():
                links[name] = norm(m.linkname)
                continue
            digest = ""
            if m.isreg():
                h = hashlib.sha256()
                f = t.extractfile(m)
                for chunk in iter(lambda: f.read(1 << 20), b""):
                    h.update(chunk)
                digest = h.hexdigest()
            typ = {tarfile.REGTYPE: "file", tarfile.AREGTYPE: "file", tarfile.DIRTYPE: "dir", tarfile.SYMTYPE: "symlink"}.get(m.type, "other:%r" % m.type)
            members[name] = (typ, m.mode & 0o7777, m.uid, m.gid, m.linkname if m.issym() else "", m.size if m.isreg() else 0, digest)
    for name, target in links.items():  # a hard link is the file it points to
        seen = set()
        while target in links and target not in seen:
            seen.add(target)
            target = links[target]
        if target not in members:
            members[name] = ("hardlink-dangling", 0, 0, 0, target, 0, "")
        else:
            members[name] = members[target]
    return members

def show(e):
    return "%s mode=%04o uid=%d gid=%d size=%d%s%s" % (e[0], e[1], e[2], e[3], e[5], " -> " + e[4] if e[4] else "", " sha256=" + e[6][:16] if e[6] else "")

old, new = load(sys.argv[1]), load(sys.argv[2])
bad = 0
removed = sorted(set(old) - set(new))
added = sorted(set(new) - set(old))
changed = sorted(n for n in set(old) & set(new) if old[n] != new[n])
for n in removed:
    print("removed %s (%s)" % (n, show(old[n])))
for n in added:
    print("added   %s (%s)" % (n, show(new[n])))
for n in changed:
    print("changed %s\n    old: %s\n    new: %s" % (n, show(old[n]), show(new[n])))
bad += len(removed) + len(added) + len(changed)
print("members: old %d, new %d; removed %d, added %d, changed %d" % (len(old), len(new), len(removed), len(added), len(changed)))

if len(sys.argv) == 5:
    def cfg(path):
        d = json.load(open(path))
        if isinstance(d, list):
            d = d[0]
        c = d.get("Config") or {}
        return {k: c.get(k) or None for k in ("Env", "User", "Entrypoint", "Cmd", "WorkingDir", "Labels", "ExposedPorts", "Volumes")}
    a, b = cfg(sys.argv[3]), cfg(sys.argv[4])
    for k in a:
        x, y = a[k], b[k]
        if k == "Env":
            x, y = sorted(x or []), sorted(y or [])
        if k in ("ExposedPorts", "Volumes"):
            x, y = sorted(x or {}), sorted(y or {})
        if x != y:
            bad += 1
            print("config %s differs\n    old: %s\n    new: %s" % (k, json.dumps(x), json.dumps(y)))
    print("config compared")
sys.exit(1 if bad else 0)
PY
