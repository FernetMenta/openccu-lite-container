# ADR 0007: One BuildKit multi-stage Dockerfile, runtime FROM debian:trixie-slim
Status: accepted (2026-12-29). Date: 2026-12-29. Supersedes decision 2 of [ADR 0006](0006-debian-userland.md) (userland unpacked as
data, no `RUN` in a target-architecture stage, final image `FROM scratch` plus one tar) and the parts of decision 12 that put the
links and the service users into the assembler. Everything else in ADR 0006 stays. Build guide: [docs/building.md](../building.md).
Amended by [ADR 0008](0008-derived-inputs-and-release.md): decisions 2 (pins in `versions.env`), 4 (digest and snapshot pins of the Debian base, the
upgrade guard) and 6 (`base.digest` label) no longer hold; the inputs are derived from the openccu-lite version and the Debian base moves.
## Context
The image was built by a Makefile that ran about 20 host scripts (`scripts/fetch-*.sh`, `scripts/build-*.sh`) and seven
`Containerfile.*` builds, copied each result to `build/` on the host and merged everything with `scripts/assemble-image.sh` into one
tar for a final `FROM scratch` Containerfile. The user's other project, `ioBroker.container-image`, builds with one BuildKit
Dockerfile (heredocs, build stages, `runtime`, `verify`), a `build/scripts/build-local.sh` with `single` and `multi` modes and
`build/lib/` helpers. The user asked (2026-12-29) to align this project with that scheme so both are maintained the same way.
## Decision
1. **One `Dockerfile` at the repository root**, first line `# syntax=docker/dockerfile:1`, `RUN <<'EOF'` heredocs, built with
   `docker buildx build` only. Host entry scripts live in `build/scripts/` (`build-local.sh`, `export-rootfs.sh`,
   `compare-rootfs.sh`, `www-manifest.sh`), code and data used inside stages or by unit tests in `build/lib/`. `scripts/`, the
   `Containerfile*` files and the host-side fetch and build steps are gone. The Makefile is a thin wrapper (`build`, `build-multi`,
   `export`, `test-image`/`verify`, `import`, `test`, `smoke`, `lint`, `www-manifest`, `clean`).
2. **`versions.env` is the only source of pins.** *(Replaced by ADR 0008: the inputs are derived.)* `build/lib/build-args.sh` passes each key the Dockerfile declares as `ARG KEY`
   (no default) as `--build-arg`; a declared key that `versions.env` lacks fails before the build. Downloads use
   `ADD --checksum=sha256:<pin>`, git sources `ADD --keep-git-dir=true <repo>#<commit>` plus a `RUN` that checks `git rev-parse HEAD`.
3. **Compile and fetch stages run on the build platform and cross compile** (`FROM --platform=$BUILDPLATFORM`): `eq3`,
   `lighttpd`, `bmcond`, `occulited`, `drm`, `www-gen`, `lite-glue`, `eq3-split`, the `java`, `hmm` and `s6` fetches, `assemble`.
