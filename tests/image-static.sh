#!/usr/bin/env bash
# Static checks of the assembled image tar (IMAGE_TAR, the base root is BASE_TAR; the Dockerfile stage verify sets both, `make export`
# writes .cache/out-<arch>/). Needs no engine, so it also covers arm64 on an amd64 machine. Run: IMAGE_TAR=... BASE_TAR=... tests/image-static.sh [amd64|arm64]
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
arch=${1:-amd64}
tarball=${IMAGE_TAR:-}
[[ -n $tarball && -f $tarball ]] || { echo "missing IMAGE_TAR=${tarball:-<unset>} (the image file system tar; run: make export ARCH=$arch)" >&2; exit 1; }
base_tar=${BASE_TAR:-}
[[ -n $base_tar && -f $base_tar ]] || { echo "missing BASE_TAR=${base_tar:-<unset>} (the Debian base root tar; run: make export ARCH=$arch)" >&2; exit 1; }
case $arch in
    amd64) machine="x86-64" ;;
    arm64) machine="ARM aarch64" ;;
    *) echo "unsupported architecture '$arch'" >&2; exit 2 ;;
esac
fail=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
listing=$work/listing
tar -tvf "$tarball" >"$listing"
# ELF binaries have the right machine type
s6svscan=$(tar -tf "$tarball" | grep -E '^\./package/admin/s6-2[^/]*/command/s6-svscan$' | head -1)
for f in ./usr/bin/occulited ./usr/sbin/lighttpd ./opt/java-azul/bin/java "$s6svscan" ./usr/bin/rfd ./usr/bin/hs485d ./usr/bin/multimacd \
    ./usr/bin/crypttool ./usr/bin/eq3configcmd ./usr/bin/detect_radio_module ./usr/lib/openccu-lite/libbindlo.so; do
    if [[ -z $f ]]; then bad "s6-svscan not found in the tar"; continue; fi
    tar -xf "$tarball" -C "$work" "$f"
    info=$(file -L "$work/$f" || true)
    if [[ $info == *ELF* && $info == *"$machine"* ]]; then ok "$f is ELF $machine"; else bad "$f: $info"; fi
    rm -f "$work/$f"
done
tar -tf "$tarball" >"$work/members"
has_file() { # description, tar member
    if grep -qxF -- "$2" "$work/members"; then ok "$1"; else bad "$1"; fi
}
tar_has_text() { # description, tar member, text
    tar -xOf "$tarball" "$2" >"$work/text" 2>/dev/null || true
    if grep -qF -- "$3" "$work/text"; then ok "$1"; else bad "$1"; fi
}
# the derived inputs of the build that made the image (build-local.sh, derive-inputs.sh); INPUTS_FILE overrides
# shellcheck source=/dev/null
source "${INPUTS_FILE:-$here/../.cache/inputs.env}"
# rfbridge and rfmeasure: Go, static (no interpreter, no needed library), licence, source offer
for rb in ./usr/libexec/openccu-container/rfbridge ./usr/libexec/openccu-container/rfmeasure; do
    tar -xf "$tarball" -C "$work" "$rb"
    info=$(file -L "$work/$rb" || true)
    if [[ $info == *ELF* && $info == *"$machine"* && $info == *"statically linked"* ]]; then ok "$rb is a static ELF $machine"; else bad "$rb: $info"; fi
    rm -f "$work/$rb"
done
tar_has_text "rfbridge licence text is the GPL" ./usr/share/licenses/rfbridge/LICENSE "GNU GENERAL PUBLIC LICENSE"
tar_has_text "rfbridge GPL-2 text is shipped" ./usr/share/licenses/rfbridge/GPL-2 "GNU GENERAL PUBLIC LICENSE"
tar_has_text "rfbridge copyright names bmcond" ./usr/share/licenses/rfbridge/COPYRIGHT "bmcond"
tar_has_text "rfbridge copyright names piVCCU" ./usr/share/licenses/rfbridge/COPYRIGHT "piVCCU"
tar_has_text "rfbridge source offer names the directory rfbridge/" ./usr/share/licenses/rfbridge/SOURCE.txt "rfbridge/"
# occulited: built from source (static, pinned commit), licence, source offer and patches
oc=./usr/bin/occulited
tar -xf "$tarball" -C "$work" "$oc"
info=$(file -L "$work/$oc" || true)
if [[ $info == *ELF* && $info == *"$machine"* && $info == *"statically linked"* ]]; then ok "$oc is a static ELF $machine"; else bad "$oc: $info"; fi
if [[ $arch == "$(uname -m | sed 's/x86_64/amd64/; s/aarch64/arm64/')" ]]; then
    chmod +x "$work/$oc"
    ver=$("$work/$oc" --version 2>&1 || true)
    if [[ $ver == *"$OCCULITED_COMMIT"* ]]; then ok "$oc --version prints the pinned commit"; else bad "$oc --version does not print $OCCULITED_COMMIT"; fi
