# Re-plug recovery on pi-home (2026-12-31, second window)
Image `ghcr.io/fernetmenta/openccu-lite-container:3.1.0-rc.0-dev-r3` (commit 2ddfc3e), rootful Podman 5.4.2, test Quadlet unit `occ-test.kube`
(`kube play --replace`, `Restart=always`, `RestartSec=5`, `LimitRTPRIO=10`, `LimitNICE=40`, `Network=bridge-net.network`) with a clean pod YAML
(`~/task7/occ-test-pod.yaml`: uid/gid 1000, `supplementalGroups: [46]`, capabilities dropped, `OPENCCU_RADIO=usb:10c4:8c07`,
`OPENCCU_RADIO_MODE=shared`, volume `occ-t7-data`, `hostPath /dev/openccu-radio` (`CharDevice`) at `/dev/bus/usb/099/001`). Plan:
[notes/replug-hardware-test-plan.md](../notes/replug-hardware-test-plan.md). Window 15:01:39 to 15:27 CET; old system restored, lights checked by the user.

## Preparation (no downtime)
udev rule `/etc/udev/rules.d/99-openccu-radio.rules` installed and kept (user decision): `/dev/openccu-radio -> bus/usb/003/007`, `root plugdev 0660`.
The old system kept running (the kernel driver does not use the usbfs node).

## Results (all times CET)
| Check | Result |
| --- | --- |
| Start with `hb_rf_usb_2` loaded and bound | `usb: detached kernel driver hb_rf_usb_2 from interface 0` (unprivileged), opened `/dev/bus/usb/099/001`, copro running, BidCos-RF registered, HmIP-RF registered 30 s after the start |
| Baseline | living-room dimmer switched from the Manager; HmIP-BRC2 and doorbell pressed |
| Re-plug 1 | unplug 15:08:12 (`lost usb`, container stays up); 15:08:32 `radio module is back as another USB device: stopping with status 76`; 15:08:38 systemd restart; new node 003/008, detach again, copro 15:08:44, BidCos-RF 15:08:48, HmIP-RF 15:09:08 (about 40 s from the plug-in) |
| After re-plug 1 | dimmer switched; trace: doorbell frame from 72C690 at 15:15:12 through `mmd_bidcos` to rfd, ACK to the module after 10 ms; an HmIP event from 7F4BAB at 15:15:01 through `mmd_hmip`, ACK from HMIPServer after 2 ms |
| Restart while unplugged | `kube play` fails (`checking HostPathCharDevice: stat /dev/openccu-radio: no such file or directory`), systemd retries every 5 s (16 attempts, no start-limit hit); after the plug-in the unit started 15:19:10, HmIP-RF 15:19:41. No UI during that time (accepted by the user, documented in docs/radio.md) |
| Unplugged with the container running | web port 200 and the login work (user login 15:24:52) |
| Re-plug 2 | 15:25:38 exit 76, 15:25:44 restart, node 003/010, HmIP-RF 15:26:15 (37 s after the exit) |
| Way back | unit removed; the kernel bound `hb_rf_usb_2` again by itself when the bridge closed the board; `ccu.service` started (rfd, HMIPServer, ReGaHss OK) |
Flapping (step 6) skipped by the user.

## Findings
1. The Homematic Manager fetches device pictures from `http://127.0.0.1/config/img/devices/...` (port 80) and fails (`fetch failed`); lighttpd listens on 8080.
   The Manager shows no or only bundled pictures.
2. `conmon ... Failed to open cgroups file` warnings at each pod restart (Podman tearing down the old pod); harmless.
