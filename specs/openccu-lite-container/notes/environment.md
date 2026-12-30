# Existing environment (task 0)

Collected read-only over a shared SSH connection on 2026-12-27. Nothing was changed
on the host. No secrets are recorded here.

## Host `pi-home.green`

| Item | Value |
| --- | --- |
| Hardware / kernel | Raspberry Pi 5 class (`6.18.65+rpt-rpi-2712`), `aarch64` |
| OS | Debian 13 (trixie) |
| Page size | **16384** (Pi 5 kernel). The arm64 image was built for the Pi 3/4 (4 KiB). Needs a test, see risks |
| Podman | 5.4.2 (Quadlet supported), rootful for the CCU today |
| Docker | not installed |
| User | `rainer` (uid 1000), groups include `dialout`, `plugdev`; subuid/subgid `100000:65536` |
| User lingering | `Linger=no` (a rootless user service would not start at boot without `loginctl enable-linger rainer`) |

## Radio module

* `lsusb`: `10c4:8c07 Silicon Labs HB-RF-USB-2` on USB bus 3, device 4
  (`/dev/bus/usb/003/004`, mode `crw-rw-r-- root:root`, so a rootless process cannot
  open it without a udev rule).
* Also present: `10c4:ea60 CP210x` (Sonoff Zigbee dongle, used by zigbee2mqtt) and a
  UPS (`0463:ffff`). These must not be touched.
* Host kernel modules loaded for the current CCU: `hb_rf_usb_2`, `generic_raw_uart`,
  `eq3_char_loop` (plus `cp210x`, `usbserial`).
* Device nodes: `/dev/raw-uart`, `/dev/eq3loop`, `/dev/mmd_hmip`, `/dev/mmd_bidcos` (all
  `root:root 0600`).
* udev rule `/etc/udev/rules.d/99-Homematic.rules` only sets `ID_MM_DEVICE_IGNORE=1`
  for the HmIP/HB radio USB ids (`1b1f:c020`, `1b1f:c00f`, `0403:6f70`, `10c4:8c07`), so
  ModemManager leaves them alone. It does not grant any user access.
* Firmware type (DualCoPro vs HmIP-only): not determined yet. See the Interfaces page.

## Current CCU container

* Quadlet `/etc/containers/systemd/ccu.kube` (root Podman), `Yaml=` points to
  `/home/rainer/progs/iobroker/podman/ccu-kube.yaml`.
* Pod `ccu`, container `openccu`, image `ghcr.io/openccu/openccu:latest`,
  `privileged: true`, `readOnlyRootFilesystem: true`.
* Mounts: PVC `ccu-data` on `/usr/local`, host `/lib/modules` (read-only),
  `/run/udev/control` (socket).
* Networks today: `bridge-net` (172.30.0.0/24, CCU at 172.30.0.222) and `macvlan-net`
  (192.168.170.0/24 on `eth0`, CCU at 192.168.170.222). ioBroker runs in its own pod
  (`iobroker.kube`, 172.30.0.4 and 192.168.170.221). zigbee2mqtt does not use macvlan.
* `ccu.service` is **active**: this is the production radio. It holds the HB-RF-USB-2
  through the kernel module.

## Consequences for the plan

1. **Never open the HB-RF-USB-2 from a test container while `ccu.service` runs.**
   Two owners of one radio module break the production HmIP network. Any hardware
   test (task 7) needs either a maintenance window with `ccu.service` stopped, or a
   second module. Take a fresh `.sbk` backup first.
2. **Rootless USB access needs a udev rule** (the device is `root:root 0664`).
   A rule granting `GROUP="plugdev"` (rainer is a member) or `TAG+="uaccess"`
   for `10c4:8c07` is the starting point. Podman needs `--device /dev/bus/usb/...`
   or a stable `/dev/hb-rf-usb-2` symlink created by the same rule, plus
   `--group-add keep-groups` / `--userns=keep-id`.