fi
rm -f "$work/$oc"
tar_has_text "occulited licence is the GPL" ./usr/share/licenses/occulited/LICENSE "GNU GENERAL PUBLIC LICENSE"
tar_has_text "occulited source offer names the pinned commit" ./usr/share/licenses/occulited/SOURCE.txt "$OCCULITED_COMMIT"
tar_has_text "occulited source offer is a written offer" ./usr/share/licenses/occulited/SOURCE.txt "For three years"
tar_has_text "occulited patches are GPL-3.0-only" ./usr/share/licenses/occulited/SOURCE.txt "licensed GPL-3.0-only"
# the patches of the parent folder and of the series of this openccu-lite version, plus the two files that ship with them
for p in $("$here/../build/lib/select-patches.sh" "$here/../patches/occulited" "$OPENCCU_LITE_VERSION") "$here/../patches/occulited/README.md" "$here/../patches/occulited/test-packages"; do
    has_file "occulited patch file $(basename "$p") shipped" "./usr/share/doc/occulited/patches/$(basename "$p")"
done
# Homematic Manager: the official package's node runtime and app for the arch, licences, source offer
hn=./opt/hmm/bin/node
tar -xf "$tarball" -C "$work" "$hn"
info=$(file -L "$work/$hn" || true)
if [[ $info == *ELF* && $info == *"$machine"* ]]; then ok "$hn is ELF $machine"; else bad "$hn: $info"; fi
rm -f "$work/$hn"
has_file "Homematic Manager backend (app/dist/cli.js) is in the image" ./opt/hmm/app/dist/cli.js
has_file "Homematic Manager UI is in the image" ./opt/hmm/app/ui/index.html
if grep -qE '^\./opt/hmm/(rc\.d|www|etc)/' "$work/members"; then bad "the add-on manager's files (rc.d, www, etc) are in the image"; else ok "the add-on manager's files are not in the image"; fi
tar_has_text "Homematic Manager licence is the AGPL" ./usr/share/licenses/hmm/LICENSE "GNU AFFERO GENERAL PUBLIC LICENSE"
tar_has_text "Homematic Manager device data notice names the HMSL" ./usr/share/licenses/hmm/NOTICE-device-data.md "Homematic Software License 2.0"
tar_has_text "Homematic Manager source offer names the version" ./usr/share/licenses/hmm/SOURCE.txt "Homematic Manager $HMM_VERSION"
tar_has_text "Homematic Manager source offer names the package checksum" ./usr/share/licenses/hmm/SOURCE.txt "$([[ $arch == amd64 ]] && echo "$HMM_SHA256_X86_64" || echo "$HMM_SHA256_AARCH64")"
has_file "Homematic Manager add-on manifest (for the add-on list) is in the image" ./opt/hmm/addon/openccu-lite.json
has_file "Homematic Manager add-on icon is in the image" ./opt/hmm/addon/icon.png
has_file "Homematic Manager's rc.d entry (info only) is in the image" ./usr/libexec/openccu-container/hmm-rcd
tar_has_text "the Manager's add-on entry (rc.d link, manifest, icon) is written at start" ./usr/libexec/openccu-container/prepare.sh 'addon-policy/hmm.manifest.json'
tar_has_text "lighttpd rule for /addons/hmm/ is written at start" ./usr/libexec/openccu-container/prepare.sh '"port" => 8090'
# no setuid or setgid member
modes=$(awk '{print substr($1, 1, 10)}' "$listing")
if grep -qE '^.{3}[sS]|^.{6}[sS]' <<<"$modes"; then
    bad "a member has a setuid or setgid bit"
else
    ok "no setuid or setgid member"
