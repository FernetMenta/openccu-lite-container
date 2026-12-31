# ioBroker test and re-plug baseline on pi-home (2026-12-31)
Image `ghcr.io/fernetmenta/openccu-lite-container:3.1.0-rc.0-dev-r2` (openccu-lite 3.1.0-rc.0, OpenCCU-Base 3.89.16, occulited 1548e170), rootful
Podman on the Pi 5, uid 1000, no capabilities, `--ulimit rtprio=10:10 --ulimit nice=40:40`, `OPENCCU_RADIO=usb:10c4:8c07`,
`OPENCCU_RADIO_MODE=shared`, login on, volume `occ-t7-data` (the user's imported backup). ioBroker: throw-away `ghcr.io/fernetmenta/iobroker:8.0.2`
on nuc8, hm-rpc **4.3.3** (`iobroker install hm-rpc@4.3.4` was asked for; 4.3.3 was installed, cause not checked). Window 11:53 to 12:36 CET;
the old system was restored and the user confirmed the lights.

## Phase B (no downtime)
Pull on the Pi, start with `OPENCCU_RADIO=none`: first log line `openccu-lite-container 3.1.0-rc.0-dev-r2 (openccu-lite 3.1.0-rc.0, OpenCCU-Base 3.89.16)`,
web up in 6 s. `--read-only` is refused by the image's start check (expected: the normal writable layer). s6 `preinit` warns that `/run` is not a tmpfs and
belongs to uid 0 (single-uid mapping); harmless.

## Shared mode with the module
Bridge `SCHED_FIFO 10`, GPIO latch form A, copro application running, SGTIN of the backup, multimacd, rfd and HMIPServer up, BidCos-RF, HmIP-RF and
VirtualDevices registered, no ERROR lines. One Java stack trace at start: `FileNotFoundException: /boot/VERSION` in `HardwareInfo` (handled, start goes on).

## Re-plug of the board (baseline, unchanged behaviour)
| UTC | Event |
| --- | --- |
| 11:04:03 | unplug: `lost usb 10c4:8c07: IN URB: broken pipe`, then retries of the old node 003/006 every 2 s (warning throttled to 30 s) |
| from 11:04:10 | multimacd `Duty cycle response timeout` every 10 s; no chain restart; rfd and HMIPServer keep running without a module |
| re-plug | `hb_rf_usb_2` binds the board again at once, new node 003/007 (`root:root 0664`) |
| 11:04:55 | manual recovery: unbind 3-1.4:1.0, chgrp plugdev + chmod 0660, new container with `--device /dev/bus/usb/003/007` |
| 11:05:29 | HmIP-RF registered: chain up 34 s after the recovery started |
Without a manual restart with the new node the system never recovers. Fix candidates (Task 9, not decided): a udev rule for 10c4:8c07 with
`GROUP="plugdev", MODE="0660"` and a stable symlink, plus the bridge exiting after a while without its node so the engine restarts the container.

## hm-rpc against the container (HmIP-RF only; BidCos-RF skipped by the user)
* Classic XML-RPC (daemon HMIP, port 2010, callback 192.168.171.49:62010): `init` accepted, `newDevices` delivered (311), objects created.
* openccu-lite daemon type (port 18080, HTTP): pairing approved on the Status page, token `iobroker-hm-rpc-0` (`meta:read rpc:configure`, no IP binding).
  Living-room dimmer to 70 % and off from ioBroker: the light switched. HmIP-BRC2 press: state change in ioBroker. Container restart: ioBroker's
  stream back after 7 s with the same token, HmIP-RF registered after 34 s.

## Findings
1. The hm-rpc dialog showed no six-digit pairing code; the user approved without comparing it (hm-rpc 4.3.3; report upstream if it repeats).
2. The CCU sees ioBroker on nuc8 as 192.168.171.10 (NAT of the firewall between the DMZ and the Pi's network), not 192.168.171.49.
3. Manager 503 for about 3 s after a container start: lighttpd tried port 8090 0.15 s before the Manager listened and marked the backend down until
   it re-enabled it (`gw-server re-enabled`). A page loaded in that gap gets 503; a reload cures it. Minor.
4. `groups: hmipserver did not answer its group list ... hmipserver did not accept the session: its check of it on the loopback failed` (once,
   11:28:26 UTC, not at a start). Cause not known; switching was not affected. To investigate.
