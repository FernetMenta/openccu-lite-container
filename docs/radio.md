# Radio module
**Short version:** set `OPENCCU_RADIO` to `usb:10c4:8c07` (HB-RF-USB-2) and pass the module with `--device` (through the [udev rule](#the-udev-rule)), or set it to
`eth:HOST` (HB-RF-ETH). Nothing else is needed for HmIP. For BidCos-RF devices on the same module set `OPENCCU_RADIO_MODE=shared`.
The container bridges one radio module to a pseudo terminal (PTY) at `/run/openccu/raw-uart`, and HMIPServer opens that PTY like a
serial port. The bridge is `rfbridge`, a Go program of this repository (source in [`rfbridge/`](../rfbridge/)). Its s6 service is named
`radio-bridge`. The container needs no kernel module and no device node except the one USB node.
Verified on a Raspberry Pi 5 with an HB-RF-USB-2 (RPI-RF-MOD board, DualCoPro firmware), in the HmIP mode and in the shared mode. The
HB-RF-ETH is tested with an emulated module only.
## What the web UI shows
The image runs occulited with an external radio backend: the bridge owns the module, and occulited reads the module's identity through the PTY
(`/run/openccu/raw-uart`) once, before HMIPServer or `multimacd` opens it. The Interfaces page then lists the interface as the hardware and
serial number of the module, for example `RPI-RF-MOD 0123456789`. Only when no identity is known does it show the label of the bridge
(`HB-RF-USB-2@rfbridge`, `HB-RF-ETH@rfbridge`) or `External radio`. The Radio page shows the device type `HB-RF-USB-2@rfbridge` or
`HB-RF-ETH@rfbridge`, serial number, firmware and address. With `OPENCCU_RADIO=none` the Interfaces page lists only VirtualDevices. If the
module answers with an identity that is not valid, the start is retried every 10 seconds and the log says why. If it does not answer within
45 seconds, the container starts without an identity.
The BidCos-RF address of the module comes from the module itself. It is kept in `/data/etc/config/ids`, so keep `/data` on a persistent volume.
## Settings
Every variable with default and allowed values is in [Environment variables](environment-variables.md#radio-module).
| Variable | Meaning |
| --- | --- |
| `OPENCCU_RADIO` | `none` (default), `usb:VID:PID` (HB-RF-USB-2: `10c4:8c07`, `10c4:8d81`, `10c4:8d91` or `10c4:8e4a`) or `eth:HOST[:PORT]` (HB-RF-ETH, IPv4 address or name, port 3008 unless given) |
| `OPENCCU_RADIO_MODE` | `hmip` (default): HmIP only. `shared`: BidCos-RF and HmIP on one module, [below](#sharing-the-module-between-bidcos-rf-and-hmip) |
| `OPENCCU_RADIO_LEDS` | `on` or `off`: the LEDs of the module. Unset leaves them as they are |
| `OPENCCU_RADIO_STATS_INTERVAL` | seconds between two `stats` lines of the bridge, 0 = off. Default 60 |
| `OPENCCU_RADIO_RTPRIO`, `OPENCCU_RADIO_NICE` | the priority the bridge asks for, see [Process priority](priority.md) |
| `OPENCCU_LOG_LEVEL_BRIDGE` | log level of the bridge, see [Logs](#logs) |
A value that is not valid stops the container with a message that names the variable. For a USB module the bridge detaches a kernel driver that holds the interface (and attaches it again at exit). It has no HTTP API and opens no listening socket.
The HB-RF-ETH protocol has no authentication or encryption. Keep the box on a trusted network.
## USB module
Pass the module through a fixed symlink that a udev rule keeps pointing at the current node, and mount it at any path of the form
`/dev/bus/usb/BBB/DDD` inside. The bridge finds the module there by its USB id, so the path inside need not be the number on the host:
```sh
podman run ... --device /dev/openccu-radio:/dev/bus/usb/099/001 -e OPENCCU_RADIO=usb:10c4:8c07 ...
```
The rule that creates the symlink and gives the access follows. Pass only this one device, not `/dev`.
### The udev rule
The USB node belongs to `root` and is not writable by others by default, and its number changes at every plug-in. One rule on the host fixes both.
Put it in `/etc/udev/rules.d/99-openccu-radio.rules`:
```
SUBSYSTEM=="usb", ENV{DEVTYPE}=="usb_device", ATTR{idVendor}=="10c4", ATTR{idProduct}=="8c07|8d81|8d91|8e4a", GROUP="plugdev", MODE="0660", SYMLINK+="openccu-radio"
```
Reload the rules (`sudo udevadm control --reload && sudo udevadm trigger`). `/dev/openccu-radio` then points at the node of the module and
disappears when it is unplugged. Add the group to the container (use a group that holds no other USB device):
* Rootful Podman, Docker: `--group-add "$(getent group plugdev | cut -d: -f3)"` (the number, not the name). In a Quadlet file:
  `GroupAdd=` (in a `.container`), or `supplementalGroups: [<gid>]` in the pod YAML.
* Rootless Podman: `--group-add keep-groups` (with `crun`), and the host user is a member of the group.
Do not use two modules with the same USB id on one host: udev links only one of them.
### After a re-plug
While the module is unplugged the container keeps running (web UI, ioBroker connections), and the bridge logs `lost usb 10c4:8c07` and
tries again every 2 seconds. The container cannot open the module's new node: access to a device node is fixed to its device number when the
container is created. The bridge therefore reads the host's `/sys/bus/usb/devices` (readable without privileges). When it finds the module there
under a bus and device number other than before, in two checks 2 seconds apart, it logs `radio module is back as another USB device`, exits with status 76
and the container ends. The engine creates it again and resolves `/dev/openccu-radio` to the new node. If the module comes back as the same
node (a USB error without a re-plug), the bridge reconnects as before, and in the [shared mode](#sharing-the-module-between-bidcos-rf-and-hmip) the chain restarts.
This needs an engine that creates the container again from its definition at every start:
| Engine | After the container ended |
| --- | --- |
| Podman, Quadlet `.kube` or `.container` with `Restart=always` | works. Put `RestartSec=5` in `[Service]` |
| Docker, Docker Compose with `restart: always` or `unless-stopped` | works (not `on-failure`: the container ends with status 0) |
| `podman run --restart=always`, `podman restart`, a restart policy in the pod YAML | restart with the **old** node, the module is not found. Remove the container and run it again (`podman run --replace`) |
A container set up for a USB module does not start without it. If the module is unplugged when the container is created, at the first
start or after a re-plug, the symlink is missing and the start fails: there is no web UI and no API until the module is back. A Quadlet unit
with `Restart=always` keeps trying and starts once the module is back. Docker does not try again: start the container with `docker start` (or
`docker compose up -d`) after the module is plugged in. To run the CCU without the module, remove the device and set `OPENCCU_RADIO=none`.
On a host where `hb_rf_usb_2` (piVCCU) still holds the module, the bridge detaches that driver. It logs `usb: detached kernel driver hb_rf_usb_2 from interface 0`
and attaches the driver again when it ends.
### Messages
* If the module is not found or cannot be opened, the bridge logs `not found / no permission (reason)` and tries again every 2 seconds. The
  message appears at the first failure, again when the reason changes, and then at most every 30 seconds.
* If a kernel driver (`cp210x`, `hb_rf_usb_2`) holds the module, the bridge detaches it and logs the driver. If the detach is refused, the
  attempt fails and the log gives the reason.
* Every open resets the module (50 ms), also after a reconnect.
## HB-RF-ETH
`OPENCCU_RADIO=eth:192.168.1.50` (or a name, with port `:3008` by default). The container talks UDP to the box. Let only one
system use the box. No device node is needed.
## LEDs
With `OPENCCU_RADIO_LEDS=on` the bridge lights the red and green LED and leaves the blue one dark, which is the state after start of the
vendor drivers. With `off` all three are dark. Without the variable the bridge writes nothing. The bridge sets this once after every
connect; the LEDs do not follow the state of the system. Not every board shows every LED (inside a case, a LED may be hidden).
## Sharing the module between BidCos-RF and HmIP
With `OPENCCU_RADIO_MODE=shared` one radio module serves BidCos-RF devices and HmIP devices at the same time. This is for a module with the
dual-protocol firmware (`DualCoPro`), for example an RPI-RF-MOD or an HB-RF-USB-2 with that firmware. The default `hmip` runs HmIP only.
Requirements. The container refuses to start in `shared` mode, with a message, if one of them is not met:
* The soft `RLIMIT_RTPRIO` of the container is at least 10 (`--ulimit rtprio=10:10`, `LimitRTPRIO=10`), see [Process priority](priority.md).
* `OPENCCU_RADIO` is not `none`.
Processes. `rfbridge` serves the module's PTY (`/run/openccu/raw-uart`) and a loop socket (`/run/openccu/mmd.sock`). `multimacd` (its own configuration `/var/etc/multimacd.conf`, written at start) takes the PTY as its
coprocessor and the socket as its master, and offers one link per protocol: `/run/openccu/mmd_bidcos` for `rfd` (BidCos-RF) and
`/run/openccu/mmd_hmip` for HMIPServer. Each of the four is an s6 service, started in this order: `radio-bridge`, `multimacd`, `rfd`, `hmipserver`.
Files. `rfd` keeps its configuration on the volume, as on an appliance: `/data/etc/config/rfd.conf`, `/data/etc/config/keys`, `/data/etc/config/ids` and
`/data/etc/config/rfd/`. `rfd` listens on `127.0.0.1:32001`, and classic RPC port 2001 forwards to it. The logs are `/log/multimacd` and `/log/rfd`; the two
directories exist in `shared` mode only ([Logging](logging.md)).
Harmless warnings. `FastMacResponder could not set port priority: Inappropriate ioctl for device` appears once at start: `multimacd`
asks the serial driver of the original board for a lower latency with an ioctl that a PTY does not have, and carries on without it.
If the bridge loses the module and reconnects, or if `multimacd` stops, the whole chain restarts: the bridge, `multimacd`, `rfd` and HMIPServer
stop and start again in that order. That is on purpose, because a slave connection cannot survive a new link to the module. Expect an
interruption of some seconds after a reconnect. (A module that returns under a new USB node ends the container, see [After a re-plug](#after-a-re-plug).)
Limits. The container has one BidCos-RF interface. `GET /api/system/v1/services` lists `rfd` in `shared` mode, but not `multimacd`: occulited
does not control it, the container starts and restarts it.
## Logs
The bridge writes one line per event, `LEVEL message`, to `/log/radio-bridge` (see [Logging](logging.md)). At `info`:
* `connect attempt`, `handshake OK`, `reconnect attempt`, `reconnect OK`, and the priority the bridge got.
* A `stats` line every `OPENCCU_RADIO_STATS_INTERVAL` seconds and at exit:
  `stats frames_rx=.. bytes_rx=.. frames_tx=.. bytes_tx=.. resets=.. reconnects=.. errors=.. drops=.. drop_bytes=.. bad=.. handshake_us=min/avg/max urb_us=min/avg/max`.
  `rx` is radio to PTY, `tx` is PTY to radio. `drops` counts writes that were lost (PTY full or radio link down), `bad` counts datagrams
  dropped for length or checksum. Times are in microseconds.
At `debug` it adds the details of each reconnect, USB open step and priority probe. At `trace` it logs every chunk that passes, as hex (the first 64 bytes). `trace` writes a lot: use it for a short
time only. The files rotate at 5,000,000 bytes and the 10 newest are kept.
### Changing the level while it runs
```sh
podman exec CONTAINER s6-svc -1 /run/service/radio-bridge   # one level more verbose (SIGUSR1)
podman exec CONTAINER s6-svc -2 /run/service/radio-bridge   # one level less verbose (SIGUSR2)
```
The change is logged and lasts until the bridge restarts.
