# Hardware test: openccu-lite 3.1.0-rc.2 with RADIO_BACKEND=external on pi-home (for review)
Image `ghcr.io/fernetmenta/openccu-lite-container:3.1.0-rc.2-dev-r3` (commit see tag). Rules as always: each phase ends with a stop; the old system and `ccu-data`
are never changed; old and new never use the module at the same time; the old system is restored at the end. Estimated window: 40 minutes.
Expected changes against the 2026-12-31 window: the image sets `RADIO_BACKEND=external` and the paths, occulited no longer renders multimacd's config (the image
does), the module is probed on the PTY, the Interfaces page shows the probed hardware. Report: `.agents/tasks/rc2-rebase/report.md` (not versioned).

## Phase P: preparation, no downtime
1. Wait for the CI run of the tag `3.1.0-rc.2-dev-r3` (about 30 minutes) and pull the image: `sudo podman pull ghcr.io/fernetmenta/openccu-lite-container:3.1.0-rc.2-dev-r3`.
2. In `~/task7/occ-test-pod.yaml` set the image tag to `3.1.0-rc.2-dev-r3` (the rest stays: shared mode, `127.0.0.1:18080`, volume `occ-rc2-data`,
   `/dev/openccu-radio` at `/dev/bus/usb/099/001`). Write `/etc/containers/systemd/occ-test.kube` as on 2026-12-31 (`Network=bridge-net.network`, `LimitRTPRIO=10`,
   `LimitNICE=40`, `Restart=always`, `RestartSec=5`, no `[Install]`), `sudo systemctl daemon-reload`.
3. New data (user, 2027-01-02: `occ-t7-data` was pruned): import today's CCU backup
   (`~/progs/iobroker/backup/backup-data/ccu/2027-01-02_031505/ccu-3.89.16.20261223-2027-01-02-0315.sbk`) into a new volume `occ-rc2-data`, on the Pi
   only (the file holds the device keys; never copy it off the Pi, print only the check summary). A temporary container with `OPENCCU_RADIO=none`,
   `OPENCCU_AUTH=off` (no password needed for the import; the test unit runs with the login on, so the user sets up the administrator at the first
   visit), `--restart=always`, `127.0.0.1:18080`: `restore/check`, `restore/import-devices`, wait for the restart, check devices, keys and
   `/data/etc/config/ids` (note the BidCos address for later), remove the container. The pod YAML uses `claimName: occ-rc2-data`.

## Phase W: the window
1. `sudo systemctl stop ccu.service`. `sudo systemctl start occ-test`.
2. Start checks (shared mode): log lines `detached kernel driver`, `usb: opened`, copro running, the probe (`radio modules` in the UI or API shows `RPI-RF-MOD`,
   the serial `TEQ0268225`, the SGTIN, the firmware), rfd started, BidCos-RF, HmIP-RF and VirtualDevices registered, time to HmIP-RF. The file `/var/etc/multimacd.conf`
   in the container has the PTY `/run/openccu/raw-uart`, the loop master `unix:/run/openccu/mmd.sock` and both slaves. `/data/etc/config/ids` still has the address of step P3.
   The Interfaces page (user, through the tunnel to 127.0.0.1:18080, login `adnim`) shows the probed hardware. No ERROR lines.
3. Function: the user sets the living-room dimmer to 70 % and back, presses the HmIP-BRC2, and presses the doorbell (the agent raises the bridge log to trace for it and
   reads the frames afterwards, as on 2026-12-31).
4. Shared-mode chain (the cases S-b to S-d that CI and rootless Podman could not run on the Pi): `sudo podman exec occ-test-openccu s6-svc -t /run/service/multimacd`;
   expect multimacd, rfd and HMIPServer to restart and both interfaces to register again; time it.
5. Task 21 on the Pi with the radio: the java process (HMIPServer) has `MALLOC_ARENA_MAX=2` and no jemalloc in its maps; the Manager has jemalloc.
6. Re-plug once with the new patches: unplug, wait 10 s, plug in; expect exit 76, the restart, the same checks as step 2 (probe, multimacd.conf, ids), and a light switch.
7. HmIP-only mode (default mode, about 5 minutes): remove `OPENCCU_RADIO_MODE` from the pod YAML, `sudo systemctl restart occ-test`; expect HMIPServer on
   `/run/openccu/raw-uart`, no rfd and no multimacd, the probe works, HmIP-RF registered; the user switches the light once. (The doorbell does not work in this mode.)

## Phase B: way back (always)
1. `sudo systemctl stop occ-test`; `sudo rm /etc/containers/systemd/occ-test.kube`; `sudo systemctl daemon-reload`. The volume `occ-rc2-data` stays.
2. If `ls /sys/bus/usb/drivers/hb_rf_usb_2/` does not list `3-1.4:1.0`: check `idProduct` 8c07, then `echo 3-1.4:1.0 | sudo tee /sys/bus/usb/drivers/hb_rf_usb_2/bind`
   (on 2026-12-31 the kernel bound it by itself).
3. `sudo systemctl start ccu.service`; the user checks the lights and the doorbell through the production ioBroker. The udev rule stays.

## After the window
* Write the evidence (`evidence/rc2-test-<date>.md`) and the results into Task 7 and Task 25 of `tasks.md`.
* Reply in occulited PR #3 with the results (the probe on the real board, the BidCos address, what the Interfaces page shows) and offer the upstream candidates
  (heap variable, the service-list rule, the restart hook of patch 0006).

## Open points
* Whether the probed hardware name on the Interfaces page is acceptable to the user, or whether the label should win (a question for upstream).
