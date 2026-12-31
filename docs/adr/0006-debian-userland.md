# ADR 0006: Debian trixie-slim userland, eQ-3 daemons built from source
Status: accepted (2026-12-28; the open decisions are settled by the user, see design section 15). Date: 2026-12-28. Supersedes
decision 1 of [ADR 0001](0001-userland-base.md) (release root filesystem as the whole image) and the parts
of [ADR 0002](0002-supervisor.md) that describe that root filesystem (`/var`, `/usr/local`, the
`lighttpd` paths and the size figures). Everything else in ADR 0001 to 0005 stays. The full design is
[design-debian-userland.md](https://github.com/FernetMenta/openccu-lite-container/blob/specs/specs/openccu-lite-container/designs/design-debian-userland.md).
**Amended 2026-12-29 by [ADR 0007](0007-buildkit-multistage.md):** decision 2 (userland unpacked as data, no `RUN` in a
target-architecture stage, `FROM scratch` image from one tar) is superseded: the image is built from one BuildKit `Dockerfile`, its
`runtime` stage is the pinned `debian:trixie-slim` of the target with the userland installed by `apt-get` (maintainer scripts run,
QEMU for a foreign architecture), and the links and service users of decision 12 are made there. The other decisions stand; file
names such as `Containerfile.*` and `scripts/*.sh` below describe the build as it was on 2026-12-28.
## Context
On the target host (Raspberry Pi 5, kernel 6.18 with 16 KiB pages) the arm64 image dies at once, exit 139,
even `/bin/sh`. The release root filesystem is a Buildroot system for 4 KiB pages: 621 of 810 ELF files have
LOAD alignment 0x1000 ([list](https://github.com/FernetMenta/openccu-lite-container/blob/specs/specs/openccu-lite-container/drafts/arm64-elf-alignment-3.0.2.txt), [result](https://github.com/FernetMenta/openccu-lite-container/blob/specs/specs/openccu-lite-container/notes/task7-minimal-test-plan.md)).
The openccu-lite author confirmed (2026-12-28): 4 KiB is Buildroot's arm64 default, he will not change it, no Pi 5
image is planned, and he advises against taking binaries out of the release image at all. He recommends
building the services from source for the container's own base. Debian's arm64 toolchain links with 0x10000.
User decisions (2026-12-28): base Debian trixie-slim; no dependency on forks, build the eQ-3 parts from the original
upstream; extra design and ADR; Task 7 postponed.
## Evidence that settled the open points (research, 2026-12-28)
**Original upstream of the eQ-3 sources.** `github.com/OpenCCU/OpenCCU-Base`, the base repository of the OpenCCU
project (Jens Maus, with eQ-3 staff as the main committers: `cn-eq3` 934, `jens-maus` 591, `gral-eq3` 342
commits). Tags 3.89.9 to 3.89.16, release 3.89.16 published 2026-12-22, last push 2026-12-28, 38 open issues.
The openccu-lite fork (`openccu-lite/OpenCCU-Base`, tag `v3.0.2`) differs from tag 3.89.16 (commit
`26b0a7782522ea932b212dab1b687ce9a34c471d`) only in `README.md` and one line of `etc/config_templates/crRFD.conf`;
`src/` is byte-identical. So the fork adds nothing we need.
GitHub marks `OpenCCU/OpenCCU-Base` itself as a fork of `homematicip/OpenCCU-Base` (eQ-3's repository, created
2025-10-30). That root has no tags and no releases, and the GitHub compare API reports it 448 commits behind
tag 3.89.16 (and `OpenCCU/OpenCCU-Base` main 471 ahead, 0 behind). It cannot give a pin for 3.89.16, so the
pin is `OpenCCU/OpenCCU-Base`. This is an open decision for the user (design, "Open decisions", 1).
**It builds on trixie.** `cmake --preset aarch64-linux-gnu` with `-DBUILD_DEFAULT_COMPONENTS=OFF -DBUILD_RFD=ON
-DBUILD_HS485D=ON -DBUILD_MULTIMACD=ON -DBUILD_CRYPTTOOL=ON -DBUILD_EQ3CONFIGCMD=ON -DHAS_USB_SUPPORT=ON
-DBUILD_TCL_MODULES=OFF` built `rfd`, `hs485d`, `multimacd`, `crypttool`, `eq3configcmd` and seven libraries for arm64
(cross, no QEMU) and amd64 (native) on the digest-pinned trixie build image, without compiler warnings. All arm64 results have LOAD alignment
0x10000. On a 16 KiB kernel in a QEMU VM they start (`RFD 2.7.2`, `multimacd 1.3.0`, `HS485D 1.5.1`, `crypttool 1.0.0`).
Needs `trixie-security` in the apt snapshot sources, packages cmake, make, pkg-config, python3, the cross gcc and
`libssl-dev`, `libusb-1.0-0-dev` for the target arch. Evidence: [userland-rebuild.md](https://github.com/FernetMenta/openccu-lite-container/blob/specs/specs/openccu-lite-container/evidence/userland-rebuild.md) (working files in `.agents/tasks/userland-rebuild/`).
**`HMIPServer.jar` and its serial library.** The four eQ-3 jars (`HMIPServer.jar`, `HMServer.jar`, `ESHBridge.jar`,
`hmip-copro-update.jar`) in the 3.0.2 release rootfs are byte-identical (sha256) to the files of tag 3.89.16 of
`OpenCCU/OpenCCU-Base`; they are architecture independent. The serial library is inside `HMIPServer.jar`
(nrjavaserial 5.2.1: `native/linux/ARM_64/libNRJavaSerialv8.so`; jSerialComm `Linux/armv8_64/libjSerialComm.so`),
is unpacked at run time into `java.io.tmpdir`, has no `NEEDED` entry and no versioned glibc symbol, has LOAD
alignment 0x10000, and `dlopen`s on trixie glibc 2.41 under a 16 KiB kernel. It is therefore not part of the
page-size problem and needs no rebuild. (Not checked: which of the two libraries the JVM picks on a real device; `hmipserver` logs it at start and Task 7 checks that line.) The jar also holds 34 libraries for other systems, so the page-size test lists the members it checks (decision 8).
**16 KiB test without the Pi is feasible.** Debian ships `linux-image-6.12.117+deb13-arm64-16k`; with QEMU
(`-M virt -cpu max`, TCG) and an initramfs it boots in about 2 s. The release's 0x1000 busybox segfaults there
(exit 139), the same failure as the Pi; static 64 KiB busybox, the trial-built daemons and both serial libraries run.
## Decision
1. **The userland is Debian trixie-slim**, pinned by index digest (the one the `bmcond` and `occulited` stages
   already use), with additional Debian packages from a pinned `snapshot.debian.org` date. The release root
   filesystem is no longer downloaded or used (supersedes ADR 0001, decision 1, and its "no Debian base" argument).
2. **No QEMU, no `RUN` in a target-architecture stage.** The target-arch trixie-slim root is exported with
   `podman create` and `podman export` (no execution); extra packages are resolved with apt against the target's own
   dpkg status with `--no-install-recommends` from an explicit package list, downloaded for the target arch and unpacked with `dpkg-deb -x` in a build-host stage.
   Maintainer scripts do not run; the build fails if a package ships a script that is not in `userland-scripts-reviewed.txt` (`package script sha256`), and fails if the
   download list holds an upgrade of a package the base already has (then base digest and snapshot date are bumped together). Slim's doc/locale/man filter is applied by hand after unpacking.
   The one program run on package data is `update-ca-certificates` (a shell script, on target-independent certificate files, through openccu-lite's `ca-prebuilt.sh`) to make the prebuilt CA directory; it is not a maintainer script and its result is checked. The result is merged by
   `scripts/assemble-image.sh` into the single tar the unchanged `FROM scratch` / `ADD` Containerfile uses.
3. **eQ-3 daemons are built from source** from `OpenCCU/OpenCCU-Base` at a pinned commit (tag 3.89.16), in a new build stage
   (`Containerfile.eq3`), cross compiled, no patches: `rfd`, `hs485d`, `multimacd`, `crypttool`, `eq3configcmd` and
   their libraries. `rfd`, `hs485d` and `multimacd` stay built and shipped, not started (Requirement 11). Not built:
   `SetInterfaceClock`, `hs485dLoader`, the Tcl modules.
4. **Prebuilt non-ELF parts come from pinned git sources, not from a release image:** exactly the paths of openccu-lite's `openccu-base-paths.txt` (applied to the pinned Base tree by our `fetch-eq3.sh`): the four jars, `/firmware`, `groups/`,
   `etc/` from `OpenCCU/OpenCCU-Base`, without the WebUI pages and measurement templates. **HB device files are included** (user decision 2026-12-28): `fetch-eq3.sh` removes the HB look-ahead from lite's path file on its four lines (`src/`, `firmware/`, pictures, descriptions) and fails if it does not find exactly four. The HB device types are needed by `rfd`/`hs485d`; the HB descriptions and pictures are read by `occulited` (`devimg`) and the Homematic Manager (`deviceImages.js`), so they are included; `config/easymodes` is not read by anything and stays out. Lighttpd configuration, the `lite-*` scripts the container calls, `restoreBackup.sh`,
   the group pages and `bindlo.c` come from the openccu-lite repository at tag `v3.0.2` (pinned commit; Apache-2.0, as
   `occulited` is already fetched) through an **include list** (`scripts/lite-glue-paths.txt`, `fetch-lite.sh` writes `build/lite-stage/`, a line that matches nothing fails): the lite overlay also holds Buildroot appliance files (`ld.so.cache`, ssh host keys, `init.d`, `profile`) that must not reach the image, and `image-static.sh` checks that none does; `/www` (device pictures, `DEVDB.tcl`, translations) generated by the openccu-lite
   `stage_lite_www.sh` logic from the pinned OpenCCU-Base source, with the exclusion list for non-reusable files.
   Each fetch verifies the commit id (git) or a sha256 (files) from `versions.env`.
5. **Java is the Azul Zulu 21 JRE tarball** (`zulu21.54.201-ca-jre21.0.13.1`, per-arch sha256 in `versions.env`), the
   same build as in 3.0.2, at `/opt/java-azul` with `/opt/java` linking to it. Not Debian's `openjdk-21-jre-headless`
   (same JDK version, but 195 MB plus nss, pcsc, lcms and others, against 144 MB).
6. **curl, jq, openssl, libusb, ca-certificates come from Debian packages; lighttpd is Debian's 1.4.79-2 source package rebuilt with one patch.** openccu-lite patches lighttpd 1.4.85 so that a POST without
   Content-Length is an empty body; Debian's answers 411, and the repo's own smoke tests send such POSTs. The patch (from the pinned openccu-lite commit, sha256 pinned) applies to 1.4.79 and is built in
   `Containerfile.lighttpd` (`lighttpd`, `lighttpd-modules-lua` for `mod_magnet`, `lighttpd-mod-openssl`). Fallback if the cross build fails: upstream tarball with meson; if that fails too, accept 411 only with the user's consent. The
   remaining 1.4.79 against 1.4.85 differences are checked by `lighttpd -tt` and the smoke tests.
7. **Tcl is dropped** (`tclsh`, `tclrega.so`, `tclrpc.so`, `lib/tcl8.6`). Only add-on CGI and the `rega system.Save()` line of
   `createBackup.sh` used it; add-ons are out of scope and the line did nothing without ReGa. The line is removed from our copy.
8. **Page size is enforced by a test, not by trust:** `make test-image ARCH=arm64` fails if any PT_LOAD of any ELF in the tar
   (ET_EXEC or ET_DYN) has alignment below 0x4000 or if a non-aarch64 ELF is in the tar; it reports every ELF below 0x10000. Inside jars only the members an aarch64 JVM can load
   (`native/linux/ARM_64/`, `Linux/armv8_64/`) are checked by the same rule; the other native libraries of `HMIPServer.jar` (x86, ARM 32-bit, PPC, BSD, Solaris) are listed as not loadable and ignored. The hardware test on the Pi 5 (16 KiB pages) runs the image. A QEMU VM test with Debian 16 KiB and 4 KiB kernels (`make test-vm16k`) was dropped on 2026-12-31: the static check covers its purpose.
9. **Process priority:** no raised priority for the bridge by default. Recommended order: measure under load (Task 7),
   `nice -n 10` for the Manager's node, a CPU weight for the CCU container where the deployment form allows it,
   `--ulimit nice=` only if measurements still show bridge delays (rootful only). Details in the design, section 12.
10. **The OpenCCU-Base pin follows the openccu-lite version.** `versions.env` holds `OPENCCU_LITE_VERSION`, `LITE_COMMIT` (the commit, not the annotated tag object), `EQ3_BASE_VERSION`, `EQ3_BASE_COMMIT`. `fetch-lite.sh` runs first and `fetch-eq3.sh` re-runs the same check from the fetched lite files (shared `lib-pins.sh`); both fail unless `LITE-VERSION`'s
    `BASE=` and `openccu-base.mk`'s `OPENCCU_BASE_COMPAT_VERSION` equal `EQ3_BASE_VERSION`, and the tag resolves to `EQ3_BASE_COMMIT`. The Task 10 refresh bumps them together.
11. **`Legacy.RemoveUnreachableClients` is not set in the container's `crRFD.conf`.** Upstream 3.89.16 sets `false` because ReGaHss loses HmIP states when a client is removed; the container has no ReGaHss, and with `false` a vanished client
    (ioBroker `hm-rpc` after an adapter restart) keeps receiving events and can hold the sender up for up to 30 s (openccu-lite D-131). Same result as the fork, chosen on purpose: a one-line patch (`patches/eq3-config/`) applied by `fetch-eq3.sh`, with a guard that
    fails if the line returns. `occulited radio run` renders `/var/etc/crRFD.conf` from the template at each start, so there is no `/data` override; a user who needs `false` rebuilds without the patch. Revisit if ReGaHss is ever bundled.
12. **Release glue is generated, not copied:** `/VERSION` (needed by `createBackup.sh` for `firmware_version`), the `/etc/config`, `/etc/shadow`, `/etc/localtime`, `/etc/timezone` and `/www/addons` links, and the service users appended to Debian's `passwd`/`group` are made by `assemble-image.sh` (design sections 3 and 5). The committed `firmware/` device types are checked against the generator output (design section 2).
Amended by [ADR 0008](0008-derived-inputs-and-release.md): the Debian base and the packages are no longer pinned (moving tag, current archive),
and the pins of the upstream sources are derived from the openccu-lite version instead of being kept in `versions.env`.

## Licence and NOTICE implications
* Until now the images contained eQ-3 programs only as unchanged files of the release. Now they contain eQ-3 programs
  **built by this project** from HMSL 2.0 source. `licenses/licenses.md` of the source: all files HMSL 2.0, except
  `libXmlRpc` and `libxmlparser` (LGPL-2.1), `src/webui` (Apache-2.0), kernel modules (GPL, not built).
  HMSL 2.0 (German text, not legal advice): 3.1 use on other hardware allowed; 3.2 modification allowed, modified
  source must be published under the HMSL; 3.3 distribution allowed if the recipient is bound and notices are kept;
  3.4 no reverse engineering of binary parts; 3.7 no extension to install, configure or operate competitors'
  hardware. No patch to eQ-3 source is planned; if one is needed it goes to `patches/eq3/` under the HMSL.
* NOTICE changes: (a) drop "downloaded from the official openccu-lite releases at build time"; the repository still holds
  no eQ-3 or openccu-lite binaries, the images do; (b) HMSL acceptance text stays and now also covers the built daemons;
  (c) source offer for the built eQ-3 programs and the LGPL-2.1 libraries (pinned commit, build files, `Containerfile.eq3`,
  `scripts/build-eq3.sh`); the LGPL libraries are linked dynamically and replaceable; (d) Debian packages: licences are the
  `/usr/share/doc/<pkg>/copyright` files (kept), written offer for the sources, the package list with source package names and versions
  is `/usr/share/licenses/debian/PACKAGES.txt`; (e) Azul Zulu (GPL-2.0 with Classpath Exception, `legal/` directory kept);
  (f) files from the openccu-lite repository: Apache-2.0 (the four `.ftl` group pages are HMSL-modified files that repository
  publishes); (g) of `src/webui` only the files on openccu-lite's path list are used (device pictures, descriptions, translations, stringtable), plus the HB pictures and descriptions that list leaves out. The HB pictures come from Icons8 (free licence, link to Icons8 required) and Flaticon/popcic (credit author and Flaticon), except `hb-lc-bl2-rd*` and `hb-cdl-6*` (Apache-2.0) [V, `licenses/licenses.md`]; NOTICE carries these attributions, and the user reviews the wording. `image-static.sh` checks that no `occu-logo*` or `rssi-icon*` file is in `www/`; (g2) lighttpd (BSD-3-Clause) is rebuilt: source offer is the Debian source package plus the patch (Apache-2.0, openccu-lite); (h) image label `org.opencontainers.image.licenses` gains `LGPL-2.1-only`
  (check the SPDX id against the file headers) and `GPL-2.0-only WITH Classpath-exception-2.0`.
* Requirement 8.1 (built "from the official openccu-lite release (rootfs)") changes to "built from pinned sources and
  artifacts listed in `versions.env`"; Requirement 8.2 stands.
* HMSL 3.7 (competitors' hardware) and the HB-RF-USB-2 through bmcond is a question that already existed; this change
  does not answer it and does not make it worse. NOTICE must not claim more than the text supports (open decision 5).
## Alternatives rejected
* **Keep the release rootfs and relink/patch it for 64 KiB:** 621 files, no sources for most, every update repeats it;
  the author advises against it.
* **`debian:trixie-slim` with `RUN apt-get` in the final image:** needs QEMU for arm64 on an amd64 build host; the repo
  builds without it.
* **debootstrap `--foreign`:** the second stage runs target binaries.
* **Build from `openccu-lite/OpenCCU-Base`:** a fork with no content difference; the user excluded forks.
* **Take the prebuilt aarch64 files committed in OpenCCU-Base `bin/aarch64-linux-gnu`:** 0x10000 but linked for a
  Buildroot-like libcrypto environment; the author's advice against prebuilt binaries applies.
* **Alpine/musl:** `hmipserver`'s serial library needs glibc.
## Consequences
* The image carries Debian's package set, so base refreshes change many files; the weekly refresh (Task 10) bumps the base
  digest, the snapshot date and the pins together.
* Image size drops by 58 MB on arm64 and 44 MB on amd64 (measured with `podman images`: 606 MB and 580 MB, before 664 MB and 624 MB; the estimate was 585 MB, design section 8). The dpkg database stays in the layer for scanners
  (`/var/lib/dpkg`), (until 2026-12-29 a tmpfs on `/var` hid it at run time; see the amendment of ADR 0002).
* Debian security fixes reach the image through base refreshes only; the Zulu JRE and the jars need their own pin bumps.
* A lighttpd rebuild (Debian source package plus one patch) must be repeated on every lighttpd update in the snapshot.
* Build inputs now include four git sources and the Azul CDN; each is pinned and verified. The build needs
  network access to GitHub, `git.openccu-lite.de`, `snapshot.debian.org` and `cdn.azul.com`.
* Tests that read release paths must be migrated (design section 9). Task 7 waits for this work (Task 17).

## Amendments found while building (2026-12-28, Task 17.6)
The first complete image run showed gaps that the design did not list. Each is a reviewed change; reasons are in `.kiro/specs/openccu-lite-container/evidence/userland-rebuild.md` section 11.
* `detect_radio_module` (Apache-2.0) is built from the original upstream `alexreinert/piVCCU` at commit `908d18fd` (`Containerfile.drm`, `make drm`). occulited runs it to probe the radio module; the release rootfs had it. Its directory tree equals tag v3.0.2 of openccu-lite's fork. NOTICE names it.
* `libatomic1` joins the explicit package list: the Homematic Manager's `node` needs `libatomic.so.1`.
* `libjemalloc2` joins the explicit package list: `hmm.sh` preloads it into the Homematic Manager (`OPENCCU_USE_JEMALLOC`, default on). The glibc arena cap `OPENCCU_MALLOC_ARENA_MAX` (default 2) is set in `entrypoint.sh` for every process.
* `fetch-lite.sh` rewrites `sha256sum -s -c` to `--status` in `restoreBackup.sh` (busybox option, rejected by GNU coreutils).
* `Containerfile.occulited` stages occulited's `deploy/lighttpd/*` and its catalog, which the release rootfs carried.
* `assemble-image.sh` makes `var/lib` mode 1777: Podman copies the image's `/var` into the tmpfs mounted there, and the unprivileged uid must be able to create directories in it. Docker does not copy; the mode is harmless there.
* The negative check accepts Debian's own `etc/ld.so.cache`, `etc/ld.so.conf*`, `etc/profile`, `etc/fstab` when identical to the base. `systemctl` stays absent: occulited ignores its failure.
