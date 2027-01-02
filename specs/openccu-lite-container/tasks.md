# Tasks: openccu-lite container component

Closed tasks and the finished history of the open ones: [tasks-done.md](tasks-done.md), by task number. This file holds the working rules and the open tasks only.
Status as of 2026-12-31. Task numbers are the same in both files.
Requirement references are to `requirements.md`.

## Working rules (agreed with the user; read before starting a task)

* No commits and no pushes unless the user asks. Work in place in this directory.
* Never change anything on the production host `pi-home.green`; read-only only, and only through
  the user's shared SSH connection (`ssh -o ControlPath=~/.ssh/cm-pi-home rainer@pi-home.green`).
  Radio or USB hardware tests only in a window agreed with the user, each phase approved, the old system always restored.
* Tests during development: amd64 only, Podman with uid 1000 only, always under a process cap:
  `(ulimit -u 2000; SMOKE_UIDS=1000 SMOKE_ENGINES=podman make smoke ARCH=amd64)`. A runaway test
  loop once spawned 2 149 shells and took the workstation down (2026-12-27). The full matrix
  (Docker, uid 4711, arm64) runs in Task 6a, Task 9 and CI.
* Keep every command short; run builds and the smoke suite in the background with a log file and
  poll it. Clean up containers, networks and volumes you start (unique name prefix).
* Keep evidence in `.kiro/specs/openccu-lite-container/evidence/`, not only in `/tmp` (a reboot clears `/tmp`).
* Lint with `make lint-container` (the CI linters in Podman containers, same versions as CI).
* Record user decisions in this spec and in the ADRs, with the date.

## Open tasks, in the order of work

