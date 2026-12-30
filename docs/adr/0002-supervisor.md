# ADR 0002: s6-overlay as the non-root supervisor
Status: accepted. Date: 2026-12-27. Refines decisions 2 and 5 of [ADR 0001](0001-userland-base.md).
**Partly superseded by [ADR 0006](0006-debian-userland.md) (proposed, 2026-12-28):** the choice of s6-overlay, the
non-root operation, the service set and the tmpfs rules stand. What changes with the Debian userland: the sections that
describe the release rootfs (the `/var` contents and the "empty `var`" rule, which now keeps only the dpkg database files and drops the rest of `var`, including `var/run` and `var/lock`; `/usr/local`
as a link in "the release's tar"; the `lighttpd` 1.4.85 configuration, now Debian's 1.4.79 rebuilt with the lite POST patch, with the lite overlay's files; the
size figures; "the image has no passwd entry for 4711" is re-tested). `build/lib/assemble-rootfs.sh` keeps its adjustments (see [ADR 0007](0007-buildkit-multistage.md)).
## Context
The image runs several processes (occulited, lighttpd, HMServer.jar). It must run as one
unprivileged uid (any `--user`), with all capabilities dropped and no systemd (and, until 2026-12-29, with a read-only root file system; see the amendment at the end). Both Podman and Docker must work, for amd64 and arm64 without emulation.
## Decision
Use **s6-overlay 3.2.3.2** (the latest release, its SHA256 derived at build time since [ADR 0008](0008-derived-inputs-and-release.md), fetched by the Dockerfile stage `s6` with `ADD --checksum`),
started by a small entrypoint as the container uid. It needs no root and no setuid file once the
setuid bit of one helper is removed (below). No other supervisor was needed.
Services (`image/etc/s6-overlay/s6-rc.d/`): `init-prepare` (oneshot), `occulited`, `lighttpd`,
`hmipserver`, `bmcond` (longruns; `bmcond` stays down unless `OPENCCU_RADIO` is set, see
[ADR 0003](0003-bmcond.md)). `occulited` is ready when `/api/meta/v1/version` answers (its `sd_notify`
is not spoken by s6).
## Evidence (amd64, 3.0.2 image, `make smoke`)
With `--read-only --cap-drop=ALL --security-opt no-new-privileges`, tmpfs on `/run:exec`, `/var`,
`/tmp`, a named volume on `/data`:
* Podman 5 (rootless) and Docker 29.8.1 (rootful), `--user 1000:1000` and `--user 4711:4711`: every
  process (s6-svscan, s6-supervise, occulited, lighttpd, java; 16 processes) has real, effective,
  saved and fs uid equal to the run uid, and CapEff and CapPrm are zero.
* The image has no passwd entry for 4711. s6, occulited, lighttpd, openssl and java work without one.
  No nss_wrapper and no editing of `/etc/passwd`.
* `podman stop` and `docker stop`: 3.6 to 3.7 s, exit code 0. The 3 s is s6's kill grace
  (`S6_KILL_GRACETIME=3000`) for the services that ignore the first signal; the test limit is 10 s.
* Size: `s6-overlay-x86_64.tar.xz` 730 216 B, `aarch64` 660 320 B, `noarch` 7 128 B. Whole image 449 MB,
  of which s6 is about 6 MB (x86_64) or 11 MB (aarch64) unpacked.
* Static check for arm64 (`make test-image ARCH=arm64`): `occulited`, `lighttpd`, `java` and `s6-svscan` are
  `ELF 64-bit ARM aarch64`. Nothing was run for arm64 (no emulation).
## Things found on the way, and what the image does about them
* **`s6-overlay-suexec` ships setuid root.** With `--cap-drop=ALL` and without `no-new-privileges`
  the kernel honours the bit, the process becomes euid 0 for a moment and then dies with
  `unable to setgid to root`. That breaks "no uid 0, not even briefly". `build/lib/assemble-rootfs.sh`
  clears the setuid and setgid bit on every member, so the image has no setuid file and `/init`
  works with or without `no-new-privileges` (tested both ways).
* **`/run` needs `exec`** (`/run/s6/basedir/bin/init`). Podman's `--tmpfs` adds `noexec` by default,
  so the commands say `--tmpfs /run:rw,exec`. Directories `/run`, `/tmp`, `/var`, `/data` are mode
  1777 in the image, so a tmpfs or new volume mounted there is writable by any uid on both engines.
* **`/var` needs a tmpfs, mounted by the user.** The release has files under `/var`; the services
  write `/var/etc`, `/var/hm_mode` and others. An early idea (symlink `/var` to `/run/var`) failed on
  Podman: its automatic `/var/tmp` tmpfs for read-only containers creates `/run/var` as root with mode
  0755, so the uid could not write there. `/var` is now an empty 1777 directory; the entrypoint
  checks it and prints the flag to add if it is not writable.
* **`s6` preinit** wants `/var/run` to be a link to `/run` and cannot always create it, so
  `entrypoint.sh` creates it (as the container uid) before `exec /init`.
