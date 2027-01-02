# Handover: automated switch to openccu-lite for the 24 h soak test (for another session)
State of 2027-01-01. Prepared by the session that also does the rc.2 rebase of the occulited patches (workflow `rc2-rebase-external-radio`).
Read first: `handover.md`, `tasks.md` (Task 7 and the working rules), `evidence/iobroker-test-2026-12-31.md`, `evidence/replug-test-2026-12-31.md`.

## Timing decision (user, 2027-01-01)
The Pi is the user's production system. The soak waits until openccu-lite 3.1.0 is released (and the container image for it exists), unless the user
decides otherwise. Until then only the preparation happens: the scripts, their test on nuc8, and the rc.2 rebase. Do not start a production switch
on a release candidate.

## Goal (user, 2027-01-01)
Switch the production CCU container on pi-home to openccu-lite for 24 hours, then switch back. The switch must be quick, so it is automated:
the agent changes the configuration of the `hm-rpc` instances of the production ioBroker itself. The switch back is automated too.
The user is present for the first real switch (the lights and the doorbell are checked by the user).

## Preconditions (not done when this was written)
1. An image with occulited from the release `v3.1.0` (until then `v3.1.0-rc.2`, the merged `RADIO_BACKEND=external`) (the merged `RADIO_BACKEND=external`): the rebase of patches/occulited (workflow
   `rc2-rebase-external-radio`, report `.agents/tasks/rc2-rebase/report.md`) must be finished, committed, tagged and published as a dev image.
   The soak uses the image that will be released. Do not soak on `3.1.0-rc.0-dev-r4` (it still has the old radio patches).
