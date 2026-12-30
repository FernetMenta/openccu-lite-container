# Equivalence of the BuildKit image with the previous image (2026-12-29)

Old: the images `localhost/openccu-lite-container:3.0.2-amd64` and `-arm64` (Makefile and `Containerfile.*` build, `FROM scratch`),
exported to `.cache/baseline/{amd64,arm64}.tar` and `.json` before anything was changed. New: `build/scripts/build-local.sh multi`
(builder `mybuilder`, docker-container driver, exit 0), then `build/scripts/export-rootfs.sh amd64|arm64`, then
`build/scripts/compare-rootfs.sh .cache/baseline/<arch>.tar .cache/out-<arch>/image-rootfs.tar` (member type, mode, uid, gid, link
target, size, sha256; mtimes ignored; a leading `./` ignored). Full reports: `.cache/compare-amd64-feat003.txt`, `.cache/compare-arm64-feat003.txt`.

The equivalence is functional (user decision 2026-12-29: `runtime` is the pinned `debian:trixie-slim` with the userland installed by
`apt-get`, so Debian's own install replaces the data unpacking). Every program of the project (eQ-3 daemons and libraries, `lighttpd`,
`java`, `occulited`, `bmcond`, `detect_radio_module`, jars, `/www`, glue, s6-overlay, `/opt/hmm`) is byte-equal to the old image.

## Result

| | amd64 | arm64 |
| --- | --- | --- |
| members old / new | 6595 / 6676 | 6589 / 6670 |
| removed | 1 | 1 |
| added | 82 | 82 |
| changed | 16 | 16 |

Both architectures show the same differences in the same groups.

## Differences and why

| Group | Members | Reason |
| --- | --- | --- |
| dpkg metadata of the installed packages | 66 `var/lib/dpkg/info/*.list` and `*.md5sums` added (33 packages), `var/lib/dpkg/status` changed | `apt-get install` writes the dpkg database; the old image carried a hand-patched `status` and no `info` files for the added packages. The `RUN` keeps `status`, `status.d` and `info/*.list`, `*.md5sums` only. |
| empty directories of the packages | 14 added (`etc/ca-certificates/update.d`, `etc/gss/mech.d`, `etc/ssl/private`, `usr/lib/cgi-bin`, `usr/lib/sasl2`, the krb5 plugin directory, example directories under `usr/share/doc`) | dpkg creates the directories of a package; the old data unpack dropped empty ones. |
| `dev/` added, `etc/hosts` removed, `etc/hostname` and `etc/resolv.conf` changed | 4 | BuildKit bind-mounts `/dev`, `/etc/hosts`, `/etc/hostname` and `/etc/resolv.conf` during a `RUN`; the layer keeps slim's content (the 14 byte hostname, 104 byte resolv.conf of the build) and no `etc/hosts`. The engines mount their own at run time, so nothing reads these. |
| `etc/ld.so.cache` | 1 | Rewritten by the libc-bin trigger when apt installs libraries. The new cache is a valid glibc cache (checked by `image-static.sh`). |
| `etc/gshadow` | 1 | The service groups were added with `groupadd`; the group `shadow` (gid 42) of Debian owns the file. `etc/passwd` and `etc/group` are byte-equal. |
| `usr/bin/chage`, `usr/bin/expiry`, `usr/sbin/unix_chkpwd` | 3 | Debian's group `shadow` (gid 42) is kept; the old assembler set every owner to 0:0. The modes have no setgid bit (checked). |
| `usr/share/licenses/debian/PACKAGES.txt` | 1 | Header line wording; the package lines are equal. |
| `SOURCE.txt` of bmcond, detect_radio_module, eq3, lighttpd, occulited | 5 | The texts named `make eq3`, `Containerfile.*` and `scripts/*.sh`; they now name the Dockerfile stages and `build/scripts/build-local.sh` (planned). |
| `SOURCE.txt` of hmm | 1 | The old baseline had two blank lines (lines 2 and 10) from an older script; the current text has none. |
| `usr/share/doc/occulited/patches/README.md` | 1 | A copy of `patches/occulited/README.md`, whose first line now names the Dockerfile stage instead of `Containerfile.occulited`. |

