# Handover for the next session: remaining work, starting with the automated soak switch
State of 2027-01-02 evening. This is the entry point for the next session. Read it first, then `handover.md` (repository, pushing, done list),
`tasks.md` (open tasks and the working rules), and for the Pi `evidence/rc2-test-2027-01-02.md` (the latest hardware test).

## State in one paragraph
Everything is committed and pushed: `main` up to `62d1f99`, `specs` up to `c63d770`. The newest image is
`ghcr.io/fernetmenta/openccu-lite-container:3.1.0-rc.2-dev-r4` (public): openccu-lite 3.1.0-rc.2 with occulited's `RADIO_BACKEND=external`, the re-plug
recovery, jemalloc and the arena cap, classic RPC off by default, the Manager's device pictures and the heating-group session fix. All of it passed
on the Pi (windows on 2026-12-31, 2027-01-02 twice). The production Pi runs the old system (`ccu.service`) again. On nuc8 the disk was cleaned
(56 GB free, the BuildKit cache of `mybuilder` is empty: the next local build is cold).

## Order of the remaining work (user's plan)
1. Prepare the soak switch scripts and test them on nuc8 (this note, below). No Pi window needed for that.
2. Wait for openccu-lite 3.1.0 (the Pi is production; no production switch on a release candidate, user 2027-01-01). Then:
   the first release (Task 26: rename `## [WORK IN PROGRESS]` in CHANGELOG.md to `## [3.1.0.0] <date>`, push the signal tag `3.1.0.0`;
   `release-promote.yml` creates `3.1.0-r1`, which builds and publishes with `latest`), then the 24 h soak with that release image.
3. occulited PR #3 (https://git.openccu-lite.de/openccu-lite/occulited/pulls/3): the user replied on 2027-01-02 13:02 with the rc.2 test results, the
   false rfd serial warning and the offer to upstream three small patches (heap variable `OCCULITED_HMIP_HEAP_MB` = `patches/occulited/3.1.x/0009`,
   rfd as a service when the external BidCos path is set = `3.1.x/0015`, the restart hook for restore/import = `0006`). Check for an answer
   (Gitea API: `https://git.openccu-lite.de/api/v1/repos/openccu-lite/occulited/issues/3/comments`); if accepted, prepare the pull requests (the user posts).
4. Smaller open items (tasks.md): ioBroker with BidCos-RF over lite-rpc (needs a short window, the doorbell); no pairing code in the hm-rpc dialog
   (check with the throw-away ioBroker on nuc8, then a short report to the hm-rpc maintainer); HmIP-only: one failed first switch after a restart (watch);
   later/optional: Tasks 23, 8, 14, 15, 16a, 13, 28 (revisit which version a push builds after the first release).

## Working rules that matter here (the user's; also in tasks.md and the agent memory)
* No commits or pushes unless the user asks. The agent pushes over HTTPS with gh when asked:
  `git -c credential.helper= -c 'credential.helper=!gh auth git-credential' push https://github.com/FernetMenta/openccu-lite-container.git <ref>`.
  Pushing changes under `.github/workflows/` needs the `workflow` scope (`gh auth refresh -h github.com -s workflow`, the user does it).
* Code and user docs go to `main` (the main checkout), notes to `specs` (the worktree `.kiro/`). User docs without history.
* The production Pi only in windows the user agrees to, each phase approved, the old system always restored; the user checks the lights and
  the doorbell. Access only through the shared SSH connection the user opens (below). Never touch the Zigbee dongle (`3-1.2`, `cp210x`).
* Only the tests a change touches; long commands in the background with a log and polling; clean up what you create by name.

## The Pi (verified 2026-12-31 to 2027-01-02)
* Rootful Podman 5.4.2, Quadlet units in `/etc/containers/systemd/` (`ccu.kube`, `iobroker.kube`, `zigbee2mqtt.kube`, `influxdb.kube`, `go2rtc.kube`,
  `eebus-grpc.kube`, networks `bridge-net.network`, `macvlan-net.network`). Sources: `~/progs/iobroker/podman/`. Host notes: `~/progs/backup/README.md`,
  `RESTORE.md`. Nightly backups by cron at 03:15 (the CCU `.sbk` lands in `~/progs/iobroker/backup/backup-data/ccu/<date>_0315xx/`): no switch then.