fi
has() { if grep -qE "$2" "$listing"; then ok "$1"; else bad "$1"; fi; }
has "usr/local is a symlink to /data" '^l.* \./usr/local -> /data$'
has "var is a 1777 directory" '^drwxrwxrwt .* \./var/$'
# var holds only the dpkg database files (the entrypoint clears the rest at every start)
extra=$(grep -E '^\./var/.' "$work/members" | grep -vE '^\./var/lib/(dpkg/?)?$|^\./var/lib/dpkg/(status|status\.d/?|info/?|status\.d/.*|info/[^/]*\.(list|md5sums))$' || true)
if [[ -n $extra ]]; then
    bad "var holds more than the dpkg database files: $(head -3 <<<"$extra" | tr '\n' ' ')"
else
    ok "var holds only the dpkg database files"
fi
has "var/lib is 1777" '^drwxrwxrwt .* \./var/lib/$'
has "data is 1777" '^drwxrwxrwt .* \./data/$'
has "run is 1777" '^drwxrwxrwt .* \./run/$'
has "init exists" '^-r?wxr-xr-x .* \./init$'
has "entrypoint exists" '^-rwxr-xr-x .* \./usr/libexec/openccu-container/entrypoint\.sh$'
has "lighttpd config exists" '\./etc/lighttpd-container/main\.conf$'
for s in init-restore init-prepare occulited lighttpd hmipserver radio-bridge multimacd rfd hmm; do
    has "s6 service $s" "\./etc/s6-overlay/s6-rc\.d/$s/type\$"
    case $s in
        init-*) has "s6 service $s in the bundle" "\./etc/s6-overlay/user-bundles.d/user/contents.d/$s\$" ;;
    esac
done
for s in occulited lighttpd hmipserver radio-bridge multimacd rfd hmm; do
    has "s6 logger $s-log" "\./etc/s6-overlay/s6-rc\.d/$s-log/type\$"
    has "s6 logger $s-log consumes $s" "\./etc/s6-overlay/s6-rc\.d/$s-log/consumer-for\$"
    has "s6 logger $s-log names the pipeline" "\./etc/s6-overlay/s6-rc\.d/$s-log/pipeline-name\$"
    has "s6 service $s feeds its logger" "\./etc/s6-overlay/s6-rc\.d/$s/producer-for\$"
    has "s6 pipeline $s-pipeline in the bundle" "\./etc/s6-overlay/user-bundles.d/user/contents.d/$s-pipeline\$"
done
has "log is 1777" '^drwxrwxrwt .* \./log/$'
# HTTP only: no TLS module, certificate or HTTPS port in the container's own files
for f in ./etc/lighttpd-container/modules.conf ./etc/lighttpd-container/main.conf \
    ./usr/libexec/openccu-container/prepare.sh ./usr/libexec/openccu-container/lib.sh; do
    tar -xOf "$tarball" "$f" >"$work/text" 2>/dev/null || true
    if grep -qE 'mod_open''ssl|ssl''settings|server\.''pem|https_(socket|port)|84''43|ssl\.engine = "enable"' "$work/text"; then bad "$f mentions TLS"; else ok "$f has no TLS"; fi
done
# --- Debian userland, eQ-3 build, lighttpd rebuild (design section 9)
has_text_in() { # description, tar member, ERE (the member's content must match)
    tar -xOf "$tarball" "$2" >"$work/text" 2>/dev/null || true
    if grep -qE -- "$3" "$work/text"; then ok "$1"; else bad "$1"; fi
}
tar_member() { tar -xOf "$tarball" "$1" 2>/dev/null; }
for s in occulited lighttpd hmipserver radio-bridge multimacd rfd hmm; do
    has_text_in "$s/run joins stderr to stdout" "./etc/s6-overlay/s6-rc.d/$s/run" '^exec 2>&1$'
