# syntax=docker/dockerfile:1
#
# openccu-lite container image, built with BuildKit only (RUN heredocs). One file, one build. The only version input is the openccu-lite
# version: build/scripts/derive-inputs.sh resolves every other input from its tag v<version> (commits, checksums, tool versions, see
# docs/building.md) and build/lib/build-args.sh hands the result in as --build-arg. Every download is verified by ADD --checksum,
# every git source is a commit that a RUN checks again. The Debian side is not pinned: debian:trixie-slim is the moving tag and apt
# reads the normal archive (trixie, trixie-updates, trixie-security), so a build has the current OS patch level. Build with
# build/scripts/build-local.sh (docs/building.md).
#
# The compile and fetch stages run on the build platform (FROM --platform=$BUILDPLATFORM, directly or through debian-build) and cross
# compile. Only runtime-base runs code of the target architecture: it is debian:trixie-slim with the Debian userland installed by apt
# (under QEMU when the host is of the other architecture). runtime copies the built parts onto it.
# See docs/adr/0007-buildkit-multistage.md, docs/adr/0008-derived-inputs-and-release.md and
# .kiro/specs/openccu-lite-container/designs/design-debian-userland.md.
#
# Stages: debian-build (base of the tool stages), base/base-tar (the trixie-slim root of the target), lite-src,
# lite-glue, eq3-split, eq3, lighttpd, www-gen, www (check against tests/www-manifest.txt), java, hmm, s6, rfbridge, occulited, drm,
# runtime-base (slim plus the userland), assemble, runtime (the image), rootfs-tar (the file system of runtime as a tar, for the
# static tests and comparison).
#
# Global ARGs: only those used in a FROM line. Every stage declares the ARGs it uses, so a change of one input rebuilds only the
# stages that read it.
ARG OCCULITED_GO_IMAGE
# =============================================================================
# debian-build: the base of all tool stages, the moving tag debian:trixie-slim on the build platform. Its apt sources are the normal
# archive (deb.debian.org: trixie, trixie-updates and, from debian-security, trixie-security), so apt installs the current packages.
# =============================================================================
FROM --platform=$BUILDPLATFORM docker.io/library/debian:trixie-slim AS debian-build
# =============================================================================
# The Debian root of the target (data only, nothing of it runs): the moving tag debian:trixie-slim of the architecture being built.
# base-tar is the same root as a tar.
# =============================================================================
FROM docker.io/library/debian:trixie-slim AS base
FROM debian-build AS base-tar

RUN --mount=from=base,target=/base <<'EOF'
set -eux
mkdir /out
tar -cf /out/debian-base.tar --numeric-owner --sort=name -C /base .
EOF

# =============================================================================
# lite-src: the pinned openccu-lite source (glue files, patches, the path list for OpenCCU-Base). Architecture independent.
# =============================================================================
FROM debian-build AS lite-src

RUN <<'EOF'
set -eux
apt-get update
DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends git
rm -rf /var/lib/apt/lists/*
EOF

ARG LITE_REPO
ARG LITE_COMMIT
ARG OPENCCU_LITE_VERSION
ARG EQ3_BASE_VERSION
ADD --keep-git-dir=true ${LITE_REPO}#${LITE_COMMIT} /src/lite
COPY build/lib/lib-pins.sh /work/lib-pins.sh
# The commit is the pin: the RUN checks it again. The archive holds the paths the build needs (no prefix); the pin agreement
# check runs on LITE-VERSION and openccu-base.mk inside it.

RUN <<'EOF'
#!/bin/bash
set -eux
cd /src/lite
[ "$(git rev-parse HEAD)" = "$LITE_COMMIT" ] || { echo "the fetched source is not the pinned commit $LITE_COMMIT, refusing to use it" >&2; exit 1; }
mkdir /out
git archive --format=tar HEAD -o /out/lite-src.tar -- \
    buildroot-external/overlay \
    buildroot-external/package/lite-bindlo \
    buildroot-external/package/openccu-base/openccu-base-paths.txt \
    buildroot-external/package/openccu-base/rootfs-patches \
    buildroot-external/package/openccu-base/openccu-base.mk \
    buildroot-external/board/lite/hmip-clients-guard.sh \
    buildroot-external/board/lite/patches/lighttpd \
    LITE-VERSION
tar -xOf /out/lite-src.tar LITE-VERSION > /tmp/LITE-VERSION
tar -xOf /out/lite-src.tar buildroot-external/package/openccu-base/openccu-base.mk > /tmp/openccu-base.mk
. /work/lib-pins.sh
check_pins /tmp/LITE-VERSION /tmp/openccu-base.mk
ls -l /out
EOF

# =============================================================================
# lite-glue: the glue tree (files of build/lib/lite-glue-paths.txt) with the shebang and sha256sum rewrites, bash -n, shellcheck and
# the checkbashisms scan. Architecture independent. Output: /out/lite-stage, /out/glue-bashisms.md.
# =============================================================================
FROM debian-build AS lite-glue

RUN <<'EOF'
set -eux
apt-get update
DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends python3 shellcheck
rm -rf /var/lib/apt/lists/*
EOF

ARG LITE_COMMIT
COPY build/lib/lite-glue.sh build/lib/lite-glue-paths.txt /work/build/lib/

RUN --mount=from=lite-src,source=/out,target=/in/lite-src <<'EOF'
set -eux
bash /work/build/lib/lite-glue.sh /in/lite-src/lite-src.tar /out
ls -l /out
EOF

# =============================================================================
# eq3-split: the pinned OpenCCU-Base tree, split with the path list of the pinned openccu-lite into the build input of eq3
# (/out/eq3-src.tar) and the non-ELF parts (/out/data/stage). /out/epoch is the commit time (SOURCE_DATE_EPOCH of the eq3 build).
# Architecture independent. The commit is the pin, the tag EQ3_BASE_VERSION is only a label.
# =============================================================================
FROM debian-build AS eq3-split

RUN <<'EOF'
set -eux
apt-get update
DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends git python3 patch
rm -rf /var/lib/apt/lists/*
EOF

ARG EQ3_BASE_REPO
ARG EQ3_BASE_COMMIT
ARG EQ3_BASE_VERSION
ARG OPENCCU_LITE_VERSION
ARG EQ3_JAR_SHA256_HMIPSERVER
ARG EQ3_JAR_SHA256_HMSERVER
ARG EQ3_JAR_SHA256_ESHBRIDGE
ARG EQ3_JAR_SHA256_HMIP_COPRO_UPDATE
ADD --keep-git-dir=true ${EQ3_BASE_REPO}#${EQ3_BASE_COMMIT} /src/eq3-base
COPY build/lib/lib.sh build/lib/lib-pins.sh build/lib/lib-eq3.sh build/lib/eq3_paths.py build/lib/check-devicetypes.sh build/lib/eq3-split.sh /work/build/lib/
COPY patches/eq3-config/ /work/patches/eq3-config/

RUN --mount=from=lite-src,source=/out,target=/in/lite-src <<'EOF'
set -eux
cd /src/eq3-base
[ "$(git rev-parse HEAD)" = "$EQ3_BASE_COMMIT" ] || { echo "the fetched source is not the pinned commit $EQ3_BASE_COMMIT, refusing to build from it" >&2; exit 1; }
mkdir /out
git log -1 --format=%ct > /out/epoch
git archive --format=tar HEAD -o /tmp/base.tar
bash /work/build/lib/eq3-split.sh /in/lite-src/lite-src.tar /tmp/base.tar /out
ls -l /out
EOF

# =============================================================================
# eq3: the eQ-3 daemons (rfd, hs485d, multimacd, crypttool, eq3configcmd), their seven libraries and openccu-lite's libbindlo.so.
# Sources: OpenCCU-Base (HMSL 2.0, libXmlRpc and libxmlparser LGPL-2.1) and bindlo.c (Apache-2.0). Cross compiled for TARGETARCH
# with the Debian cross gcc. The binaries link dynamically against glibc, libstdc++, libssl3 and libusb-1.0, which the userland provides.
# =============================================================================
FROM debian-build AS eq3
ARG TARGETARCH

RUN <<'EOF'
set -eux
case "$TARGETARCH" in
    amd64) triplet=x86_64-linux-gnu ;;
    arm64) triplet=aarch64-linux-gnu ;;
    *) echo "unsupported TARGETARCH '$TARGETARCH'" >&2; exit 1 ;;
esac
pkgs="cmake make patch pkg-config python3 file binutils libssl-dev:${TARGETARCH} libusb-1.0-0-dev:${TARGETARCH}"
if [ "$(dpkg --print-architecture)" = "$TARGETARCH" ]; then
    pkgs="$pkgs gcc g++ libc6-dev"; cross=""
else
    dpkg --add-architecture "$TARGETARCH"
    pkgs="$pkgs gcc-$triplet g++-$triplet binutils-$triplet libc6-dev-${TARGETARCH}-cross"; cross="$triplet-"
fi
printf 'TRIPLET=%s\nCROSS=%s\n' "$triplet" "$cross" > /toolchain.env
apt-get update
DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends $pkgs
rm -rf /var/lib/apt/lists/*
EOF

COPY --from=eq3-split /out/eq3-src.tar /out/epoch /src/
COPY patches/eq3/ /src/patches/

RUN --mount=from=lite-src,source=/out,target=/in/lite-src <<'EOF'
set -eux
tar -xOf /in/lite-src/lite-src.tar buildroot-external/package/lite-bindlo/src/bindlo.c > /src/bindlo.c
EOF

ARG EQ3_BASE_VERSION
ARG EQ3_BASE_COMMIT
# Configure and build the five programs. The path list of openccu-lite leaves CMakePresets.json out of the source, so the
# preset's settings are given on the command line (cross: the toolchain file of the source, CROSS_PREFIX). GCC takes
# __DATE__ and __TIME__ from SOURCE_DATE_EPOCH, so the version strings, and with them the binaries, are reproducible.
# The build fails on compiler warnings.
RUN <<'EOF'
set -eux
. /toolchain.env
SOURCE_DATE_EPOCH=$(cat /src/epoch); export SOURCE_DATE_EPOCH
mkdir /src/b; cd /src/b; tar -xf ../eq3-src.tar
for p in /src/patches/*.patch; do
    [ -e "$p" ] || continue
    patch -p1 --no-backup-if-mismatch -s < "$p" || { echo "ERROR: patch ${p##*/} (patches/eq3) does not apply to OpenCCU-Base $EQ3_BASE_VERSION (commit $EQ3_BASE_COMMIT). The patch needs to be reviewed against that source; the build stops." >&2; exit 1; }