4. **`runtime` is `debian:trixie-slim` of the target architecture** *(the digest and snapshot pins and the upgrade guard are replaced by ADR 0008: the base is the moving tag and apt reads the current archive)* (user decision 2026-12-29, as ioBroker's runtime is
   `node:<major>-trixie-slim`). The stage `runtime-base` is `FROM` the per-architecture manifest digest of `versions.env` and runs
   normal `RUN` steps: `apt-get install --no-install-recommends` of the userland package list from the pinned `snapshot.debian.org`
   date (maintainer scripts run; the rebuilt lighttpd `.deb` files of stage `lighttpd` replace Debian's; an upgrade of a base
   package fails), the service users and groups from `image/etc/{passwd,group}.add` (`groupadd`/`useradd`), the links
   (`/usr/local -> /data`, `/etc/ssl/certs -> /var/etc/ssl/certs`, `/etc/config`, `/etc/shadow`, `/etc/localtime`, `/etc/timezone`,
   `/www/addons`), the 1777 directories, no setuid or setgid bit, `/var` reduced to the dpkg database, and the prebuilt CA
   directory (the `/etc/ssl/certs` that `ca-certificates`' postinst wrote, moved to `/usr/share/ca-certificates-prebuilt`).
   `runtime` is `FROM runtime-base` plus one `COPY --from=assemble /delta/ /` (s6-overlay, the built binaries, jars, `/www`,
   the lite glue, `image/`, `/VERSION`); it has no `RUN`. For arm64 on an amd64 host only `runtime-base` runs under QEMU
   (binfmt_misc); that is accepted (development and tests run on amd64; arm64 is built once at the end and natively in CI).
5. **No `verify` stage** (the user's decision: there is no installer to check inside the image). The static checks
   (`tests/image-static.sh` with the ELF page-size check, `tests/image-paths.sh`) run on the exported file system (`make test-image`,
   stage `rootfs-tar`, a build-platform stage that mounts `runtime` as data, so no arm64 code runs for them). The `/www` comparison
   with `tests/www-manifest.txt` runs in the build (stage `www`).
6. **OCI labels** `org.opencontainers.image.base.name` (`docker.io/library/debian:trixie-slim`) and
   `org.opencontainers.image.base.digest` (the per-architecture manifest digest, set in stage `base-<arch>`), so the base refresh
   can compare the digest.
7. **Equivalence with the previous image is functional, not byte-equal.** The file list and checksums are compared with
   `build/scripts/compare-rootfs.sh`; differences are reported per group with a reason, function is shown by the smoke tests
   (amd64, Podman, uid 1000), the static alignment check of `make test-image` and the hardware test on the Pi 5 (arm64). The QEMU 16 KiB VM test that was part of this was dropped on 2026-12-31.
## Removed with decision 4
The data-unpacking userland stage and its helpers: `userland.py` (simulation parser, script listing, slim path filter by hand, dpkg
status patching, package list), `userland-scripts-reviewed.txt` (the maintainer-script guard), the use of openccu-lite's
`ca-prebuilt.sh`, the passwd/group merge, the base-tar copy, the `var` filter and the empty `etc/hosts`/`hostname`/`resolv.conf`
in the assembler. `build/lib/assemble-rootfs.sh` now builds only the delta; it keeps the overlay order, the merged-usr mapping,
the guard against replacing a file a Debian package owns (it reads `runtime-base`'s `var/lib/dpkg/info/*.list`), the setuid strip
and the foreign-ELF check, and copies the modes of directories that exist in `runtime-base` (COPY would replace them).
## Differences to ioBroker.container-image
1. Build configuration is `versions.env` (many pins), not `package.json`; `build-args.sh` replaces `build-config.js`.
2. All compile stages cross compile; only `runtime-base` needs QEMU for a foreign architecture (ioBroker's build runs its install under QEMU).
3. No `verify` stage; the static checks run on the exported root (`make test-image`).
4. A Makefile wraps the scripts (no npm scripts).
5. Extra helper scripts: `export-rootfs.sh`, `compare-rootfs.sh`, `www-manifest.sh`.
## Mapping of the old files
| Old | New |
| --- | --- |
| `Containerfile` | stage `runtime` of `Dockerfile` (on `runtime-base`) |
| `Containerfile.{bmcond,drm,eq3,lighttpd,occulited,www}` | stages `bmcond`, `drm`, `eq3`, `lighttpd`, `occulited`, `www-gen` |
| `Containerfile.userland`, `scripts/build-userland.sh`, `userland.py` | stage `runtime-base` (`apt-get install`) |
| `scripts/fetch-base.sh` | stages `base-<arch>`, `base`, `base-tar` |
| `scripts/fetch-s6.sh`, `fetch-java.sh`, `fetch-hmm.sh` | stages `s6`, `java`, `hmm` (`ADD --checksum`) |
| `scripts/fetch-lite.sh` | stages `lite-src`, `lite-glue`; logic in `build/lib/lite-glue.sh` |
| `scripts/fetch-eq3.sh`, `lib-eq3.sh`, `eq3_paths.py`, `check-devicetypes.sh` | stage `eq3-split`; files in `build/lib/` |
| `scripts/fetch-bmcond.sh`, `fetch-occulited.sh`, `fetch-pivccu.sh` | `ADD --keep-git-dir` in the stages `bmcond`, `occulited`, `drm` |
| `scripts/build-{bmcond,drm,eq3,lighttpd,occulited}.sh` | gone (the stage does the work) |
| `scripts/build-www.sh` | stage `www-gen` (generation), stage `www` with `build/lib/check-www.sh` (comparison), `build/scripts/www-manifest.sh` (`-m`) |
| `scripts/assemble-image.sh` | `build/lib/assemble-rootfs.sh` (stage `assemble`, delta over `runtime-base`) |
| `scripts/lib.sh`, `lib-pins.sh`, `lite-glue-paths.txt` | `build/lib/` |
| Makefile `fetch`, `lite`, `eq3-src`, `eq3`, `java`, `lighttpd`, `userland`, `www`, `bmcond`, `occulited`, `drm`, `hmm` | removed; `make build` runs `build/scripts/build-local.sh single` |
| `make test-image` | `make test-image` (exports the file system, runs the same two scripts on the tar) |
| `build/` output directory | `.cache/out-<arch>/` (`export-rootfs.sh`) |
## Evidence
Comparison with the previous image on amd64 and arm64, sizes, timings and what was not verified:
`.kiro/specs/openccu-lite-container/evidence/buildkit-equivalence.md`.
## Consequences
* Maintainer scripts of the userland packages run, so the image follows Debian's own install; the reviewed-script list is gone.
* The image keeps slim's layers; files the `runtime-base` `RUN` deletes (most of `/var`) still count in the base layer's size.
* Differences to the previous image on amd64 (2026-12-29): `var/lib/dpkg/info/*.list` and `*.md5sums` of the added packages and a
  real dpkg `status`; `etc/ld.so.cache` rewritten by the libc-bin trigger; `etc/gshadow` with the service groups; Debian's group
  ownership kept (`chage`, `expiry`, `unix_chkpwd` group `shadow`, the old assembler set 0:0); empty directories of the packages;
  `dev/` and the base's `etc/hostname`, `etc/resolv.conf` (bind-mounted during `RUN`, the engine mounts its own at run time), no
  empty `etc/hosts`; `PACKAGES.txt` header wording; the rewritten `SOURCE.txt` files. Binaries, jars, `/www` and the glue are equal.
* `image-static.sh` accepts a glibc `etc/ld.so.cache` that differs from slim's (it is rebuilt by apt's trigger).
* An arm64 build on an amd64 host needs binfmt_misc with QEMU.

## User sign-offs (2026-12-29)
* QEMU for the arm64 `runtime-base` stage on an amd64 host is accepted. The `FROM scratch` data-only unpack was not kept.
* Functional equivalence with the previous image is accepted, with the listed differences (dpkg metadata, empty package directories,
  `ld.so.cache`, `gshadow`, group ownership of three binaries, build-time `/etc` files, the SOURCE.txt texts, WorkingDir, two labels).
* No `verify` stage.
* Podman/buildah cannot build this Dockerfile (`ADD --keep-git-dir` is not supported). BuildKit only is accepted.