done
# the Debian root: package database, no pruned content
has_file "dpkg status is in the image" ./var/lib/dpkg/status
has_file "Debian package list is in the image" ./usr/share/licenses/debian/PACKAGES.txt
extra=$(grep -E '^\./usr/share/man/.' "$work/members" | grep -v '/$' || true)
if [[ -n $extra ]]; then bad "usr/share/man has files"; else ok "no man pages"; fi
if grep -qE '^\./usr/share/doc/[^/]+/changelog' "$work/members"; then bad "a changelog is under usr/share/doc"; else ok "no changelog under usr/share/doc"; fi
if grep -qE '(^|/)tclsh[0-9.]*$|^\./usr/lib/tcl8' "$work/members"; then bad "tclsh or the Tcl library is in the image"; else ok "no tclsh"; fi
if grep -qE '^\./(Image|lib32|usr/lib32|zImage)(/|$)' "$work/members"; then bad "an appliance leftover (/Image, lib32) is in the image"; else ok "no /Image, no lib32"; fi
if grep -qE '^\./www/.*(occu-logo|rssi-icon)' "$work/members"; then bad "occu-logo or rssi-icon under www/"; else ok "no occu-logo or rssi-icon under www/"; fi
# lighttpd: the rebuilt Debian package with the POST patch
tar_member ./var/lib/dpkg/status | awk -v RS= '$0 ~ /(^|\n)Package: lighttpd\n/ { print }' >"$work/lighttpd.status"
# the Debian version is whatever trixie had at build time (not pinned): +occ1 marks the rebuilt package
lighttpd_version=$(sed -n 's/^Version: //p' "$work/lighttpd.status")
if [[ $lighttpd_version == *+occ1 ]]; then ok "lighttpd is the rebuilt package ($lighttpd_version)"; else bad "lighttpd version in dpkg status is '$lighttpd_version', not <Debian version>+occ1"; fi
tar_member ./usr/sbin/lighttpd >"$work/lighttpd.bin" || true
if grep -qa 'content-length missing' "$work/lighttpd.bin"; then bad "lighttpd still has the 411 string (patch not applied)"; else ok "lighttpd carries the POST patch (no 411 string)"; fi
tar_has_text "lighttpd licence file (Debian copyright)" ./usr/share/doc/lighttpd/copyright "BSD"
tar_has_text "lighttpd source offer names the Debian version" ./usr/share/licenses/lighttpd/SOURCE.txt "${lighttpd_version%+occ1}"
tar_has_text "lighttpd source offer names the patch commit" ./usr/share/licenses/lighttpd/SOURCE.txt "$LITE_COMMIT"
# the image tag (build arg IMAGE_TAG, default of build-local.sh and export-rootfs.sh: local) and the resolved versions
want_tag=${IMAGE_VERSION_TAG:-local}
tar_member ./usr/share/openccu-container/image-tag >"$work/image-tag" || true
if [[ $(cat "$work/image-tag") == "$want_tag" ]]; then ok "image tag file holds '$want_tag'"; else bad "image tag file is '$(cat "$work/image-tag")', want '$want_tag'"; fi
tar_has_text "inputs.txt names the image tag" ./usr/share/openccu-container/inputs.txt "image-tag $want_tag"
tar_has_text "inputs.txt names the openccu-lite commit" ./usr/share/openccu-container/inputs.txt "openccu-lite $OPENCCU_LITE_VERSION $LITE_COMMIT"
tar_has_text "inputs.txt names the OpenCCU-Base commit" ./usr/share/openccu-container/inputs.txt "OpenCCU-Base $EQ3_BASE_VERSION $EQ3_BASE_COMMIT"
tar_has_text "inputs.txt names the lighttpd version" ./usr/share/openccu-container/inputs.txt "lighttpd $lighttpd_version"
tar_has_text "the banner script is in the image" ./usr/libexec/openccu-container/banner.sh "openccu-lite-container"
# eQ-3 patches: shipped, named in the source offer, and present in the multimacd binary
for p in 0001-multimacd-loop-master-over-a-unix-socket.patch 0002-multimacd-real-time-priorities-within-RLIMIT_RTPRIO.patch; do
    has_file "eq3 patch $p is shipped" "./usr/share/doc/eq3/patches/$p"