done
export PKG_CONFIG_LIBDIR="/usr/lib/$TRIPLET/pkgconfig:/usr/share/pkgconfig"
toolchain=""
if [ -n "$CROSS" ]; then
    toolchain="-DCMAKE_TOOLCHAIN_FILE=/src/b/cmake/toolchains/$TRIPLET.cmake"
    [ -f "/src/b/cmake/toolchains/$TRIPLET.cmake" ] || { echo "no toolchain file for $TRIPLET in the source" >&2; exit 1; }
fi
flags="-ffile-prefix-map=/src/b=."
cmake -S /src/b -B /src/b/build -G 'Unix Makefiles' $toolchain \
    -DCMAKE_BUILD_TYPE=Release -DTARGET_PLATFORM="$TRIPLET" -DCROSS_PREFIX="$CROSS" \
    -DCMAKE_C_FLAGS="$flags" -DCMAKE_CXX_FLAGS="$flags" \
    -DCMAKE_EXE_LINKER_FLAGS=-Wl,--build-id=none -DCMAKE_SHARED_LINKER_FLAGS=-Wl,--build-id=none \
    -DDEPLOY_TO_REPO=OFF -DBUILD_DEFAULT_COMPONENTS=OFF -DBUILD_TCL_MODULES=OFF \
    -DBUILD_RFD=ON -DBUILD_HS485D=ON -DBUILD_MULTIMACD=ON -DBUILD_CRYPTTOOL=ON -DBUILD_EQ3CONFIGCMD=ON -DHAS_USB_SUPPORT=ON \
    >/tmp/configure.log 2>&1 || { cat /tmp/configure.log; exit 1; }
tail -30 /tmp/configure.log
cmake --build /src/b/build --target package -j"$(nproc)" >/tmp/build.log 2>&1 || { tail -80 /tmp/build.log; exit 1; }
tail -15 /tmp/build.log
if grep -q 'warning:' /tmp/build.log; then grep 'warning:' /tmp/build.log | head -20 >&2; echo "compiler warnings in the eq3 build" >&2; exit 1; fi
DESTDIR=/out cmake --install /src/b/build --component runtime --prefix /usr
mkdir -p /out/usr/lib/openccu-lite
"${CROSS}gcc" -O2 -Wall -Werror -fPIC -shared -ffile-prefix-map=/src=. -Wl,-z,max-page-size=65536 -Wl,--build-id=none \
    -o /out/usr/lib/openccu-lite/libbindlo.so /src/bindlo.c -ldl
chmod 0644 /out/usr/lib/openccu-lite/libbindlo.so
EOF

# Strip, then check the set of files, the NEEDED libraries and the LOAD segment alignment.
RUN <<'EOF'
set -eux
. /toolchain.env
cd /out/usr
[ "$(find . -type f | wc -l)" -eq 13 ] || { find . -type f | sort >&2; echo "expected 5 programs, 7 libraries and libbindlo.so" >&2; exit 1; }
for f in bin/rfd bin/hs485d bin/multimacd bin/crypttool bin/eq3configcmd \
         lib/libelvutils.so lib/libhsscomm.so lib/libUnifiedLanComm.so lib/libLanDeviceUtils.so lib/libeq3config.so \
         lib/libXmlRpc.so lib/libxmlparser.so lib/openccu-lite/libbindlo.so; do
    [ -f "$f" ] || { echo "missing $f" >&2; exit 1; }
    "${CROSS}strip" --strip-unneeded "$f"
    for n in $(readelf -d "$f" | sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p'); do
        case "$n" in
            libc.so.6|libstdc++.so.6|libgcc_s.so.1|libm.so.6|libssl.so.3|libcrypto.so.3|libusb-1.0.so.0|ld-linux-*) ;;
            libelvutils.so|libhsscomm.so|libUnifiedLanComm.so|libLanDeviceUtils.so|libeq3config.so|libXmlRpc.so|libxmlparser.so) ;;
            *) echo "$f: unexpected NEEDED $n" >&2; exit 1 ;;
        esac
    done
    aligns=$(readelf -lW "$f" | awk '$1 == "LOAD" { print $NF }' | sort -u | tr '\n' ' ')
    echo "$f LOAD alignment: $aligns"
    if [ "$TARGETARCH" = arm64 ] || [ "$f" = lib/openccu-lite/libbindlo.so ]; then
        for a in $aligns; do
            [ "$((a))" -ge 65536 ] || { echo "$f: LOAD alignment $a is below 0x10000" >&2; exit 1; }
        done
    fi
done
EOF

ARG EQ3_BASE_REPO
ARG EQ3_BASE_VERSION
ARG EQ3_BASE_COMMIT
ARG LITE_REPO
ARG LITE_COMMIT
# Licences and the source offer. HMSL 2.0 covers the OpenCCU-Base sources except libXmlRpc and libxmlparser (LGPL-2.1); bindlo.c is Apache-2.0.
RUN <<'EOF'
set -eux
SOURCE_DATE_EPOCH=$(cat /src/epoch)
d=/out/usr/share/licenses/eq3; mkdir -p "$d"
tar -xf /src/eq3-src.tar -C "$d" --strip-components=1 licenses
install -m 0644 /usr/share/common-licenses/Apache-2.0 "$d/Apache-2.0"
printf '%s\n' \
    'rfd, hs485d, multimacd, crypttool, eq3configcmd and their libraries are built from OpenCCU-Base under the HomeMatic' \
    'Software License 2.0 (HMSL2.txt); libXmlRpc and libxmlparser are LGPL-2.1 (lgpl-2.1.txt). Index: licenses.md.' \
    'libbindlo.so is built from bindlo.c of openccu-lite, Apache-2.0 (Apache-2.0).' \
    '' \
    "Upstream:   ${EQ3_BASE_REPO}" \
    "Tag:        ${EQ3_BASE_VERSION}" \
    "Commit:     ${EQ3_BASE_COMMIT}" \
    "bindlo.c:   ${LITE_REPO}, commit ${LITE_COMMIT}," \
    '            buildroot-external/package/lite-bindlo/src/bindlo.c' \
    'Patches:    /usr/share/doc/eq3/patches (applied in file name order with patch -p1)' \
    '            0001 multimacd: loop master over a Unix socket (no kernel module eq3_char_loop in a container)' \
    '            0002 multimacd: real-time priorities within RLIMIT_RTPRIO (runs without CAP_SYS_NICE and rtprio 99)' \
    'Rebuild:    build/scripts/build-local.sh in the openccu-lite-container sources (Dockerfile stages eq3-split and eq3,' \
    '            build/lib/eq3_paths.py). The build sees the files that openccu-lite takes from OpenCCU-Base' \
    '            (openccu-base-paths.txt of the commit above) and the homebrew device types as well.' \
    'Source:     the tag above plus the patches are the complete corresponding source; the repository of this image' \
    '            carries the build files. LGPL-2.1: the libraries are shared objects and can be replaced.' \
    > "$d/SOURCE.txt"