- [ ] 7. HB-RF-USB-2 on real hardware (`pi-home.green`) — _Req 3, 4, 7_
  - State: three windows done (2026-12-30), the ioBroker test (2026-12-31, HmIP-RF only, shared mode) and the re-plug test (2026-12-31,
    image `3.1.0-rc.0-dev-r3`): two re-plugs recovered by themselves in about 40 s, the bridge detaches `hb_rf_usb_2` unprivileged, the rootful
    Quadlet `.kube` works (leftover of Task 9). Evidence: [evidence/replug-test-2026-12-31.md](evidence/replug-test-2026-12-31.md).
  - Remaining:
    - Done 2027-01-02: the rc.2 test with the real board passed ([evidence/rc2-test-2027-01-02.md](evidence/rc2-test-2027-01-02.md)); findings there
      (false rfd serial warning of the import check, Manager blank page once, one failed first switch in HmIP-only mode).
    - Later, after the migration: HMIPServer's RSS over a few days with and without jemalloc (Task 21).
    - 24 h soak with the switch automated (user, 2027-01-01): [notes/handover-soak-switch.md](notes/handover-soak-switch.md). The Pi is
      production: the soak waits until openccu-lite 3.1.0 is released; only the preparation (scripts, test on nuc8) happens before.
    - Cosmetic "Via HB-RF-ETH@bmcond" on the Interfaces page (patch 0009; may go with the PR #3 rework in Task 25).
    - ioBroker findings: no pairing code in the `hm-rpc` dialog. The `groups` warning was a bug (heating groups failed with 502, HMIPServer checked
      sessions on port 80), fixed in 62d1f99; the Manager 503 gap (2.4 to 3.3 s at start) is left as it is (`.agents/tasks/groups-503/report.md`).
    - Done 2027-01-02 (short window 17:43 to 17:47, `3.1.0-rc.2-dev-r4`, shared mode): the Manager shows the device pictures (from the CCU, no
      `fetch failed`), `GET /api/system/v1/groups` answers `{"devices_to_configure":[],"groups":[]}` in the user's browser (before: 502).
    - ioBroker with BidCos-RF (skipped by the user in the 2026-12-31 round).
    - Deferred by the user: device firmware update (see Task 23), the flapping check.
  - Decisions that still apply: production only in agreed windows, each phase approved, old system always restored (2026-12-28); udev rule stays installed (2026-12-31).
    Start without the board (user, 2026-12-31): accepted as it is and documented (docs/radio.md): a container set up for a USB module does not
    start without it; no placeholder or bridge change (investigation: `.agents/tasks/start-without-board/report.md`).
  - Details: [evidence/task7-2026-12-30.md](evidence/task7-2026-12-30.md), [evidence/iobroker-test-2026-12-31.md](evidence/iobroker-test-2026-12-31.md),
    [notes/task7-minimal-test-plan.md](notes/task7-minimal-test-plan.md), [notes/handover.md](notes/handover.md).

- [ ] 25. BidCos-RF and HmIP on one DualCoPro module (shared module, Option A) — _Req 11_ — _user, 2026-12-30_
  - State: stages 0 to 3 done (2026-12-30 and 2026-12-31). HmIP and BidCos-RF run together on the Pi with the user's doorbell. The patches
    `patches/eq3/0001` (unix socket loop master) and `0002` (`SCHED_RR` within `RLIMIT_RTPRIO`) and occulited patch 0015 are in `main`.
  - 2026-12-31: occulited PR #3 (`RADIO_BACKEND=external`, two ready ports for BidCos and HmIP) fits our `hmip` and `shared` modes. Our patch 0009
    (radio part) and most of 0015 can shrink once it is merged and released. The user posted a reply in the PR (issuecomment-55). The gap: external mode
    gives no module identity (serial, SGTIN, firmware, board name). Report: `.agents/tasks/pr3-external-radio/report.md`.
  - Remaining:
    - Re-plug in shared mode: covered by the Task 7 re-plug test.
    - Done 2027-01-02: PR #3 merged (occulited v3.1.0-rc.2); 3.1.x patches reduced (0009 heap only, 0013 auth switch, 0015 rfd as s6 service), the image sets
      `RADIO_BACKEND=external` and writes multimacd.conf (commit 75aa28c); hardware test passed (evidence/rc2-test-2027-01-02.md). Open: reply in the PR with the
      results, offer the upstream candidates (heap variable, the service-list rule, the restart hook of 0006), report the false rfd serial warning.
    - Stage 3 items without a recorded result: AES, chain restart on an ETH loss, latency of both protocols, the flush at the 0-to-1 open (item b), `nice` and `SCHED_RR` values in the field, `multimacd` start when the module is slow.
    - BidCos names missing on the user's backup (the synthetic backup works; cause open, see evidence/task7-2026-12-30.md).
    - The 15 to 20 minute web UI slot with the user (Status, Control, Manager, Interfaces), findings into the evidence file.
    - rfd default log level: 5 (errors only, the appliance's); decide whether to raise it.
    - Offer the two multimacd patches upstream (OpenCCU/OpenCCU-Base) as pull requests once proven on hardware.
  - Decisions that still apply (user, 2026-12-30): Option A, rfbridge replaces `eq3_char_loop`, Option B is not done; shared mode needs `rtprio` >= 10 and the start
    check refuses without it; a bridge reconnect restarts the whole chain through s6; HmIP-only stays the default and shared is the explicit `OPENCCU_RADIO_MODE=shared`.
  - Details: [notes/eq3-char-loop-userspace-investigation.md](notes/eq3-char-loop-userspace-investigation.md), [notes/task25-stage0-spike.md](notes/task25-stage0-spike.md),
    [designs/radio-protocol.md](designs/radio-protocol.md) sections 17 to 19, [evidence/task7-2026-12-30.md](evidence/task7-2026-12-30.md).

- [ ] 26. First release 3.1.0 — _Req 8.3_
  - When openccu-lite 3.1.0 is out: rename `## [WORK IN PROGRESS]` in CHANGELOG.md to `## [3.1.0.0] <date>` and push the signal tag `3.1.0.0`
    (docs/building.md).
- [ ] 27. Refresh on new versions of the "latest" inputs — _Req 8.3_ — _user, 2027-01-02_
  - State: not started. `base-refresh.yml` rebuilds only when `debian:trixie-slim` is newer than the published image; the inputs derived as "latest"
    (Homematic Manager within its compatibility, s6-overlay, the Go minor line) are derived again only at such a rebuild. A new Manager release alone
    reaches the image only with the next base image or the next release.
  - Remaining: extend the weekly check: compare the versions the published `<version>-r<n>` image records (its `openccu-container.*` labels or
    `/usr/share/openccu-container/inputs.txt`) with what `build/scripts/derive-inputs.sh <version>` resolves today; a difference (Manager, s6-overlay,
    Go minor line) also creates the next `<version>-r<n+1>` tag. Say in the log and the release notes why the refresh happened. Same scheme question for
    ioBroker.container-image (it has the same gap if it derives "latest" inputs).
- [ ] 28. (later, to revisit) Which version a push to main builds — _user, 2027-01-02_
  - Decided (user, 2027-01-02): a push or pull request builds only the highest openccu-lite version among our own image tags (`<version>-r<n>` and
    `<version>-dev-r<n>`, `build/scripts/tagged-version.sh`), never an upstream version nobody tagged; a new upstream version is evaluated by a dev tag.
    The refresh rebuilds the two newest minor lines of our release tags. Nothing is built that was never tagged before.
  - Dev tags count for now because no release exists. Revisit after the first release: maybe only release tags should decide (a dev tag of a newer rc
    would then not move the push CI ahead of the released line).
- [ ] 11. Documentation and migration guide — _Req 7_
  - Remaining: upstream proposal for the occulited patches (under way through occulited PR #3, see Task 25).
- [ ] 23. (later, to look into) Radio module firmware update through the container — _user, 2026-12-30_
  - State: out of scope today (Requirements 2.1, 4.2). The read-only test in the Task 7 window was positive (handover).
  - Remaining: look into `hmip-copro-update.jar` over the bridge's PTY, as a mode of `rfbridge` or a service started on request; then decide whether it becomes a feature, with a recovery path for a failed flash.

- [ ] 8. HB-RF-ETH — _Req 3_
  - State: emulator test exists.
  - Remaining: community testers for real modules (checklist).

- [ ] 14. HmIP-HAP / HmIPW-DRAP network mode — _Req 10_
  - State: not started; no hardware available.
  - Remaining: find out how to route `224.0.0.0/24` over the LAN interface without `NET_ADMIN` (netavark network routes, macvlan, or host networking) and whether `hmipserver` needs ports 9293/9294 reachable from the access points; the network variant in the examples; a test with a multicast sender on a macvlan or host network; docs and a community test checklist.

- [ ] 15. BidCos-RF and classic Wired without a shared module — _Req 11_ (optional, later; the shared module is Task 25)
  - State: not started. ADR 0004 records what is missing.
  - Remaining: s6 services for `rfd` (HM-CFG-USB-2, HM-LGW) and `hs485d` (HMW-LGW) as the uid; config on `/data`; LAN devices settings in container mode; emulated gateway tests if feasible; community testers.

- [ ] 16a. (optional, undecided) Skip the six-digit client registration step — _Req 5.3_ (part of the closed Task 16)
  - State: the user decides after trying the components. Do not implement before that.
  - Option: registration requests from configured networks are approved at once. Catch: any program on those networks gets a token with the scopes it asks for, up to administrator.
  - Works today: an API token from System → Remote access pasted into the client; the bundled Manager gets its token at start.

- [ ] 13. (optional) Clean UI filter — _Req 2.2_
  - State: not started; after the whole system has been seen working.
  - Remaining: Svelte patch that filters the System menu by the `container` capability, UI rebuilt in a pinned Node build stage; replaces the injected stylesheet. Upstream candidate.

## Open questions for the user


- Registry and repository hosting: decided by the user (2026-12-28): GitHub and ghcr.io.
- Other ioBroker `hm-rpc` instances: answered by the user (2026-12-28): `hm-rpc.0` (BidCos, 2001) with a single device that is being replaced by an HmIP device. BidCos is not needed for the migration; Task 15 stays optional. Update 2026-12-30: the user keeps the BidCos device if Task 25 works.
- Firmware type of the RPI-RF-MOD on the HB-RF-USB-2 board: answered in the Task 7 windows (2026-12-30): DualCoPro.
- Maintenance windows: agreed with the user one at a time (see the Working rules).