done
if tar_member ./usr/share/licenses/eq3/SOURCE.txt | grep -q 'none at present'; then bad "eq3 SOURCE.txt still says there are no patches"; else ok "eq3 SOURCE.txt names the patches"; fi
tar_member ./usr/bin/multimacd >"$work/multimacd.bin" || true
if grep -qa 'could not connect to master socket' "$work/multimacd.bin"; then ok "multimacd carries patch 0001 (master socket)"; else bad "multimacd lacks patch 0001 (master socket)"; fi
if grep -qa 'real-time priority limited to RLIMIT_RTPRIO' "$work/multimacd.bin"; then ok "multimacd carries patch 0002 (RLIMIT_RTPRIO)"; else bad "multimacd lacks patch 0002 (RLIMIT_RTPRIO)"; fi
tar_has_text "detect_radio_module licence is Apache-2.0" ./usr/share/licenses/detect_radio_module/LICENSE "Apache License"
tar_has_text "detect_radio_module source offer names the pinned commit" ./usr/share/licenses/detect_radio_module/SOURCE.txt "$PIVCCU_COMMIT"
# eQ-3 programs built from source: licences and source offer
tar_has_text "eq3 source offer names the pinned commit" ./usr/share/licenses/eq3/SOURCE.txt "$EQ3_BASE_COMMIT"
tar_has_text "eq3 HMSL 2.0 text" ./usr/share/licenses/eq3/HMSL2.txt "Homematic"
tar_has_text "eq3 LGPL-2.1 text" ./usr/share/licenses/eq3/lgpl-2.1.txt "GNU LESSER GENERAL PUBLIC LICENSE"
if grep -qE '^\./opt/java-azul/legal/.' "$work/members"; then ok "Zulu legal/ is in the image"; else bad "Zulu legal/ is missing"; fi
for f in ./opt/HMServer/HMIPServer.jar ./opt/HMServer/HMServer.jar ./opt/HmIP/hmip-copro-update.jar ./etc/config_templates/crRFD.conf; do
    has_file "$f is in the image" "$f"
done
# HB (homebrew) device files are included
if grep -qE '^\./firmware/rftypes/hb-[^/]*\.xml$' "$work/members"; then ok "an hb-*.xml is in firmware/rftypes"; else bad "no hb-*.xml in firmware/rftypes"; fi
has_text_in "DEVDB.tcl has an HB entry" ./www/config/devdescr/DEVDB.tcl '[Hh][Bb]-'
for sz in 50 250; do
    if grep -qE "^\./www/config/img/devices/$sz/hb[-_][^/]*$" "$work/members"; then ok "an HB picture is in config/img/devices/$sz"; else bad "no HB picture in config/img/devices/$sz"; fi
done
# crRFD.conf: the unreachable-client removal is not switched on
tar -xOf "$tarball" ./etc/config_templates/crRFD.conf >"$work/text" 2>/dev/null || true
if [[ -s $work/text ]] && ! grep -qE '^[[:space:]]*Legacy\.RemoveUnreachableClients' "$work/text"; then ok "crRFD.conf sets no Legacy.RemoveUnreachableClients"; else bad "crRFD.conf sets Legacy.RemoveUnreachableClients (or is missing)"; fi
# the scripts that need bash
for f in ./usr/bin/restoreBackup.sh ./usr/bin/cronBackup.sh ./usr/bin/createBackup.sh; do
    if [[ $(tar_member "$f" | head -1) == '#!/bin/bash' ]]; then ok "$f starts with #!/bin/bash"; else bad "$f does not start with #!/bin/bash"; fi
done
# /VERSION, the links and the service users
want_version=$(printf 'VERSION=%s\nPRODUCT=ova\nPLATFORM=ova\nVARIANT=lite\nLITE=%s\n' "$EQ3_BASE_VERSION" "$OPENCCU_LITE_VERSION")
if [[ $(tar_member ./VERSION)$'\n' == "$want_version"$'\n' ]]; then ok "/VERSION content"; else bad "/VERSION content: $(tar_member ./VERSION | tr '\n' ' ')"; fi
for l in "etc/config -> ../usr/local/etc/config" "etc/shadow -> config/shadow" "etc/localtime -> config/localtime" \
    "etc/timezone -> config/timezone" "www/addons -> /etc/config/addons/www" "etc/ssl/certs -> /var/etc/ssl/certs"; do
    has "link /${l%% *}" "^l.* \\./${l%% *} -> ${l##* -> }\$"
done
pw=$(tar_member ./etc/passwd); gr=$(tar_member ./etc/group)
for u in root occulite rfd hmipserver multimacd hs485d hmlangw; do
    if grep -q "^$u:" <<<"$pw"; then ok "passwd has $u"; else bad "passwd lacks $u"; fi