3. **Two supported runtime modes.** The image must run fully rootless (the general
   goal, for other users), and on this host as **rootful Podman with an unprivileged
   container** (no `privileged`, no extra capabilities, nothing running as root on the
   host). Rootful Podman is only used on this host for historical reasons (macvlan); the
   new container does not need it. Both modes get a Quadlet example; a compose example
   covers Docker.
4. **Networking: no macvlan by default.** OpenCCU's docs require macvlan, but nothing
   in this setup needs it: the radio is USB (no network discovery), and ioBroker and
   zigbee2mqtt are plain bridge-network pods. The container uses a normal bridge
   network with published ports (`bridge-net` in rootful Podman, the default network
   rootless), the same for Compose. Macvlan stays out of the examples unless a real
   need appears. Cases that may need it, to be verified before they are documented:
   LAN broadcast or multicast discovery (HB-RF-ETH discovery, HmIP access points
   or LAN gateways on the same LAN), and clients that must reach the CCU on its own
   LAN address and the standard ports. Configuring an HB-RF-ETH by IP address works
   without macvlan (unicast UDP).
5. **16 KiB page size on the Pi 5** must be tested with the arm64 image (Azul JVM, Go
   `occulited`, glibc binaries). The current OpenCCU image runs here, which is
   encouraging, but the openccu-lite arm64 release is built for the Pi 4.

## ioBroker connection

* Today: classic RPC (`hm-rpc` instances talking to the CCU over the XML-RPC ports, with
  a callback from the CCU to ioBroker). Seen in the admin UI: `hm-rpc.1`, **v4.3.3**
  (new enough for the openccu-lite daemon, and after the 4.3.0 "deletes devices" bug),
  daemon "HomeMatic IP", HomeMatic address `openccu`, port **2010**, protocol XML-RPC,
  adapter (callback) address 192.168.170.221 on eth1, adapter port 62010. Other
  instances (BidCos on 2001 etc.) were not shown.
* openccu-lite offers the `hm-rpc` daemon type **openccu-lite** (hm-rpc 4.3.0 or later,
  currently in ioBroker's beta repository; needs js-controller 6.0.11, Node.js 22.19).
  It talks to the system's `lite-rpc` on the **HTTPS web port (443)** (of the appliance; the container serves HTTP on 8080 only, see
  [ADR 0004](../../../../docs/adr/0004-container-mode.md)) with an API token,
  pairing with a six-digit code on the system's Status page. There is no callback, no
  adapter address and no port to open towards ioBroker. An existing instance is
  converted in place and keeps its object ids. Source: upstream `docs/iobroker.md`.
* For this container the daemon type is the better fit: one port, outbound-only from
  ioBroker's point of view, works through published ports and a bridge network.
  Classic RPC stays available as a fallback and for the transition (it is switched on
  by the import when the old firewall allowed the XML-RPC ports; it runs without a
  login, so it should only be reachable from the ioBroker network).
* To verify: the `hm-rpc` port field accepts a non-443 port (needed for rootless mode,
  where ports below 1024 are not allowed by default), and the pairing request
  ("must come from the system's local networks") passes through the bridge/published
  port path, since the container sees a bridge address, not the real client IP.
* Known limit: hm-rpc 4.3.0 deletes the objects of other devices when a new device is
  paired later (settings like history are lost). Fixed in later versions, or tick
  "Don't delete devices".

## Host prerequisites found

* Needed for the recommended rootless user service: `loginctl enable-linger rainer`
  (lingering is off now) and the udev rule for the radio. The user's subuid range
  (`100000:65536`) is already there.
* Optional, only if the container stays under rootful Podman with `--userns=auto`:
  `/etc/subuid` and `/etc/subgid` have no `containers` entry on this host.

## Still needed from you

* Whether other `hm-rpc` instances exist (BidCos-RF on 2001, VirtualDevices on 9292).
* Whether you accept a short maintenance window with `ccu.service` stopped for the
  hardware test, and a recent `.sbk` backup that you have verified.
* Firmware type of the HB-RF-USB-2 (Interfaces page of the current system).
