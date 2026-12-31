# Design: Debian userland, eQ-3 daemons built from source
Status: accepted (2026-12-28, open decisions settled, section 15). Date: 2026-12-28. Decision record: [ADR 0006](../../../../docs/adr/0006-debian-userland.md).
Task: Task 17 in `.kiro/specs/openccu-lite-container/tasks-done.md`. Implementation is in progress (plan items 1 and 2 done: pins, baselines, `fetch-lite.sh`).
**Amended 2026-12-29 ([ADR 0007](../../../../docs/adr/0007-buildkit-multistage.md), section 21):** the build is one BuildKit `Dockerfile`; the image is
`FROM` the pinned `debian:trixie-slim` of the target with the userland installed by `apt-get`. Sections 1, 2 ("Base and how packages get
in", "Slim's path filter", "Maintainer scripts do not run", "CA bundle"), 4 and 5 describe the earlier data-unpacking build; section 21 says what replaces them.
Evidence: [userland-rebuild.md](../evidence/userland-rebuild.md) (commands, versions, results, hashes). Working files: `.agents/tasks/userland-rebuild/{trial,qemu16k}/`.
Revision 2 (2026-12-28) answers the design review (15 findings) and the user requirement to derive the OpenCCU-Base pin from the openccu-lite version; section 16 lists each response. Revisions 3 and 4 answer reviews 2 and 3 (sections 17, 18) and the user decision on HB device files.
Marks: **[V]** verified by a command run during the research; **[U]** not verified, with the check named.
Terms: "release rootfs" is the ext4 root filesystem of the openccu-lite 3.0.2 release image that `make fetch`
extracts today. "Base" is `OpenCCU/OpenCCU-Base`. "lite repo" is `git.openccu-lite.de/openccu-lite/openccu-lite`.

## 1. Overview
The image stops using the release rootfs. It is assembled from five kinds of input, each pinned in `versions.env`
and verified when fetched: the Debian trixie-slim root of the target architecture plus a few Debian packages; the eQ-3
daemons built from Base source in a new build stage; the eQ-3 jars, firmware and templates taken from the Base git
tag, limited to the paths openccu-lite ships; the openccu-lite glue (lighttpd configuration, the `lite-*` scripts the container calls, group pages, `libbindlo`; `/www` is generated) taken, by an explicit include list, from a
pinned tag of the lite repo; and the pieces already built or fetched today (`occulited`, `bmcond`, s6-overlay,
Homematic Manager), plus the Azul Zulu JRE and a lighttpd rebuilt from the Debian source package with openccu-lite's one patch. The final `Containerfile` stays `FROM scratch` + `ADD image-rootfs.tar`:
`scripts/assemble-image.sh` still merges everything into one tar and still applies the container adjustments
(setuid strip, `/usr/local` to `/data`, empty files for the engine's bind mounts). Nothing in the build executes a
target-architecture binary, so arm64 images are still built on an amd64 host without QEMU.
Technology stack (locked on approval): Debian 13 trixie-slim (glibc 2.41), apt/dpkg tooling in build stages only,
GCC 14 and CMake from trixie for the eQ-3 sources, `dpkg-buildpackage` (cross) for lighttpd, Go as today for `occulited`, Python 3 for the assembly and
the ELF checker, Bash/POSIX sh as today, QEMU `qemu-system-aarch64` (in a container) for the page-size VM test.

## 2. Decisions
**Base and how packages get in without running the target.** Options: (A) `FROM debian` for the target platform and
`RUN apt-get install` (needs QEMU for arm64 on amd64: rejected); (B) debootstrap `--foreign` (second stage runs target
code: rejected); (C) take the target-arch trixie-slim root as data and add packages by unpacking `.deb` files (chosen).
`scripts/fetch-base.sh` runs `podman pull --platform linux/<arch> <DEBIAN_IMAGE>`, `podman create`, `podman export`
into `build/debian-base-<arch>.tar`, then compares the pulled manifest digest with `DEBIAN_MANIFEST_<ARCH>` in
`versions.env` (pulling by index digest is already verified by the engine; the per-arch check catches a changed
index entry). Creating a container does not run it. [U: a foreign-arch pull, create and export has not been run here; `scripts/build-bmcond.sh` uses `create` and `cp` the same way for a locally built image. Check in step 17.2.]
The packages are resolved in `Containerfile.userland` (build-host architecture) against the target's own dpkg status, so apt sees exactly
what the target base already has. The status file is the one in the exported root (`var/lib/dpkg/status`). Command (the snapshot sources
are the `DEBIAN_APT_SNAPSHOT` ones, with `trixie-security`, without which libc6 and libssl versions conflict [V]):
```
apt-get -o APT::Architecture=<arch> -o Dir::State::Status=<export>/var/lib/dpkg/status -o Dir::Cache=<dir> \
        install --download-only --no-install-recommends -y \
        lighttpd lighttpd-modules-lua lighttpd-mod-openssl curl jq openssl libusb-1.0-0 libatomic1 ca-certificates
```
`--no-install-recommends` is required: without it the same request pulls 41 instead of 33 packages, among them `bash-completion`, `krb5-locales`,
`libldap-common`, `libsasl2-modules`, `publicsuffix` and `lighttpd-mod-deflate` [V, evidence 7]. `lighttpd-mod-openssl` is in the list because lite's `modules.conf`
loads `mod_openssl` (its `ssl.*` options are used when the user enables HTTPS in the Manager or by `lite-*` scripts). With these arguments a simulation against trixie-slim
resolves 33 new packages and upgrades none; `libssl3t64`, `libudev1`, `libz1`, `libzstd1` are already in slim [V]. The earlier note that the trial needed them was
about a bare initramfs, not about the slim base.
Each `.deb` is unpacked with `dpkg-deb -x` into the stage. If apt refuses the foreign status file [U], the fallback is `dpkg --add-architecture`
plus an unpack of the full dependency closure; both are scripted in step 17.2 and the one that works is kept.
**Rule for packages the base already has.** Before the download, `apt-get -s install ...` is parsed: any `Inst <pkg> [<old version>]` line (an upgrade of a package in the
base) fails the stage ("the snapshot is newer than the base image: bump `DEBIAN_IMAGE` and `DEBIAN_APT_SNAPSHOT` together", Task 10 does that). So the delta never contains a
package the base has, the unpack never overwrites a base file, and the status file never gets a duplicate stanza. A unit case in the stage test feeds a synthetic simulation with an upgrade line and expects the failure.
**Slim's path filter has to be applied by hand.** trixie-slim's `/etc/dpkg/dpkg.cfg.d/docker` excludes docs, locales, man and info for `dpkg` runs only; `dpkg-deb -x` ignores it.
After unpacking, the stage deletes: `usr/share/doc/*` except `*/copyright` (a doc directory that is a symlink is kept), `usr/share/locale/*` except the files slim re-includes
(its `path-include` lines are read from the exported root), `usr/share/man`, `usr/share/info`, `usr/share/lintian`, `usr/share/bash-completion`. `image-static.sh` checks:
no `usr/share/man`, no `usr/share/doc/*/changelog*`, no `usr/share/locale/*/LC_MESSAGES` beyond the re-included set.
**Maintainer scripts do not run.** The stage lists the scripts of each downloaded package (`dpkg-deb -e`) and compares `package script sha256` with the committed file
`userland-scripts-reviewed.txt`; a missing line or a changed hash fails the stage. Reviewed set (scripts expected in the 33 packages [U: the file is generated and reviewed in step 17.2]):
| Package | Script | What it does | Replacement in this design |
| --- | --- | --- | --- |
| `lighttpd` (our rebuild) | `postinst`, `postrm`, `preinst` | adds the `www-data` use, creates `/var/log/lighttpd` and `/var/cache/lighttpd`, links `conf-enabled` snippets, restarts the service | not needed: the container uid owns nothing under `/var` (a tmpfs); lite's `lighttpd.conf` does not include `conf-enabled`; see "lighttpd run-time directories" below |
| `ca-certificates` | `postinst`, `postrm` | runs `update-ca-certificates`, writes `/etc/ca-certificates.conf` | the CA step below (one build-host run of the package's script, not a maintainer script) |
| `libc-bin`-type triggers (`ldconfig`) of the library packages | trigger files | refresh `ld.so.cache` | not needed: all libraries sit in glibc's built-in default directories (`/usr/lib/<triplet>`, `/usr/lib`) |
| every other package | none expected | | the stage fails if one appears |
(`libc-bin` is in the base and is never downloaded.)
**lighttpd run-time directories.** `image/etc/lighttpd-container/main.conf` already overrides `server.pid-file` (`/run/lighttpd/`), `server.errorlog` (`/dev/stderr`) and
`server.upload-dirs` (`/run/lighttpd-buffer`, `/data/tmp/lighttpd`). Lite's `lighttpd.conf` also defines `var.log_root=/var/log`, `var.state_dir=/var/run`, `var.home_dir=/var/lib/lighttpd`,
`var.cache_dir=/var/cache/lighttpd`, `var.socket_dir`; they are only used by modules lite does not load (`mod_fastcgi`, `mod_cgi`, `accesslog` writes to `log_root` only if
`conf.d/access_log.conf` is included, which the container's `main.conf` must not do [U: check with the file list of the include tree]). `prepare.sh` creates nothing new for them; the
step-17.7 check is `lighttpd -tt -f main.conf` as uid 1000 and 4711 plus a smoke run that shows no "No such file or directory" for `/var/...` in the lighttpd log. If one shows up, the directory is created
by `prepare.sh` under `/run/lighttpd` and the variable overridden in `main.conf` with `:=`.
**CA bundle (exact recipe).** `ca-certificates` is architecture independent. `Containerfile.userland` unpacks its `.deb` (data only) into `<stage>`, creates an empty
`<stage>/etc/ca-certificates.conf` and runs openccu-lite's own `board/lite/ca-prebuilt.sh <stage>` (fetched from the pinned lite commit by `fetch-lite.sh`; Apache-2.0). That script runs
`sh <stage>/usr/sbin/update-ca-certificates --default --certsdir <stage>/usr/share/ca-certificates --localcertsdir <empty> --certsconf <empty file> --etccertsdir <work>/certs --hooksdir <none>` with the build host's `sh`
and `openssl` (package `openssl` of the build stage), repoints the links to `/usr/share/ca-certificates/...`, checks that links, bundle entries and hash links agree and writes
`<stage>/usr/share/ca-certificates-prebuilt`. This is the only program execution on package data in the stage. It is not a maintainer script, it reads target-independent files (PEM certificates),
and the result is checked, so it does not break the rule "no target code, no maintainer scripts" (ADR 0006, decision 2 states it). `/usr/share/ca-certificates` comes from the downloaded `.deb`, not from the build host.
`/etc/ssl/certs` becomes a symlink to `/var/etc/ssl/certs`; `lite-ca-certificates` (called by `prepare.sh`) copies the prebuilt directory there at start and runs `/usr/sbin/update-ca-certificates` only when the user added or distrusted certificates (that script is in the `ca-certificates` package and stays).
`image-static.sh` checks: the prebuilt directory has `ca-certificates.crt` and at least one hash link per certificate; the number of `BEGIN CERTIFICATE` blocks in `ca-certificates.crt` equals the number of `*.pem` links; and every `usr/share/ca-certificates/**/*.crt` is in the bundle (compare sha256 of the concatenation implied by sorted names).

**Why a Debian package set and not only the minimum.** The image keeps Debian's own `bash`, `dash`, `coreutils`,
`tar`, `gzip`, `grep`, `sed`, `findutils`, `util-linux` (all in slim), so `createBackup.sh` (bashisms, `tar --transform`,
`--exclude-tag`) and the POSIX-sh scripts under `image/` run on real implementations instead of busybox applets.
Explicit top-level list (the closure test in section 9 may add to it; every addition is a reviewed change to this list): `curl`, `jq`, `openssl`, `lighttpd`,
`lighttpd-modules-lua` (holds `mod_magnet` [V]; the other modules are in `lighttpd` or built in [V]), `lighttpd-mod-openssl`, `libusb-1.0-0`, `libatomic1` (added by the closure test of Task 17.6: the Homematic Manager's `node` needs `libatomic.so.1`), `ca-certificates`. apt adds 24 dependency packages (34 in total [V]). `lighttpd` and its two module packages are replaced by our rebuild (see "lighttpd" below).

**Version pin derived from openccu-lite (user requirement 2026-12-28).** The OpenCCU-Base version is not chosen on its own: it is the one the pinned openccu-lite release uses.
`versions.env` holds `OPENCCU_LITE_VERSION=3.0.2` (the tag `v3.0.2`), `LITE_COMMIT=d557b7775ed7a82ff6152197c4af3043ec2a08a0` (the commit, `git rev-parse v3.0.2^{commit}`; the tag is annotated and its tag object `6c1ec229` is not the value to pin, otherwise
`verify_git_commit` fails), `EQ3_BASE_VERSION=3.89.16` and `EQ3_BASE_COMMIT=26b0a7782522ea932b212dab1b687ce9a34c471d`. `fetch-lite.sh` reads, from the fetched lite commit, `LITE-VERSION` (`BASE=`)
and `buildroot-external/package/openccu-base/openccu-base.mk` (`OPENCCU_BASE_COMPAT_VERSION`) and fails with `error: openccu-lite <ver> uses OpenCCU-Base <x>, versions.env pins <y>` unless
`BASE`, `OPENCCU_BASE_COMPAT_VERSION` and `EQ3_BASE_VERSION` are equal and `LITE-VERSION`'s `VERSION` equals `OPENCCU_LITE_VERSION`. `fetch-eq3.sh` fails unless the commit that tag `EQ3_BASE_VERSION` of `OpenCCU/OpenCCU-Base` resolves to equals `EQ3_BASE_COMMIT`.
The Task 10 refresh bumps `OPENCCU_LITE_VERSION`, `LITE_COMMIT`, `EQ3_BASE_VERSION` and `EQ3_BASE_COMMIT` together from the new lite `LITE-VERSION`, and the same two checks gate the pull request. The pin is not taken from the fork's
tag (`OPENCCU_BASE_VERSION = v3.0.2` names a fork tag; we do not fetch the fork, [V] `src/` is identical to tag 3.89.16).

**eQ-3 daemons.** Source: `OpenCCU/OpenCCU-Base`, commit `26b0a7782522ea932b212dab1b687ce9a34c471d` (tag 3.89.16),
fetched with git, commit verified, archived to `build/eq3-src-<commit>.tar` (same pattern as `scripts/fetch-occulited.sh`).
The licence is HMSL 2.0 with LGPL-2.1 for `libXmlRpc` and `libxmlparser` [V, `licenses/licenses.md`]. Activity [V]: last push
2026-12-28, release 3.89.16 on 2026-12-22, 38 open issues. The ADR gives the fork chain and why `homematicip/OpenCCU-Base` is not the pin.
Build: `Containerfile.eq3` on the build host's architecture, cross compiling with the Debian cross gcc exactly as
`Containerfile.bmcond` does (same `DEBIAN_IMAGE`, same snapshot, `trixie-security` source), running the trial's command
[V]: `cmake --preset aarch64-linux-gnu` (amd64: the native preset) `-DDEPLOY_TO_REPO=OFF -DBUILD_DEFAULT_COMPONENTS=OFF
-DBUILD_TCL_MODULES=OFF -DBUILD_RFD=ON -DBUILD_HS485D=ON -DBUILD_MULTIMACD=ON -DBUILD_CRYPTTOOL=ON -DBUILD_EQ3CONFIGCMD=ON
-DHAS_USB_SUPPORT=ON`, `cmake --build --target package`, `cmake --install --component runtime --prefix /usr`. `HAS_USB_SUPPORT=ON` matches lite's
`openccu-base.mk`. The stage fails on compiler warnings (as the bmcond stage does), checks `readelf -d` NEEDED against an
allowlist (libc, libstdc++, libgcc_s, libm, libssl, libcrypto, libusb-1.0, and the project's own libraries), and checks LOAD
alignment. Reproducibility: `SOURCE_DATE_EPOCH` = commit time; GCC replaces `__DATE__` and `__TIME__` with it (documented GCC
behaviour; the trial binaries carry the build date, `RFD 2.7.2 (Dec 28 2026)`, so this matters). Verified by building twice
and comparing sha256 [U], step 17.3. If `__DATE__` stays, the fallback is `-Wno-builtin-macro-redefined -D__DATE__=...` in
`CFLAGS`, still without a source patch. `crypttool.cfg` is not an install output of that component: it comes from the Base git `etc/config_templates/` (part of the non-ELF rule below). Install layout [V against `trial/out-arm64`, whose `bin/` and `lib/` correspond to these paths under the prefix]: `/usr/bin/{rfd,hs485d,multimacd,crypttool,eq3configcmd}` and
`/usr/lib/lib{elvutils,hsscomm,UnifiedLanComm,LanDeviceUtils,eq3config,XmlRpc,xmlparser}.so*`. Debian's merged `/usr` makes
`/bin/crypttool` and `/bin/eq3configcmd`, the paths `occulited` uses, resolve. `/usr/lib` is on glibc's default search path, so no
RUNPATH is needed [U, confirm with `ldd`-equivalent `readelf` in the test]. Runtime needs glibc 2.38 or newer [V], met by 2.41.
No eQ-3 patch is planned. `patches/eq3/` exists with a README only, so a later patch has an agreed place and licence.

**Prebuilt non-ELF eQ-3 parts: one rule.** The image gets exactly the paths that openccu-lite takes from OpenCCU-Base, no hand-written list. `fetch-lite.sh` extracts
`buildroot-external/package/openccu-base/openccu-base-paths.txt` from the pinned lite commit (format: one path per line, a path matches itself and everything below it, `regex:` lines are Python regular
expressions matched at the start of the path, `#` comments). `scripts/fetch-eq3.sh` applies it to the pinned Base tree (`git archive` filtered by the same rules, in Python, in `scripts/eq3_paths.py`) and fails when a line names nothing (as lite's `prune_source.py` does).
Lite then installs only part of that set, as `openccu-base.mk` says. For the non-source part this is: `etc/` as it is, `firmware/` (including the HB device types, see "HB devices" below), `opt/HMServer/{HMIPServer.jar,HMServer.jar,coupling/,groups/}`, `opt/HmIP/`.
**Generated device types (`/firmware/{rftypes,hs485types}`).** openccu-lite builds with `-DBUILD_WEBUI_AND_DEVICETYPES=ON -DBUILD_HMSERVER=ON -DBUILD_HMIP_TOOLS=ON`; with the device types option, `src/devicetypes/GenerateDeviceTypes.cmake` runs `build-tools/bidcos-devicetype-strip` over `src/devicetypes/{rftypes,hs485types}` and writes `firmware/`. Our build takes the committed `firmware/` of the Base tag instead and does not enable these options. This is allowed only if the two are equal, and the review checked one file only (`rf_cfm_tw.xml`: the git copy is byte-identical to the strip output). Step 17.4 therefore runs `bidcos-devicetype-strip` on every `src/devicetypes/{rftypes,hs485types}/*.xml` of the pinned tree and requires byte equality with `firmware/`; differences are listed in `.kiro/specs/openccu-lite-container/evidence/userland-rebuild.md`. If any differ, the build switches to `-DBUILD_DEVICETYPES=ON` (the generator output wins, never a pre-staged file). `BUILD_HMSERVER` and `BUILD_HMIP_TOOLS` only copy assets that the non-ELF rule already takes from git (jars, `opt/HmIP`), so they stay off. The same check repeats at every refresh (Task 10).
**Intentionally absent:** lite's finalize step removes `etc/lighttpd/lighttpd_ssl.conf` and `etc/config_templates/hmip_networkkey.conf`; we do not ship either. Base `etc/config_templates` holds only `crRFD.conf`, `crypttool.cfg` and `log4j2.xml`, so the second is absent by source. `occulited` (`radio/run.go`) reads `hmip_networkkey.conf` and handles its absence as in 3.0.2 [V by the 3.0.2 image, which has none]. TLS for lighttpd is not used in container mode (`main.conf`).
**Not taken:** `opt/HMServer/pages` (the WebUI FreeMarker pages; only the four group pages that `occulited` reads come from the lite overlay) and `opt/HMServer/measurement` (diagram templates). They are not in lite's list, so they are not in ours.
Lite's file excludes `hb-*`, `hb_*`, `hbw-*`, `hbw_*` by one look-ahead, `(?!(?:[^/]+/)*(?i:hbw?)[-_][^/]*$)`, on four lines (`src/`, `firmware/`, the device pictures, `devdescr/`). It has two forms: three lines carry it as written, and the line for `src/` carries it with `devicetypes/` inside the group, `(?!(?:devicetypes/)?(?:[^/]+/)*(?i:hbw?)[-_][^/]*$)` (Base 3.89.16, lines 37, 44, 61, 62 of the path file). This design removes it on all four (user decision, see "HB devices" below): `fetch-eq3.sh` (through `scripts/eq3_paths.py`) deletes either form from the lines of lite's file and fails unless it finds exactly four lines with one match each (lite changed its filter: review). Everything else in the file is read, not re-typed. The sha256 of the four jars are pinned in `versions.env` as a second check
besides the commit [V values in evidence 4: HMIPServer.jar `383ca17a...`, HMServer.jar `a9db08b5...`, ESHBridge.jar `ac95ad5f...`, hmip-copro-update.jar `b46adc2f...`, identical to the 3.0.2 release rootfs]. The jars are Java bytecode for any architecture.
The `build-eq3.sh` step builds from the filtered `src/` and `CMakeLists.txt`, `cmake/`, `build-tools/`, `licenses/` that the same file lists, so the build sees what lite's build sees.
The serial library: not rebuilt; see the ADR. The jar holds 34 native libraries for other systems (ARM 32-bit, x86, PPC, FreeBSD, Solaris...), so the jar check is selective (section 9): only the two members an aarch64 JVM can load are checked.

**`crRFD.conf` and `Legacy.RemoveUnreachableClients` (explicit choice).** Upstream 3.89.16 (`etc/config_templates/crRFD.conf`, #535) sets `Legacy.RemoveUnreachableClients=false`, with the comment that ReGaHss loses the HmIP
states once a client is removed. The fork comments the line out, so HMIPServer's own default applies (a client is removed after 3 failed calls in a row). Decision: **the container does not set it**, like openccu-lite.
Reason: the upstream reason is ReGaHss, which the container does not have, and openccu-lite's guard text (`board/lite/hmip-clients-guard.sh`, D-131) gives the cost of `false` without ReGaHss: a client that is gone is kept and gets every event again, holding the
sender up for up to 30 s. Consumers are the classic-API clients registered by ioBroker `hm-rpc` and by `occulited`'s own subscriptions: with the default, a client that disappears (adapter restart, container stopped) is dropped after three failures and the
adapter re-registers on start; with `false` a stale entry stays. Implementation: `fetch-eq3.sh` applies `patches/eq3-config/0001-crrfd-no-remove-unreachable-clients.patch` (one line: the setting is commented out) to the extracted template and then runs the
check of lite's guard (`grep -E '^[[:space:]]*Legacy\.RemoveUnreachableClients[[:space:]]*='` finds nothing, else the build fails). If a new Base tag changes the context of the line, `patch` fails and the refresh stops. It is a configuration template, not a program; the change is published in this
repository under HMSL 2.0 (clause 3.2, see ADR). Mechanism [V, read in `occulited` source]: `occulited radio run` (called by `hmipserver.sh`) reads `/etc/config_templates/crRFD.conf` (`internal/radio/inputs.go`) and renders `/var/etc/crRFD.conf` at every start (`render.go` `CrRFDConf`, `run.go`); it adds only the node, the advanced flags and `Legacy.BindAddress`. `prepare.sh` and `image/` never touch the file. **There is no user override under `/data`.** A user who needs `false` must rebuild the image without the patch; an environment switch read by `occulited` would be a new occulited patch and is not planned. A smoke check reads `/var/etc/crRFD.conf` after start and fails if it holds an uncommented `Legacy.RemoveUnreachableClients` line. Revisit if the container ever bundles ReGaHss or a user report needs `false`.

**Java.** Options: Azul Zulu tarball (144 MB, pinned sha256 per arch, same 21.0.13.1 as 3.0.2, already 0x10000, own `legal/`)
or Debian `openjdk-21-jre-headless` 21.0.13.1+2 (all ELF 0x10000 [V], 195 MB plus nss, pcsc, lcms, jpeg, `ca-certificates-java`,
security updates through Debian). Chosen: Azul. Reason: the same bits that eQ-3's `HMIPServer.jar` was run with on the appliance
(the lite project pins it); smaller; no extra dependency tree. The cost is a separate pin to bump; the weekly refresh (Task 10)
checks the Azul metadata for a newer 21 build. `fetch-java.sh` downloads
`cdn.azul.com/zulu/bin/zulu21.54.201-ca-jre21.0.13.1-linux_{aarch64,x64}.tar.gz`, verifies the sha256 from `versions.env`
(values to be taken from Azul's metadata API and cross-checked against the extracted `opt/java-azul` of the 3.0.2 rootfs once,
step 17.4) and unpacks it to `opt/java-azul`, with `opt/java -> java-azul`. `hmipserver.sh` and `occulited`'s `detect.go` keep their paths.

**openccu-lite glue.** `scripts/fetch-lite.sh` fetches the lite repo at tag `v3.0.2` with git, verifies `LITE_COMMIT` in
`versions.env` (the commit, see the pin paragraph), runs the pin agreement check, and writes `build/lite-src-<commit>.tar` (git archive of `buildroot-external/overlay`, `buildroot-external/package/lite-bindlo`,
`buildroot-external/package/openccu-base/{openccu-base-paths.txt,rootfs-patches}`, `buildroot-external/board/lite/{ca-prebuilt.sh,hmip-clients-guard.sh,patches/lighttpd}`, `LITE-VERSION`, `.../openccu-base.mk`).
**Which overlay files are taken (review 3, finding 1).** The overlay has four directories, `base`, `base-openccu`, `RFD`, `lite`, that the appliance build merges in that order (later wins). `overlay/base` and `base-openccu` hold the Buildroot appliance: `etc/ld.so.cache`, `etc/ld.so.conf*`,
`etc/ssh/*` (including private host keys committed in the overlay), `etc/profile*`, `etc/fstab`, `etc/hosts`, `etc/hostname`, `etc/inittab`, `etc/init.d/*`, `etc/network/*`, `etc/chrony.conf`, `etc/sysctl.conf`, `root/.ssh`, `lib/udev/rules.d/*`, and `lite/usr/lib/systemd/*`. None of these may reach the image
(a Buildroot `ld.so.cache` would hide Debian's libraries). The rule is therefore an **include list, not an exclude list**: `scripts/lite-glue-paths.txt`, committed, one path prefix per line with the overlay directory in front (`base:etc/lighttpd/`; a prefix matches itself and everything below it). `fetch-lite.sh` applies it to the archive,
merges the matches in the order `base`, `base-openccu`, `RFD`, `lite` into **`build/lite-stage/`** (one directory, no architecture because it holds no ELF; links stay links) and **fails when a line matches nothing** (as lite's `prune_source.py` does for `openccu-base-paths.txt`). Initial content, from the paths that `image/`, `occulited` (`grep` over `internal/`) and the 3.0.2 tar use:
```
base:etc/lighttpd/                  base:etc/HMServer.conf          base:etc/rfd.port            base:etc/hs485d.port
base:etc/config_templates/InterfacesList.xml                        base:etc/config_templates/log4j2.xml
base:etc/config_templates/ntpclient base-openccu:bin/restoreBackup.sh                            base-openccu:bin/cronBackup.sh
RFD:etc/config_templates/rfd.conf   RFD:etc/config_templates/multimacd.conf                      RFD:etc/multimacd.conf
RFD:etc/crRFD.conf                  (link to /var/etc/crRFD.conf, as in the 3.0.2 tar)
lite:etc/lighttpd/                  lite:etc/hmipserver.default     lite:etc/config_templates/log4j2.xml
lite:etc/config_templates/rfd.conf  lite:opt/HMServer/pages/        lite:www/index.html
lite:usr/libexec/occu/lite-ca-certificates   lite:usr/libexec/occu/lite-classic-rpc-conf   lite:usr/libexec/occu/lite-starting-page
lite:usr/libexec/occu/lite-radio-gate        lite:usr/libexec/occu/lite-extension-dirs     lite:usr/libexec/occu/lite-addon-rc
lite:usr/libexec/occu/lite-addon-own         lite:usr/libexec/occu/lite-dhcp6              lite:usr/libexec/occu/lite-journal-persist
everything else of the four directories: not taken
```
Of the six `lite-*` scripts, `lite-addon-own`, `lite-dhcp6` and `lite-journal-persist` (the last row) are in the list only because `occulited` names their paths; `lite-addon-delay`, `lite-addon-payload` and `lite-journal-sync` are intentionally not taken (neither the container nor `occulited` names them; the list file says so in a comment block); step 17.1 (strace baseline, `tests/required-paths.txt`) confirms or removes each, and the file is final only after that step. `base-openccu/bin/createBackup.sh` is not taken: `image/usr/bin/createBackup.sh` is ours.
Where a name exists in two overlay directories the later one wins (`lite:etc/config_templates/rfd.conf` over `RFD:...`, `lite:etc/lighttpd/*` over `base:etc/lighttpd/*`), as in lite's build. `image-static.sh` adds a **negative check**: no `etc/ssh`, `etc/init.d`, `etc/ld.so.cache`, `etc/ld.so.conf*`, `etc/profile*`, `etc/fstab`, `etc/inittab`, `etc/network`, `root/.ssh`, `usr/lib/systemd/system/occu-*` and no `lib/udev/rules.d/*usbmount*` member in the tar.
Alternative considered: the release rootfs with a per-file sha256 manifest; rejected because it keeps
the 600 MB image download, `sfdisk`, `debugfs` and `podman unshare` in the build and ties every file to the Buildroot output. A third
option, owning copies of the glue in this repo, is possible later (it is Apache-2.0) but would fork the lighttpd configuration
from upstream releases; not chosen now. The lite repo is the same host `occulited` already comes from.
`libbindlo.so` is built from `bindlo.c` (Apache-2.0, one file) in `Containerfile.eq3` with the same flags (`-shared -fPIC -Wl,-z,max-page-size=65536`,
which makes alignment explicit) to `/usr/lib/openccu-lite/libbindlo.so`.

**Web files (`/www`).** Generated, not taken from an image: `Containerfile.www` (build-host architecture, output is the same for both
architectures, built once) runs the logic of the lite repo's `rootfs-patches/stage_lite_www.sh` on the filtered Base tree: `tclsh` (Debian `tcl` in the build
stage only), `python3`, `create_devdb_tcl.tcl` with a sorting `glob` and `utf82ansi.py`, plus the copies of device pictures, `stringtable_de.txt`
and `translate.lang*.js`. `stage_lite_www.sh` copies all of `src/webui/www/config/img/devices`; which files are present is decided by the same `openccu-base-paths.txt` after the HB look-ahead is removed (HB pictures and descriptions are in, see "HB devices"). The earlier claim that `occu-logo*.png` and `rssi-icon.png` are filtered there was wrong: neither name appears in lite's files (`git grep` at `d557b77`). They are not in the file list of
`/www` (only the device pictures, the descriptions, the two scripts' output, the translations and the stringtable are), so they do not reach the image; `image-static.sh` checks that no `occu-logo*` or `rssi-icon*` exists under `www/`.
Third-party icon licences of the HB pictures are covered by NOTICE (ADR). Check: `tests/www-manifest.txt` (path and sha256 per file, committed, no binaries)
is compared with the staged tree, and written once from the 3.0.2 release rootfs so the first run proves equality; differences are listed in
`.kiro/specs/openccu-lite-container/evidence/` and decided one by one. If generation cannot reproduce `DEVDB.tcl`, the fallback is to take the three generated non-ELF files
(`DEVDB.tcl`, `stringtable_de.txt`, the translations) from the 3.0.2 release with their sha256 pinned (non-ELF files are safe to take
from a release; ELF files are not) and keep the rest from source.

**HB devices (user decision 2026-12-28, settles review 3 finding 2).** Included: `firmware/rftypes/hb-*.xml` and `hbw-*` type definitions (96 files in Base 3.89.16 [V]; `rfd` and `hs485d` need them for homebrew BidCos devices; the optional BidCos use stays available, as the standing constraint "do not prune optional components" requires). The same removal of lite's look-ahead also brings in `src/devicetypes` HB files, so the byte check of step 17.4 covers them too.
The classic WebUI parts for HB devices are `config/devdescr` (89 HB description files in Base [V]), `config/img/devices` (71 HB pictures in `50/`, 96 in `250/` [V]) and `config/easymodes`. Whether anything in the container reads them [V, by `grep` and source reading, evidence 8]:
* `occulited`: `internal/devimg` reads `/www/config/devdescr/DEVDB.tcl` and maps a device type to the picture under `/www/config/img/devices/{50,250}` for the Status page's service messages; a type without an entry gets no picture, no error. **Read, so HB descriptions and pictures are included.**
* Homematic Manager: `deviceImages.js` (`CCU_IMAGE_BASE=/config/img/devices`, `CCU_DEVDB_PATH=/config/devdescr/DEVDB.tcl`) fetches both over HTTP from the CCU's URL, which `lighttpd` serves from `/www`. **Read, so included.**
* `config/easymodes`: not in lite's path list, not in `/www`, and no hit in `occulited`'s Go sources, the Manager's `deviceImages` code, `HMIPServer.jar`/`HMServer.jar` member names, or `image/`. The Manager ships its own easymodes data (`data/easymodes-2.7.1` in its package). **Not read, stays out** (it is not an HB-specific omission: lite never ships it).
* `rfd`, `hs485d`, `hmipserver`: read `/firmware`, not `/www` [U for `HMIPServer.jar` internals; no `devdescr`, `easymodes` or `img/devices` string in its member names, and the 3.0.2 image has no HB files at all and runs].
The HB pictures come from Icons8 and Flaticon (popcic) except `hb-lc-bl2-rd*.png` and `hb-cdl-6*.png` (Apache-2.0) [V, `licenses/licenses.md`]. This is not what decides inclusion. NOTICE names the icon licences and links Icons8 and credits popcic and Flaticon (ADR, licence section); the user reviews that text (open decision 5). `image-static.sh` checks that at least one `hb-*.xml` is in `firmware/rftypes`, `DEVDB.tcl` has an HB entry, and a picture of an HB device exists in `50/` and `250/`.
The `dualcopro_*.eq3` files exist only in the release rootfs (radio-module coprocessor firmware, out of scope, Requirement 4.2) and are not in Base, so they are simply absent.

**lighttpd (finding 1 of the review).** The release's lighttpd 1.4.85 carries `board/lite/patches/lighttpd/0001-post-without-content-length.patch`: a POST with neither `Content-Length` nor `Transfer-Encoding` is taken as an empty body instead of
answered with 411. Debian's lighttpd 1.4.79 answers 411. This is a service-interface difference: `tests/smoke-container.sh` sends bodiless POSTs through the API (`POST /system/v1/backup/run`, `/backup/prepare`) [V], and `curl -X POST` scripts and ioBroker/Manager calls do the same.
Options: (a) accept 411 and document it; (b) rebuild lighttpd from the Debian source package with the one patch; (c) let `occulited` or the gate Lua script add `Content-Length: 0`. (c) cannot work: the 411 is raised while the request headers are parsed (`request.c`), before `mod_magnet` or the proxy run.
Chosen: **(b)**, because the smoke tests already depend on the behaviour and (a) would change the interface that Requirements 5 and 7 clients use. `Containerfile.lighttpd` (build-host arch, cross for arm64 like `Containerfile.bmcond`): `apt-get source lighttpd=1.4.79-2` from the snapshot (`deb-src` line, source package sha256 from `Sources` verified by apt),
`patches/lighttpd/0001-post-without-content-length.patch` (taken from the pinned lite commit by `fetch-lite.sh`, sha256 in `versions.env` `LIGHTTPD_PATCH_SHA256`; applies to 1.4.79 with an offset of 78 lines [V, `patch -p0 --dry-run`]) added to `debian/patches/series`, version `1.4.79-2+occ1`,
`apt-get build-dep -a <arch>`, `DEB_BUILD_OPTIONS=nocheck dpkg-buildpackage -a<arch> -B -uc -us -d` (tests of a foreign-arch build cannot run; build dependencies are installed by `apt-get build-dep -a <arch>` first, hence `-d` only skips the host-side re-check). The three binary packages `lighttpd`, `lighttpd-modules-lua`, `lighttpd-mod-openssl` replace the downloaded ones in the userland stage; the stage checks that their `Depends` lines equal those of the snapshot packages (same source, so they must). Licence: lighttpd is BSD-3-Clause, patch Apache-2.0 (lite repo), Debian packaging files per `copyright`; the source is the Debian source package plus the patch (source offer, ADR).
[U: cross `build-dep` for arm64 on the amd64 host. Fallback: build the upstream tarball `lighttpd-1.4.79.tar.xz` (sha256 pinned) with the meson cross file for aarch64 and the same patch, install only the binary and the modules in use, and keep Debian's package metadata for the other files. If neither works the decision falls back to (a), which the user must accept explicitly.]
Other 1.4.85-only differences: step 17.7 diffs the options used by lite's `lighttpd.conf` and `modules.conf` against `lighttpd -tt` of 1.4.79 and lists every directive that 1.4.79 rejects or ignores in `.kiro/specs/openccu-lite-container/evidence/`; a smoke case `curl -X POST http://127.0.0.1:<port>/api/...` without a body expects a status that is not 411.

**Process model and paths (unchanged).** s6 services, the PTY, `OPENCCU_*` variables, `/data`, one uid, no capabilities, read-only root,
the backup format. The new base changes where files live, not how services behave.

## 3. Per-component sourcing

| Release rootfs component | New source | Why |
| --- | --- | --- |
| `rfd`, `hs485d`, `multimacd`, `crypttool`, `eq3configcmd`, their 7 libraries | Source build, `Containerfile.eq3`, Base commit `26b0a778` | Author's advice; 0x10000 by toolchain; builds on trixie for both architectures [V] |
| `SetInterfaceClock`, `hs485dLoader` | Not built | Not used by any service; add a CMake option later if needed |
| `tclsh`, `tclrega.so`, `tclrpc.so`, `lib/tcl8.6`, `usr/lib/tcl8.6/homematic` | Dropped | Only add-on CGI and a no-op line of `createBackup.sh`; add-ons out of scope |
| `HMIPServer.jar`, `HMServer.jar`, `ESHBridge.jar`, `hmip-copro-update.jar`, `groups/`, `legacy-parameter-definition.config`, `crrfd.fwfix` | Base tag, filtered by lite's `openccu-base-paths.txt` (section 2); sha256 of the jars pinned | Byte-identical to the release [V]; Java is architecture independent |
| nrjavaserial / jSerialComm libraries | Inside `HMIPServer.jar`, unchanged | 0x10000 and `dlopen` on 16 KiB [V]; checked by test on every build |
| `opt/HMServer/pages/*.ftl` (4 group pages) | `lite:opt/HMServer/pages/` of the glue list (section 2). The rest of `pages/` and `measurement/` of Base are not taken | HMSL-modified files that repo publishes; lite does not ship the WebUI pages |
| `opt/java-azul`, `opt/java` | Azul tarball, sha256 pinned | See section 2 |
| `usr/bin/occulited`, `usr/libexec/openccu-container/bmcond` | Unchanged (`Containerfile.occulited`, `Containerfile.bmcond`) | Already source builds, 0x10000 |
| `usr/lib/openccu-lite/libbindlo.so` | Source build of `bindlo.c` from the lite repo | One C file; ELF must be built for the new libc |
| `lighttpd` 1.4.85 and modules | Debian source package `lighttpd` 1.4.79-2 rebuilt with the lite POST patch (`Containerfile.lighttpd`), packages `lighttpd`, `lighttpd-modules-lua`, `lighttpd-mod-openssl` | Needs the patch for bodiless POSTs (section 2); `mod_magnet` in the lua package [V]; other version gaps are risk R2 |
| `/etc/lighttpd/*`, lua scripts, `www/index.html` | `base:etc/lighttpd/`, then `lite:etc/lighttpd/` (wins), and `lite:www/index.html`, from the glue list; `occulited.conf`, `occulite-gate.lua`, `occulite-starting.*` come from the `occulited` repo `deploy/lighttpd/` (fetched with the occulited source) | Configuration, not ELF |
| `usr/libexec/occu/lite-*` scripts | `lite:usr/libexec/occu/` entries of the glue list: `lite-ca-certificates`, `lite-classic-rpc-conf`, `lite-starting-page` (called by `prepare.sh`) and the six that `occulited` names (list in section 2). The other 36 appliance scripts of that directory are not taken | Only what the container calls |
| `usr/bin/createBackup.sh` | `image/` copy, Tcl line removed, shebang `/bin/bash` | Bashisms; Debian has bash |
| `restoreBackup.sh`, `cronBackup.sh` | `base-openccu:bin/` of the glue list; line 1 `#!/bin/sh` is rewritten to `#!/bin/bash` by `fetch-lite.sh` (both scripts use `[[ ]]`, `/bin/sh` is dash; the build fails if line 1 was anything else) | `occulited` calls `/bin/restoreBackup.sh` |
| `triggerAlarm.tcl`, `updateAddonConfig.tcl` | not taken (Tcl, no `tclsh` in the image; ReGa and the add-on manager do not exist in the container) | nothing in the container or `occulited` names them |
| `etc/config_templates/crRFD.conf`, `crypttool.cfg` | Base tag `etc/config_templates/` (non-ELF rule); `crRFD.conf` patched to not set `Legacy.RemoveUnreachableClients` (section 2) | Base `etc/` holds only these two and `log4j2.xml` |
| `etc/config_templates/log4j2.xml` | `lite:etc/config_templates/log4j2.xml` over `base:` over the Base tag copy | Lite's copy is the one the 3.0.2 image has |
| `etc/config_templates/rfd.conf`, `multimacd.conf`, `InterfacesList.xml`, `ntpclient` | `lite:` or `RFD:` or `base:etc/config_templates/` of the glue list, later directory wins | `RFD` holds `rfd.conf` and `multimacd.conf`; `base` holds `InterfacesList.xml`, `ntpclient`; `lite` overrides `rfd.conf` |
| `etc/HMServer.conf`, `etc/rfd.port`, `etc/hs485d.port` | `base:` of the glue list | In `overlay/base/etc/`, not in the Base git tree |
| `etc/hmipserver.default` | `lite:etc/hmipserver.default` | In `overlay/lite/etc/` |
| `etc/multimacd.conf`, `etc/crRFD.conf` (link to `/var/etc/crRFD.conf`) | `RFD:etc/` of the glue list | In `overlay/RFD/etc/`; the link is in the 3.0.2 tar. The started services use `/var/etc/crRFD.conf` directly, so the link only keeps the old path valid |
| `/firmware/*` | Base tag `firmware/` through lite's path list **with its HB look-ahead removed** (section 2, "HB devices"): `hb-*`, `hbw-*` device types are included | User decision: BidCos stays usable for homebrew devices; not pruned otherwise (scope doc) |
| `/www/config/img/devices`, `devdescr/DEVDB.tcl`, `stringtable_de.txt`, `webui/js/lang` | `Containerfile.www` (lite's staging logic), HB pictures and descriptions included | Read by `occulited` (`devimg`) and the Manager (`deviceImages.js`); see section 2 "HB devices". `config/easymodes` stays out: nothing reads it |
| busybox applets | Debian coreutils, dash, bash, util-linux | Real implementations; closure test finds any gap |
| `curl`, `jq`, `openssl` CLI | Debian packages | `hmm.sh` needs them; not in slim |
| `libusb-1.0` | Debian `libusb-1.0-0` (+ `libudev1`) | Needed by `rfd` and `bmcond` |
| `ca-certificates`, prebuilt directory | Debian `ca-certificates` `.deb`, directory made by lite's `ca-prebuilt.sh` at build time | Same recipe as lite's build; section 2 |
| s6-overlay | Unchanged | |
| `/opt/hmm` | Unchanged (`make hmm`) | |
| `/VERSION` | Generated by `assemble-image.sh` from `versions.env`: `VERSION=$EQ3_BASE_VERSION PRODUCT=ova PLATFORM=ova VARIANT=lite LITE=$OPENCCU_LITE_VERSION`, same keys and order as the 3.0.2 baseline written in 17.1 (lite makes it with `board/lite/version-file.sh`) | `createBackup.sh` sources it and writes `VERSION=`/`LITE=` into the `.sbk` member `firmware_version` and the file name; hmipserver and the occulited version API read it. Missing it would change the `.sbk` |
| `/etc/config`, `/etc/shadow`, `/etc/localtime`, `/etc/timezone`, `/www/addons` | Links created by `assemble-image.sh` with the targets of `openccu-base.mk` `FINALIZE_TARGET`: `/etc/config -> ../usr/local/etc/config`, `/etc/shadow -> config/shadow`, `/etc/localtime -> config/localtime`, `/etc/timezone -> config/timezone`, `/www/addons -> /etc/config/addons/www` | Debian has no equivalent. `occulited` reaches `/etc/config/...` (`crRFDDataDir`, `rfd.conf`, `hmip_address.conf`, the classic-RPC htpasswd) and `prepare.sh` assumes `/etc/config` is `/data/etc/config`. The links replace Debian's own `/etc/shadow` and `/etc/localtime`; the guard allowlist (section 5) names them |
| `/etc/passwd`, `/etc/group` | Debian's files kept. Appended by `assemble-image.sh` from `image/etc/passwd.add`, `group.add` (written in 17.1 from the 3.0.2 baseline): **only** entries with uid/gid 8100 to 8114: the users `occulite` (8100), `rfd`, `hmipserver`, `multimacd`, `hs485d`, `hmlangw` (8110 to 8114) and the groups of the same names plus `certs` (8101) and `usbstorage` (8102) [V, 3.0.2 baseline]. The appliance daemons `chrony`, `dbus`, `sshd`, `hssled`, `eq3cfg`, `ssdp` (uids 100 to 105, which collide by number with Debian's `users` group 100) and the groups `raw-uart`, `eq3loop`, `mmd-*`, `clock` are **not** appended. An appended name or id that already exists in Debian's file fails the build instead of being skipped (the 8100 range is free in Debian) | Names appear as owners in lite scripts and in `occulited` (`root:www-data` htpasswd mode). Container mode runs under any uid and does not need these names; no account gets a shell or password. If 17.6 proves with a grep over `patches/occulited` and the lite scripts that no name is looked up, the append may be dropped; until then it stays |
| `/Image` (31.9 MB kernel), `/lib32`, `/usr/lib32` (16 MB), appliance leftovers (dbus, sshd, nfs, e2fsprogs, iptables, chrony, udev, fonts, kernel modules) | Dropped | Waste today [V]; not started |

`occulited` calls these absolute paths, which must resolve in the new image: `/bin/{crypttool,eq3configcmd,createBackup.sh,restoreBackup.sh}`,
`/opt/java/bin/java`, `/opt/HmIP/hmip-copro-update.jar`, `/usr/sbin/lighttpd`, `/etc/config_templates/*`, `/firmware/*`, `/www/config/*`,
`/etc/lighttpd/*`. `/bin/tclsh` is no longer there; `internal/system/cgi.go` is add-on only. A grep over the `occulited` 3.0.2 source finds no other `tclsh` call [V, reviewer]; one test of the add-on path in container mode (step 17.6) shows the answer when `tclsh` is missing. No `occulited` patch is planned; if the check finds a caller, the patch goes into `patches/occulited/` (GPL-3.0-only).

## 4. Build stages and order
All stages run on the build host's architecture; none runs target code. `make build ARCH=...` runs them in this order (independent ones may run in parallel):
1. **fetch** (host scripts, no container): `fetch-base.sh` (Debian root tar), `fetch-s6.sh` (existing), then `fetch-lite.sh` (lite repo, commit verified, writes `build/lite-src-<LITE_COMMIT>.tar`, extracts `openccu-base-paths.txt`), then `fetch-eq3.sh`. `fetch-lite.sh` also produces `build/lite-stage/` from `scripts/lite-glue-paths.txt` (section 2), so no later stage has to select overlay files. `fetch-eq3.sh` refuses to run unless that tar exists and re-runs the pin agreement check itself (`LITE-VERSION` `BASE`, `openccu-base.mk` `OPENCCU_BASE_COMPAT_VERSION`, `EQ3_BASE_VERSION`) from the files in it, through one shared function in `scripts/lib-pins.sh`; it then checks the tag-to-commit match, filters the Base tree by the paths file, and applies the `crRFD.conf` patch and guard. The Makefile target `eq3` depends on `lite`, so no target reaches the eQ-3 sources without the check. Both scripts' unit tests have the case "`EQ3_BASE_VERSION` differs from `BASE`". Also `fetch-java.sh` (Azul, sha256 verified), and the existing `fetch-bmcond.sh`, `fetch-occulited.sh`, `fetch-hmm.sh`.
2. **`Containerfile.eq3`**: cross build of the daemons and `libbindlo.so`, to `build/eq3-<arch>/stage/usr/...`.
2b. **`Containerfile.lighttpd`**: Debian source package `lighttpd` with the lite patch, cross built, `.deb` files in `build/lighttpd-<arch>/`.
3. **`Containerfile.userland`** (needs 2b): Debian packages as an unpacked delta (lighttpd packages from 2b), slim path filter, CA directory, to `build/userland-<arch>/stage/`.
4. **`Containerfile.www`**: `/www` once, to `build/www/stage/`.
5. **`Containerfile.bmcond`, `Containerfile.occulited`**: unchanged except that the build image and snapshot variables are renamed
   (`DEBIAN_IMAGE`, `DEBIAN_APT_SNAPSHOT`) and bmcond's runtime libusb is now provided by step 3 (its NEEDED allowlist is unchanged).
6. **`make hmm`**: unchanged.
7. **`scripts/assemble-image.sh`**: merges base tar, s6, `image/`, and the stage directories into `build/ctx-<arch>/image-rootfs.tar`.
8. **`Containerfile`**: `FROM scratch`, `ADD image-rootfs.tar /`, labels, env. The comment block and the `LABEL licenses` change; `PATH` loses nothing.
`SOURCE_DATE_EPOCH` for each stage is the commit time of its source, as in the existing stages.

## 5. Changes to `scripts/assemble-image.sh`
* The base input `-r` is `build/debian-base-<arch>.tar` (default). `scripts/fetch-release.sh` and the `OPENCCU_LITE_BASE_URL` variable are removed.
* Overlay directories become a repeatable `-x DIR` list instead of `-x/-y/-z`. Default order, later wins: userland, eq3, lite glue (`build/lite-stage`), www, java,
  bmcond, occulited, hmm, `image/`. The `replaced` set (members of the base that an overlay replaces) covers all overlay directories, not two. `test_assemble.sh` is updated for this.
* `DROP` no longer drops `var` wholesale. **Rule:** `assemble-image.sh` keeps only `var/lib/dpkg/status`, `var/lib/dpkg/status.d/*`, `var/lib/dpkg/info/*.list` and `var/lib/dpkg/info/*.md5sums`, so scanners see the package
  database; everything else under `var` (including `var/run` and `var/lock`, which are symlinks in the Debian base, `var/cache`, `var/lib/apt`, `var/log`, `var/tmp`) is dropped, so no `var/run -> /run` link or
  `var/lib/dpkg/{lock,updates,alternatives}` survives. `var` itself remains a 1777 directory. At run time the tmpfs on `/var` hides the database; this is accepted. `test_assemble.sh` has cases for `var/run` and `var/lock` as symlinks in the base (both dropped) and for the kept dpkg files.
* `usr/local` becomes a symlink to `/data`; `etc/hosts`, `etc/hostname`, `etc/resolv.conf` become empty files; setuid and setgid bits are stripped; `run`, `tmp`, `data`, `var` are 1777: unchanged.
  New: `etc/ssl/certs` becomes a symlink to `/var/etc/ssl/certs`, and Debian's `etc/lighttpd/conf-enabled` and `conf-available` are not carried (lite's `lighttpd.conf` does not include them).
* Prunes: the Debian packages' `usr/share/{doc,locale,man,info,lintian,bash-completion}` are filtered in `Containerfile.userland` (section 2, "Slim's path filter"), because `dpkg-deb -x` ignores slim's `path-exclude`.
  The base root itself (slim) is already filtered. `assemble-image.sh` does not prune docs again; `image-static.sh` checks the result. The old `lost+found zImage boot` prune is gone (no rootfs).
* New guard: the script lists every case where an overlay member replaces a file that a Debian package owns (known from the kept `var/lib/dpkg/info/*.list`), and `test_assemble.sh` checks the list against an
  allowlist (`etc/lighttpd/lighttpd.conf` and `modules.conf` of the lite glue, `etc/ssl/certs`, `etc/hosts`, `etc/hostname`, `etc/resolv.conf`, `etc/shadow`, `etc/localtime`, `etc/timezone`). An unexpected replacement fails the build.
* New in the script: write `/VERSION`, create the five links and append the service users (section 3). `test_assemble.sh` checks `/VERSION` content, the link targets and the passwd/group merge (skipped duplicates). `image-static.sh` checks the same on the tar.
* A new final check in the script: no ELF of another architecture than the target (a stale `lib32` would show here), so the failure appears in `make build`, not only in `make test-image`.

## 6. s6 services, `image/` scripts and patches
* **s6 service set unchanged.** `init-restore`, `init-prepare`, `occulited`, `lighttpd`, `hmipserver`, `bmcond`, `hmm` keep their `run` scripts, ordering and the `S6_*` environment.
* `image/etc/lighttpd-container/main.conf` includes `/etc/lighttpd/lighttpd.conf` from the lite overlay and sets `server.modules-dir` only if the check in step 17.7 shows that
  Debian's modules directory differs from `/usr/lib/lighttpd` (the Debian path is `/usr/lib/lighttpd` [V], the same as lite's, so expected: no change). `lighttpd.sh` runs `/usr/sbin/lighttpd -D -f ...`; add a `lighttpd -tt -f` configuration test to the smoke setup.
* `image/usr/bin/createBackup.sh`: shebang `#!/bin/bash`, the `tclsh ... rega system.Save()` line removed (it ran into `/dev/null` with ignored errors and did nothing without ReGa [V from the script]). The `.sbk` file list and layout must stay the same; checked by `tests/test_restore.sh` and the backup cases of the smoke tests, plus a comparison of the member list of a `.sbk` made by the old image (kept as `.kiro/specs/openccu-lite-container/evidence/` text) and the new one.
* `image/usr/libexec/openccu-container/hmm.sh`: `exec nice -n 10 /opt/hmm/bin/node ...` (section 12; the line is part of Task 17 only if the user accepts the recommendation).
* `hmipserver.sh`: no change (`JAVA_HOME=/opt/java/`, `LD_PRELOAD=/usr/lib/openccu-lite/libbindlo.so`, `java.io.tmpdir` on `/run`). `bmcond.sh`: no change.
* `entrypoint.sh`, `prepare.sh`, `lib.sh`: no logic change expected. `prepare.sh` calls `/usr/libexec/occu/lite-*`, which come from the lite overlay unchanged. The `ca-certificates` script calls `/usr/sbin/update-ca-certificates` only for user-added certificates; that exists in Debian.
* `Containerfile`: comments and `LABEL org.opencontainers.image.licenses` updated (ADR 0006); `ENV PATH` unchanged (`/command:/usr/bin:/bin:/usr/sbin:/sbin`).
* `patches/occulited/`: none expected. `patches/bmcond/`: unchanged. `patches/eq3/`: new directory with `README.md` only; `patches/eq3-config/` and `patches/lighttpd/` as above.
* `versions.env`: removed `OPENCCU_LITE_BASE_URL`; `OPENCCU_LITE_VERSION` (existing) is the only version variable; no `LITE_VERSION` is added. `LITE_REPO` and `LITE_COMMIT` are new. `3.0.2` is the occulited tag, the lite tag (`v3.0.2`) and the image version. Added: `DEBIAN_IMAGE`, `DEBIAN_MANIFEST_AMD64/ARM64` (full digests; today only prefixes are written in a comment), `DEBIAN_APT_SNAPSHOT` (replace the `BMCOND_*` names), `EQ3_BASE_REPO`, `EQ3_BASE_COMMIT`, `EQ3_BASE_VERSION=3.89.16`, `EQ3_JAR_SHA256_*`, `LITE_REPO`, `LITE_COMMIT` (the commit, `git rev-parse v3.0.2^{commit}` = `d557b777...`, not the annotated tag object), `LIGHTTPD_DEBIAN_VERSION=1.4.79-2`, `LIGHTTPD_PATCH_SHA256`, `JAVA_VERSION`, `JAVA_SHA256_AARCH64/X86_64`.  `fetch-lite.sh` checks that `LITE-VERSION`'s `VERSION` equals `OPENCCU_LITE_VERSION`.
* Makefile: `fetch` and `build` run the new stages; `fetch-release.sh` out (at the end of Task 17, step 17.10, after the baseline comparisons); new targets `eq3`, `lighttpd`, `userland`, `www`, `test-vm16k` (level 1) and `test-vm16k-full` (level 2); `make help` text updated.
* `patches/eq3-config/` (the `crRFD.conf` line) and `patches/lighttpd/` (README; the patch itself is taken from the lite commit and verified by sha256, the file is not copied into the repo); `patches/eq3/` stays README only.

## 7. Error handling and validation
Build-time operations (a failure stops the build, exit non-zero, message on stderr, no partial `build/ctx-<arch>/image-rootfs.tar`; the assemble script writes `.tmp` and renames, as today):
| Operation | Failure | Class | Caller sees |
| --- | --- | --- | --- |
| git fetch of Base, lite repo | network, commit not equal to the pin | fatal | `error: commit <x> != pinned <y>`; nothing is archived (same as `verify_git_commit`) |
| Azul download | HTTP error, sha256 mismatch | fatal | message with expected and actual sha256; the cached file is deleted |
| Debian base export | pull fails, per-arch manifest digest differs | fatal | message names image and digests |
| apt resolve/download in `Containerfile.userland` | package not in snapshot, version conflict | fatal | apt output; hint to check `DEBIAN_APT_SNAPSHOT` and `trixie-security` |
| package with unreviewed maintainer script | `package script sha256` not in `userland-scripts-reviewed.txt` | fatal | package, script and hash |
| apt would upgrade a package of the base | `Inst <pkg> [<old>]` in the simulation | fatal | package and both versions; hint to bump `DEBIAN_IMAGE` and `DEBIAN_APT_SNAPSHOT` together |
| version pin mismatch | `LITE-VERSION` `BASE`, `OPENCCU_BASE_COMPAT_VERSION`, `EQ3_BASE_VERSION` differ, or tag resolves to another commit | fatal | `error: openccu-lite <ver> uses OpenCCU-Base <x>, versions.env pins <y>` |
| `crRFD.conf` patch or guard | patch does not apply, or the template sets `Legacy.RemoveUnreachableClients` | fatal | file and line |
| lighttpd rebuild | patch does not apply, build-dep or build fails, `Depends` differ from the snapshot package | fatal | log; fallback in section 2 |
| CA bundle | `ca-prebuilt.sh` check fails (links, bundle, hashes) | fatal | its message |
| `openccu-base-paths.txt` entry | names nothing in the Base tree | fatal | the entry |
| eQ-3 build | compiler warning, NEEDED not in allowlist, alignment below 0x10000 | fatal | the warning or file; full log printed (as in bmcond) |
| www generation | `tclsh`/python error, empty `DEVDB.tcl`, manifest mismatch | fatal | file list of differences; `tests/www-manifest.txt` is only updated by hand with `make www-manifest` |
| assemble | missing input, unexpected shadowing, foreign-arch ELF | fatal | list of paths |
No new run-time error paths: the services and `prepare.sh` keep their behaviour (a missing binary makes the s6 service fail as today, and `init-prepare` failure ends the container with a message, `S6_BEHAVIOUR_IF_STAGE2_FAILS=2`). Logging: build scripts print to stderr and the build log; nothing is logged by the image for this change.
Input validation: every value in `versions.env` is required; a script exits with a message if a variable it needs is empty. Commits must be 40 hex characters; sha256 values 64 hex. Architecture is `amd64` or `arm64`, otherwise exit 2 (existing `to_docker_arch` rule).
Invariants and who enforces them: (1) "no setuid/setgid file" — `assemble-image.sh` strips, `image-static.sh` checks; (2) "no foreign-arch ELF and every arm64 LOAD alignment at least 0x4000" — `assemble-image.sh` rejects foreign ELF early, `tests/elf-align.py` through `image-static.sh` is the authority for alignment (it reads the final tar, so it also sees what a later change adds); (3) "pinned inputs" — each fetch script owns its verification, because only it knows the format (commit or sha256); (4) "one uid, no capabilities" — unchanged, enforced by the smoke tests.

## 8. Size estimate (unpacked, arm64; [U], from measured component sizes)
| Part | MB |
| --- | --- |
| Debian trixie-slim | 107 |
| Azul Zulu 21 JRE | 144 |
| Jars (HMIPServer, HMServer, ESHBridge, copro update) | 86 |
| Homematic Manager (`/opt/hmm`, own node) | 163 |
| occulited | 31 |
| `/firmware` (8.8 MB in the rootfs; HB device types add 96 small XML files, the coprocessor files are absent) | 8 |
| `/www` (with HB pictures and descriptions) | 10 |
| eQ-3 daemons and libraries, `libbindlo` | 4 |
| 33 Debian packages (lighttpd and two modules, curl, jq, openssl, libusb, ca-certificates and 24 libraries) with `--no-install-recommends`; sum of `Installed-Size` 20.5 MB on amd64 [V], before the doc/locale filter | 21 |
| s6-overlay, bmcond, scripts | 11 |
| **Total** | **585** |
Today: 664 MB (arm64) and 624 MB (amd64) [V, `podman images`]. Expected: arm64 about 585 MB (80 MB less), amd64 about 550 MB (the ratio today is 0.94). `/Image` (31.9 MB) and `lib32`/`usr/lib32` (16 MB) are gone either way. **Measured at the end of Task 17 (`podman images`, 2026-12-28): arm64 606 MB, amd64 580 MB**, against 664 MB and 624 MB before (58 and 44 MB less, not the estimated 80 and 74). The estimate was low mainly for the Homematic Manager, Zulu and the jars.

## 9. Test migration
| Test | Today | Change |
| --- | --- | --- |
| `tests/image-static.sh` | ELF machine check of `usr/bin/occulited`, `usr/bin/lighttpd`, `opt/java-azul/bin/java`, s6-svscan; bmcond, occulited licences | `usr/bin/lighttpd` becomes `usr/sbin/lighttpd`; add checks for the five eQ-3 programs and `libbindlo.so`; the ELF alignment check (below); the jar-embedded libraries; licence and source-offer files of the eQ-3 build and the lighttpd rebuild, Debian `PACKAGES.txt`, Azul `legal/`; no `tclsh`; no `/Image`; image has `var/lib/dpkg/status`; no `usr/share/man`, no `usr/share/doc/*/changelog*`; no `occu-logo*`, `rssi-icon*` under `www/`; at least one `hb-*.xml` in `firmware/rftypes`, an HB entry in `DEVDB.tcl` and an HB picture in `config/img/devices/{50,250}`; the negative list of the lite glue (section 2: no `etc/ssh`, `etc/init.d`, `etc/ld.so.cache`, `etc/profile*`, `etc/fstab`, ...); CA directory checks (section 2); `crRFD.conf` sets no `Legacy.RemoveUnreachableClients`; lighttpd version string `1.4.79-2+occ1` |
| new `tests/elf-align.py` | - | Reads the tar and parses ELF64 headers (magic, `e_machine`, `e_type`, program headers). **Rule for the tar proper:** every ELF member outside a jar must be the target machine (aarch64, or x86-64 for amd64) and, on arm64, every PT_LOAD must have `p_align` >= 0x4000 (fail below; warn for 0x4000 to 0xFFFF; count those at 0x10000 or more). amd64: machine type only. **Rule for jars:** `HMIPServer.jar` holds 34 native libraries for other systems [V], so a jar is not scanned as a whole. Only members whose path starts with an entry of an explicit list are checked, for the same machine and alignment rule: `native/linux/ARM_64/` and `Linux/armv8_64/` (arm64; `native/linux/x86_64/` and `Linux/x86_64/` for amd64). All other `.so` members of a jar are not checked and are printed as `not loadable on this architecture: <jar>!<member>` (count only). Names in the list are the two the JVM can load; a new directory in a future jar for the same architecture would be missed, so the test also fails if the jar has no member in the list (the library moved). Which of the two libraries the JVM actually loads is a separate check (R4) |
| new `tests/test_elf_align.sh` | - | Unit test with synthetic ELF headers and jars (zip): aligned 0x1000 (fails), 0x4000 (passes with warning), 0x10000 (passes), x86-64 ELF in an arm64 tar (fails), a jar with an x86 `.so` and a good ARM_64 `.so` (passes, x86 member reported as not loadable), a jar with a 0x1000 ARM_64 `.so` (fails), a jar with no listed member (fails); part of `make test` |
| new `tests/image-paths.sh`, `tests/required-paths.txt` | - | The absolute paths `occulited` and the `image/` scripts use (list in section 3) plus every command they run must exist in the tar with the right type; derived once by grep over the occulited sources and `image/`, kept in the repo; this is the closure test that finds missing Debian packages |
| `tests/test_assemble.sh` | synthetic release rootfs | Synthetic Debian-like base; overlay list; shadow guard; foreign-arch ELF; dpkg status kept |
| `tests/test_lib.sh`, `test_entrypoint_lib.sh`, `test_restore.sh` | shell libs | No change expected; `test_restore.sh` also covers the `createBackup.sh` change |
| `tests/make-sbk.sh` | calls `/bin/crypttool` of the rootfs | Calls the built crypttool from `build/eq3-<arch>/stage` or runs inside the image |
| `tests/smoke*.sh` | start the real image | No script change expected (paths inside the container are the same); amd64 full run in Task 17, arm64 on the VM and on the Pi in Task 7 |
| new `tests/vm16k/` | - | Section 11 |
| new `tests/www-manifest.txt` | - | Section 2 |
Order in `make test`: unit tests (no engine), then `make test-image ARCH=amd64` and `ARCH=arm64` (static, no engine). The existing process cap for tests applies (tasks.md working rules).

## 10. Risks and how each is checked
| # | Risk | Check |
| --- | --- | --- |
| R1 | apt cannot resolve against a foreign dpkg status; foreign-arch `podman export` fails | Step 17.2 builds arm64 on this amd64 host; fallback in section 2; unit: assert the delta contains no file that the base already has with different content except the allowlist |
| R2 | lighttpd 1.4.79 rejects a directive or module option of lite's 1.4.85 configuration; bodiless POST gets 411 | The rebuild carries the lite patch (section 2); `lighttpd -tt -f main.conf` in `Containerfile.userland` (amd64 native; arm64 on the VM); the directive diff of step 17.7; smoke case `curl -X POST` without body is not 411; the existing smoke POSTs; gate Lua script behaviour in `tests/smoke.sh` |
| R3 | A command or library the services need is missing on Debian (busybox applet, tool in the old rootfs) | `tests/image-paths.sh` closure list from grep; full smoke matrix on amd64; the one-off comparison of "files used" is `strace -f -e trace=execve` across a smoke run on the old image, recorded **before** `fetch-release.sh` is removed (step 17.1) as `.kiro/specs/openccu-lite-container/evidence/` text and compared with the new image's tools |
| R4 | `hmipserver` fails on glibc 2.41 or with Zulu on the 16 KiB kernel; the JVM picks a serial library that was not checked | VM level 2 (section 11); both serial libraries `dlopen` [V]; **named check:** `hmipserver` logs the library it extracts and loads at start; VM level 2 and Task 7 grep that line (`tests/vm16k/` expects `libNRJavaSerialv8.so` or `libjSerialComm.so` from `ARM_64` / `armv8_64`) and the final proof is the Pi in Task 7 |
| R5 | eQ-3 daemons not reproducible (`__DATE__`) | Build twice, compare sha256 (step 17.3), as done for bmcond (ADR 0003); if the macro stays, the fallback in section 2 applies |
| R6 | `/www` generation differs from the release (`DEVDB.tcl` order, filter) | `tests/www-manifest.txt` first run against the 3.0.2 rootfs; fallback in section 2 |
| R7 | Licence statements wrong or incomplete (HMSL, LGPL, Debian, Zulu) | NOTICE review by the user before the first image is published; `image-static.sh` checks that the licence files and source offers exist; open decision 5 |
| R8 | Upstream drift: Base `main` is active (471 commits ahead of the root repo) and pins move often | Pin by commit; refresh workflow (Task 10) bumps `EQ3_BASE_COMMIT` and jar sha256 together and reruns `make test`, `test-image` and the VM test |
| R9 | A 0x1000 ELF returns with a Debian or Azul update | `elf-align.py` fails the build; this is why the check is in `make test-image` |
| R10 | uid without passwd entry breaks a Debian tool (nss) | Existing smoke runs with uid 4711 [V today]; rerun in Task 17; Debian glibc nss behaves as the Buildroot one for a missing entry [U] |
| R11 | Debian packages ship maintainer-script effects we skip (alternatives, ld cache, users, `/var` directories) | `userland-scripts-reviewed.txt` (section 2) lists every script with hash and replacement; `ldconfig` cache is not needed because all libraries are in default directories; lighttpd `/var` use is tested with uid 1000 and 4711 |
| R12 | Cross-built eQ-3 binaries behave differently on a real radio module | Task 7 (hardware); until then only start/version checks on the VM |
| R13 | The build now needs four network sources; one outage blocks a build | Everything is cached under `.cache/` and `build/`; pins make a cached copy reusable; CI cache (Task 10) |
| R14 | OpenCCU-Base and openccu-lite versions drift apart (a refresh bumps one) | `fetch-lite.sh` and `fetch-eq3.sh` (shared `lib-pins.sh`; `eq3` target depends on `lite`) fail on mismatch; Task 10 bumps both and the checks gate the pull request |
| R15 | Cross build of the lighttpd source package fails or the patch no longer applies after a bump | Step 17.7; fallback in section 2; `LIGHTTPD_PATCH_SHA256` fails first when the lite patch changes |
| R17 | Release glue missing (`/VERSION`, `/etc/config` links, users) so `.sbk` or `/etc/config/...` paths break | `image-static.sh` checks each link and `/VERSION`; a restore/smoke case compares `.sbk` member names and the `firmware_version` content with the 3.0.2 baseline of 17.1 |
| R19 | Lite overlay files that clash with Debian or leak (Buildroot `ld.so.cache`, ssh host keys, `init.d`) reach the image | Include list `scripts/lite-glue-paths.txt` (a line matching nothing fails), shadow guard allowlist in `assemble-image.sh`, negative check in `image-static.sh` |
| R18 | Committed `firmware/` differs from the generated device types | Step 17.4 byte comparison with `bidcos-devicetype-strip`; fallback `-DBUILD_DEVICETYPES=ON` |
| R16 | `crRFD.conf` choice wrong for a user (needs `false`) | Documented in section 2. There is no `/data` override (`occulited radio run` renders `/var/etc/crRFD.conf` from the template at each start); a user needing `false` rebuilds without the patch; smoke check on the rendered file; revisit when ReGaHss or a user report appears |

## 11. Testing 16 KiB compatibility without the Pi
Feasible on an amd64 host without KVM [V, `qemu16k/`]. Debian trixie provides `linux-image-6.12.117+deb13-arm64-16k` (`CONFIG_ARM64_16K_PAGES=y`) and the standard 4 KiB arm64 kernel; `qemu-system-aarch64 -M virt -cpu max`
runs them under TCG. The kernel `.deb` files are pinned by snapshot URL and sha256 in `versions.env`; the host needs only the container engine, because the VM tools (`qemu-system-arm`, `e2fsprogs`) live in `tests/vm16k/Containerfile`
(trixie, digest pinned). Known gotchas [V]: `-cpu cortex-a72` prints nothing, use `-cpu max`; use `-serial file:` for non-interactive runs; `-nic none` avoids the missing `efi-virtio.rom`.
* **Level 0, static:** `tests/elf-align.py` (section 9). Engine-free, runs in `make test-image`, catches every file with alignment under 0x4000. It cannot catch other 16 KiB problems (hard-coded page size, `mmap` offsets).
* **Level 1, programs in the VM (`make test-vm16k ARCH=arm64`):** `tests/vm16k/run.sh` builds an ext4 image from the unpacked image tar with `mke2fs -d` (no root), boots the 16 KiB kernel with it on virtio-blk, runs an init script that `chroot`s into it as uid 1000 and prints the version of `rfd`, `multimacd`, `hs485d`, `crypttool`, `eq3configcmd`, `lighttpd -tt`, `java -version`, `occulited` version, `bmcond`, `/opt/hmm/bin/node --version`, `s6-svscan -h`, then a `dlopen` of the two serial libraries extracted from the jar. The serial log is parsed for a marker per program and `KernelPageSize: 16 kB` from `/proc/self/smaps`. Pass: all markers, no segfault. Expected duration: minutes (JVM under TCG).
  A control run with a binary known to have 0x1000 alignment must segfault, proving the VM detects the problem [V: the release busybox exits 139].
* **Level 2, the container services in the VM (best effort, Makefile target `make test-vm16k-full`, listed in section 6 and step 17.9):** run `entrypoint.sh` with a minimal engine-less setup (tmpfs for `/run`, `/var`, `/tmp`, a directory for `/data`), wait up to 15 minutes for `GET /api/meta/v1/version` through `lighttpd`, with `OPENCCU_RADIO=none`. TCG makes the JVM slow [U]; if the time limit cannot be met the level is documented as manual and Task 7 covers it. Not required for Task 17 to be done; level 1 is. **Result [V, evidence section 12]:** the services start and the API answers within seconds, but with `OPENCCU_RADIO=none` the JVM is not started, so the serial library log line of R4 is not seen; it stays with Task 7. The entrypoint needs pid 1 (the harness uses `unshare -p -f`).
* **4 KiB control:** the same scripts with the standard Debian arm64 kernel (`linux-image-6.12.x+deb13-arm64`) show that the one arm64 image runs on both page sizes [V, evidence section 12: kernel `linux-image-6.12.117+deb13-arm64`, same markers ok, the control binary runs].
* **Not used:** QEMU user mode (`-p` page size): not faithful for ELF loading.
* **Final proof:** Task 7 on the Pi 5, Phase 2 of `.kiro/specs/openccu-lite-container/notes/task7-minimal-test-plan.md` (start and web UI, no radio) before the hardware steps.

## 12. Process priority of the radio bridge (option evaluation, not implemented)
**Is it needed?** No measurement exists. The appliance sets `Nice=-15`, `LimitRTPRIO=99` and `OOMScoreAdjust=-900` for `multimacd` (a different job: a UART multiplexer for BidCos),
nothing for `hmipserver`; `bmcond` has no priority code [V, grep]. The user's concern is CPU spikes from GUIs (Homematic Manager inside the container, ioBroker admin in another container) while someone interacts. A bridge that mostly sleeps and wakes on
USB events gets a short wake-up latency under the CFS/EEVDF scheduler even on a busy core (reasoning, not measured), and a Pi 5 has four cores. So the likely effect of a raised priority is small, and the CPU weight between containers matters more than nice.
**Mechanisms in the order the user set, with what was measured on this host (Podman 5.7.0, cgroup v2, rootful and rootless):**
1. **CPU weight between containers.** Each container is its own cgroup; `nice` is only compared inside one cgroup, so it cannot help against ioBroker.
   * `podman run --cpu-shares N` (rootful) [V]: default weight 100; 512 gives 59, 1024 gives 100, 2048 gives 174, 4096 gives 303.
   * `podman kube play` ignores `resources.requests.cpu` [V]: pod weight stays 100; `limits.cpu: "2"` sets only a CFS quota (`CpuQuota=200000`), which caps and does not prioritise.
   * A Quadlet `.kube` unit's `[Service] CPUWeight=` does not govern the pod [V]: the pod lands in `machine.slice/machine-libpod_pod_<id>.slice`, outside the service cgroup.
   * `podman pod create --cpu-shares N` [V] uses another conversion: 2048 gives 79 (below the default 100), 4096 gives 157, 10240 gives 391, 26214 gives 1000. A pod-level value needs the pod table, not the container table, and ioBroker pods are siblings under `machine.slice`.
   * A plain Quadlet `.container` with `PodmanArgs=--cpu-shares=...` or `[Service] CPUWeight=` [U]: the container is created with `--cgroups=split`, so it should sit under the service cgroup and a service weight should apply hierarchically; a test of this shape was started and blocked, so it is not verified.
   * The user's other containers are `.kube` Quadlets (`.kiro/specs/openccu-lite-container/notes/environment.md`). A durable weight there needs a different deployment form (`.pod` + `.container` Quadlets, or a plain `.container` for the CCU, which needs no pod because it publishes ports and maps a device itself) [U]. Lowering the weight of the other pods has the same constraints and conversions.
   * `systemctl set-property` on the pod slice works at run time but the slice name contains the pod id and is not durable [V].
2. **Lower the GUI inside the container.** `exec nice -n 10 /opt/hmm/bin/node ...` in `hmm.sh`. Raising the nice value needs no privilege [V: uid 1000, `--cap-drop=ALL`, `nice -n 10 nice` prints 10]. It helps against `hmipserver` and the bridge in the same container, not against ioBroker. One line, no side effect on a quiet system.
3. **Raise the bridge: RLIMIT_NICE.** Rootful Podman, `--user 1000:1000 --cap-drop=ALL --security-opt no-new-privileges --ulimit nice=25:25`: `nice -n -5 nice` prints -5 and the process stays uid 1000; without the ulimit it fails with "Permission denied" [V]. Rootless Podman fails at container start (`error setting rlimit type 13: operation not permitted`, the user's hard limit is 0) [V]. Docker `--ulimit` [U]. The limit applies to every process of the container, not only the bridge. Real-time classes (`chrt`) need `RLIMIT_RTPRIO` [U]. The `bmcond` run script would use `exec nice -n -5 bmcond ...`; the later Go bridge could call `setpriority` itself under the same limit.
**Recommendation.**
1. Do not raise the bridge's priority by default. No `--ulimit`, no new documented requirement.
2. Add `nice -n 10` for the Manager (item 2): cheap, unprivileged, works rootless and rootful. Include in Task 17 (sub-step 17.9) if the user agrees.
3. Decide the CPU weight after measuring. The load measurement (Manager and ioBroker admin open while devices switch) is added to Task 7: record `cpu.pressure` (PSI) of the CCU cgroup and of the neighbours, and the bridge's scheduling delay from `/proc/<pid>/schedstat` (run delay per second) with and without load. If the bridge's delay stays under a few milliseconds (HmIP timing is tolerant to that [U]), stop. If not, document the weight for the deployment form the user actually uses; do not claim a `.kube` setting that was measured not to work.
4. `--ulimit nice=` plus `nice -n -5` for the bridge only if steps 2 and 3 are not enough, documented as rootful-only, with the per-container side effect noted.

## 13. Edge cases
* Foreign-arch pull when the host already has the other architecture's image of the same name: always pass `--platform` and use a unique image name prefix `occ-` and clean up (as the existing scripts do).
* A package that provides a file the overlay also provides (`/etc/lighttpd/lighttpd.conf`): the overlay wins by order, and the shadow guard lists it as allowed.
* `/var/lib/dpkg` kept in the tar but hidden by the tmpfs: scanners read the layer, not the running container; no service reads dpkg.
* The 3.0.2 `createBackup.sh` calls `tclsh`; the `.sbk` of the new image has the same members but no ReGa save; ReGa does not exist in the container, so nothing is lost.
* The kernel's `vm.mmap_min_addr` and 16 KiB pages: Java's heap and Go need no setting [U, covered by level 1].
* `S6_*`, `/run` exec and `/var` tmpfs rules are unchanged; Debian's `/var/run` and `/var/lock` links are dropped by `assemble-image.sh` (it keeps only the dpkg database files listed in section 5 under `var`), and `/run` is a 1777 directory; the entrypoint logic is unchanged.
* Merged `/usr`: Debian has `/bin -> usr/bin`. The tar merge must not replace those links by directories; `assemble-image.sh` emits members in order and `test_assemble.sh` has a case for a `bin` symlink in the base and `bin/...` members in an overlay (overlay members are written as `usr/bin/...` where the base has the link).

## 14. Requirement and spec changes
* Requirement 8.1 reworded as in the ADR. `design.md` (Components table, Key decisions table) and `tasks.md` and `tasks-done.md` (Task 7 note, new Task 17) are updated; ADR 0001 and 0002 carry a "superseded" notice.
* `docs/container-mode-scope.md` rows on "firmware" and "Tcl" stay valid; the Tcl row gets a pointer to this design.
* NOTICE and `scripts/` documentation are changed in Task 17, not now.

## 15. Decisions (settled by the user, 2026-12-28)
All ten decisions are settled with the answers below. Standing rule from the user: where OpenCCU and openccu-lite differ, follow openccu-lite; source code comes from the original upstream, not from forks. Items 5 and 6 to 8 keep a follow-up named in them.
1. **Pin `OpenCCU/OpenCCU-Base` as the eQ-3 upstream?** It is the maintained repository (tags, releases, eQ-3 staff commits) but GitHub marks it as a fork of `homematicip/OpenCCU-Base`, which has no tags and is 448 commits behind tag 3.89.16. **Settled: yes** (user, 2026-12-28; the tag is read from the openccu-lite pin, source from the original upstream). The version follows the pinned openccu-lite release (`BASE=`), checked at fetch.
2. **Java: Azul tarball (chosen) or Debian `openjdk-21-jre-headless`.** **Settled: Azul**, for size and the same build as the appliance; Debian's package gets security updates through base refreshes.
3. **Glue source: lite repo tag `v3.0.2` (chosen), or copies owned in this repo.** Owning them removes the dependency on `git.openccu-lite.de` for files, at the price of tracking upstream lighttpd changes by hand. **Settled: lite repo at the pinned commit** (`LITE_COMMIT`).
4. **HB device files (settled by the user, 2026-12-28):** `hb-*`/`hbw-*` device types in `firmware/`, and the HB descriptions and pictures in `/www`, are included, because `rfd`/`hs485d` need the first and `occulited` and the Manager read the others (section 2, "HB devices"). Open for the user only: the NOTICE wording for the Icons8/Flaticon pictures (item 5).
5. **Licence statements:** the NOTICE text for HMSL 2.0 (clauses 3.2, 3.3, 3.7, the competitor-hardware clause with HB-RF-USB-2 and bmcond), the Icons8/Flaticon attribution for the HB pictures, LGPL source offer, the lighttpd rebuild and Debian packages is for the user to review; this design is not legal advice. **Settled as a task:** the NOTICE text is written in Task 17 and reviewed by the user.
6. **Priority:** accept the recommendation in section 12 (no default raise; `nice -n 10` for the Manager; weight after measurement). **Settled: accepted** (user, 2026-12-28). And whether the CCU may be deployed as a plain `.container` Quadlet instead of `.kube`, if a CPU weight turns out to be needed.
7. **Level 2 VM test (services in the VM):** accept "best effort, manual if TCG is too slow". **Settled: accepted.**
8. **Task order:** Task 17 now and Task 7 after it (as set by the user), with the 16 KiB VM test as the gate before the Pi. **Settled: accepted.**
9. **lighttpd:** a rebuild of the Debian source package with the lite POST patch (chosen, adds a build stage) or accept 411 for bodiless POSTs (smoke tests and `curl -X POST` scripts would need `-d ''`). **Settled: rebuild with the lite patch.**
10. **`Legacy.RemoveUnreachableClients` (settled by the user, 2026-12-28):** not set, as in openccu-lite. openccu-lite has dropped ReGa (only an add-on, not expected with ioBroker), so upstream's reason for `false` does not apply. General rule from the user: behaviour decisions of this kind follow openccu-lite, because this is a container for openccu-lite.
## 16. Responses to the design review (2026-12-28)
| # | Finding | Response |
| --- | --- | --- |
| 1 | lighttpd POST patch | Addressed: option (b) rebuild with the patch (section 2 "lighttpd", Containerfile.lighttpd, R2, R15, open decision 9). Option (c) shown not to work; the patch applies to 1.4.79 [V]; smoke POSTs without body exist [V] |
| 2 | ELF check fails on the jar | Addressed: section 9 rule (listed members only, others reported, unit cases), Task 17.8 |
| 3 | Base file selection | Addressed: one rule from `openccu-base-paths.txt` (section 2); `pages` and `measurement` removed; filter source corrected; the `occu-logo`/`rssi-icon` claim removed and replaced by a check; HB exclusion default and conflict stated (open decision 4) |
| 4 | slim `path-exclude` | Addressed: explicit filter in `Containerfile.userland`, checks in `image-static.sh` |
| 5 | recommends | Addressed: command with `--no-install-recommends` and the explicit list; size row re-derived (21 MB) |
| 6 | packages already in base | Addressed: rule (a), fail on any upgrade, unit case |
| 7 | maintainer scripts | Addressed: table, `userland-scripts-reviewed.txt` format `package script sha256`, lighttpd `/var` use; `libc-bin` dropped from the text |
| 8 | CA bundle | Addressed: exact recipe with lite's `ca-prebuilt.sh`, stated as the single allowed execution, checks in `image-static.sh` |
| 9 | baselines vs 17.1 | Addressed: baselines written in 17.1, removal of `fetch-release.sh` moved to 17.10 |
| 10 | `var` conflict | Addressed: section 5 rule and section 13 text, `test_assemble.sh` cases |
| 11 | evidence location | Addressed: `.kiro/specs/openccu-lite-container/evidence/userland-rebuild.md`; ADR and design point to it |
| 12 | size sum | Addressed: 584 MB |
| 13 | `test-vm16k-full` | Addressed: section 6 and 17.9 |
| 14 | `LITE_COMMIT` | Addressed: the commit `d557b777...`, not the tag object |
| 15 | serial library check | Addressed: named check in R4 |
| new | user requirement: pin derived from the lite version | Addressed: section 2 "Version pin", `versions.env`, R14, error table |
| new | user requirement: `crRFD.conf` choice | Addressed: section 2, decision "not set", patch plus guard, R16, open decision 10 |

## 17. Responses to review 2 (2026-12-28)
| # | Finding | Response |
| --- | --- | --- |
| 1 | HIGH: `/VERSION`, `/etc` and `/www` links, passwd/group unaccounted | Addressed: rows in section 3, generation and links in section 5, checks in `image-static.sh`/`test_assemble.sh`, `.sbk` comparison, R17. passwd/group: Debian's plus the baseline service users until a grep proves them unneeded |
| 2 | MEDIUM: crRFD mechanism wrong | Addressed: section 2 states that `occulited radio run` renders `/var/etc/crRFD.conf` at each start and that no override exists; smoke check on the rendered file; R16 and open decision 10 corrected; ADR 11 aligned |
| 3 | MEDIUM: fetch order and pin check | Addressed: section 4 runs `fetch-lite.sh` first; `fetch-eq3.sh` needs its tar and re-runs the check (`lib-pins.sh`); `eq3` target depends on `lite`; unit case in both |
| 4 | MEDIUM: generated device types | Addressed: section 2 states the generator, adds the byte-equality check in 17.4 with the `-DBUILD_DEVICETYPES=ON` fallback, and says why the other two options stay off; R18 |
| 5 | NIT: install layout | Addressed: `--component runtime --prefix /usr`; `crypttool.cfg` from git `etc/` |
| 6 | NIT: two pin variables | Addressed: `OPENCCU_LITE_VERSION` only |
| 7 | NIT: lighttpd nocheck | Addressed: `DEB_BUILD_OPTIONS=nocheck`, `-d` |
| 8 | NIT: absent files | Addressed: stated in section 2 |

## 18. Responses to review 3 (2026-12-28) and the HB decision
| # | Finding | Response |
| --- | --- | --- |
| 1 | HIGH: lite overlay file selection, missing stage, wrong attributions, missing rows | Addressed: section 2 "Which overlay files are taken": include list `scripts/lite-glue-paths.txt` (a line matching nothing fails), result `build/lite-stage/` made by `fetch-lite.sh` (section 4); section 3 rows now name the overlay directory per file and add `etc/rfd.port`, `etc/hs485d.port`, `etc/multimacd.conf`, the `etc/crRFD.conf` link; negative check in `image-static.sh`, allowlist in section 5, R19; Task 17.5 updated |
| 2 | MEDIUM: HB exclusion contradicts the constraint | Addressed by the user's decision (brief addendum): HB firmware types included; HB WebUI parts included because `occulited` and the Manager read them (evidence 8); `easymodes` stays out because nothing reads it and lite never ships it. Implemented by removing lite's look-ahead on four lines, with a count check (section 2). The review's proposal to exclude pictures was not followed: pictures are read |
| 3 | NIT: garbled sentence | Fixed in section 6 |
| 4 | NIT: "and the others" | Fixed: only uid/gid 8100 to 8114; appliance accounts (uids 100 to 105) not appended; a name clash fails the build (section 3) |

## 19. Amendments found while building (2026-12-28)
See ADR 0006 "Amendments found while building" and `.kiro/specs/openccu-lite-container/evidence/userland-rebuild.md` section 11: `detect_radio_module` from upstream piVCCU (section 3 gains a row: `usr/bin/detect_radio_module`, `Containerfile.drm`), `libatomic1` in the section 2 package list, `sha256sum -s` rewrite in `restoreBackup.sh`, occulited's lighttpd drop-ins and catalog staged by `Containerfile.occulited`, `var/lib` mode 1777 in section 5, the negative check compared with Debian's own files, `tests/image-paths.sh` also checks the NEEDED libraries of every ELF file.
## 20. Amendments at the close of Task 17 (2026-12-28)
* **Stage directories and merge order (review 4, finding 3).** Base's non-ELF files (firmware, jars, config templates, data) are staged by `fetch-eq3.sh` to `build/eq3-data/stage/` (one tree for both architectures). The Azul tree is unpacked by `fetch-java.sh` to `build/java-<arch>/stage/opt/java-azul` with the link `opt/java -> java-azul`. `assemble-image.sh` overlays, later wins: userland, eq3 (built daemons and libraries), eq3-data, lite glue, www, java, bmcond, occulited, hmm, then `image/`. `tests/test_assemble.sh` has the case "lite-stage wins over eq3-data".
* **Look-ahead and scripts:** the two forms of the HB look-ahead and the six `lite-*` scripts are stated in section 2 and section 3; the shebang rewrite and the two Tcl scripts are rows of the section 3 table.
* **Removed:** `scripts/fetch-release.sh`, `OPENCCU_LITE_BASE_URL` and the helpers `select_asset`, `expected_sha256`, `verify_sha256` of `scripts/lib.sh` with their cases in `tests/test_lib.sh`.
* **16 KiB test:** `tests/vm16k/` (section 11) runs from `make test-vm16k ARCH=arm64`; results are in `.kiro/specs/openccu-lite-container/evidence/userland-rebuild.md` section 12.
## 21. Amendment 2026-12-29: runtime FROM debian:trixie-slim, built with BuildKit
User decision 2026-12-29, recorded in [ADR 0007](../../../../docs/adr/0007-buildkit-multistage.md). It replaces the "no target code, no QEMU" rule
(it was a design choice, not a user requirement; the user's rule is to develop and test on amd64).
* **Build.** One `Dockerfile` (`# syntax=docker/dockerfile:1`), `build/scripts/build-local.sh single|multi`, pins from `versions.env`
  through `build/lib/build-args.sh`. The compile and fetch stages (`eq3`, `lighttpd`, `bmcond`, `occulited`, `drm`, `www-gen`,
  `lite-glue`, `eq3-split`, `java`, `hmm`, `s6`) run on the build platform and cross compile, as in section 4.
* **Base and packages (replaces section 2, "Base and how packages get in").** Stage `runtime-base` is `FROM` the per-architecture
  manifest digest (`DEBIAN_MANIFEST_<ARCH>`) and runs `apt-get install --no-install-recommends` of the same request
  (`lighttpd lighttpd-modules-lua lighttpd-mod-openssl curl jq openssl libusb-1.0-0 libatomic1 ca-certificates`) from the
  `DEBIAN_APT_SNAPSHOT` sources, the three lighttpd packages as the `+occ1` files of stage `lighttpd`. The rule for packages the
  base already has stays: an `Inst <pkg> [<old>]` line of the simulation fails the stage. The base image's own apt sources are put back.
* **Maintainer scripts run** (replaces "Maintainer scripts do not run"); `userland-scripts-reviewed.txt` and `userland.py` are gone.
  Their effects that the container does not want are undone in the same `RUN`: `etc/init.d`, lighttpd's `rc?.d` and systemd links,
  `etc/lighttpd/conf-enabled` and `conf-available` are removed; everything under `/var` but the dpkg database
  (`status`, `status.d`, `info/*.list`, `info/*.md5sums`) is removed, as section 5 required. Slim's dpkg path filter applies by
  itself (real `dpkg` run), so the filter by hand is gone.
* **CA bundle (replaces the recipe).** `ca-certificates`' postinst writes `/etc/ssl/certs`; the stage moves it to
  `/usr/share/ca-certificates-prebuilt`, empties `/etc/ca-certificates.conf` and links `/etc/ssl/certs -> /var/etc/ssl/certs`.
  `lite-ca-certificates` uses it as before. `ca-prebuilt.sh` is no longer taken from the lite repository.
* **Users, links, modes (replaces the generation in section 5).** `groupadd`/`useradd` from `image/etc/{group,passwd}.add` (a clash
  fails); the links of section 3; `run`, `tmp`, `data`, `var`, `var/lib` 1777; no setuid or setgid bit; `/usr/share/licenses/debian/PACKAGES.txt`
  from `dpkg-query` (origin `base` or `added`). `etc/hosts`, `etc/hostname`, `etc/resolv.conf` stay as in slim (BuildKit bind-mounts
  them during `RUN`; the engine mounts its own at run time).
* **Assembly.** `build/lib/assemble-rootfs.sh` (stage `assemble`, build platform) writes only the delta: `/VERSION`, s6-overlay, the
  overlays in the order eq3, eq3-data, lite-stage, www, java, bmcond, occulited, drm, hmm, `image/`. It reads `runtime-base`'s root
  (mounted as data) for the merged-usr links, the package file lists (the allowlist guard stays: `etc/lighttpd/lighttpd.conf`,
  `modules.conf`) and the modes of existing directories. `runtime` is `FROM runtime-base` plus `COPY --from=assemble /delta/ /`, no `RUN`.
* **Checks.** No `verify` stage. `make test-image` exports the root (stage `rootfs-tar`, build platform) and runs `image-static.sh`
  (including `elf-align.py`) and `image-paths.sh`; the `/www` check runs in stage `www`. `image-static.sh` accepts a glibc
  `etc/ld.so.cache` that differs from slim's (apt's libc-bin trigger rebuilds it).
* **Labels.** `org.opencontainers.image.base.name=docker.io/library/debian:trixie-slim`, `org.opencontainers.image.base.digest` = the
  per-architecture manifest digest.