* **`/usr/local` is a symlink to `/data`** (made by the `runtime-base` stage of the Dockerfile; ADR 0007). The appliance's `/etc/config -> ../usr/local/etc/config` then lands on the volume.
  occulited works with it and logs the same `addon parents` warnings it logs for a root-owned
  `/usr/local`.
* `/etc/hosts`, `/etc/hostname`, `/etc/resolv.conf` were links into `/var/etc`; they are empty
  regular files so both engines can bind-mount over them.
* **lighttpd.** Upstream's config binds `:80` and `:443` and has `server.systemd-socket-activation =
  "enable"`. `/etc/lighttpd-container/main.conf` includes it and overrides with `:=` (a plain second
  assignment is refused); `modules.conf` there has the same modules and includes but listens on
  `OPENCCU_HTTP_PORT` (8080) and `OPENCCU_HTTPS_PORT` (8443) from `/run/lighttpd/ports.conf`, no IPv6
  socket. lighttpd runs in the foreground as the container uid, with no user switch.
* **TLS certificate.** The appliance's `S50lighttpd` makes `/etc/config/server.pem` (EC secp384r1, 3650
  days, key and certificate in one file, mode 0600) as root and `chgrp certs`. `prepare.sh` does the same as
  the container uid, if the file is missing or expires within a day, unless `server.pem.managed` or
  `server.pem.acme` exists. The file is on the volume and never printed.
* **hmipserver** (`HMServer.jar`, virtual devices) works unprivileged without the helper:
  `occulited radio run|prep|ready|stopped hmipserver` write only under `/run` and `/var`. It needs HmIP
  set to "none" (without a radio module `radio prep` refuses on purpose). Saving that choice ends with
  `stopping hmipserver: no init control` (no systemd), but stores it, so the service loops on `radio
  prep` every 10 s until it succeeds, then starts java. Measured: java listens on 127.0.0.1:39292 and
  occulited lists `VirtualDevices` with a subscriber within about 25 s of the change. Known noise: one
  `FileNotFoundException: /boot/VERSION` stack trace at start (caught; `/boot` is pruned from the image).
  Known risk: java's `-Xmx3840m` comes from the host's RAM and a container memory limit can kill it.
## Alternatives rejected
* systemd: excluded by decision.
* `tini` or a shell script: no readiness ordering and no ordered stop of several services.
* `supervisord`: needs Python, not in the release image. busybox `runsv`: not built into its busybox.
Update (task 6): TLS and port 8443 were removed again and the helper does not exist, see
[ADR 0004](0004-container-mode.md).

## Consequences
* The user must mount tmpfs on `/run` (with `exec`), `/var` and `/tmp`; the entrypoint says so when one is missing.
* No `HEALTHCHECK` yet (planned with the compose files, task 9).
* `S6_BEHAVIOUR_IF_STAGE2_FAILS=2`: a failed `init-prepare` (unwritable `/data`, bad port) stops the container
  with a non-zero exit code and a message in the log.
* Everything that needs root on the appliance is listed in
  [helper-root-operations.md](https://github.com/FernetMenta/openccu-lite-container/blob/specs/specs/openccu-lite-container/notes/helper-root-operations.md) for task 6.

## Amendment (2026-12-29): no read-only root file system

User decision (Task 22): the container runs on the engine's normal writable layer. There is no `--read-only`, no `--tmpfs` and no
`emptyDir` for `/run`, `/var` or `/tmp` in the commands, README, docs and tests, and it is not kept as an option. Users would
otherwise have to know and mount the tmpfs paths, which no comparable container needs. All other hardening stays: one unprivileged
uid (any `--user`), all capabilities dropped, `no-new-privileges`, no setuid or setgid file, volumes `/data` and `/log`.

Consequences:
* The writable layer keeps `/run`, `/var` and `/tmp` across a restart of the same container (restart policy, the restart after a restore
  or an import, `podman restart`). `entrypoint.sh` therefore removes their content at every start (not `/var/lib/dpkg`, not
  `/run/.containerenv`) and creates `/var/run` again. s6-overlay needs this: its preinit and `s6-rc-init` fail when `/run/s6`,
  `/run/s6-rc` or `/run/service` exist from the previous run. The PTY link, sockets, PID and lock files and the token files under `/run`
  go with it, and `init-prepare` creates what the services need. `/data` and `/log` are never touched.
* The `/run` needs `exec` rule of the section above no longer matters (the layer is not mounted `noexec`).
* `hmipserver.sh`'s background `radio ready` helper has a time limit and stops with java: a blocked helper kept s6-overlay's last
  stage waiting, so a restore never restarted the container (found by the new restart test, with and without the read-only root).
* The start check stays as a check that `/run` and `/var` are writable by the uid; its message no longer asks for a tmpfs.
* The point "The user must mount tmpfs" under Consequences is void.
* The tests (`tests/smoke*.sh`) run without the read-only and tmpfs flags, and restart the same container after a backup import and
  after `podman restart`.
