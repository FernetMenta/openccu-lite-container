#!/usr/bin/env bash
# Unit test for image/usr/libexec/openccu-container/banner.sh (the first line of the container log), with a fixture root in
# OPENCCU_ROOT, run by dash when it is there (the entrypoint is a POSIX sh script). Run: tests/test_banner.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
banner=$here/../image/usr/libexec/openccu-container/banner.sh
fail=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
sh_cmd='sh'
if command -v dash >/dev/null; then sh_cmd=dash; fi
banner() { # ROOT -> the banner line
    OPENCCU_ROOT=$1 "$sh_cmd" -c ". '$banner'; image_banner"
}
check() { # name, expected, actual
    if [[ $2 == "$3" ]]; then ok "$1"; else bad "$1: want '$2' got '$3'"; fi
}
full=$tmp/full; mkdir -p "$full/usr/share/openccu-container"
printf '3.0.2-r3\n' >"$full/usr/share/openccu-container/image-tag"
printf 'VERSION=3.89.16\nPRODUCT=ova\nPLATFORM=ova\nVARIANT=lite\nLITE=3.0.2\n' >"$full/VERSION"
check "tag and versions present" "openccu-lite-container 3.0.2-r3 (openccu-lite 3.0.2, OpenCCU-Base 3.89.16)" "$(banner "$full")"
nt=$tmp/notag; mkdir -p "$nt"; cp "$full/VERSION" "$nt/VERSION"
check "image tag file missing" "openccu-lite-container unknown (openccu-lite 3.0.2, OpenCCU-Base 3.89.16)" "$(banner "$nt")"
nv=$tmp/nover; mkdir -p "$nv/usr/share/openccu-container"; cp "$full/usr/share/openccu-container/image-tag" "$nv/usr/share/openccu-container/"
check "/VERSION missing" "openccu-lite-container 3.0.2-r3 (openccu-lite unknown, OpenCCU-Base unknown)" "$(banner "$nv")"
mkdir -p "$tmp/empty"
check "nothing present" "openccu-lite-container unknown (openccu-lite unknown, OpenCCU-Base unknown)" "$(banner "$tmp/empty")"
et=$tmp/emptytag; mkdir -p "$et/usr/share/openccu-container"; : >"$et/usr/share/openccu-container/image-tag"; cp "$full/VERSION" "$et/VERSION"
check "empty tag file" "openccu-lite-container unknown (openccu-lite 3.0.2, OpenCCU-Base 3.89.16)" "$(banner "$et")"
dev=$tmp/dev; mkdir -p "$dev/usr/share/openccu-container"; printf '3.0.2-dev-r1\n' >"$dev/usr/share/openccu-container/image-tag"; cp "$full/VERSION" "$dev/VERSION"
check "a dev tag" "openccu-lite-container 3.0.2-dev-r1 (openccu-lite 3.0.2, OpenCCU-Base 3.89.16)" "$(banner "$dev")"
lines=$(banner "$full" | wc -l)
check "exactly one line" 1 "$lines"
# the entrypoint prints the banner before anything else (also before the refusal to run as root)
first=$(grep -n 'image_banner\|id -u' "$here/../image/usr/libexec/openccu-container/entrypoint.sh" | head -1)
if [[ $first == *image_banner* ]]; then ok "entrypoint.sh calls image_banner before the uid check"; else bad "entrypoint.sh order: $first"; fi
exit $fail
