#!/usr/bin/env bash
# Build the openccu-lite glue tree from the lite-src tar (the stage lite-src of the Dockerfile) and the include list
# lite-glue-paths.txt next to this script (see .kiro/specs/openccu-lite-container/designs/design-debian-userland.md section 2). No git, no engine: the stage
# lite-glue of the Dockerfile runs it.
#
#   [LITE_SKIP_BASHISMS=1] build/lib/lite-glue.sh LITE_SRC_TAR OUTDIR
#
# Output: OUTDIR/lite-stage/ (the files of the include list, merged in the order base, base-openccu, RFD, lite; later wins) and
# OUTDIR/glue-bashisms.md (the bashism scan report). Line 1 of bin/restoreBackup.sh and bin/cronBackup.sh is rewritten from
# #!/bin/sh to #!/bin/bash (they use [[ ]]; /bin/sh is dash in the image), and the scripts that keep #!/bin/sh are scanned with
# checkbashisms (the Debian devscripts package, fetched with apt-get download; needs the apt sources of the stage).
# LITE_SKIP_BASHISMS=1 skips the scan. shellcheck is used when it is installed.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
[[ $# -eq 2 ]] || { sed -n '2,12p' "$0"; exit 2; }
tarball=$1
outdir=$2
stage=$outdir/lite-stage
report=$outdir/glue-bashisms.md
glue=$here/lite-glue-paths.txt
# scripts that are rewritten to bash (they use [[ ]]), relative to the stage
bash_scripts=(bin/restoreBackup.sh bin/cronBackup.sh)
[[ -f $tarball ]] || { echo "missing input: $tarball" >&2; exit 1; }
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$outdir"
# The stage: apply the include list to the tar. A line that matches nothing fails.
rm -rf "$stage.tmp" "$stage"
python3 - "$tarball" "$glue" "$stage.tmp" <<'PY'
import os, shutil, stat, sys, tarfile
tarpath, gluepath, out = sys.argv[1:4]
ORDER = ["base", "base-openccu", "RFD", "lite"]
PREFIX = "buildroot-external/overlay/"
rules = []
with open(gluepath) as f:
    for n, line in enumerate(f, 1):
        line = line.split("#", 1)[0].strip()
        if not line:
            continue
        d, sep, p = line.partition(":")
        p = p.strip("/")
        if not sep or d not in ORDER or not p or ".." in p.split("/"):
            sys.exit("error: %s line %d: '%s' is not <overlay dir>:<relative path>, dir one of %s" % (gluepath, n, line, ", ".join(ORDER)))
        rules.append((n, d, p))
members = {}
with tarfile.open(tarpath) as t:
    for m in t:
        name = m.name.rstrip("/")
        if not name.startswith(PREFIX):
            continue
        d, _, rel = name[len(PREFIX):].partition("/")
        if d in ORDER and rel:
            members[(d, rel)] = (m, t.extractfile(m).read() if m.isreg() else None)
    chosen = {d: {} for d in ORDER}
    bad = False
    for n, d, p in rules:
        hit = [k for k in members if k[0] == d and (k[1] == p or k[1].startswith(p + "/"))]
        if not hit:
            print("error: %s line %d: '%s:%s' matches nothing in the openccu-lite archive" % (gluepath, n, d, p), file=sys.stderr)
            bad = True
        for k in hit:
            chosen[d][k[1]] = members[k]
    if bad:
        sys.exit(1)
os.makedirs(out)
for d in ORDER:
    for rel in sorted(chosen[d]):
        m, data = chosen[d][rel]
        dest = os.path.join(out, rel)
        if m.isdir():
            if os.path.lexists(dest) and not os.path.isdir(dest) or os.path.islink(dest):
                os.unlink(dest)
            os.makedirs(dest, exist_ok=True)
            continue
        os.makedirs(os.path.dirname(dest), exist_ok=True)
        if os.path.islink(dest) or os.path.isfile(dest):
            os.unlink(dest)
        elif os.path.isdir(dest):
            shutil.rmtree(dest)
        if m.issym():
            os.symlink(m.linkname, dest)
        elif m.isreg():
            with open(dest, "wb") as f:
                f.write(data)
            os.chmod(dest, stat.S_IMODE(m.mode) & 0o755)
        else:
            sys.exit("error: %s/%s has an unsupported type (only files, directories and symlinks are taken)" % (d, rel))
PY
rm -rf "$stage"
mv "$stage.tmp" "$stage"

# Shebang rewrite: exactly "#!/bin/sh" becomes "#!/bin/bash", anything else fails.
for s in "${bash_scripts[@]}"; do
    f=$stage/$s
    [[ -f $f && ! -L $f ]] || { echo "error: $s is not in the glue stage" >&2; exit 1; }
    first=$(head -n 1 "$f")
    if [[ $first != '#!/bin/sh' ]]; then
        echo "error: line 1 of $s is '$first', expected '#!/bin/sh'; check the script and this rewrite" >&2
        exit 1
    fi
    sed -i '1s|.*|#!/bin/bash|' "$f"
    bash -n "$f" || { echo "error: bash -n failed for $s" >&2; exit 1; }
    if command -v shellcheck >/dev/null; then
        shellcheck -s bash -S error "$f" || { echo "error: shellcheck -s bash found errors in $s" >&2; exit 1; }
    else
        echo ">> shellcheck not installed, skipped for $s"
    fi
    echo ">> $s: #!/bin/bash, bash -n ok"
done

# busybox option rewrite: restoreBackup.sh checks the backup with "sha256sum -s -c" (busybox: -s is quiet); GNU sha256sum
# spells it --status and rejects -s, which makes every restore fail with "inconsistent or compromised backup archive".
f=$stage/bin/restoreBackup.sh
n=$(grep -c -F 'sha256sum -s -c' "$f" || true)
if [[ $n -ne 1 ]]; then
    echo "error: bin/restoreBackup.sh has $n lines with 'sha256sum -s -c', expected 1; check the script and this rewrite" >&2
    exit 1
fi
sed -i 's|sha256sum -s -c|sha256sum --status -c|' "$f"
bash -n "$f" || { echo "error: bash -n failed for bin/restoreBackup.sh after the sha256sum rewrite" >&2; exit 1; }
echo ">> bin/restoreBackup.sh: sha256sum -s -c -> sha256sum --status -c"
# Scan the other taken scripts that start with #!/bin/sh (dash in the image) for bashisms.
if [[ ${LITE_SKIP_BASHISMS:-} == 1 ]]; then
    echo ">> LITE_SKIP_BASHISMS=1, bashism scan skipped"
else
    mapfile -t sh_scripts < <(cd "$stage" && find . -type f ! -path ./www/\* -print0 | sort -z |
        xargs -0 -r grep -l -m1 -x '#!/bin/sh' | sed 's|^\./||')
    sum=$(cd "$stage" && { [[ ${#sh_scripts[@]} -gt 0 ]] && sha256sum "${sh_scripts[@]}" || true; } | sha256sum | cut -d' ' -f1)
    echo ">> scanning ${#sh_scripts[@]} scripts with checkbashisms"
    # checkbashisms is a perl script of devscripts. The apt sources of the stage are the Debian archive (http, the Release files
    # are verified with the Debian archive keyring).
    mkdir -p "$tmp/dl"
    (cd "$tmp/dl" && apt-get update -qq >/dev/null && apt-get download -qq devscripts && dpkg-deb -x devscripts_*.deb "$tmp/d")
    tool="devscripts $(dpkg-deb -f "$tmp"/dl/devscripts_*.deb Version)"
    rc=0
    : >"$tmp/scan.out"
    for f in "${sh_scripts[@]}"; do
        {
            echo "== $f"
            if (cd "$stage" && perl "$tmp/d/usr/bin/checkbashisms" "$f" 2>&1); then
                echo "no bashisms"
            else
                r=$?
                [[ $r -eq 1 ]] || rc=$r
            fi
        } >>"$tmp/scan.out"
    done
    { echo "== tool"; echo "$tool"; } >>"$tmp/scan.out"
    [[ $rc -eq 0 ]] || { cat "$tmp/scan.out" >&2; echo "error: the bashism scan failed to run" >&2; exit 1; }
    {
        echo "# Bashism scan of the openccu-lite glue scripts"
        echo
        echo "Written by build/lib/lite-glue.sh (stage lite-glue of the Dockerfile). Source: openccu-lite ${LITE_COMMIT:-unknown}, files of build/lib/lite-glue-paths.txt."
        echo
        echo "Scope: every taken file whose first line is exactly \`#!/bin/sh\` (dash in the image), except \`bin/restoreBackup.sh\` and"
        echo "\`bin/cronBackup.sh\`: their line 1 is rewritten to \`#!/bin/bash\` and they are checked with \`bash -n\`"
        echo "and \`shellcheck -s bash\`. Tool: checkbashisms of the Debian devscripts package from the Debian archive at build time."
        echo
        echo "Scanned input sha256: $sum"
        echo
        echo '```'
        cat "$tmp/scan.out"
        echo '```'
    } >"$report"
    echo ">> wrote $report"
    if grep -q '^possible bashism' "$tmp/scan.out"; then
        echo "error: checkbashisms found bashisms in scripts that run under /bin/sh, see $report" >&2
        exit 1
    fi
fi
echo ">> wrote $stage"
