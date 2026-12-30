# Design: openccu-lite container component

Short overview. Details and evidence live in the ADRs and docs linked below; this file points
to them and records how the pieces fit.

## Architecture

Arrows follow the UML convention: from the dependent to its dependency ("uses"). Data flows
both ways along most of them.

```mermaid
flowchart LR
  subgraph host[Host]
    usb["HB-RF-USB-2 (/dev/bus/usb/BBB/DDD)"]
    eth["HB-RF-ETH (UDP 3008)"]
    proxy["Reverse proxy (TLS, optional)"]
  end
  subgraph ctr["Container: one uid, no caps"]
    s6["s6-overlay (non-root)"]
    br["radio bridge (bmcond fork now, own Go bridge later)"]
    pty["PTY /run/openccu/raw-uart"]
    hmip["hmipserver (HMIPServer.jar or HMServer.jar)"]
    occ["occulited (container mode)"]
    lt["lighttpd (HTTP 8080)"]
    hmm["Homematic Manager (127.0.0.1:8090)"]
  end
  data[("/data volume = /usr/local")]
  iob["ioBroker hm-rpc (container network)"]

  br -->|serves master side| pty
  br -->|usbfs| usb
  br -->|UDP| eth
  hmip -->|opens as serial port| pty
  occ -->|"lite-rpc, XML-RPC"| hmip
  lt -->|proxies| occ
  lt -->|"proxies /addons/hmm/"| hmm
  hmm -->|lite-rpc with token| occ
  s6 -.->|supervises| br
  s6 -.->|supervises| hmip
  s6 -.->|supervises| occ
  s6 -.->|supervises| lt
  s6 -.->|supervises| hmm
  occ -->|state| data
  hmip -->|state| data
  iob -->|"HTTP 8080 (lite-rpc)"| lt
  iob -.->|"classic RPC 2010 (during migration)"| hmip
  proxy -->|"HTTP 8080"| lt
```

Notes:

* The bridge and `hmipserver` both depend on the PTY: the bridge holds its master side and
  creates the link, `hmipserver` opens the link as its serial port. Neither talks to the other
  directly.
* Dashed arrows are not "uses": s6 supervises (starts, stops, restarts) the services; classic RPC
  goes to the interface process through lighttpd's port mapping or directly, to be settled in
  Task 6 (ADR 0004).

## Components

| Component | Source | Notes |
| --- | --- | --- |
| Userland | pinned Debian trixie-slim root plus a few Debian packages, eQ-3 daemons built from OpenCCU-Base source, openccu-lite glue files, one BuildKit `Dockerfile`, `runtime` on the pinned `debian:trixie-slim` (`make build`, Tasks 17 and 19) | [ADR 0001](../../../docs/adr/0001-userland-base.md), superseded in part by [ADR 0006](../../../docs/adr/0006-debian-userland.md) and [ADR 0007](../../../docs/adr/0007-buildkit-multistage.md), [build guide](../../../docs/building.md), [design](designs/design-debian-userland.md). Kernel image and `/boot` pruned; `/firmware` kept (device descriptions). The release rootfs segfaults on 16 KiB page kernels. |
| Supervisor | s6-overlay 3.2.3.2, setuid stripped, non-root | [ADR 0002](../../../docs/adr/0002-supervisor.md). Services: `init-restore`, `init-prepare`, `bmcond`, `hmipserver`, `occulited`, `lighttpd`, `hmm`. |
| Entrypoint | `image/usr/libexec/openccu-container/` (`entrypoint.sh`, `prepare.sh`, `lib.sh`) | Checks `/data` and `/var`, maps `/usr/local` to `/data`, validates `OPENCCU_*`. |
| Radio bridge | trimmed bmcond fork (interim) | [ADR 0003](../../../docs/adr/0003-bmcond.md), [evidence](evidence/task5-bmcond.md). Replaced by own Go bridge in Task 12. |
| hmipserver | eQ-3 `HMIPServer.jar` from the pinned OpenCCU-Base tag (unchanged), run by the Azul Zulu JRE | Opens the PTY directly; needs `Adapter.1.Port=/run/openccu/raw-uart` and `-Dgnu.io.rxtx.SerialPorts=/run/openccu/raw-uart`. |
| occulited | rebuilt from pinned source (commit `4f0a0cd4`) plus `patches/occulited/0001`–`0012` | Container mode, no privilege helper, s6 service control; see [ADR 0004](../../../docs/adr/0004-container-mode.md). |
| lighttpd | Debian 1.4.79-2 rebuilt with openccu-lite's POST patch (`make lighttpd`), container config in `image/etc/lighttpd-container/` | Plain HTTP only, one port. |
| Homematic Manager | official add-on package `hmm-ccu-<arch>` v4.0.1, pinned with SHA256 (`make hmm`), at `/opt/hmm` | [ADR 0005](../../../docs/adr/0005-homematic-manager.md). s6 service `hmm` as the uid, state `/data/hmm`, `/addons/hmm/` behind the system's login, lite-rpc token minted at start with `occulited token`. |

