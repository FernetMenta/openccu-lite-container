# ADR 0001: Use the release root filesystem as the image userland

Status: accepted (spike result, openccu-lite 3.0.2). Date: 2026-12-27. Decisions 2 and 5 are
refined by [ADR 0002](0002-supervisor.md) (supervisor, `/var` and `/usr/local` layout).
**Superseded in part by [ADR 0006](0006-debian-userland.md) (proposed, 2026-12-28): decision 1 (the release root
filesystem as the whole image), its "A Debian base is not used" reasoning, the 440/480 MB size figure and the
"not a normal Linux base image" consequence no longer apply.** The release rootfs has 4 KiB-aligned ELF files and
segfaults on 16 KiB kernels (Raspberry Pi 5). The userland becomes Debian trixie-slim plus eQ-3 daemons built
from source. Decisions 2 to 5 (no systemd, no uid 0, glue) and the amendments about runtime modes, `runAsUser`
and macvlan are not touched. Until ADR 0006 is accepted and implemented, this ADR describes the image as built.

## Context

The plan assumed a Debian base with the eQ-3 and openccu-lite binaries copied
in, and listed three risks: (1) the Buildroot-built binaries may not run on
Debian, (2) `occulited` may depend on systemd, (3) its radio detection relies on
kernel and sysfs devices.

## What the spike found (3.0.2, amd64 and arm64)

Release layout:

* `openccu-lite-x86_64-ova-<v>.zip` and `openccu-lite-aarch64-rpi4-<v>.zip` each
  hold one raw disk image. Partition 2 is an ext4 root filesystem (label
  `rootfs`, about 460 MB unpacked). It can be read without root with
  `debugfs -R "rdump / dir" image?offset=N`.
* The root filesystem contains everything: `rfd`, `multimacd`, `hs485d`,
  `occulited` (static Go binary), `lighttpd`, Azul Java at `/opt/java-azul`,
  `HMIPServer.jar` and `HMServer.jar` under `/opt/HMServer`.
* It is a glibc system (Buildroot 2026.11), the binaries are dynamically linked
  against its own libraries. `/usr/local` holds only `etc/`; the rest of the
  user data is created at first boot (userfs).
* All services are systemd units under `/usr/lib/systemd/system`.

Measured in a rootless Podman container (no `--privileged`, all capabilities
dropped, `no-new-privileges`):

* The stock `occulited` binary starts as the unprivileged `occulite` user
  (uid 8100) without systemd and answers `GET /api/meta/v1/version`
  (capabilities `auth`, `meta`, `rpc`, `system`; `keyserver_mode` is
  `KEYSERVER_LOCAL`). `tests/smoke.sh` checks this.