d=/out/usr/share/doc/eq3/patches; mkdir -p "$d"
for p in /src/patches/*.patch; do [ -e "$p" ] || continue; install -m 0644 "$p" "$d/"; done
find /out -exec touch -h -d "@${SOURCE_DATE_EPOCH}" {} +
EOF

# =============================================================================
# lighttpd: the Debian source package lighttpd of trixie as it is today (apt-get source, no version pinned) plus openccu-lite's one
# patch (a POST without Content-Length and without Transfer-Encoding is taken as an empty body instead of answered with 411), see
# patches/lighttpd/README.md and .kiro/specs/openccu-lite-container/designs/design-debian-userland.md ("lighttpd"). The patch is
# board/lite/patches/lighttpd/0001-post-without-content-length.patch of the openccu-lite tag; when it no longer applies to Debian's
# current source, the build stops. The result is the three binary packages lighttpd, lighttpd-modules-lua and lighttpd-mod-openssl in
# version <Debian version>+occ1 (/out/VERSION), plus the source package and /out/SOURCE.txt; the stage runtime-base installs them
# instead of Debian's. Cross compiled for TARGETARCH with dpkg-buildpackage -a.
# =============================================================================
FROM debian-build AS lighttpd
ARG TARGETARCH
RUN <<'EOF'
set -eux
sed -i 's/^Types: deb$/Types: deb deb-src/' /etc/apt/sources.list.d/debian.sources
case "$TARGETARCH" in
    amd64|arm64) ;;
    *) echo "unsupported TARGETARCH '$TARGETARCH'" >&2; exit 1 ;;
esac
pkgs="build-essential dpkg-dev fakeroot patch"
if [ "$(dpkg --print-architecture)" != "$TARGETARCH" ]; then
    dpkg --add-architecture "$TARGETARCH"
    pkgs="$pkgs crossbuild-essential-${TARGETARCH}"
fi
apt-get update
DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends $pkgs
rm -rf /var/lib/apt/lists/*
EOF
WORKDIR /src
# The source package, the version that trixie has now (apt verifies the Sources index signature and the file hashes).
RUN <<'EOF'
set -eux
apt-get update
apt-get source --download-only lighttpd
ls -l /src
dpkg-source -x lighttpd_*.dsc lighttpd-src
(cd lighttpd-src && dpkg-parsechangelog -S Version) > /src/debian-version
echo "Debian source package lighttpd $(cat /src/debian-version)"
rm -rf /var/lib/apt/lists/*
EOF
ARG LITE_REPO
ARG LITE_COMMIT
# Add the patch to the quilt series (checked with --dry-run first: a reject fails the build with a message), add a changelog entry that
# keeps the date of the Debian entry (so SOURCE_DATE_EPOCH, and with it the packages, do not depend on the build time), and install the
# build dependencies.
RUN --mount=from=lite-src,source=/out,target=/in/lite-src <<'EOF'
set -eux
deb=$(cat /src/debian-version)
tar -xOf /in/lite-src/lite-src.tar buildroot-external/board/lite/patches/lighttpd/0001-post-without-content-length.patch > /src/0001-post-without-content-length.patch
cd /src/lighttpd-src
cp /src/0001-post-without-content-length.patch debian/patches/0001-post-without-content-length.patch
if ! patch -p1 --dry-run -s < debian/patches/0001-post-without-content-length.patch; then
    echo "ERROR: openccu-lite's lighttpd patch 0001-post-without-content-length.patch (commit $LITE_COMMIT) does not apply to Debian's lighttpd $deb (trixie). The patch needs to be reviewed against the new source (patches/lighttpd/README.md); the build stops." >&2
    exit 1
fi
printf '%s\n' 0001-post-without-content-length.patch >> debian/patches/series
date_rfc=$(dpkg-parsechangelog -S Date)
dist=$(dpkg-parsechangelog -S Distribution)
{ printf 'lighttpd (%s+occ1) %s; urgency=medium\n\n' "$deb" "$dist"
  printf '  * openccu-lite-container: add the openccu-lite patch 0001-post-without-content-length.patch\n'
  printf '    (a POST without Content-Length and Transfer-Encoding has an empty body, no 411).\n\n'
  printf ' -- openccu-lite-container <noreply@invalid>  %s\n\n' "$date_rfc"
  cat debian/changelog; } > /tmp/changelog
mv /tmp/changelog debian/changelog
apt-get update
DEBIAN_FRONTEND=noninteractive apt-get build-dep -y --no-install-recommends -a "$TARGETARCH" "./"
rm -rf /var/lib/apt/lists/*
EOF
# Build the binary packages for the target architecture only (-B), without the tests (they cannot run for a foreign architecture).
# The build fails when the three packages are not there.
RUN <<'EOF'
set -eux
deb=$(cat /src/debian-version)
cd /src/lighttpd-src
SOURCE_DATE_EPOCH=$(date -d "$(dpkg-parsechangelog -S Date)" +%s); export SOURCE_DATE_EPOCH
DEB_BUILD_OPTIONS=nocheck dpkg-buildpackage -a"$TARGETARCH" -B -uc -us -d >/tmp/build.log 2>&1 || { tail -100 /tmp/build.log; exit 1; }
tail -20 /tmp/build.log
cd /src
mkdir /out
for p in lighttpd lighttpd-modules-lua lighttpd-mod-openssl; do
    f="${p}_${deb}+occ1_${TARGETARCH}.deb"
    [ -f "$f" ] || { ls -l /src >&2; echo "missing $f" >&2; exit 1; }
    mv "$f" /out/
done
printf '%s\n' "${deb}+occ1" > /out/VERSION
mkdir /out/source
cp /src/0001-post-without-content-length.patch /out/source/
cp /src/lighttpd_*.dsc /src/lighttpd_*.orig.tar.* /src/lighttpd_*.debian.tar.* /out/source/
printf '%s\n' \
    'lighttpd is free software under the BSD-3-Clause licence (/usr/share/doc/lighttpd/copyright).' \
    "This image ships lighttpd ${deb}+occ1: the Debian source package lighttpd ${deb} (Debian 13 trixie)" \
    "rebuilt with one patch, openccu-lite's 0001-post-without-content-length.patch (Apache-2.0), taken from" \
    "the openccu-lite commit ${LITE_COMMIT} (buildroot-external/board/lite/patches/lighttpd)." \
    "Source:    apt-get source lighttpd=${deb} (https://deb.debian.org/debian/ or https://snapshot.debian.org/)" \
    "Patch:     ${LITE_REPO}, commit above, path above" \
    'Rebuild:   build/scripts/build-local.sh in the openccu-lite-container sources (Dockerfile stage lighttpd,' \
    '           patches/lighttpd/README.md)' > /out/SOURCE.txt
ls -l /out /out/source
EOF
# =============================================================================
# www-gen: the web files of the image (/www): the device pictures, DEVDB.tcl, the string table and the translations, generated from
# the filtered OpenCCU-Base tree (eq3-split) by openccu-lite's own rootfs-patches/stage_lite_www.sh (design section 2, "Web files").
# The output is the same for every architecture, so it is built once. tcl and python3 are in this build stage only (create_devdb_tcl.tcl
# and utf82ansi.py need them), nothing of it reaches the image. Two runs of the script: /out/stage is the real tree (with the homebrew
# devices), /out/ref is the same tree from a source without the HB descriptions and pictures, which must equal the 3.0.2 release
# (tests/www-manifest.txt, compared by build/lib/check-www.sh).
# =============================================================================
FROM debian-build AS www-gen

RUN <<'EOF'
set -eux
apt-get update
DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends tcl python3
rm -rf /var/lib/apt/lists/*
EOF

COPY --from=eq3-split /out/eq3-src.tar /work/
WORKDIR /work
RUN --mount=from=lite-src,source=/out,target=/in/lite-src <<'EOF'
set -eux
tar -xOf /in/lite-src/lite-src.tar buildroot-external/package/openccu-base/rootfs-patches/stage_lite_www.sh > /work/stage_lite_www.sh
EOF

# The 3.0.2 release prints the coordinates of DEVDB.tcl with 12 significant digits (0.808), Tcl 8.6 of this build prints the shortest
# string that round-trips (0.8079999999999999 for 0.792 + 0.016). The wrapper runs tclsh with tcl_precision 12, so the generator,
# which stays as upstream has it, gives the release's file byte for byte (tests/www-manifest.txt). stage_lite_www.sh takes the tclsh path as an argument.
RUN <<'EOF'
set -eux
printf '%s\n' '#!/bin/sh' 'set -eu' 'f=$(mktemp)' 'trap "rm -f $f" EXIT' \
    "printf 'set tcl_precision 12\\nsource %s\\n' \"\$1\" > \"\$f\"" 'shift' 'tclsh "$f" "$@"' > /usr/local/bin/tclsh-p12
chmod 0755 /usr/local/bin/tclsh-p12; cat /usr/local/bin/tclsh-p12
EOF

RUN <<'EOF'
set -eux
mkdir /src /gen /ref
tar -xf eq3-src.tar -C /src
command -v tclsh
bash stage_lite_www.sh /src /gen /usr/local/bin/tclsh-p12 "$(command -v python3)"
cp -a /src /src-ref
find /src-ref/src/webui \( -path '*/config/devdescr/*' -o -path '*/config/img/devices/*' \) -type f \
    | while read -r f; do b=$(basename "$f"); case "$(printf '%s' "$b" | tr 'A-Z' 'a-z')" in hb-*|hb_*|hbw-*|hbw_*) rm -- "$f" ;; esac; done
bash stage_lite_www.sh /src-ref /ref /usr/local/bin/tclsh-p12 "$(command -v python3)"
mkdir -p /out/stage /out/ref; mv /gen/www /out/stage/www; mv /ref/www /out/ref/www
EOF

# =============================================================================
# www: the check of the generated tree against tests/www-manifest.txt (build/lib/check-www.sh): the reference tree equals the 3.0.2
# release, the real tree differs only by the homebrew files and DEVDB.tcl. A separate stage, so that build/scripts/www-manifest.sh can
# still export www-gen when the manifest is refreshed. assemble takes /out/stage from here, so every build runs the check.
# =============================================================================
FROM www-gen AS www
COPY build/lib/check-www.sh /work/build/lib/check-www.sh
COPY tests/www-manifest.txt /work/www-manifest.txt
RUN --mount=from=lite-glue,source=/out/lite-stage,target=/in/lite-stage <<'EOF'
set -eux
bash /work/build/lib/check-www.sh /out /work/www-manifest.txt /in/lite-stage/www/index.html
EOF
# www-ref: the reference tree and the glue's www/index.html only, for build/scripts/www-manifest.sh (not part of the image).
FROM scratch AS www-ref
COPY --from=www-gen /out/ref/ /ref/
COPY --from=lite-glue /out/lite-stage/www/index.html /lite/www/index.html
# =============================================================================
# java: the Azul Zulu JRE (same build as the 3.0.2 release), ADD --checksum per architecture, unpacked to /out/opt/java-azul with the
# link opt/java -> java-azul (the tarball's legal/ directory is kept).
# =============================================================================
FROM scratch AS java-amd64
ARG JAVA_BASE_URL
ARG JAVA_ZULU_BUILD
ARG JAVA_VERSION
ARG JAVA_SHA256_X86_64
ADD --checksum=sha256:${JAVA_SHA256_X86_64} ${JAVA_BASE_URL}/zulu${JAVA_ZULU_BUILD}-ca-jre${JAVA_VERSION}-linux_x64.tar.gz /java.tar.gz

FROM scratch AS java-arm64
ARG JAVA_BASE_URL
ARG JAVA_ZULU_BUILD
ARG JAVA_VERSION
ARG JAVA_SHA256_AARCH64
ADD --checksum=sha256:${JAVA_SHA256_AARCH64} ${JAVA_BASE_URL}/zulu${JAVA_ZULU_BUILD}-ca-jre${JAVA_VERSION}-linux_aarch64.tar.gz /java.tar.gz

FROM java-${TARGETARCH} AS java-pkg

FROM debian-build AS java
ARG TARGETARCH
ARG JAVA_ZULU_BUILD
ARG JAVA_VERSION

RUN --mount=from=java-pkg,target=/in/java <<'EOF'
set -eux
case "$TARGETARCH" in
    amd64) azul=x64 ;;
    arm64) azul=aarch64 ;;
    *) echo "unsupported TARGETARCH '$TARGETARCH'" >&2; exit 1 ;;
esac
top=zulu$JAVA_ZULU_BUILD-ca-jre$JAVA_VERSION-linux_$azul
work=$(mktemp -d)
tar -xzf /in/java/java.tar.gz --no-same-owner --no-same-permissions -C "$work"
[ -x "$work/$top/bin/java" ] && [ -d "$work/$top/legal" ] || { echo "unexpected package layout: $top/bin/java or legal/ is missing" >&2; exit 1; }
mkdir -p /out/opt
mv "$work/$top" /out/opt/java-azul
ln -s java-azul /out/opt/java
chmod -R u+rwX,go+rX /out/opt/java-azul
rm -rf "$work"
EOF

# =============================================================================
# hmm: the Homematic Manager add-on package (AGPL-3.0-or-later code, device data under the HMSL 2.0), ADD --checksum per architecture
# (hmm-ccu-<x86_64|aarch64>-<version>.tar.gz of the release v$HMM_VERSION on GitHub), see docs/adr/0005-homematic-manager.md. The
# parts the image needs are staged in /out/opt/hmm and /out/usr/share/licenses/hmm. The package's add-on manager files (rc.d, www
# CGIs, update_script, monit, lighttpd template) are not used in the container and not staged, except what the container needs to
# report the Manager as an installed add-on the way the appliance's installer leaves it: the package's manifest (openccu-lite.json)
# and its icon, in /opt/hmm/addon/ (prepare.sh stores them, see docs/adr/0005-homematic-manager.md).
# =============================================================================
FROM scratch AS hmm-amd64
ARG HMM_BASE_URL
ARG HMM_VERSION
ARG HMM_SHA256_X86_64
ADD --checksum=sha256:${HMM_SHA256_X86_64} ${HMM_BASE_URL}/v${HMM_VERSION}/hmm-ccu-x86_64-${HMM_VERSION}.tar.gz /hmm.tar.gz

FROM scratch AS hmm-arm64
ARG HMM_BASE_URL
ARG HMM_VERSION
ARG HMM_SHA256_AARCH64
ADD --checksum=sha256:${HMM_SHA256_AARCH64} ${HMM_BASE_URL}/v${HMM_VERSION}/hmm-ccu-aarch64-${HMM_VERSION}.tar.gz /hmm.tar.gz

FROM hmm-${TARGETARCH} AS hmm-pkg

FROM debian-build AS hmm
ARG TARGETARCH
ARG HMM_VERSION
ARG HMM_SHA256_X86_64
ARG HMM_SHA256_AARCH64

RUN --mount=from=hmm-pkg,target=/in/hmm <<'EOF'
set -eux
case "$TARGETARCH" in
    amd64) hmmarch=x86_64; want=$HMM_SHA256_X86_64 ;;
    arm64) hmmarch=aarch64; want=$HMM_SHA256_AARCH64 ;;
    *) echo "unsupported TARGETARCH '$TARGETARCH'" >&2; exit 1 ;;
esac
work=$(mktemp -d)
tar -xzf /in/hmm/hmm.tar.gz --no-same-owner --no-same-permissions -C "$work"
pkg=$work/hmm
for f in bin/node app/dist/cli.js app/ui/index.html app/package.json app/LICENSE versions www/icon.png; do
    [ -e "$pkg/$f" ] || { echo "unexpected package layout: hmm/$f is missing" >&2; exit 1; }
done
[ -e "$work/openccu-lite.json" ] || { echo "unexpected package layout: openccu-lite.json is missing" >&2; exit 1; }
stage=/out
mkdir -p "$stage/opt/hmm" "$stage/usr/share/licenses/hmm"
cp -a "$pkg/bin" "$pkg/app" "$pkg/versions" "$stage/opt/hmm/"
rm -f "$stage/opt/hmm/bin/update_addon" "$stage/opt/hmm/bin/.nobackup"
mkdir -p "$stage/opt/hmm/addon"
cp "$work/openccu-lite.json" "$stage/opt/hmm/addon/openccu-lite.json"
cp "$pkg/www/icon.png" "$stage/opt/hmm/addon/icon.png"
chmod -R u+rwX,go+rX "$stage/opt/hmm"
chmod 755 "$stage/opt/hmm/bin/node"
cp "$pkg/app/LICENSE" "$stage/usr/share/licenses/hmm/LICENSE"
cp "$pkg/LICENSE.node" "$stage/usr/share/licenses/hmm/LICENSE.node"
cp "$pkg/app/node_modules/homematic-device-config/NOTICE.md" "$stage/usr/share/licenses/hmm/NOTICE-device-data.md"
cat >"$stage/usr/share/licenses/hmm/SOURCE.txt" <<TXT
Homematic Manager $HMM_VERSION (https://github.com/hobbyquaker/homematic-manager)
This image carries the official add-on package hmm-ccu-$hmmarch-$HMM_VERSION.tar.gz of the release v$HMM_VERSION, unchanged
(SHA256 of the package: $want), without the add-on manager's own files. The code is under the
GNU Affero General Public License 3.0 or later (LICENSE). Its device data (package
homematic-device-config, NOTICE-device-data.md) is derived from eQ-3 AG data and under the
Homematic Software License 2.0: free for private and non-commercial use, commercial
redistribution needs permission from eQ-3 AG. The Node.js runtime of the package is under the
licences in LICENSE.node.
Source: the tag v$HMM_VERSION of https://github.com/hobbyquaker/homematic-manager. Whoever gave you this
image will also give you, on request and for three years from the date you received it, a
copy of that source at no more than the cost of providing it. The image's own build scripts are
in the openccu-lite-container repository this image was built from.
TXT
rm -rf "$work"
EOF

# =============================================================================
# s6: s6-overlay (supervisor, docs/adr/0002-supervisor.md), the noarch and the architecture tarball, ADD --checksum each.
# =============================================================================
FROM scratch AS s6-amd64
ARG S6_OVERLAY_BASE_URL
ARG S6_OVERLAY_VERSION
ARG S6_OVERLAY_SHA256_NOARCH
ARG S6_OVERLAY_SHA256_X86_64
ADD --checksum=sha256:${S6_OVERLAY_SHA256_NOARCH} ${S6_OVERLAY_BASE_URL}/v${S6_OVERLAY_VERSION}/s6-overlay-noarch.tar.xz /s6-overlay-noarch-${S6_OVERLAY_VERSION}.tar.xz
ADD --checksum=sha256:${S6_OVERLAY_SHA256_X86_64} ${S6_OVERLAY_BASE_URL}/v${S6_OVERLAY_VERSION}/s6-overlay-x86_64.tar.xz /s6-overlay-x86_64-${S6_OVERLAY_VERSION}.tar.xz

FROM scratch AS s6-arm64
ARG S6_OVERLAY_BASE_URL
ARG S6_OVERLAY_VERSION
ARG S6_OVERLAY_SHA256_NOARCH
ARG S6_OVERLAY_SHA256_AARCH64
ADD --checksum=sha256:${S6_OVERLAY_SHA256_NOARCH} ${S6_OVERLAY_BASE_URL}/v${S6_OVERLAY_VERSION}/s6-overlay-noarch.tar.xz /s6-overlay-noarch-${S6_OVERLAY_VERSION}.tar.xz
ADD --checksum=sha256:${S6_OVERLAY_SHA256_AARCH64} ${S6_OVERLAY_BASE_URL}/v${S6_OVERLAY_VERSION}/s6-overlay-aarch64.tar.xz /s6-overlay-aarch64-${S6_OVERLAY_VERSION}.tar.xz

FROM s6-${TARGETARCH} AS s6

# =============================================================================
# rfbridge: the Go port of the radio bridge and rfmeasure, its measuring tool (GPL-2.0-or-later, rfbridge/ of this repository,
# standard library only). Static binaries (CGO_ENABLED=0) cross compiled for TARGETARCH with the Go toolchain of the pinned Go image.
# =============================================================================
FROM --platform=$BUILDPLATFORM ${OCCULITED_GO_IMAGE} AS rfbridge
ARG TARGETARCH
ENV GOTOOLCHAIN=local GOFLAGS=-trimpath CGO_ENABLED=0 GOPROXY=off GOCACHE=/tmp/gocache
COPY rfbridge/ /src/rfbridge/
# The source is a plain directory without git history: file times in /out are a fixed date (2024-01-01), so the stage output depends
# on the sources only. Check format, vet and test (no -race, it needs cgo), build, check that the binaries are static, lay out /out.
RUN <<'EOF'
set -eux
case "$TARGETARCH" in amd64|arm64) ;; *) echo "unsupported TARGETARCH '$TARGETARCH'" >&2; exit 1 ;; esac
cd /src/rfbridge
unformatted=$(gofmt -l .)
if [ -n "$unformatted" ]; then echo "gofmt: $unformatted" >&2; exit 1; fi
go vet ./...
go test ./...
d=/out/usr/libexec/openccu-container; mkdir -p "$d"
GOOS=linux GOARCH="$TARGETARCH" go build -buildvcs=false -ldflags "-s -w -buildid=" -o "$d/rfbridge" ./cmd/rfbridge
GOOS=linux GOARCH="$TARGETARCH" go build -buildvcs=false -ldflags "-s -w -buildid=" -o "$d/rfmeasure" ./cmd/rfmeasure
chmod 0755 "$d/rfbridge" "$d/rfmeasure"
for b in rfbridge rfmeasure; do
    if readelf -d "$d/$b" | grep -q '(NEEDED)'; then echo "$b is not static" >&2; exit 1; fi
done
d=/out/usr/share/licenses/rfbridge; mkdir -p "$d"
install -m 0644 LICENSE "$d/LICENSE"
install -m 0644 COPYRIGHT "$d/COPYRIGHT"
install -m 0644 /usr/share/common-licenses/GPL-2 "$d/GPL-2"
printf '%s\n' \
    'rfbridge and rfmeasure are free software under the GNU General Public License, version 2 or later (LICENSE, GPL-2, COPYRIGHT).' \
    'They are a port of bmcond (Tostmann) and use what piVCCU (Reinert) documents about the HB-RF-ETH protocol, see COPYRIGHT.' \
    '' \
    'Source:    the directory rfbridge/ of the openccu-lite-container repository at the version of this image' \
    '           is the complete corresponding source (Go standard library only, no other dependency).' \
    'Rebuild:   build/scripts/build-local.sh in that repository (Dockerfile stage rfbridge)' \
    'Offer:     For three years from the date you received this image, whoever gave you the' \
    '           image will give you, on request, a complete copy of the corresponding source' \
    '           of rfbridge and rfmeasure as built here, at no more than the cost of providing it' \
    '           (GPL-2.0 section 3).' \
    > "$d/SOURCE.txt"
find /out -exec touch -h -d "@1704067200" {} +
EOF
# =============================================================================
# occulited: the openccu-lite management daemon (GPL-3.0-only, see patches/occulited/README.md). Cross compiled for TARGETARCH with the
# Go toolchain of the pinned Go image. The binary is static (CGO_ENABLED=0), as upstream scripts/build.sh builds it. /out also holds what
# openccu-lite's package/occulited installs besides the binary: deploy/lighttpd/* under /etc/lighttpd and the catalog under /etc/occulite.
# =============================================================================
FROM --platform=$BUILDPLATFORM ${OCCULITED_GO_IMAGE} AS occulited
ARG TARGETARCH
ARG OCCULITED_REPO
ARG OCCULITED_COMMIT
ARG OCCULITED_VERSION
ENV GOTOOLCHAIN=local GOFLAGS=-trimpath CGO_ENABLED=0 GOPROXY=https://proxy.golang.org GOCACHE=/tmp/gocache
ADD --keep-git-dir=true ${OCCULITED_REPO}#${OCCULITED_COMMIT} /src/occulited-git
COPY patches/occulited/ /src/patches/
COPY build/lib/select-patches.sh /src/select-patches.sh
# Check the commit, archive it as before, apply the patches in order of their number (the parent folder plus the folder of the
# openccu-lite series, build/lib/select-patches.sh; a reject fails the build), check, test, build and lay out /out.
RUN <<'EOF'
set -eux
[ "$(git -C /src/occulited-git rev-parse HEAD)" = "$OCCULITED_COMMIT" ] || { echo "the fetched source is not the pinned commit $OCCULITED_COMMIT, refusing to build from it" >&2; exit 1; }
SOURCE_DATE_EPOCH=$(git -C /src/occulited-git log -1 --format=%ct); export SOURCE_DATE_EPOCH
git -C /src/occulited-git archive --format=tar --prefix="occulited-$OCCULITED_VERSION/" HEAD -o /src/occulited-src.tar
case "$TARGETARCH" in amd64|arm64) ;; *) echo "unsupported TARGETARCH '$TARGETARCH'" >&2; exit 1 ;; esac
cd /src; tar -xf occulited-src.tar; cd "occulited-${OCCULITED_VERSION}"
selected=$(bash /src/select-patches.sh /src/patches "$OCCULITED_VERSION")
for p in $selected; do
    git apply -p1 --whitespace=nowarn "$p" || { echo "ERROR: patch ${p##*/} (patches/occulited) does not apply to occulited $OCCULITED_COMMIT (openccu-lite $OCCULITED_VERSION). The patch needs to be reviewed against that source; the build stops." >&2; exit 1; }
