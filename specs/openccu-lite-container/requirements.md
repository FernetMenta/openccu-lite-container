# Requirements: openccu-lite container component

## Introduction

Today OpenCCU runs on the user's host (`pi-home.green`, Raspberry Pi 5, Debian 13, rootful
Podman with Quadlet) as a privileged root container that needs host kernel modules, the host's
`/lib/modules`, the udev socket and a macvlan network. The goal is an image of
[openccu-lite](https://git.openccu-lite.de/openccu-lite/openccu-lite) that runs as an
unprivileged container component, made of only what a CCU needs as a radio and API service.
It must be easy for other users to run with Docker Compose or Podman.

This spec consolidates decisions made during the planning session (2026-12-27). Evidence and
rationale are in `docs/` (ADRs, `architecture.md`, `container-mode-scope.md`) and next to this file (`notes/environment.md`, `evidence/`, `designs/`).
Where this spec and a doc disagree, this spec wins and the doc must be fixed.

## Terms

* **Device pairing** (Anlernen): connecting a Homematic device to the CCU. Done with Homematic
  Manager.
* **Client registration**: how an API client (ioBroker `hm-rpc` with daemon type openccu-lite,
  Homematic Manager) gets its API token: it shows a six-digit code, an administrator approves
  it on the Status page. openccu-lite's own docs call this "pairing"; this spec does not, to
  avoid confusion with device pairing.

## Requirement 1: No root, no privileges

**User story:** As an operator, I want no process in the container to run as root, so that a
container started by rootful Podman or Docker cannot act as root on the host.

**Acceptance criteria**

1. WHEN the container runs THEN every process SHALL have uid and gid of one unprivileged user
   (default 1000), with real, effective, saved and filesystem uid equal.
2. WHEN `--user` / `runAsUser` names any other uid (tested: 4711) THEN the container SHALL work
   the same.
3. The container SHALL work with all capabilities dropped and `no-new-privileges`, with the
   normal writable container layer (no `--read-only`, no tmpfs mounts needed), persistent state
   in the volume at `/data` and logs in `/log`. A read-only root filesystem is not a goal (user,
   2026-12-29: dropped for simplicity; it needed extra tmpfs mounts that users would miss).
4. The image SHALL contain no setuid or setgid file, need no `--privileged`, no `--device` other
   than the radio module's USB node, and no host kernel module.
5. IF `/data` is not writable by the uid, or `/run` or `/var` is not writable, THEN the container SHALL
   exit with code 1 and a message that names the cause and the fix.
6. It SHALL run both rootless and under rootful Podman or Docker.

## Requirement 2: A component, not an appliance

**User story:** As a user who runs ioBroker and only needs the CCU as a hardware layer, I want
only the parts I need, so that there is less to fail and to maintain.

**Acceptance criteria**

1. The container SHALL NOT provide: firewall management; network, DNS, host name or Wi-Fi
   settings; NFS/SMB/share backup targets; clock/NTP settings; SSH and root password
   settings; hardware pages (LED, buttons, HDMI, bootloader, voltage, S.M.A.R.T., kernel log);
   USB storage handling; appliance system update and recovery; journal and boot pages; the
   add-on manager; reboot and halt; factory reset (deleting `/data` replaces it); radio module
   (coprocessor) firmware flashing; TLS.
2. WHEN a dropped feature's API route is called THEN it SHALL answer a clear "not available
   in a container" status, and the web UI SHALL NOT show its page.
3. Dropped features SHALL do no background work and write no log lines (measured over a
   60 s window).
4. The container SHALL provide: HmIP radio connection and `hmipserver` control; backup create,
   download, upload, restore and import of an OpenCCU `.sbk` on the local volume; users,
   passkeys, OIDC, API tokens, HmIP local key mode; lite-rpc, XML-RPC, system and metadata
   APIs; the openccu-lite web UI.
5. WHEN a restore or import needs a restart THEN the container SHALL restart its services
   internally (supervisor, or exit with the engine's restart policy); no reboot button.

## Requirement 3: Radio, HmIP only

**User story:** As a user with an HB-RF-USB-2 (or an HB-RF-ETH), I want the container to talk
to my radio module without kernel modules on the host.

**Acceptance criteria**

1. The radio module SHALL be selected by `OPENCCU_RADIO`: `none` (default, virtual devices
   only, `HMServer.jar`), `usb:VID:PID` (HB-RF-USB-2 ids `10c4:8c07`, `10c4:8d81`,
   `10c4:8d91`, `10c4:8e4a`) or `eth:HOST[:PORT]` (HB-RF-ETH, default port 3008).
2. A userspace bridge SHALL connect the module to a PTY at `/run/openccu/raw-uart`,
   byte-transparently in both directions, with no CPU use while idle, reconnect after the
   module disappears and returns, and SIGTERM exit within one second.
3. The bridge SHALL have no listening socket and SHALL NOT detach a kernel driver from a USB
   interface unless explicitly enabled; with a driver bound it SHALL fail with a clear message.
4. `hmipserver` SHALL open the module directly through the PTY. A radio module SHALL NOT be
   shared by HmIP and BidCos: that needs `multimacd` and the `eq3_char_loop` kernel module,
   which a container cannot load. `multimacd` is never started.
5. In v1, `rfd` and `hs485d` SHALL NOT start or log errors while no BidCos module or gateway is
   configured. Their binaries and configuration paths SHALL stay in the image (Requirement 11).
6. Direct GPIO/UART modules are out of scope for v1.

## Requirement 4: Device firmware

**User story:** As a user, I want to update the firmware of my HmIP devices.

**Acceptance criteria**

1. Over-the-air firmware updates of paired HmIP devices SHALL work (driven from Homematic
   Manager or the system's firmware pages), with firmware files stored on `/data`.
2. Firmware updates of the radio module itself are not provided (Requirement 2.1).

## Requirement 5: Networking and clients

**User story:** As a user, I want ioBroker to connect over the container network, and the web
UI to be published through my reverse proxy if I want.

**Acceptance criteria**

1. The container SHALL serve plain HTTP on one configurable web port (default 8080, no port
   below 1024 needed) and SHALL NOT redirect to HTTPS. TLS is the reverse proxy's job.
2. No macvlan SHALL be required, except for setups with an HmIP-HAP or HmIPW-DRAP
   (Requirement 10); default examples use bridge networks. Publishing ports to the host is
   optional.
3. ioBroker `hm-rpc` with the `openccu-lite` daemon type (hm-rpc 4.3.0 or later; the user has
   4.3.3) SHALL connect over the container network, and its client registration (six-digit code approved
   on the Status page) SHALL be accepted from the container network's address range.
4. Classic RPC (XML-RPC on 2001/2010/9292, no login) SHALL be on by default, so existing classic
   instances keep working during migration, and SHALL be switchable off by a documented
   setting. Examples SHALL NOT publish its ports beyond the container network.
5. Behind a reverse proxy that terminates TLS, password login SHALL work. Passkeys are not
   required (user, 2026-12-27); the session cookie is not marked `Secure` behind a proxy, and
   this is documented.
6. An option SHALL switch authentication of the web UI and API off completely (like
   ioBroker's admin without login), for users who protect access elsewhere (container network,
   proxy). Login SHALL be on by default. If easy to implement, the web UI and the APIs/client registration
   SHALL be switchable separately. No permanent warning is shown while it is off; the start
   log and the docs say it.

## Requirement 6: Homematic Manager bundled

**User story:** As a user, I want device pairing, device configuration and direct links out of the box,
without installing another component.

**Acceptance criteria**

1. The image SHALL include Homematic Manager (from its official release package, checksum
   verified), reachable through the container's web port.
2. It SHALL connect to the interfaces through lite-rpc with a token, without a manual client registration step
   if feasible, and without root.
3. Add-ons other than Homematic Manager are not supported.

## Requirement 7: Migration from OpenCCU

**User story:** As a user of the OpenCCU container, I want to move to this container with my
devices and keys.

**Acceptance criteria**

1. An OpenCCU `.sbk` backup SHALL be importable into a fresh container with an empty `/data`.
2. The docs SHALL describe: take a fresh backup, keep the old container and its volume
   untouched as the way back, use the same radio module (HmIP identity is bound to it), never
   run old and new against the same module at the same time, and the one-way nature of the move.

## Requirement 8: Build, platforms and maintenance

**User story:** As a maintainer, I want reproducible images that follow upstream releases.

**Acceptance criteria**

1. The image SHALL be built for amd64 and arm64 from pinned sources and artifacts (the Debian
   trixie-slim root, the OpenCCU-Base source at the tag that the pinned openccu-lite release names,
   the openccu-lite glue files at the pinned commit, Azul Zulu JRE), each listed in `versions.env`
   with a verified commit or checksum. (Changed by Task 17, ADR 0006; before: from the official
   openccu-lite release rootfs.)
2. The repository SHALL contain no eQ-3 or openccu-lite binaries; `NOTICE` SHALL state the
   licences (HMSL 2.0 for eQ-3 parts, GPL-3.0 for occulited with a source offer when patched,
   AGPL-3.0 and HMSL for Homematic Manager, the bridge's licence) truthfully.
3. A weekly scheduled build SHALL check for new openccu-lite releases and base image updates,
   test, and publish multi-arch images to ghcr.io (assumption, not yet confirmed by the user);
   pre-releases never become `latest`.
4. Deployment examples SHALL be provided for Podman Quadlet (rootless and rootful, `User=1000`)
   and Docker Compose (`user: "1000:1000"`), both with `--cap-drop=ALL` and `no-new-privileges`.

## Requirement 9: Own radio bridge (later)

**User story:** As a maintainer, I do not want to depend on an inactive single-author upstream
for the radio bridge.

**Acceptance criteria**

1. The interim trimmed bmcond fork SHALL be replaced by an own bridge in Go (no cgo, usbfs,
   `/dev/ptmx`, static binary), a port based on the available sources with piVCCU preferred over
   bmcond, under GPL-2.0-or-later (bmcond and the used piVCCU files allow it), in its own directory with its licence
   file, bmcond's notices kept (user, 2026-12-28; replaces the clean Apache-2.0 rewrite).
2. The rewrite SHALL keep the interface of Requirement 3 and pass the same acceptance tests.
3. It is scheduled before the real-hardware test (Task 7), after the userland rebuild (Task 17)
   (user, 2026-12-28), so the hardware test and its timing measurements use the final bridge.

## Requirement 10: HmIP access points (HmIP-HAP, HmIPW-DRAP), optional

**User story:** As a user with an HmIP-HAP or an HmIPW-DRAP (HmIP Wired), I want the container
to work with it. (The target user does not need this; other users do.)

Facts (sources: OpenCCU wiki "Introduction / Requirements"; OpenCCU
`home-assistant-addon-hapdrap` README; the release's `crRFD.conf` template):

* HAP and DRAP are served by `HMIPServer.jar` over the LAN; no radio bridge is involved for
  them. They still need a local HmIP radio module next to them (OpenCCU lists DRAP as
  "+ RPI-RF-MOD / HmIP-RFUSB"; an HB-RF-USB-2 carries an RPI-RF-MOD). A Wired-only system without
  a radio module is not supported.
* They communicate over multicast UDP on `224.0.0.0/24` (link-local), which does not cross a
  bridge network. OpenCCU's helper attaches the container to a macvlan network with a fixed
  LAN address and routes `224.0.0.0/24` over it.
* `hmipserver` serves access-point firmware updates on ports 9293 and 9294
  (`AccessPoint.Update.Server.URL`, `AccessPoint.HawkBit.Update.Server.URL`).

**Acceptance criteria**

1. The container SHALL support an optional LAN-attached network mode for HAP/DRAP setups:
   macvlan (or ipvlan) with its own LAN address, or host networking, with `224.0.0.0/24` routed
   over the LAN interface. This is the one case where macvlan is allowed (Requirement 5.2).
2. The route SHALL be set without giving the container `NET_ADMIN` (for example by the network
   definition of the engine, or by making the LAN network the container's only network).
3. The default mode (bridge network) SHALL stay unchanged for users without HAP/DRAP.
4. The examples SHALL include a HAP/DRAP variant for rootful Podman, rootless Podman (host
   networking, since rootless Podman has no macvlan) and Docker Compose.
5. Support is marked "community tested" until someone with the hardware confirms it.

## Requirement 11: BidCos-RF and classic HomeMatic Wired, optional later

**User story:** As a user with classic HomeMatic devices, I want to use them on their own
module or gateway, next to HmIP.

Clarification (user, 2026-12-27): v1 is "HmIP only" because HmIP and BidCos must not share one
radio module (that needs `eq3_char_loop`). BidCos and classic Wired are allowed later, and v1
decisions SHALL NOT block them.

Facts (sources: openccu-lite `docs/radio.md`; OpenCCU wiki "Introduction / Requirements"):

* BidCos-RF without `multimacd`: `rfd` on an HM-CFG-USB-2, or `rfd` with BidCos LAN gateways
  (HM-LGW-O-TW-W-EU), or `rfd` with no local module and gateways only.
* BidCos-RF on a UART module (HM-MOD-RPI-PCB, also on an HB-RF-USB or HB-RF-ETH) reaches `rfd`
  only through `multimacd`, so it needs `eq3_char_loop` even on a module of its own. Not
  possible in this container unless a userspace replacement for `eq3_char_loop` exists.
* Classic HomeMatic Wired: `hs485d` with an HMW-LGW-O-DR-GS-EU over the LAN, no radio module.
* HmIP Wired (HmIPW-DRAP) is Requirement 10, not this one.

**Acceptance criteria (later)**

1. WHEN a BidCos LAN gateway or an HM-CFG-USB-2 is configured THEN `rfd` SHALL run as the uid
   under s6, without `multimacd`.
2. WHEN an HMW-LGW is configured THEN `hs485d` SHALL run as the uid under s6.
3. Their configuration (`rfd.conf`, `hs485d.conf`, gateway keys) SHALL live on `/data`, and the
   LAN devices settings SHALL work in container mode.
4. Classic RPC ports 2001 (`rfd`) and 2000 (`hs485d`) SHALL follow the classic RPC switch.

**Constraints on v1 (so it does not block this)**

* Do not prune `rfd`, `hs485d` or their files from the image; keep `/firmware` (`rftypes`,
  `hs485types`).
* "Not started" means "no s6 service defined yet", not removed code paths.
* Prefer "no BidCos module or gateway configured" checks to hard-coded "HmIP only".
* `OPENCCU_RADIO` selects one module today; a later extension may add a second variable or a
  list for a BidCos module.

## Constraints for all work

* Never touch the production host `pi-home.green` or its radio except read-only, and only with
  the user's shared SSH connection. Hardware tests need a maintenance window with
  `ccu.service` stopped and a fresh `.sbk` backup.
* No commits or pushes unless the user asks.
* Integration and smoke tests stay mandatory (podman and docker, uid 1000 and 4711).