* It refuses to run as root by design ("this system runs it as the occulite user
  with the privilege helper"). The helper is `occulited helper --socket
  /run/occulite/helper.sock --group occulite`, run as root by
  `occulited-helper.service`.
* It listens on loopback only (`--listen` accepts loopback addresses only), so
  the web port needs `lighttpd` in front, as on the appliance.
* `lighttpd` takes its ports from systemd socket activation
  (`server.systemd-socket-activation = "enable"` in `lighttpd.conf`). The
  config includes `/etc/config/lighttpd/*.conf` last, which is the hook for a
  container-specific port and for turning socket activation off.
* `hmipserver` is started by a systemd unit whose preparation steps run
  `occulited radio prep|ready|stopped hmipserver` as root and write
  `/var/etc/crRFD.conf`, the JVM options and an environment file.

## Decision

1. **Use the extracted release root filesystem as the whole image**
   (`FROM scratch` + `ADD rootfs.tar`), minus the appliance's kernel image,
   `/boot` and `/firmware`. This removes risk 1 completely: the binaries run on
   the libraries they were built with, and a new release is a new tarball.
   A Debian base is not used. It would add a second set of libraries to keep
   compatible and gains nothing, since Java and all native programs ship with
   the release.
2. **Keep upstream's privilege split.** Run `occulited helper` as container root
   (which is the unprivileged host user in a rootless container) and `occulited`
   as `occulite`. No patch is needed for the "refuses root" check.
3. **Risk 2 is smaller than expected for the daemon itself, and open for the
   surrounding glue.** `occulited` runs without systemd. What still needs
   replacing is the glue the units provide: `sd_notify` readiness
   (`Type=notify`), journald logging (`--log text` works), runtime directories,
   `lighttpd` socket activation, and the `occulited radio prep` steps around
   `hmipserver`. The service-control backend (restart/stop of `hmipserver` from
   the UI through systemd) is the part that still needs a patch (task 6).
4. **Risk 3 is not yet tested** (needs the s6 services and a radio PTY). It is
   the first thing to verify in task 5/6. Task 5 tested the PTY and decided to keep
   bmcond: see [ADR 0003](0003-bmcond.md).
5. **No systemd in the image.** The units are used as the specification for the
   s6 services (task 4); they are not run.

## Amendment (2026-12-27): supported runtime modes

The target host runs **rootful Podman with unprivileged containers** (historically
because of macvlan, which the new container does not need), and other users run
rootless. The image must work in both, with no
`privileged`, no added capabilities and nothing running as host root. Decision 2
(helper as container root) therefore needs one of two forms, to be settled in task 4:

* **Mapped root:** `occulited helper` stays uid 0 *inside* the container, but the
  container uses a user namespace (`--userns=auto` in rootful Podman, the default
  in rootless mode), so container root is an unprivileged host uid. No host root.
* **No root at all:** patch or reconfigure the helper to run as a non-root uid.
  This needs the list of root-only operations (chown, `adduser`, `/etc` writes)
  from the helper and is a larger patch.

**Superseded by the "no uid 0" decision below. Earlier decision (user, 2026-12-27): mapped root.** All other containers on the target host
run as uid 1000, and only the old OpenCCU container needed root. For this image,
uid 0 inside a user namespace is accepted. Rootless mode (the recommended way, also on
the target host since macvlan is dropped) needs nothing extra: the user already has a
subuid range. Only rootful Podman with `--userns=auto` needs a range for the user
`containers` in `/etc/subuid` and `/etc/subgid`; the target host has none, so the
rootful example is optional there. A rootful Quadlet with explicit `UIDMap=`/`GIDMap=`
lines may work without it (untested). A no-uid-0 variant stays a possible later option.

## Amendment (2026-12-27): `runAsUser: 1000` expectation

The user runs every other container with `runAsUser: 1000` / `runAsGroup: 1000`
(rootful Podman, no user namespace) and expects the same for this image. Measured with
the 3.0.2 amd64 image as `--user 1000:1000 --cap-drop=ALL --security-opt no-new-privileges`:

* `occulited` starts and its meta API answers.
* `occulited helper` exits with "the helper must run as root".

So `runAsUser: 1000` works only if the helper is patched (or replaced) to run
unprivileged, with the root-only operations either done directly as uid 1000 on
volumes owned by uid 1000, or skipped where a container has no use for them
(hostname, network, users for confined add-ons). All services then share one uid, so
upstream's per-service users (`occulite` 8100, `hmipserver` 8111, `www-data`) lose
their separation; the container boundary remains.

**Decision (user, 2026-12-27): no process in the container runs as uid 0, ever.**
A container started by rootful Podman or Docker must have no root processes, for
security reasons. This replaces the "mapped root" option as the design target; mapped
root is not provided. Consequences for the tasks:

* The image runs every process as one unprivileged uid (default 1000, any uid given by
  `runAsUser` must work). No `su`/`setuid`, no user switching inside the container.
* Everything the image writes goes to a volume or the container layer (a tmpfs until 2026-12-29, see ADR 0002) owned
  by that uid: `/data` (replaces `/usr/local`), `/run`, `/var`, `/tmp`. The volume
  owner must match the uid; the docs say so, and the entrypoint fails with a clear message
  if `/data` is not writable.
* The supervisor must work without root (task 4 verifies s6-overlay in non-root mode;
  otherwise a different small supervisor).
* `occulited helper` is patched (or replaced) to run as the same unprivileged uid.
  The patch list is derived from the helper's root-only operations: file ownership
  changes, `/etc` writes, creating users for confined add-ons, hostname and network
  settings, the root-side `radio prep` steps. Operations that a container has no use for
  are disabled in container mode. Add-on confinement is not available in this mode.
* The rootful and rootless examples both use `runAsUser: 1000` semantics (Quadlet
  `User=1000`, compose `user: "1000:1000"`), with `--cap-drop=ALL` and
  `no-new-privileges`. Upstream's per-service users are not used in this mode.

## Amendment (2026-12-27): no macvlan by default

OpenCCU's docs mandate macvlan. For this image, with a USB radio and clients on a
bridge network, nothing requires it. Examples use a bridge network with published
ports (configurable, no port below 1024 needed). Macvlan is documented only if a
verified need appears (broadcast/multicast discovery, a dedicated LAN address).

## Consequences

* Image size is about 440 MB (amd64) and 480 MB (arm64), identical in content to
  what upstream tests. Weekly refresh builds only need to change
  `versions.env`.
* The image is not a "normal" Linux base image: no package manager. Extra tools
  (s6-overlay, bmcond) are added as static or self-contained files in later
  build stages.
* The eQ-3 files (HMSL) are in the image, so the NOTICE and the license labels
  matter (see NOTICE).

Update (task 6): the helper is gone in the container, see [ADR 0004](0004-container-mode.md).

## Open questions (tracked for the next tasks)

* How `occulited` decides the radio plan without udev/sysfs (task 6).
* Whether the Backup page's "Import and reboot" works as a process restart
  (task 3 follow-up, needs the s6 supervisor).
* Readiness: the unit comments say `occulited` sends `READY=1` over the systemd
  notify protocol once its API answers. Not verified outside systemd; an s6
  service can poll `/api/meta/v1/version` instead.

## Amendment (2026-12-29): no read-only root file system

The tmpfs mounts of this ADR are gone: the container uses the normal writable layer and clears `/run`, `/var` and `/tmp` at every start. See the amendment in [ADR 0002](0002-supervisor.md).