2. A real `openccu.kube` Quadlet unit with a clean pod YAML (see `docs/examples/`), `Restart=always`, `RestartSec=5`, `LimitRTPRIO=10`, `LimitNICE=40`,
   `Network=bridge-net.network`, the radio as `hostPath /dev/openccu-radio` (`CharDevice`) mounted at `/dev/bus/usb/099/001`, `supplementalGroups: [46]`,
   `OPENCCU_RADIO=usb:10c4:8c07`, `OPENCCU_RADIO_MODE=shared`, a named volume for `/data` (decide: the existing `occ-t7-data` with the imported backup,
   or a fresh import of the newest CCU backup, see the Pi's `~/progs/iobroker/backup/backup-data/ccu/<timestamp>/`), the web port published.
   The udev rule `/etc/udev/rules.d/99-openccu-radio.rules` is already installed and stays.
3. The user decisions below.

## Facts about the Pi (verified 2026-12-31)
* Rootful Podman 5.4.2, Quadlet units in `/etc/containers/systemd/` (`ccu.kube`, `iobroker.kube`, `zigbee2mqtt.kube`, `influxdb.kube`, `go2rtc.kube`,
  `eebus-grpc.kube`, networks `bridge-net.network`, `macvlan-net.network`). Sources of the units and pod YAMLs: `~/progs/iobroker/podman/`.
  Host notes: `~/progs/backup/README.md`, `RESTORE.md`. Nightly backups by cron at 03:15: no switch around that time.
* The old system: `ccu.service` (container `ccu-openccu`, image `ghcr.io/openccu/openccu:latest`, volume `ccu-data`, address 192.168.170.222).
  The production ioBroker container is `iobroker-iobroker` (pod `iobroker`, image `ghcr.io/fernetmenta/iobroker:8.0.2`); its `hm-rpc` instances point
  at 192.168.170.222. Passwordless `sudo` for `rainer`. Access only through the shared SSH connection the user opens:
  `ssh -o ControlPath=$HOME/.ssh/cm-pi-home rainer@pi-home.green` (ask the user to open it: `ssh -M -S ~/.ssh/cm-pi-home -o ControlPersist=4h -fN rainer@pi-home.green`).
* The board: HB-RF-USB-2 (RPI-RF-MOD, DualCoPro), USB `3-1.4`, `10c4:8c07`. The host driver `hb_rf_usb_2` (piVCCU) holds it while `ccu.service` runs; our
  bridge detaches it unprivileged at start (`usb: detached kernel driver hb_rf_usb_2 from interface 0`) and the kernel binds it again when the bridge closes it.
  The Zigbee dongle is `3-1.2` on `cp210x`: never touch it.
* Pushing: `git -c credential.helper= -c 'credential.helper=!gh auth git-credential' push https://github.com/FernetMenta/openccu-lite-container.git <ref>`.

## Design of the automation (proposal, to agree with the user)
A script pair on the dev host (kept in the repo under `build/scripts/` or in `.kiro` notes, decide), run over the shared SSH connection, each with `--dry-run`:
`soak-switch-on.sh` and `soak-switch-off.sh`.
* Way: the `iobroker` command inside the production ioBroker container (`sudo podman exec iobroker-iobroker iobroker object get|extend system.adapter.hm-rpc.N ...`),
  as done on the test ioBroker on 2026-12-31. Not the MCP server for the switch (see below).
* Switch on:
  1. Pre-checks: the instances are connected, `ccu.service` healthy, the new image pulled, the udev symlink present, free disk.
  2. Save `system.adapter.hm-rpc.N` of every instance to a dated file on the Pi (no password field printed). Count the objects of each instance
     (`iobroker object list "hm-rpc.N.*" | wc -l`).
  3. `systemctl stop ccu.service`; `systemctl disable ccu.service` for the 24 hours (a Pi reboot must not start the old CCU and take the board);
     `enable --now` the new unit (an `openccu.service` from `openccu.kube`; Quadlet units cannot be enabled by `systemctl enable`, they use `[Install]`
     in the .kube: check how the existing units do it).
  4. Wait until `HmIP-RF` and `BidCos-RF` are registered (log lines `rpc: registered`), about 30 to 40 s.
  5. For each instance: get a token without the pairing dialog (create it inside the container with an administrator session: `occulited token ...` or
     `POST /api/auth/v1/tokens`, scopes `meta:read rpc:configure` as the pairing minted: `devices:configure names:read`), write it into `native.liteToken`
     and set `daemon=openccu-lite`, `homematicAddress`, `homematicPort`, `useHttps=false`, `liteInterface` (`HmIP-RF` or `BidCos-RF`), then restart the instance.
  6. Checks: each instance is alive and connected, states update (read a known state), the object count is unchanged (the ids must stay the same), the
     log of the instance has no errors. On any failed check: automatic rollback.
* Rollback / switch off: restore the saved instance objects, restart the instances, `systemctl disable --now` the new unit, bind the board to
  `hb_rf_usb_2` if the kernel did not (check `ls /sys/bus/usb/drivers/hb_rf_usb_2/`, `idProduct` 8c07 first), `enable --now ccu.service`, check the
  instances are connected to the old CCU. The user checks the lights and the doorbell.
* Test the scripts first on nuc8 against a throw-away ioBroker (`ghcr.io/fernetmenta/iobroker:8.0.2`, hm-rpc 4.3.x, a container with `OPENCCU_RADIO=none`
  and a fake radio is enough for the switch logic); the lights and the real radio can only be checked on the Pi with the user present.

## The ioBroker MCP server (user, 2027-01-01)
The user configured an MCP server for this workspace: an ioBroker adapter that lets an agent control ioBroker (read and write states). It is for
monitoring during the soak (instance connected, states arriving) and maybe for checks of the switch. Findings of the first session:
* The tools were not visible in the session in which it was added (MCP servers load at session start or after an MCP reload). A new session should list them
  as `tool::<server>::<tool>`. Kiro blocks reading `~/.kiro/settings/mcp.json` (credentials): do not try to work around it.
* The server's password comes from the user's `.profile`; it has to be in the environment of the process that starts Kiro / the server. Sourcing it in the agent's
  bash tool does not reach the server process. Never read or print the password.
* Test plan: read-only calls first (list instances, `hm-rpc.0` connected, read one state); a write test only on a harmless object chosen by the user.
* Whether the adapter can edit instance settings is unknown; the script path above does not depend on it.

## Production ioBroker instances (read 2027-01-02 through the ioBroker MCP server, `list_instances`, read-only)
`hm-rpc.0` and `hm-rpc.1` (4.3.3), both alive and connected to the old CCU; `hm-rega.0` (6.1.0), connected. `hm-rega` does not work with openccu-lite
(no ReGa): the switch has to stop `hm-rega.0` for the soak and start it again at the switch back. The MCP server works from nuc8 after: the home CA
(`CN=fritz.box`) in nuc8's trust store (`/usr/local/share/ca-certificates/myCa.crt`), `SSL_CERT_FILE` and `NODE_EXTRA_CA_CERTS` in `~/.profile`, and
the Kiro server on nuc8 restarted with that environment (it does not read `.profile` by itself). Its URL is `https://iobroker.green:8011/mcp`.

## Decisions needed from the user
1. Which `hm-rpc` instances exist (numbers, protocol, current address and port) (read them read-only from the Pi) and which get converted.
2. Disable `ccu.service` for the 24 hours (recommended), and how the user wants the reboot case handled.
3. The data for the soak: the existing `occ-t7-data` or a fresh import of the newest CCU backup (devices paired since then, new keys).
4. Network: the ioBroker pod and the new container on `bridge-net`, the address `http://openccu:8080` for the instances; what else uses 192.168.170.222
   (bookmarks, other clients) and must change for the soak.
5. Soak period and what to record (RSS of the processes, restarts, bridge counters, `groups` warning, event delivery in ioBroker); the comparison of
   HMIPServer's RSS with and without jemalloc is a later item (Task 21).
6. Timing: not around 03:15 (backups); a day when the user can check the lights at the switch and at the switch back.

## Things to check during the soak (from 2026-12-31 findings)
Doorbell presses (BidCos-RF), HmIP-BRC2 events, dimmer switching from ioBroker, container restarts (`podman ps`, `systemctl show openccu -p NRestarts`),
the bridge `stats` line (errors, drops), log growth under `/log`, the `groups: hmipserver did not accept the session` warning (seen once on 2026-12-31),
the Manager device pictures (fetched from port 80, known issue, Task 7), no `hb_rf_usb_2` rebind loop.
