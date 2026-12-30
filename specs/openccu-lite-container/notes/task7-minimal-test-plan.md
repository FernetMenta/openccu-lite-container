# Task 7: hardware test plan (for review)

Status: updated 2026-12-29 for the current image (Debian trixie-slim userland, BuildKit build, Go bridge
`rfbridge`, service `radio-bridge`, logging to `/log`). Phases 0, 1 and 2 are done; they needed no downtime.
Phases 3 and 4 need the maintenance window and wait for the user.

Scope (user decisions, 2026-12-28 and 2026-12-29): no ioBroker, no 24 h soak, no device firmware update. New in this
round: the comparison of the two radio bridges (`rfbridge` and `bmcond`) with the measurements of the bridge spec
(`designs/radio-protocol.md` section 8.2), the open hardware points of the spec, the LEDs, and the real-time priority.
Lights cannot be switched while the old system is stopped, so the window is kept short or split in two.

Target host: `pi-home.green`, a Raspberry Pi 5 (arm64, 16 KiB pages). The radio module is an RPI-RF-MOD on an
HB-RF-USB-2 board (`10c4:8c07`). The old system is the OpenCCU container started by `ccu.service`.

Rules for every phase:
* Each phase ends with a stop. The next phase starts only after the user approves it.
* Nothing is changed on the Pi without the user's OK for that phase. The commands of a phase are shown before they run.
* The old container and its volume (`ccu-data`) are never modified or removed.
* The old and the new system never run against the module at the same time.
* The backup file holds the device keys. It is copied with restricted permissions, never put in the repository, and
  deleted from every temporary location when the test is over.
* No git commit is made as part of this test (results go to the project side and are committed afterwards).

## Image delivery (the Pi has no build environment)

The arm64 image is built on the development machine with BuildKit (`PLATFORM=linux/arm64
IMAGE_TAG=openccu-lite-container:t7-arm64 build/scripts/build-local.sh single`; the runtime stage runs under QEMU),
saved with `docker save | gzip`, copied with `scp` over the shared SSH connection, checked with SHA-256 and loaded
with `sudo podman load` into the rootful store (like the other containers on the Pi). The archive and the image are
removed after the test.

## Phase 0: read-only look at the Pi (done 2026-12-28)

### Phase 0 results (2026-12-28, read-only, from the host, the backup README and RESTORE.md)

Architecture of the Pi (from `~/progs/backup/README.md`, `RESTORE.md`, the Quadlet files):
* Raspberry Pi 5, Debian 13 (trixie), aarch64, kernel 6.18.65+rpt-rpi-2712, **16 KiB page size**, boots
  from SD, 7.9 GiB RAM (about 4 GiB available), 23 GB free on `/`, Podman 5.4.2 (crun, cgroups v2),
  no Docker. Passwordless `sudo` for `rainer`.
* All applications are **rootful** Podman pods, started by Quadlet from
  `/home/rainer/progs/iobroker/podman/` (`ccu.kube` and `ccu-kube.yaml` for the OpenCCU). Pods: ioBroker
  (192.168.170.221), OpenCCU (192.168.170.222), InfluxDB, Zigbee2MQTT, EEBUS gRPC, go2rtc.
* The OpenCCU pod is the unit `ccu.service` (generated, `Restart=always`, `podman kube play --replace`),
  container `ccu-openccu`, image `ghcr.io/openccu/openccu:latest` (privileged, `/lib/modules` and
  `/run/udev/control` mounted), data volume `ccu-data` mounted at `/usr/local`, networks `bridge-net`
  (172.30.0.222) and `macvlan-net` (192.168.170.222). Nothing else depends on `ccu.service` (only
  `multi-user.target`). ioBroker reaches it over the network, not through systemd.
* All containers on this host are started by **rootful Podman** (Quadlet) and run as a non-root user inside
  (`User=`). The new container is started the same way: rootful Podman, `--user 1000:1000`, no capabilities,
  normal writable layer (no read-only root, user decision 2026-12-29). Rootless Podman is left for another day.
* Nightly backup: cron 03:15 runs `backup.sh`, which also runs `createBackup.sh` inside `ccu-openccu`.
  The window must not overlap 03:15.
* The `.sbk` is `~/progs/iobroker/backup/backup-data/ccu/2026-12-28_031505/ccu-3.89.14.20261121-2026-12-28-0315.sbk`
  (1,689,600 bytes). The CCU is OpenCCU 3.89.14.20261121. `RESTORE.md` says the CCU restore path
  has not been tested end to end yet.