* Old system: `ccu.service`, container `ccu-openccu`, volume `ccu-data`, address 192.168.170.222. Production ioBroker: container `iobroker-iobroker`
  (pod `iobroker`, `ghcr.io/fernetmenta/iobroker:8.0.2`), on `bridge-net` (172.30.0.4) and `macvlan-net` (192.168.170.221, `iobroker.green`).
* SSH: the user opens `ssh -M -S ~/.ssh/cm-pi-home -o ControlPersist=4h -fN rainer@pi-home.green`; the agent uses
  `ssh -o ControlPath=$HOME/.ssh/cm-pi-home -o BatchMode=yes rainer@pi-home.green ...` (check with `ssh -S ~/.ssh/cm-pi-home -O check rainer@pi-home.green`).
  Passwordless `sudo`.
* Board: HB-RF-USB-2 with an RPI-RF-MOD (DualCoPro 4.4.22, serial `TEQ0268225`, SGTIN 3014F711A0001F5F298D7FC1), USB `3-1.4`, `10c4:8c07`. The udev rule
  `/etc/udev/rules.d/99-openccu-radio.rules` (group plugdev 46, mode 0660, symlink `/dev/openccu-radio`) is installed and stays. The piVCCU driver
  `hb_rf_usb_2` holds the board while `ccu.service` runs; the bridge detaches it at start, the kernel binds it again when the bridge closes it.
* Test material on the Pi: volume `occ-rc2-data` (today's CCU backup imported, 32 HmIP devices, the doorbell, BidCos address 0x0b1a1e, an
  administrator account created by the user); `~/task7/occ-test-pod.yaml` (shared mode, `127.0.0.1:18080`, `occ-rc2-data`, image `dev-r4`);
  the test unit `occ-test.kube` is written per window and removed afterwards (template in `notes/rc2-hardware-test-plan.md`).
* Recovery times seen: start to HmIP-RF 20 s (shared) / 10 s (HmIP only); re-plug about 40 s; chain restart 23 s.

## The soak switch: goal and design (proposal, to agree with the user)
Goal (user, 2027-01-01): switch the production CCU to openccu-lite for 24 hours and back, quickly and automated; the agent changes the production
ioBroker's instance configuration itself. The user is present at the first real switch.
Production instances (read 2027-01-02 through the ioBroker MCP server, read-only): `hm-rpc.0` and `hm-rpc.1` (4.3.3, connected to the old CCU),
`hm-rega.0` (6.1.0, connected). `hm-rega` does not work with openccu-lite (no ReGa): stop it for the soak, start it again at the switch back.
Read the two hm-rpc instances' settings read-only first (which is HmIP-RF, which BidCos-RF, address, port, callback) without printing secret fields.

Script pair on nuc8 (decide: `build/scripts/` in the repo or the notes), run over the shared SSH connection, each with `--dry-run`:
`soak-switch-on.sh` and `soak-switch-off.sh`.
* Way: the `iobroker` command inside the production ioBroker container
  (`sudo podman exec iobroker-iobroker iobroker object get|extend system.adapter.hm-rpc.N ...`), as done on the test ioBroker on 2026-12-31;
  `iobroker object extend ... '{"common":{"enabled":false}}'` to stop an instance. The MCP server is for monitoring, not for the switch.
* Switch on:
  1. Pre-checks: instances connected, `ccu.service` healthy, the image pulled, `/dev/openccu-radio` present, free disk.
  2. Save `system.adapter.hm-rpc.0`, `.1` and `hm-rega.0` to a dated file on the Pi; count each instance's objects (`iobroker object list "hm-rpc.N.*" | wc -l`).
  3. `systemctl stop ccu.service` and disable it for the 24 hours (a reboot must not start it and take the board): check how the Quadlet `ccu.kube` is
     enabled (`[Install]` in the .kube, generated unit) and how to switch that off and back; start the new `openccu.kube` (written for the soak, see below).
  4. Wait for `rpc: registered` of BidCos-RF and HmIP-RF (20 to 40 s).
  5. Stop `hm-rega.0`. For each hm-rpc instance: a token without the pairing dialog (created in the container: `occulited token ...` or the tokens API
     with an administrator session; the pairing minted `meta:read rpc:configure` for the access `devices:configure names:read`), written into
     `native.liteToken`; set `daemon=openccu-lite`, `homematicAddress` (the container name on `bridge-net`, e.g. `openccu`, or its address),
     `homematicPort=8080`, `useHttps=false`, `liteInterface` (HmIP-RF or BidCos-RF); restart the instance.
  6. Checks: each instance alive and connected, states update, the object count is unchanged (object ids must not change), no errors in the instance
     log. On any failed check: automatic rollback.