done
pkgs=$(sed -e 's/#.*//' /src/patches/test-packages | xargs)
unformatted=$(gofmt -l ./cmd ./internal)
if [ -n "$unformatted" ]; then echo "gofmt: $unformatted" >&2; exit 1; fi
if [ -n "$pkgs" ]; then go vet $pkgs; go test -skip "^(TestAPIDocuments|TestCounterRepairEdges)$" $pkgs; fi
GOOS=linux GOARCH="$TARGETARCH" go build -buildvcs=false \
    -ldflags "-s -w -X main.version=${OCCULITED_COMMIT} -X main.commit=${OCCULITED_COMMIT}" \
    -o /tmp/occulited ./cmd/occulited
d=/out/usr/bin; mkdir -p "$d"; install -m 0755 /tmp/occulited "$d/occulited"
d=/out/usr/share/licenses/occulited; mkdir -p "$d"; install -m 0644 LICENSE "$d/LICENSE"
install -D -m 0644 deploy/lighttpd/occulited.conf /out/etc/lighttpd/conf.d/occulited.conf
for f in occulite-gate.lua occulite-starting.lua occulite-starting.html; do install -D -m 0644 "deploy/lighttpd/$f" "/out/etc/lighttpd/$f"; done
install -D -m 0644 catalog/catalog.json /out/etc/occulite/catalog.json
mkdir -p /out/etc/occulite/manifests
for f in catalog/manifests/*; do [ -e "$f" ] && install -m 0644 "$f" /out/etc/occulite/manifests/; done
printf '%s\n' \
    'occulited is free software under the GNU General Public License, version 3 only (LICENSE).' \
    '' \
    "Upstream:  ${OCCULITED_REPO}" \
    "Commit:    ${OCCULITED_COMMIT}" \
    "Version:   ${OCCULITED_VERSION}" \
    'Patches:   /usr/share/doc/occulited/patches (the ones applied to this version, in file name order with git apply -p1, equal to patch -p1)' \
    'Rebuild:   build/scripts/build-local.sh in the openccu-lite-container sources (Dockerfile stage occulited)' \
    'Source:    the commit above plus the patches are the complete corresponding source.' \
    '           The patches are in this image; the upstream source is at the URL above.' \
    'Offer:     For three years from the date you received this image, whoever gave you the' \
    '           image will give you, on request, a complete copy of the corresponding source' \
    '           of occulited as built here (the commit above, patches/occulited and the build' \
    '           files Dockerfile (stage occulited) and build/scripts/build-local.sh), at no more' \
    '           than the cost of providing it (GPL-3.0 section 6).' \
    'Patches:   the patches are licensed GPL-3.0-only, like occulited.' \
    > "$d/SOURCE.txt"
d=/out/usr/share/doc/occulited/patches; mkdir -p "$d"
for p in $selected /src/patches/README.md /src/patches/test-packages; do install -m 0644 "$p" "$d/"; done
find /out -exec touch -h -d "@${SOURCE_DATE_EPOCH}" {} +
EOF

# =============================================================================
# drm: detect_radio_module of piVCCU (Apache-2.0), the probe that occulited runs on the radio module's node. Cross compiled for
# TARGETARCH with the Debian cross g++. libstdc++ is linked statically (the tool's own Makefile does the same), glibc and libgcc_s
# come from the image's root.
# =============================================================================
FROM debian-build AS drm
ARG TARGETARCH

RUN <<'EOF'
set -eux
case "$TARGETARCH" in
    amd64) triplet=x86_64-linux-gnu; cross=g++-x86-64-linux-gnu ;;
    arm64) triplet=aarch64-linux-gnu; cross=g++-aarch64-linux-gnu ;;
    *) echo "unsupported TARGETARCH '$TARGETARCH'" >&2; exit 1 ;;
esac
pkgs="git make file binutils"
if [ "$(dpkg --print-architecture)" = "$TARGETARCH" ]; then
    pkgs="$pkgs g++ libc6-dev"; cxx=g++; strip=strip
else
    dpkg --add-architecture "$TARGETARCH"
    pkgs="$pkgs $cross binutils-$triplet libc6-dev-${TARGETARCH}-cross"; cxx="$triplet-g++"; strip="$triplet-strip"
fi
printf 'CXX=%s\nSTRIP=%s\n' "$cxx" "$strip" > /toolchain.env
apt-get update
DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends $pkgs
rm -rf /var/lib/apt/lists/*
EOF

ARG PIVCCU_REPO
ARG PIVCCU_COMMIT
ARG PIVCCU_DRM_TREE
ARG DRM_FORK_REPO
ARG DRM_FORK_TAG
ADD --keep-git-dir=true ${PIVCCU_REPO}#${PIVCCU_COMMIT} /src/pivccu-git
# Check the commit and the tree of detect_radio_module/ (equal to the tree of the fork tag DRM_FORK_TAG that openccu-lite builds), archive it, build.
RUN <<'EOF'
set -eux
[ "$(git -C /src/pivccu-git rev-parse HEAD)" = "$PIVCCU_COMMIT" ] || { echo "the fetched source is not the pinned commit $PIVCCU_COMMIT, refusing to build from it" >&2; exit 1; }
tree=$(git -C /src/pivccu-git rev-parse HEAD:detect_radio_module)
[ "$tree" = "$PIVCCU_DRM_TREE" ] || { echo "detect_radio_module/ tree is $tree, expected $PIVCCU_DRM_TREE (the tree of ${DRM_FORK_TAG} in ${DRM_FORK_REPO})" >&2; exit 1; }
SOURCE_DATE_EPOCH=$(git -C /src/pivccu-git log -1 --format=%ct); export SOURCE_DATE_EPOCH
git -C /src/pivccu-git archive --format=tar --prefix=pivccu/ HEAD detect_radio_module LICENSE -o /src/pivccu-src.tar
. /toolchain.env
cd /src; tar -xf pivccu-src.tar; cd pivccu/detect_radio_module
make CXX="$CXX" \
    CXXFLAGS="-O2 -Wall -pthread -static-libstdc++ -fPIE -D_FORTIFY_SOURCE=2 -fstack-protector-strong -ffile-prefix-map=/src=." \
    LDFLAGS="-pie -Wl,-z,relro,-z,now -Wl,-z,max-page-size=65536 -Wl,--build-id=none" >/tmp/make.log 2>&1 || { cat /tmp/make.log; exit 1; }
cat /tmp/make.log
"$STRIP" --strip-all detect_radio_module
needed=$(readelf -d detect_radio_module | sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p')
for n in $needed; do
    case "$n" in libc.so.6|libm.so.6|libgcc_s.so.1|ld-linux-*) ;; *) echo "unexpected NEEDED $n" >&2; exit 1 ;; esac
done
d=/out/usr/bin; mkdir -p "$d"; install -m 0755 detect_radio_module "$d/detect_radio_module"
d=/out/usr/share/licenses/detect_radio_module; mkdir -p "$d"; install -m 0644 /src/pivccu/LICENSE "$d/LICENSE"
printf '%s\n' \
    'detect_radio_module is free software under the Apache License 2.0 (LICENSE).' \
    '' \
    "Upstream:  ${PIVCCU_REPO}" \
    "Commit:    ${PIVCCU_COMMIT}" \
    "Path:      detect_radio_module/ (unpatched; identical to tag ${DRM_FORK_TAG} of ${DRM_FORK_REPO})" \
    'Rebuild:   build/scripts/build-local.sh in the openccu-lite-container sources (Dockerfile stage drm)' \
    'Source:    the commit above is the complete corresponding source.' \
    > "$d/SOURCE.txt"
find /out -exec touch -h -d "@${SOURCE_DATE_EPOCH}" {} +
EOF

# =============================================================================
# runtime-base: debian:trixie-slim of the target architecture (stage base, the moving tag) with the Debian userland installed the
# normal way: apt-get install --no-install-recommends from the Debian archive as it is now (trixie, trixie-updates, trixie-security;
# maintainer scripts run), the rebuilt lighttpd packages of the stage lighttpd instead of Debian's, the service users and groups of
# image/etc/{passwd,group}.add, and the changes of the root for a non-root container (links, 1777 directories, var reduced to
# the dpkg database, no setuid or setgid bit). This is the only stage that runs code of the target architecture: on another host
# architecture it runs under QEMU (binfmt_misc).
# =============================================================================
FROM base AS runtime-base
ARG TARGETARCH
# The top-level request (design section 2); apt adds the dependencies. --no-install-recommends is required.
ARG USERLAND_PACKAGES="lighttpd lighttpd-modules-lua lighttpd-mod-openssl curl jq openssl libusb-1.0-0 libatomic1 libjemalloc2 ca-certificates"
RUN --mount=from=lighttpd,source=/out,target=/in/lighttpd \
    --mount=type=bind,source=image/etc,target=/in/etc <<'EOF'
#!/bin/bash
set -euxo pipefail
: "${USERLAND_PACKAGES:?}" "${TARGETARCH:?}"
# --- apt sources: the base image's own (deb.debian.org over http: the base has no CA certificates yet, the Release files are verified
# against the Debian archive keyring). Nothing is pinned, the install gets the packages that the archive has now.
LIGHTTPD_VERSION=$(cat /in/lighttpd/VERSION)
dpkg-query -W -f '${Package}\n' | LC_ALL=C sort > /tmp/base-packages
mkdir /tmp/etc-backups
cp -a /etc/*- /tmp/etc-backups/ 2>/dev/null || true
# --- the userland: the rebuilt lighttpd packages (stage lighttpd) replace Debian's, the rest comes from the archive
mkdir /tmp/debs
pkgs=""
for p in $USERLAND_PACKAGES; do
    case "$p" in
        lighttpd|lighttpd-modules-lua|lighttpd-mod-openssl)
            f="/in/lighttpd/${p}_${LIGHTTPD_VERSION}_${TARGETARCH}.deb"
            [ -f "$f" ] || { echo "missing $f (stage lighttpd)" >&2; exit 1; }
            cp "$f" /tmp/debs/; pkgs="$pkgs /tmp/debs/${f##*/}" ;;
        *) pkgs="$pkgs $p" ;;
    esac