USB and kernel (the important part):
* **Two Silicon Labs CP210x devices.** `10c4:8c07` is the HB-RF-USB-2 (bus 3, device 4, node
  `/dev/bus/usb/003/004`, interface `3-1.4:1.0`, bound to the host driver `hb_rf_usb_2`). `10c4:ea60` is
  the **Sonoff Zigbee dongle** (`3-1.2:1.0`, driver `cp210x`, `/dev/ttyUSB0`, used by Zigbee2MQTT).
* The host has the piVCCU kernel modules from the package `pivccu-modules-dkms` 1.0.89: `hb_rf_usb_2`,
  `generic_raw_uart`, `eq3_char_loop` (loaded at boot through `/etc/modules-load.d/eq3_char_loop.conf`; the
  other two load because the board is plugged in). They are loaded on the host, not by the container. So
  stopping `ccu.service` does **not** free the board: `hb_rf_usb_2` stays bound to `3-1.4:1.0`.
* `cp210x` and `usbserial` must **not** be removed: they also serve the Zigbee dongle. Only the one
  interface `3-1.4:1.0` is unbound from `hb_rf_usb_2` (and bound again in Phase 4). Zigbee is untouched.
* The USB nodes are `root:root 0664`. The existing rule `99-Homematic.rules` only sets
  `ID_MM_DEVICE_IGNORE`. A new rule must give group access to `10c4:8c07`. `rainer` is in `plugdev`.