Image configuration (Env, User, Entrypoint, Cmd, Volumes, ExposedPorts equal; amd64, `docker inspect` of the new image against `podman image inspect`
of the old one): `WorkingDir` is `/` in the old image (buildah writes it) and empty in the new one (a container starts in `/` either way);
the label `io.buildah.version` (added by Podman to the old image) is missing in the new one, and the new image adds the labels
`org.opencontainers.image.base.name` and `org.opencontainers.image.base.digest` (manifest digest of the Debian base).

## Sizes

| | old | new |
| --- | --- | --- |
| amd64 image (`podman images`) | 580 MB | 585 MB |
| amd64 `image-rootfs.tar` | not measured | 579.8 MB |
| arm64 image | 606 MB | not loaded (multi builds are not loaded); `image-rootfs.tar` 605.9 MB |
| amd64 in docker | | 845 MB on disk, 248 MB content (layers: slim, the `runtime-base` `RUN` 19.3 MB, the `COPY` delta 490 MB) |

## Timings (this host, amd64, 2026-12-29)

* Cold single build amd64: about 7 minutes (FEAT-001 run).
* `build-local.sh multi` second run (cache of the first run partly kept): 5 min 21 s. The longest steps: `occulited` tests and build arm64 230 s and
  amd64 209 s, `eq3` compile arm64 146 s, `runtime-base` arm64 under QEMU 146 s, `lighttpd` package build arm64 55 s plus 112 s.
  The first multi run was lost when its shell ended (the process was a child of the tool call); its steps are in the cache.
* `export-rootfs.sh amd64` 11 s and `arm64` 13 s with a warm cache.
* `make test` (unit tests) 243 `ok` lines, exit 0. `make test-image` amd64: image-paths 134 entries, 914 ELF files, NEEDED libraries all present; arm64: 912 ELF files, all present.

## QEMU

`runtime-base` for arm64 is the only step that runs target code. The multi build log has `RUN` steps for `linux/arm64` only in
`runtime-base`; the other `linux/arm64` steps are `FROM`, `ADD` and `COPY`, and the compile stages show as `linux/amd64->arm64`
(cross compile on the build platform). The host had no binfmt entry for arm64; it was registered with
`docker run --privileged --rm tonistiigi/binfmt --install arm64` and the builder restarted (`docker buildx stop mybuilder`). The
entry stays until the next reboot.

## Function tests

* amd64, Podman 5.7.0, uid 1000, `bash -c 'ulimit -u 2000; ...'`, image `docker.io/library/openccu-lite-container:local` after `docker save | podman load`:
  `tests/smoke.sh` 43 ok, `tests/smoke-container.sh` 64 ok, `tests/smoke-hmm.sh` 27 ok, each exit 0, no failure line.
* arm64: `make test-vm16k ARCH=arm64` PASSED (all programs of the image run on the Debian 16 KiB page kernel, the 4 KiB kernel is the control).

## Podman as build engine

`podman build --target runtime` (Podman 5.7.0, build args from `build/lib/build-args.sh`) parses the heredoc `RUN` blocks and stops at
step 6 of 30: `ADD --keep-git-dir is not supported`. Podman is not a build engine for this Dockerfile.

## Lint
`/tmp/hadolint218 Dockerfile tests/vm16k/Containerfile` (hadolint 2.18.0, the CI version) with the final `.hadolint.yaml` (12 ignored rules, each with its reason in the file): exit 0. Without the extra ignores it reported DL3003, DL4006, DL3046, DL3009, SC2086, SC2016, SC2018, SC2114 and exited 1.

## Not verified

* arm64 smoke tests (the arm64 image ran in the 16 KiB VM only), Docker as the smoke runtime, uid 4711, a real radio module, `tests/smoke-radio.sh`
  (not part of this step's checks).
* `.github/workflows/ci.yml` (not run).
* A cold `multi` build from an empty cache in one run (the first run ended early, the second used its cache).
* Reproducibility between two builds on different hosts.