* Switch off / rollback: restore the saved instance objects (hm-rpc.0, .1, hm-rega.0), restart them, stop and disable the new unit, bind the board to
  `hb_rf_usb_2` if the kernel did not (check `idProduct` 8c07 first), enable and start `ccu.service`, check the instances are connected to the old CCU.
  The user checks the lights and the doorbell.
* The soak unit `openccu.kube`: like `docs/examples/podman-quadlet-rootful.kube` with a clean pod YAML: image the release (`3.1.0-r1`), `Restart=always`,
  `RestartSec=5`, `LimitRTPRIO=10`, `LimitNICE=40`, `Network=bridge-net.network`, radio `hostPath /dev/openccu-radio` (`CharDevice`) at
  `/dev/bus/usb/099/001`, `supplementalGroups: [46]`, `OPENCCU_RADIO=usb:10c4:8c07`, `OPENCCU_RADIO_MODE=shared`, a volume for `/data`, the web port
  published as the user decides. Note: a container set up for a USB module does not start while the board is unplugged (accepted by the user,
  docs/radio.md).
* Test first on nuc8 with a throw-away ioBroker (`ghcr.io/fernetmenta/iobroker:8.0.2`, install hm-rpc, two instances configured like production in classic
  mode against a CCU stand-in) and the image with `OPENCCU_RADIO=none` or the fake radio (`tests/fake-radio.py`): the switch logic, the object count,
  the rollback. The lights and the real radio only on the Pi with the user.

## The ioBroker MCP server (works since 2027-01-02)
The adapter `mcp.0` (1.5.1) in the production ioBroker, URL `https://iobroker.green:8011/mcp`. In this workspace its tools are `tool::iobroker::*`
(for example `list_instances`, `get_states`, `get_object`, `history_query`, `set_state`, `get_logs`): load with `load_resource`, call with `tool_call`.
Read-only calls are fine; a write (set_state, set_object, delete_*) only when the user asks, and never on a production light without the user.
What made it work on nuc8: the home CA (`CN=fritz.box`) installed in nuc8's trust store (`/usr/local/share/ca-certificates/myCa.crt`, copied from the Pi),
`SSL_CERT_FILE` and `NODE_EXTRA_CA_CERTS` in `~/.profile` (backup `~/.profile.bak-2027-01-02`), and the Kiro server on nuc8 restarted from an environment
that read `.profile` (it does not read it by itself). The server's password also comes from the user's environment: never read or print it; Kiro
blocks reading `~/.kiro/settings/mcp.json`, do not work around that. The nvm `node` on nuc8 has file capabilities, so it ignores `NODE_*` variables.
Use it during the soak to watch the instances (connected), event delivery (state timestamps of the doorbell, the BRC2, the dimmer) and the logs.

## Decisions needed from the user before the soak
1. Which of `hm-rpc.0`/`.1` is HmIP-RF and which BidCos-RF, and that both get converted (yes, assumed).
2. Disable `ccu.service` for the 24 hours (recommended) and the reboot case.
3. The data: `occ-rc2-data` (today's backup) or a fresh import of the newest CCU backup on the soak day (recommended: fresh, devices may have changed).
4. Network: the new container on `bridge-net` next to ioBroker (address `http://openccu:8080` or its IP for the instances); whether the web port is
   published on the LAN for the user; what else uses 192.168.170.222 and must change for the soak.
5. What to record during the soak (RSS per process, restarts, bridge `stats` errors/drops, log growth under `/log`, event delivery in ioBroker);
   the HMIPServer RSS with and without jemalloc is a later item (Task 21).
6. Timing: not around 03:15; a day when the user can check the lights at both switches.

## Things to watch during the soak
Doorbell (BidCos-RF), HmIP-BRC2 events, the dimmer from ioBroker, container restarts (`systemctl show openccu -p NRestarts`), the bridge `stats` line,
log growth, the heating groups API (`GET /api/system/v1/groups` 200), no `hb_rf_usb_2` rebind loop, the Interfaces page warning "rfd reports CCU2
TEQ0268225, not the imported identity" (known false alarm, reported upstream).