done
for g in occulite certs usbstorage rfd hmipserver multimacd hs485d hmlangw; do
    if grep -q "^$g:" <<<"$gr"; then ok "group has $g"; else bad "group lacks $g"; fi
done
# the lite appliance's files must not reach the image. A path that Debian's own root has is accepted
# when it is the same content (Debian's etc/profile, ld.so.conf, fstab). etc/ld.so.cache is rewritten by ldconfig when apt installs
# the userland (libc-bin trigger): it is accepted when it is a glibc cache (the appliance's would come from the lite glue).
if python3 - "$tarball" "$base_tar" <<'PY'
import fnmatch, hashlib, os, sys, tarfile
img, base = sys.argv[1:3]
pats = ["etc/ssh", "etc/ssh/*", "etc/init.d", "etc/init.d/*", "etc/ld.so.cache", "etc/ld.so.conf*", "etc/profile*", "etc/fstab",
        "etc/inittab", "etc/network", "etc/network/*", "root/.ssh", "root/.ssh/*", "usr/lib/systemd/system/occu-*",
        "lib/udev/rules.d/*usbmount*", "usr/lib/udev/rules.d/*usbmount*"]
def norm(n):
    n = n[2:] if n.startswith("./") else n
    return n.rstrip("/")
def digest(t, m):
    return hashlib.sha256(t.extractfile(m).read()).hexdigest() if m.isreg() else (m.type, m.linkname)
ref = {}
if os.path.exists(base):
    with tarfile.open(base) as t:
        for m in t:
            n = norm(m.name)
            if any(fnmatch.fnmatchcase(n, p) for p in pats):
                ref[n] = digest(t, m)
bad = []
with tarfile.open(img) as t:
    for m in t:
        n = norm(m.name)
        if any(fnmatch.fnmatchcase(n, p) for p in pats) and ref.get(n) != digest(t, m):
            if n == "etc/ld.so.cache" and m.isreg() and t.extractfile(m).read(20).startswith(b"glibc-ld.so.cache"):
                continue
            bad.append(n)
if bad:
    print("\n".join(bad), file=sys.stderr)
    sys.exit(1)
PY
then ok "no appliance files (etc/ssh, init.d, ld.so.cache, profile, fstab, inittab, network, root/.ssh, occu-* units, usbmount rules)"; else bad "appliance files are in the image (listed above)"; fi
# the prebuilt CA bundle (the /etc/ssl/certs that ca-certificates' postinst wrote, moved by the Dockerfile stage runtime-base)
ca=$work/ca
mkdir -p "$ca"
tar -xf "$tarball" -C "$ca" ./usr/share/ca-certificates ./usr/share/ca-certificates-prebuilt 2>/dev/null || true
pre=$ca/usr/share/ca-certificates-prebuilt
if [[ -f $pre/ca-certificates.crt ]]; then
    blocks=$(grep -c 'BEGIN CERTIFICATE' "$pre/ca-certificates.crt" || true)
    pems=$(find "$pre" -maxdepth 1 -name '*.pem' | wc -l)
    hashes=$(find "$pre" -maxdepth 1 -name '*.[0-9]' | wc -l)
    crts=$(find "$ca/usr/share/ca-certificates" -name '*.crt' | wc -l)
    if [[ $blocks -gt 0 && $blocks -eq $pems && $blocks -eq $hashes && $blocks -eq $crts ]]; then
        ok "CA bundle: $blocks certificates, as many .pem and hash links and source .crt files"
    else
        bad "CA bundle counts differ: bundle $blocks, .pem $pems, hash links $hashes, .crt $crts"
    fi
    if [[ $(find "$ca/usr/share/ca-certificates" -name '*.crt' | LC_ALL=C sort | xargs cat | sha256sum) == "$(sha256sum <"$pre/ca-certificates.crt")" ]]; then
        ok "CA bundle equals the concatenation of the source .crt files"
    else
        bad "CA bundle differs from the concatenation of the source .crt files"
    fi
else
    bad "usr/share/ca-certificates-prebuilt/ca-certificates.crt is missing"
fi
# ELF machine and alignment, jar libraries
if elf_out=$(python3 "$here/elf-align.py" "$tarball" "$arch" 2>&1); then ok "elf-align: $(tail -1 <<<"$elf_out")"; else bad "elf-align failed"; grep -E '^FAIL|^elf-align' <<<"$elf_out" | head -30; fi
exit $fail
