# Hardware test: re-plug recovery on pi-home (for review)
Image `ghcr.io/fernetmenta/openccu-lite-container:3.1.0-rc.0-dev-r3` (commit 2ddfc3e). Rules as always: each phase ends with a stop; the old system and
`ccu-data` are never changed; old and new never use the module at the same time; the old system is restored at the end. Estimated window: 30 minutes.

## Phase P: preparation, no downtime
1. Pull the image: `sudo podman pull ghcr.io/fernetmenta/openccu-lite-container:3.1.0-rc.0-dev-r3`.
2. Install the udev rule (user decision: it stays installed; the old system uses the kernel driver, not the usbfs node, so it is not affected):
   ```
   sudo tee /etc/udev/rules.d/99-openccu-radio.rules <<'R'
   SUBSYSTEM=="usb", ENV{DEVTYPE}=="usb_device", ATTR{idVendor}=="10c4", ATTR{idProduct}=="8c07|8d81|8d91|8e4a", GROUP="plugdev", MODE="0660", SYMLINK+="openccu-radio"
   R
   sudo udevadm control --reload && sudo udevadm trigger --subsystem-match=usb --attr-match=idProduct=8c07
   ls -lL /dev/openccu-radio; readlink /dev/openccu-radio   # expect crw-rw---- root plugdev 189,N -> bus/usb/003/DDD
   ```
   Check that `ccu.service` still runs normally afterwards (lights).
3. Write the test unit (not enabled, never started at boot): `/etc/containers/systemd/occ-test.kube` and `~/task7/occ-test-pod.yaml`.
   * `.kube`: `Yaml=/home/rainer/task7/occ-test-pod.yaml`, `Network=bridge-net.network`, `[Service] LimitRTPRIO=10`, `LimitNICE=40`,
     `Restart=always`, `RestartSec=5`; no `[Install]` section.
   * Pod YAML (clean, no io.podman annotations): pod `occ-test`, `restartPolicy: Never`, `runAsUser: 1000`, `runAsGroup: 1000`,
     `supplementalGroups: [46]`, capabilities dropped, `allowPrivilegeEscalation: false`; env `OPENCCU_RADIO=usb:10c4:8c07`,
     `OPENCCU_RADIO_MODE=shared`; port `hostIP: 127.0.0.1`, `hostPort: 18080` -> 8080; volume `occ-t7-data` (existing, as PVC claim name) on `/data`;
     `hostPath /dev/openccu-radio` (`CharDevice`) mounted at `/dev/bus/usb/099/001`.
   * `sudo systemctl daemon-reload`; `systemctl cat occ-test` shows the generated `kube play --replace`.

## Phase W: the window
1. `sudo systemctl stop ccu.service`. The piVCCU driver `hb_rf_usb_2` stays loaded and bound: no manual unbind this time (the bridge detaches it).
2. `sudo systemctl start occ-test`. Expect in the log: `usb: detached kernel driver hb_rf_usb_2 from interface 0`, `usb: opened /dev/bus/usb/099/001`,
   copro running, the SGTIN, rfd CONNECTED, HmIP-RF registered. Note the `DDD` of `readlink /dev/openccu-radio`.
3. Re-plug (the user unplugs, waits about 10 s, plugs in). Expect: `lost usb 10c4:8c07` at unplug, the container stays up (web UI answers);
   within about 4 s of the plug-in `radio module is back as another USB device: stopping with status 76`; the unit restarts (`journalctl -u occ-test`);
   after the restart `readlink` shows a new `DDD`, the detach line appears again (hb_rf_usb_2 bound the board at the re-plug), HmIP-RF registered.
   Record the times: plug-in, exit line, unit restart, HmIP-RF registered.
4. Functional check: the user switches a light from the Homematic Manager in the container's UI (tunnel to 127.0.0.1:18080) and presses the HmIP-BRC2
   and the doorbell (events in the Manager).
5. Unplugged at restart: unplug, wait until the container is up without the module, then `sudo systemctl restart occ-test`. Expect the start to fail on
   the missing `/dev/openccu-radio` and systemd to retry every 5 s; plug in: the unit comes up by itself.
6. Flapping (optional, user's choice): unplug and plug within 2 s. Expect at most one restart; no `start-limit-hit` in `systemctl status occ-test`.

## Phase B: way back (always)
1. `sudo systemctl stop occ-test`; `sudo rm /etc/containers/systemd/occ-test.kube`; `sudo systemctl daemon-reload`. The volume `occ-t7-data` stays.
2. If `ls /sys/bus/usb/drivers/hb_rf_usb_2/` does not list `3-1.4:1.0`: `echo 3-1.4:1.0 | sudo tee /sys/bus/usb/drivers/hb_rf_usb_2/bind`
   (check `idProduct` 8c07 first).
3. `sudo systemctl start ccu.service`; the user checks the lights and the doorbell through the production ioBroker.
4. The udev rule stays (user decision); `~/task7/occ-test-pod.yaml` stays for the next round.

## Open points
* Whether the kernel binds `hb_rf_usb_2` again by itself when the bridge closes the board (step B.2 covers both cases).
* Docker and Compose are not part of this round (tested on nuc8).
