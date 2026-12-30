# Architecture
The image runs [openccu-lite](https://git.openccu-lite.de/openccu-lite/openccu-lite) as one container for `amd64` and `arm64`. It
runs as a single unprivileged uid with all capabilities dropped. The root file system is the engine's normal writable layer; state that
must survive lives on the volumes `/data` and `/log`. This page lists the components, shows how they depend on each other, and gives the reason for each design
choice. What the container leaves out of openccu-lite is in [container-mode-scope.md](container-mode-scope.md).
## Components
| Component | What it is | Where it comes from |
| --- | --- | --- |
| Userland | Debian 13 `trixie-slim` plus a few Debian packages. Not a CCU root file system. | The moving tag `debian:trixie-slim` and the current Debian archive, no pinned OS patch level ([ADR 0008](adr/0008-derived-inputs-and-release.md)). |
| eQ-3 daemons | `rfd`, `hs485d`, `multimacd`, `crypttool`, `eq3configcmd`, their libraries and `libbindlo.so`. By default the image runs HmIP only: `rfd`, `hs485d` and `multimacd` are in the image but not started. With `OPENCCU_RADIO_MODE=shared` `multimacd` and `rfd` run. `multimacd` and `rfd` are built with the patches in `patches/eq3/`. | Compiled from the OpenCCU-Base source at the tag that the pinned openccu-lite release names. |
| HMIPServer | The Java server for HmIP devices (`HMIPServer.jar`, or `HMServer.jar` with virtual devices only). Runs on Azul Zulu 21. | The jars of the openccu-lite release, checksum verified. |
| `occulited` | The openccu-lite system service: web UI backend, API (lite-rpc, XML-RPC, metadata), users, tokens, backup and restore, the radio plan. Runs in container mode. | Built from a pinned commit with the patches in `patches/occulited/`. |
| lighttpd | The web server on the one HTTP port (default 8080). Serves the web files and forwards requests. | Debian's `lighttpd` rebuilt with the openccu-lite POST patch (`+occ1`), with openccu-lite's configuration. |
| Radio bridge `rfbridge` | Connects an HB-RF-USB-2 (USB) or an HB-RF-ETH (network) to a pseudo terminal (PTY) at `/run/openccu/raw-uart`. Runs only when `OPENCCU_RADIO` is not `none`. The s6 service is named `radio-bridge`. [Radio module](radio.md). | Go program in `rfbridge/` of this repository (GPL-2.0-or-later), static, built in the stage `rfbridge`. [ADR 0003](adr/0003-bmcond.md). |
| s6-overlay | Starts and supervises the services, runs the two start steps. No systemd. | Pinned release, checksum verified. [ADR 0002](adr/0002-supervisor.md). |
| Homematic Manager | Web tool for device pairing, device configuration and direct links. | The official add-on package, pinned and checksum verified. [ADR 0005](adr/0005-homematic-manager.md). |
| `/log` volume | One directory per service with timestamped, size-rotated log files (`s6-log`), written in addition to the container output. Not part of backups. [Logging](logging.md). | A volume or bind mount; writable by any uid when the engine provides it. |
| `/data` volume | All state: configuration, devices, users, backups, the Manager's profile. | A volume or bind mount that belongs to the container uid. |
| Glue | openccu-lite's start files and web files, and the container's own scripts in `/usr/libexec/openccu-container/`. | openccu-lite at a pinned commit, and `image/` of this repository. |
## How the parts depend on each other
Arrow convention for all diagrams on this page: an arrow goes from the dependent to what it depends on ("uses"). A dashed arrow
with a label is a relation that is not "uses". One diagram shows one kind of relation.
The first diagram shows who uses whom at run time.
```mermaid
flowchart LR
    client["Browser, ioBroker hm-rpc"] --> lighttpd
    lighttpd --> occulited
    lighttpd --> hmm["Homematic Manager"]
    hmm --> occulited
    occulited --> hmipserver
    hmipserver --> occulited
    hmipserver --> pty["PTY /run/openccu/raw-uart"]
    bridge["rfbridge"] --> pty
    bridge --> module["Radio module (USB or ETH)"]
    hmipserver --> java["Zulu JRE and eQ-3 libraries"]
    occulited --> data[("/data")]
    hmipserver --> data
    hmm --> data
```
* HMIPServer and the bridge both use the PTY. Neither calls the other.
* In the shared radio mode `multimacd` sits between them (see [Radio module](#radio-module)): the bridge serves the PTY and a loop socket to `multimacd`, and `rfd` and HMIPServer use the links that `multimacd` offers.
* `occulited` and HMIPServer use each other: `occulited` makes the radio plan that HMIPServer reads at start, and it talks to
  HMIPServer over XML-RPC.
* Homematic Manager reaches the system only through lite-rpc, with a token that `occulited` creates at every start.
The second diagram shows the start order that s6-rc enforces. An arrow goes from a service to the service it needs before it
starts. s6 itself supervises every service; that relation is dashed.
```mermaid
flowchart LR
    s6["s6-overlay"] -. "supervises" .-> lighttpd
    s6 -. "supervises" .-> occulited
    s6 -. "supervises" .-> hmipserver
    s6 -. "supervises" .-> radio_bridge["radio-bridge"]
    s6 -. "supervises" .-> hmm
    s6 -. "supervises" .-> multimacd
    s6 -. "supervises" .-> rfd
    init_prepare["init-prepare"] --> init_restore["init-restore"]
    lighttpd --> init_prepare
    occulited --> init_prepare
    radio_bridge --> init_prepare
    hmipserver --> radio_bridge
    hmipserver --> occulited
    hmipserver --> multimacd
    hmipserver --> rfd
    multimacd --> radio_bridge
    rfd --> multimacd
    hmm --> occulited
```
* `init-restore` applies a staged backup, then `init-prepare` creates the directories and configuration on `/data` and under `/run` and `/var`. Both run as the container uid.
* `occulited` controls `hmipserver` through `s6-svc` when the radio plan changes. A restore or an import ends with `s6-svscanctl`,
  and the engine's restart policy starts the container again.
* With `OPENCCU_RADIO=none` the `radio-bridge` service stays down.
* `multimacd` and `rfd` (and their log services) stay down unless `OPENCCU_RADIO_MODE=shared`. In that mode a bridge exit or a `multimacd` exit restarts the chain behind it through the `finish` scripts.
## Why it is built this way
* **One unprivileged uid, no capabilities, no `--privileged`.** The container runs rootless under Podman or Docker, and under
  rootful Podman as an unprivileged container. Every process, including the Java server and the Manager, runs as the one uid
  (default 1000, any uid works). Operations that openccu-lite does as root through a helper are either done at start as that uid
  or disabled. [ADR 0001](adr/0001-userland-base.md), [ADR 0004](adr/0004-container-mode.md).
* **Normal writable layer, no read-only root.** No `--read-only` and no tmpfs mounts, so the start command stays short ([ADR 0002](adr/0002-supervisor.md)). The layer keeps `/run`, `/var` and `/tmp` across a restart of the same container, so the
  entrypoint clears them at every start. State is on `/data` and `/log`; an update is a new image and the volumes stay.
* **No host kernel modules.** The radio module is bridged in user space. The bridge talks to the USB module through usbfs or to
  the HB-RF-ETH over the network, and presents a PTY to HMIPServer. The host needs no kernel module of OpenCCU or piVCCU (`eq3_char_loop`,
  `hb_rf_usb_2`), and none of its drivers may hold the module. The only device node is the one USB node. [ADR 0003](adr/0003-bmcond.md).
* **No systemd.** s6-overlay supervises the services as a non-root user and is small. [ADR 0002](adr/0002-supervisor.md).
* **Debian userland and eQ-3 daemons built from source.** The release root file system of openccu-lite has ELF files aligned to
  4 KiB, which crash on kernels with 16 KiB pages (Raspberry Pi 5). The daemons are built from source and the rest comes from
  Debian, with an ELF alignment of at least 64 KiB checked on arm64 and the programs run on a 16 KiB page kernel in QEMU in the tests.
  [ADR 0006](adr/0006-debian-userland.md).
* **Behaviour follows openccu-lite.** Where OpenCCU and openccu-lite differ, the image follows openccu-lite: its glue files, its
  web UI, its API and its HmIP-only radio handling. Source code comes from the original upstream. [ADR 0006](adr/0006-debian-userland.md).
* **One HTTP port, no TLS.** TLS belongs to the reverse proxy in front of the container, so the container holds no certificates.
  [ADR 0004](adr/0004-container-mode.md).
* **One multi-stage `Dockerfile`.** Every input is derived from the openccu-lite version and checked in the build. [ADR 0007](adr/0007-buildkit-multistage.md),
  [ADR 0008](adr/0008-derived-inputs-and-release.md), [building.md](building.md).
## Homematic Manager
The Manager's backend listens on `127.0.0.1:8090` inside the container and is not published. lighttpd forwards `/addons/hmm/` to it
after the web UI's session check, so the Manager uses the system's login and needs none of its own. It runs as the container uid,
keeps its profile in `/data/hmm`, and starts once the first administrator exists. It reaches the interfaces through lite-rpc at
`http://127.0.0.1:<web port>` with a token named `hmm` that `occulited token` creates at every start. `occulited` accepts that token
from `127.0.0.1` only. The package adds about 168 MB to the image. [ADR 0005](adr/0005-homematic-manager.md).

The web UI's Addons tab fills from `GET /api/system/v1/addons` and `GET /api/system/v1/nav`. The container reports the Manager
there as an installed add-on, with the data the appliance's installer would write, made at every start from the package's own
files: the `rc.d/hmm` entry (its `info` gives name and version), the add-on's manifest and icon, the `hm_addons.cfg` entry and the
lighttpd rule. The list marks it running from its s6 service. So the Manager has its tab, name, icon, pin and session hand-over as
on an appliance. It is read-only: the add-on manager's routes answer 501, and its page and the catalogue are not offered.
## Radio module
`OPENCCU_RADIO` selects the module: `none`, `usb:VID:PID` (HB-RF-USB-2) or `eth:HOST[:PORT]` (HB-RF-ETH). The bridge never detaches a
kernel driver from a USB module that another driver holds. It has no HTTP API and opens no listening socket. HMIPServer waits for the
PTY at start.
With `OPENCCU_RADIO_MODE=shared` one module serves BidCos-RF and HmIP. `rfbridge` serves the PTY and a loop socket, `multimacd` (patched to use the socket
instead of the kernel module `eq3_char_loop`) offers a link per protocol, `rfd` takes the BidCos-RF link and HMIPServer the HmIP link. The mode needs
`RLIMIT_RTPRIO` of at least 10 and `rfbridge`. [radio.md](radio.md#sharing-the-module-between-bidcos-rf-and-hmip). Settings, LEDs, logs and statistics are in [radio.md](radio.md), the priority of the processes in [priority.md](priority.md).
## Where things are
| Path | Content |
| --- | --- |
| `/data` | State, the volume. `/data/etc/config` is the configuration, `/data/hmm` the Manager's profile. |
| `/run`, `/var`, `/tmp` | Writable layer, cleared by the entrypoint and rebuilt at every start. |
| `/run/openccu/raw-uart` | The PTY between the bridge and HMIPServer (shared mode: between the bridge and `multimacd`). |
| `/run/openccu/mmd.sock`, `mmd_bidcos`, `mmd_hmip` | Shared mode only: the loop socket of the bridge, and the links of `multimacd` for `rfd` and HMIPServer. |
| `/usr/libexec/openccu-container/` | Entry point, start steps and the service scripts. |
| `/etc/s6-overlay/s6-rc.d/` | The service definitions. |