* The module reports (from the old container's start log): RPI-RF-MOD on HB-RF-USB-2, **RF firmware
  4.4.22**, and the same module serves HmRF (BidCos) and HmIP, so it runs the DualCoPro firmware. This
  answers the open question about the firmware type. The new container uses only the HmIP part.
* The old container resets the module at its own start (`raw-uart: Reset radio module` in dmesg).

Consequences for the plan (applied in the phases below):
* Unbind only `3-1.4:1.0` from `hb_rf_usb_2`; never `rmmod` `cp210x`.
* The new container runs under **rootful Podman as uid 1000**, defined like `zigbee2mqtt-kube.yaml`: a pod
  with `securityContext.runAsUser: 1000`, `runAsGroup: 1000` and `supplementalGroups`, and the device as a
  `hostPath` of type `CharDevice`. For the test it is a `podman run` with the same settings
  (`--user 1000:1000 --group-add 46 --device /dev/bus/usb/003/004`, gid 46 is `plugdev`).
* **One difference from Zigbee2MQTT.** The Zigbee node `/dev/ttyUSB0` is `root:dialout 0660` by default, so
  `supplementalGroups: [20]` is enough and no udev rule exists. The HB-RF-USB-2 is a raw USB node
  (`/dev/bus/usb/003/004`), which the kernel creates as `root:root 0664`. The bridge opens it read-write
  and no group can do that. Something has to change the owner and mode of that node:
  * For the test: a one-time `sudo chgrp plugdev` and `sudo chmod 0660` on that node. It is not
    persistent and reverts at the next re-plug or reboot. No udev file is installed.
  * For production (Task 9 docs): a udev rule for `10c4:8c07` with `GROUP="plugdev", MODE="0660"`.
  * The node number changes at each re-plug, so a kube file would need the path updated. A stable
    symlink from the rule is an option; whether the bridge accepts it is a question for Task 9.
* The new container does not use the old container's networks or addresses. In the test it publishes the
  web port on `127.0.0.1` only. ioBroker is not connected, so 192.168.170.222 stays unused while the old
  system is stopped.
* The image is loaded into the rootful store (`sudo podman load`, `/var/lib/containers/storage`, 23 GB free
  on `/`). About 700 MB are needed.
* The 16 KiB page size is checked in Phase 2 with the first start (the JVM for HMIPServer and the Manager's
  Node.js must start).

Additional facts (2026-12-29):
* The real-time limits for the bridge work in the user's deployment style without annotations: a rootful Quadlet
  `.kube` unit with `[Service]` `LimitRTPRIO=10` and `LimitNICE=40` (tested on the development host,
  `evidence/task12-step2.md` "Rootful Podman"). For the window the container is started with `podman run` and
  `--ulimit rtprio=10:10 --ulimit nice=40:40`, which grants the same limits.

## Phase 1: import test on the development machine (done, no production impact)

### Result 2026-12-29 (current image): passed
amd64 image `openccu-lite-container:t7-amd64`, Podman, uid 1000, hardening flags, `OPENCCU_RADIO=none`, port on
`127.0.0.1`. The `.sbk` came from `~/task7/real.sbk` on the Pi (SHA-256 `58d84851599c25dc...e47ae2`, equal to the
original in the backup folder); the copy, the container and the volume were removed afterwards.
* `restore/check`: OpenCCU 3.89.14.20261121, 32 HmIP devices, 1 BidCos-RF device, SGTIN `3014F711A0001F5F298D7FC1`,
  security counter `fine`. `restore/apply` refuses it (422), as designed. `restore/import-devices` accepted it; the
  container restarted (boot reason `restore`); `/data/etc/config/crRFD/data` holds the identity (`.ap`, `.apkx`,
  `.bbkx`) and 32 `.dev` files; all processes run as uid 1000; every service logs under `/log`.
* Seen once in the log during the restart: `s6-fdholder-retrieve: fatal: unable to connect to a fd-holder daemon`
  (shutdown of the loggers, between the two boots). Harmless here; to look at with the logging setup.

The result of 2026-12-28 (old image) is superseded by this one.

## Phase 2: prepare the Pi (done, no downtime, old system kept running)

### Result 2026-12-29: passed
1. Image delivered: `img-arm64.tar.gz` (236 MB, SHA-256 `6db1f713...0212999`) in `~/task7`, loaded as
   `docker.io/library/openccu-lite-container:t7-arm64` (616 MB) into the rootful store.
2. First start on the Pi 5 without the module (`OPENCCU_RADIO=none`, web port on `127.0.0.1`, rootful Podman,
   `--user 1000:1000`, `--cap-drop=ALL`, the hardening of that day: a read-only root with tmpfs mounts, dropped 2026-12-29 by Task 22):
   * The API answers after 1 s. `getconf PAGESIZE` is 16384, `uname -m` aarch64: the userland runs on the 16 KiB
     kernel (this was the blocker of 2026-12-28).
   * All processes uid 1000, `CapEff` 0. Nice values: lighttpd and occulited 5, Homematic Manager 10, as designed.
   * `/log` holds one directory per service. The radio bridge logs `no radio configured`.
   * Without the tmpfs mounts of that day the image refused to start with a clear message; with Task 22 no mounts are needed.
   * Observation: `/addons/hmm/` answers 401 with `OPENCCU_AUTH=off` from `curl` (no session cookie). To check in a
     browser in the window; not a blocker.
   * Not covered without the module: HMIPServer (Java) does not start with `OPENCCU_RADIO=none`, so the JVM's first
     start on the 16 KiB kernel happens in Phase 3 (it passed in the 16 KiB VM test).
3. Backup imported into the new volume `occ-t7-data` (the old volume is not mounted): check as in Phase 1, import
   accepted, restart with boot reason `restore`, identity and 32 device files present. The volume is kept for Phase 3.
4. Production checked afterwards: `ccu.service` active, `ccu-openccu` running.

## Phase 3: the window (old system stopped)

Length: about 2 hours for both bridges, or two windows of about 1 hour (window A: `rfbridge`; window B: `bmcond`
and the comparison rounds). The user picks. Nothing in this phase runs before the user starts it.

### 3.1 Prepare (old system still running, 5 minutes)
* Read the board's node: `lsusb` and `/sys/bus/usb/devices/3-1.4` (`idVendor` `10c4`, `idProduct` `8c07`). Today
  `/dev/bus/usb/003/004`, interface `3-1.4:1.0`, driver `hb_rf_usb_2`.
* Prepare a `usbmon` text capture of bus 3 (read only, for T-2 and T-3), only if `/sys/kernel/debug/usb/usbmon`
  exists; otherwise T-2 is skipped.

### 3.2 Switch over (5 minutes)
1. `sudo systemctl stop ccu.service`; check that `ccu-openccu` is gone and `ccu-data` is unchanged.
2. Check the interface once more (`idProduct` of `3-1.4` is `8c07`), then unbind only it:
   `echo 3-1.4:1.0 | sudo tee /sys/bus/usb/drivers/hb_rf_usb_2/unbind`. The Zigbee dongle (`3-1.2:1.0`, `cp210x`)
   is not touched; check `/dev/ttyUSB0` afterwards.
3. One-time access for the container uid: `sudo chgrp plugdev /dev/bus/usb/003/004; sudo chmod 0660
   /dev/bus/usb/003/004` (reverts at re-plug or reboot; no udev rule is installed).

### 3.3 Window A: `rfbridge` (about 45 minutes)
Start (the user's setup, as `podman run`):
```
sudo podman run -d --name occ-t7 --user 1000:1000 --group-add 46 --cap-drop=ALL \
  --security-opt no-new-privileges \
  --ulimit rtprio=10:10 --ulimit nice=40:40 \
  --device /dev/bus/usb/003/004 -e OPENCCU_RADIO=usb:10c4:8c07 -e OPENCCU_LOG_LEVEL_BRIDGE=debug \
  -v occ-t7-data:/data -p 127.0.0.1:18080:8080 docker.io/library/openccu-lite-container:t7-arm64
```
Checks in this order; the first failure of 1 to 5 ends the window and Phase 4 starts:
1. Bridge: `priority: SCHED_FIFO 10` in `/log/radio-bridge/current`; USB open as uid 1000, interface claimed, CP210x
   setup and reset pulse without error (spec O-2: which latch form the board accepts is in the debug log).
2. HMIPServer (Java) starts on the 16 KiB kernel, logs which serial library it loaded, and the adapter handshake with
   the key server completes.
3. The HmIP interface is connected and the 32 devices of the backup are listed in the Homematic Manager (browser over
   an SSH tunnel to `127.0.0.1:18080`). One actuator is switched from the Manager (light on and off).
4. LEDs: `OPENCCU_RADIO_LEDS=off` (restart the container) darkens all three; `on` lights red and green.
5. Reset timing (O-5): time from start to the first module frame in the bridge log.
Measurements (spec 8.2), `rfmeasure` inside the container on the PTY, numbers into `evidence/task7-*.md`:
* T-1 round trip: `rfmeasure --count 1000 --interval 20ms /run/openccu/raw-uart`. Only while HMIPServer is stopped
  (`s6-svc -d /run/service/hmipserver`), because both cannot own the PTY at once; started again afterwards.
* T-4 CPU: `rfmeasure --proc <bridge pid> --seconds 60`, idle and with devices switching.
* T-5 under load: T-1 again with the Manager open and clicked through, and with ioBroker admin open on the host.
* T-3 (b) hot unplug (user agreed, 2026-12-29): unplug and re-plug the board. The host's `hb_rf_usb_2` module is still
  loaded and binds the board again at once, and the node number changes. So after the re-plug: read the new node, unbind
  `3-1.4:1.0` again (3.2.2), repeat the access step (3.2.3), restart the container with the new `--device` path, and
  measure the time to the first module frame. Watch the bridge log during the unplug (disconnect handling, O-8).
* T-6 integrity: the `stats` lines (`bad`, `drops`, `errors`) over the whole window.

### 3.3b Coprocessor update tool, read only (Task 23, about 5 minutes)
With HMIPServer stopped (`s6-svc -d /run/service/hmipserver`): find out whether eQ-3's `hmip-copro-update.jar` (in the image)
can talk to the module over the PTY: run it only with options that identify the module and read its firmware version
(check its usage text first; no option that writes or flashes). Record the output. Start HMIPServer again afterwards.

### 3.4 Window B: `bmcond` (about 45 minutes)
The same container with `-e OPENCCU_RADIO_BRIDGE=bmcond` (development switch). The same checks 1 to 3 and the same
measurements T-1, T-4, T-5, back to back with `rfbridge` (A, B, A, B where time allows). bmcond gets no real-time
priority (it sets none); that is part of the comparison.

### 3.5 End of the window
Stop and remove `occ-t7` (the volume `occ-t7-data` stays for analysis), then Phase 4.

## Phase 4: way back (about 5 minutes, always done)
1. `sudo podman rm -f occ-t7`.
2. Give the board back to the host driver: `echo 3-1.4:1.0 | sudo tee /sys/bus/usb/drivers/hb_rf_usb_2/bind`. If that
   fails: unplug and re-plug the board, or reboot the Pi.
3. `sudo systemctl start ccu.service`.
4. Check that the old system is up, its HmIP interface is connected and a device answers; the user confirms that the
   lights work. Restart the ioBroker `hm-rpc` instance if it does not reconnect on its own.

## Cleanup after the test
Remove `~/task7/img-arm64.tar.gz`, the loaded image `t7-arm64`, the scripts in `~/task7` and the `.sbk` copies, unless
the user wants them for another round. Decide with the user whether `occ-t7-data` stays. The device node's owner and
mode revert at the next re-plug or reboot.

## Risks
* The JVM's first start on the 16 KiB kernel (HMIPServer) happens in Phase 3; it passed in the 16 KiB VM test only.
* The unbind takes the board from the old system until Phase 4 binds it again. A wrong unbind (the Zigbee interface
  `3-1.2:1.0`) would take down Zigbee2MQTT; the interface is checked right before the command.
* The reset pulse and the CP210x setup of `rfbridge` meet the real board for the first time; the latch form (O-2) and
  the polarity are untested. A module that no longer answers may need a power cycle (unplug the board).
* A device could lose its connection and need re-pairing. The design (same module, imported keys) should prevent it;
  the safeguards are the verified backup and the untouched old volume.
* Two bridges in one round double the time without the old system; splitting into two windows reduces it.

## Not part of this round
ioBroker (`hm-rpc` classic and openccu-lite daemon), the 24 h soak, a device firmware update, HB-RF-ETH (no box in the
inventory), the kernel-driver-bound case with detach.

## Open points for the user
* Settled (user, 2026-12-29): one window of about 2 hours, on 2026-12-30 (not around 03:15, the nightly backup); the
  hot-unplug test is included; the user confirms at home that lights work again after Phase 4.