done
apt-get update
# The simulation is printed for the log: an 'Inst <pkg> [<old>]' line is a package of the base image that the archive has a newer
# version of (the base image is older than the archive), which is expected with a moving base.
apt-get -s install --no-install-recommends -y $pkgs > /tmp/sim.txt
cat /tmp/sim.txt
DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends $pkgs
[ "$(dpkg-query -W -f '${Version}' lighttpd)" = "$LIGHTTPD_VERSION" ] || { echo "lighttpd is not the rebuilt package $LIGHTTPD_VERSION" >&2; exit 1; }
rm -rf /var/lib/apt/lists/*
mkdir -p /usr/share/licenses/lighttpd
install -m 0644 /in/lighttpd/SOURCE.txt /usr/share/licenses/lighttpd/SOURCE.txt
# --- the Debian package list (binary and source packages; licences and source offer)
mkdir -p /usr/share/licenses/debian
{
    echo "# Debian packages in this image: binary package, version, architecture, source package, source version, origin."
    echo "# origin 'base' is the debian:trixie-slim root file system, 'added' the packages installed on top of it with apt."
    echo "# Sources: https://deb.debian.org/debian/ or https://snapshot.debian.org/ (apt-get source <source>=<version>). The Debian side is not pinned."
    echo "# lighttpd is rebuilt with one patch (patches/lighttpd/README.md): version <version>+occ1."
    dpkg-query -W -f '${Package} ${Version} ${Architecture} ${source:Package} ${source:Version}\n' | LC_ALL=C sort |
        while read -r p v a sp sv; do
            if grep -qxF "$p" /tmp/base-packages; then o=base; else o=added; fi
            echo "$p $v $a $sp $sv $o"
        done
} > /usr/share/licenses/debian/PACKAGES.txt
# --- the CA bundle: the directory ca-certificates' postinst wrote (update-ca-certificates with every certificate) becomes the
# prebuilt directory that openccu-lite's lite-ca-certificates copies to /var/etc/ssl/certs at start; /etc/ca-certificates.conf is
# emptied, as on the appliance (lite-ca-certificates takes the prebuilt copy only then).
[ -s /etc/ssl/certs/ca-certificates.crt ] || { echo "ca-certificates wrote no bundle" >&2; exit 1; }
mv /etc/ssl/certs /usr/share/ca-certificates-prebuilt
chmod 0755 /usr/share/ca-certificates-prebuilt
: > /etc/ca-certificates.conf
# --- the service users and groups (a name or id that exists already fails groupadd/useradd)
while IFS=: read -r name _ gid _; do
    [ -n "$name" ] || continue
    groupadd -r -g "$gid" "$name"
done < /in/etc/group.add
while IFS=: read -r name _ uid gid gecos home shell; do
    [ -n "$name" ] || continue
    useradd -r -M -N -u "$uid" -g "$gid" -c "$gecos" -d "$home" -s "$shell" "$name"
done < /in/etc/passwd.add
while IFS=: read -r name _ _ members; do
    [ -n "$members" ] || continue
    for m in ${members//,/ }; do usermod -a -G "$name" "$m"; done
done < /in/etc/group.add
# the backup files (passwd-, group-, ...) stay those of the base
for f in /etc/*-; do [ -e "/tmp/etc-backups/${f##*/}" ] || rm -f "$f"; done
cp -a /tmp/etc-backups/. /etc/
# --- not carried: the SysV scripts and Debian's lighttpd module links (the container has its own configuration)
# and the start links of lighttpd's maintainer scripts (the container's s6 service starts it)
rm -rf /etc/init.d /etc/lighttpd/conf-enabled /etc/lighttpd/conf-available
find /etc/rc?.d -type l -name '[SK][0-9][0-9]lighttpd' -delete
rm -f /etc/systemd/system/multi-user.target.wants/lighttpd.service /etc/systemd/system/timers.target.wants/lighttpd-maint.timer
rmdir /etc/systemd/system/multi-user.target.wants
# --- the links of the appliance: /usr/local is the volume, the configuration files live there
rm -rf /usr/local
ln -s /data /usr/local
ln -s /var/etc/ssl/certs /etc/ssl/certs
ln -s ../usr/local/etc/config /etc/config
rm -f /etc/shadow /etc/localtime /etc/timezone
ln -s config/shadow /etc/shadow
ln -s config/localtime /etc/localtime
ln -s config/timezone /etc/timezone
mkdir -p /www
ln -s /etc/config/addons/www /www/addons
# --- no setuid or setgid bit (nothing in the container runs as root; s6-overlay-suexec is handled in assemble)
find / -xdev -type f \( -perm -4000 -o -perm -2000 \) -exec chmod ug-s {} +
# --- var keeps only the dpkg database files (status, status.d, info/*.list, info/*.md5sums); the entrypoint clears the rest of
# /var at every start.
find /var -mindepth 1 -depth \
    ! -path /var/lib ! -path /var/lib/dpkg ! -path /var/lib/dpkg/status \
    ! -path /var/lib/dpkg/status.d ! -path '/var/lib/dpkg/status.d/*' ! -path /var/lib/dpkg/info \
    ! \( -path '/var/lib/dpkg/info/*' \( -name '*.list' -o -name '*.md5sums' \) \) \
    -exec rm -rf {} +