## Network modes

| Mode | When | How |
| --- | --- | --- |
| Bridge (default) | USB or HB-RF-ETH radio, ioBroker on the container network | bridge network, published web port optional |
| LAN-attached | HmIP-HAP or HmIPW-DRAP present (Req 10) | macvlan/ipvlan with an own LAN address, or host networking (rootless); `224.0.0.0/24` routed over the LAN interface, without `NET_ADMIN` |

## Configuration (environment)

| Variable | Values | Default |
| --- | --- | --- |
| `OPENCCU_RADIO` | `none` \| `usb:VID:PID` \| `eth:HOST[:PORT]` | `none` |
| `OPENCCU_HTTP_PORT` | web port (plain HTTP) | 8080 |
| `OPENCCU_CLASSIC_RPC` | `on` \| `off` | `on` |
| `OPENCCU_LOCAL_NETWORKS` | CIDR list of networks from which API clients may register (get a token) | automatic (private ranges and interface networks) |
| `OPENCCU_HMIP_HEAP_MB` | 128..65536 | 60 % of the memory limit, cap 3840 |
| `OPENCCU_HTTPS_PORT` | ignored, one log line (no TLS) | |
| `OPENCCU_AUTH` | `on` \| `off`: one switch for UI and APIs, `off` = no login (ADR 0004, Task 16) | `on` |

The container needs a restart policy (`--restart=always`, Quadlet `Restart=always`): a restore or
import ends the container so that it starts again with the restored state.

## Key decisions (where recorded)

| Decision | Where |
| --- | --- |
| Release rootfs as userland, no Debian base | ADR 0001, superseded by ADR 0006 (Debian trixie-slim, eQ-3 daemons built from source, 16 KiB pages) |
| No uid 0 at all (supersedes "mapped root") | ADR 0001 amendment |
| No macvlan, bridge networks | ADR 0001 amendment, `.kiro/specs/openccu-lite-container/notes/environment.md` |
| s6-overlay non-root | ADR 0002 |
| Drop/keep scope, classic RPC on by default, Manager bundled, firmware split | `docs/container-mode-scope.md` |
| bmcond trimmed fork now, own Go bridge (Apache-2.0, clean rewrite) later | ADR 0003 |
| Container mode of occulited, no helper, client registration networks, proxy (no passkeys), tokens | ADR 0004 |
| Homematic Manager: package, service, web rule, login, lite-rpc token | ADR 0005 |

## Testing

* `make test`: unit tests (shell libs, Go where present).
* `make smoke ARCH=amd64`: podman and docker, uid 1000 and 4711; `tests/smoke.sh` (image),
  `tests/smoke-radio.sh` (bridge with `tests/fake-radio.py`, a fake HB-RF-ETH), `tests/smoke-container.sh`
  (container mode) and `tests/smoke-hmm.sh` (Homematic Manager).
* `make test-image ARCH=...`: static checks of the image (binaries, no setuid).
* USB and real radio: only on hardware (Task 7), in a maintenance window.
* Linters: shellcheck (`-x -P SCRIPTDIR`, `-s sh` on image scripts), yamllint, gofmt/go vet,
  hadolint in CI.

## Target host facts

See `.kiro/specs/openccu-lite-container/notes/environment.md`: Pi 5 (aarch64, 16 KiB pages), Debian 13, Podman 5.4.2, no Docker;
HB-RF-USB-2 `10c4:8c07` on USB bus 3 next to a Sonoff Zigbee dongle and a UPS; current CCU is
`ccu.service` (Quadlet `.kube`, privileged); ioBroker `hm-rpc.1` v4.3.3, classic, HmIP on 2010.