# --- the writable mount points: 1777 (var/lib too, uid 1000 creates /var/lib/misc in Podman's copy)
mkdir -p /data /log
chmod 1777 /run /tmp /data /log /var /var/lib
rm -rf /tmp/* /tmp/.[!.]* || true
EOF
# =============================================================================
# assemble: build/lib/assemble-rootfs.sh merges s6-overlay, the overlay directories of the stages above (in this order, the later one
# wins) and the files under image/ into one tree, /delta, that the runtime stage copies onto runtime-base. It reads the root of
# runtime-base (mounted, data only) for the merged-usr links, the file lists of the installed packages (an overlay that replaces a file
# of a package must be on its allowlist) and the modes of the directories that exist there already.
# =============================================================================
FROM debian-build AS assemble
ARG TARGETARCH
# assemble-rootfs.sh reads the versions of s6-overlay and the image from the inputs file (the same keys as the derived inputs).
ARG OPENCCU_LITE_VERSION
ARG EQ3_BASE_VERSION
ARG S6_OVERLAY_VERSION
RUN <<'EOF'
set -eux
apt-get update
DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends python3
rm -rf /var/lib/apt/lists/*
EOF
RUN mkdir -p /work/.cache && printf 'OPENCCU_LITE_VERSION=%s\nEQ3_BASE_VERSION=%s\nS6_OVERLAY_VERSION=%s\n' \
    "$OPENCCU_LITE_VERSION" "$EQ3_BASE_VERSION" "$S6_OVERLAY_VERSION" > /work/.cache/inputs.env
COPY build/lib/lib.sh build/lib/assemble-rootfs.sh /work/build/lib/
RUN --mount=from=runtime-base,target=/in/root \
    --mount=from=s6,target=/in/s6 \
    --mount=from=eq3,source=/out,target=/in/eq3 \
    --mount=from=eq3-split,source=/out/data/stage,target=/in/eq3-data \
    --mount=from=lite-glue,source=/out/lite-stage,target=/in/lite-stage \
    --mount=from=www,source=/out/stage,target=/in/www \
    --mount=from=java,source=/out,target=/in/java \
    --mount=from=rfbridge,source=/out,target=/in/rfbridge \
    --mount=from=occulited,source=/out,target=/in/occulited \
    --mount=from=drm,source=/out,target=/in/drm \
    --mount=from=hmm,source=/out,target=/in/hmm \
    --mount=type=bind,source=image,target=/in/image <<'EOF'
set -eux
bash /work/build/lib/assemble-rootfs.sh -a "$TARGETARCH" \
    -R /in/root -s /in/s6 -i /in/image \
    -x /in/eq3 -x /in/eq3-data -x /in/lite-stage -x /in/www \
    -x /in/java -x /in/rfbridge -x /in/occulited -x /in/drm -x /in/hmm \
    -o /tmp/delta.tar
mkdir /delta
tar -xpf /tmp/delta.tar --numeric-owner -C /delta
rm /tmp/delta.tar
EOF
# The image tag and the resolved versions are written last, so a new tag or a new version rebuilds only this step and the COPY of runtime.
# image-tag: the tag of this build (CI: the pushed git tag; build-local.sh: IMAGE_VERSION_TAG, default local; a plain build: unknown).
# inputs.txt: every resolved version and commit, one line each (also printed in the build log).
ARG IMAGE_TAG=unknown
ARG LITE_COMMIT
ARG EQ3_BASE_COMMIT
ARG OCCULITED_COMMIT
ARG OCCULITED_GO_IMAGE
ARG JAVA_ZULU_BUILD
ARG JAVA_VERSION
ARG PIVCCU_COMMIT
ARG DRM_FORK_TAG
ARG HMM_VERSION
RUN --mount=from=lighttpd,source=/out,target=/in/lighttpd <<'EOF'
set -eu
d=/delta/usr/share/openccu-container
mkdir -p "$d"
printf '%s\n' "$IMAGE_TAG" > "$d/image-tag"
{
    echo "image-tag $IMAGE_TAG"
    echo "openccu-lite $OPENCCU_LITE_VERSION $LITE_COMMIT"
    echo "OpenCCU-Base $EQ3_BASE_VERSION $EQ3_BASE_COMMIT"
    echo "occulited $OPENCCU_LITE_VERSION $OCCULITED_COMMIT"
    echo "go-image $OCCULITED_GO_IMAGE"
    echo "azul-zulu-jre $JAVA_ZULU_BUILD-ca-jre$JAVA_VERSION"
    echo "detect_radio_module fork-tag $DRM_FORK_TAG piVCCU $PIVCCU_COMMIT"
    echo "homematic-manager $HMM_VERSION"
    echo "s6-overlay $S6_OVERLAY_VERSION"
    echo "lighttpd $(cat /in/lighttpd/VERSION)"
} > "$d/inputs.txt"
chmod 0644 "$d/image-tag" "$d/inputs.txt"
echo "== image $IMAGE_TAG: resolved inputs =="
cat "$d/inputs.txt"
EOF
# =============================================================================
# runtime: the image. runtime-base (debian:trixie-slim plus the userland) and the assembled tree in one COPY; no RUN.
# org.opencontainers.image.version is the image tag (IMAGE_TAG); the openccu-container.* labels name the resolved versions and commits.
# =============================================================================
FROM runtime-base AS runtime
ARG IMAGE_TAG=unknown
ARG OPENCCU_LITE_VERSION
ARG LITE_COMMIT
ARG EQ3_BASE_VERSION
ARG EQ3_BASE_COMMIT
ARG OCCULITED_COMMIT
ARG OCCULITED_GO_IMAGE
ARG JAVA_ZULU_BUILD
ARG JAVA_VERSION
ARG PIVCCU_COMMIT
ARG HMM_VERSION
ARG S6_OVERLAY_VERSION
COPY --from=assemble /delta/ /
LABEL org.opencontainers.image.title="openccu-lite-container" \
      org.opencontainers.image.description="openccu-lite for rootless Podman and Docker (HmIP only)" \
      org.opencontainers.image.licenses="Apache-2.0 AND GPL-3.0-only AND LicenseRef-HMSL-2.0 AND GPL-2.0-or-later AND AGPL-3.0-or-later AND LGPL-2.1-only AND BSD-3-Clause AND GPL-2.0-only WITH Classpath-exception-2.0" \
      org.opencontainers.image.version="${IMAGE_TAG}" \
      org.opencontainers.image.base.name="docker.io/library/debian:trixie-slim" \
      openccu-container.openccu-lite.version="${OPENCCU_LITE_VERSION}" \
      openccu-container.openccu-lite.commit="${LITE_COMMIT}" \
      openccu-container.openccu-base.version="${EQ3_BASE_VERSION}" \
      openccu-container.openccu-base.commit="${EQ3_BASE_COMMIT}" \
      openccu-container.occulited.commit="${OCCULITED_COMMIT}" \
      openccu-container.go.image="${OCCULITED_GO_IMAGE}" \
      openccu-container.java.version="${JAVA_ZULU_BUILD}-ca-jre${JAVA_VERSION}" \
      openccu-container.detect-radio-module.commit="${PIVCCU_COMMIT}" \
      openccu-container.homematic-manager.version="${HMM_VERSION}" \
      openccu-container.s6-overlay.version="${S6_OVERLAY_VERSION}"
ENV PATH=/command:/usr/bin:/bin:/usr/sbin:/sbin \
    S6_READ_ONLY_ROOT=1 \
    S6_BEHAVIOUR_IF_STAGE2_FAILS=2 \
    S6_KILL_GRACETIME=3000 \
    S6_VERBOSITY=1 \
    OPENCCU_HTTP_PORT=8080 \
    OPENCCU_CLASSIC_RPC=off \
    OPENCCU_RADIO=none \
    OPENCCU_LOG_LEVEL=info
EXPOSE 8080
VOLUME ["/data", "/log"]
USER 1000:1000
ENTRYPOINT ["/usr/libexec/openccu-container/entrypoint.sh"]
# =============================================================================
# rootfs-tar: the file system of runtime as /image-rootfs.tar (members ./...) and the base root as /debian-base.tar, for the tests and the
# comparison with earlier builds. Not shipped: build with --target rootfs-tar --output type=local,dest=DIR.
# =============================================================================
FROM debian-build AS rootfs-tar-build

RUN --mount=from=runtime,target=/image <<'EOF'
set -eux
mkdir /out
tar -cf /out/image-rootfs.tar --numeric-owner --sort=name -C /image .
EOF

FROM scratch AS rootfs-tar
COPY --from=rootfs-tar-build /out/image-rootfs.tar /
COPY --from=base-tar /out/debian-base.tar /
