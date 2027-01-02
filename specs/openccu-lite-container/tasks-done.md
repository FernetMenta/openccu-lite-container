# Tasks: done (and the finished history of open tasks)

Moved out of `tasks.md` on 2026-12-31. The text is the old `tasks.md` word for word, in task-number order. The open work is in [tasks.md](tasks.md).
Sections marked "(task still open, see tasks.md)" hold the history of a task that is not finished; the open part is in `tasks.md`.

Old header line of `tasks.md`:

Status as of 2026-12-29 (Task 7 postponed, Task 17 done, Task 19 done: the image is one BuildKit Dockerfile, see `docs/building.md`). Numbering follows the README roadmap. Each task names its check.

## Task 0

- [x] 0. Inspect the existing environment (read-only) — `.kiro/specs/openccu-lite-container/notes/environment.md`

## Task 1

- [x] 1. Repository scaffold, licence, NOTICE, CI skeleton — _Req 8_

## Task 2

- [x] 2. Fetch and verify release artifacts (`make fetch`, unit tests) — _Req 8.1_

## Task 3

- [x] 3. Feasibility spike, ADR 0001 — _Req 1_

## Task 4

- [x] 4. Non-root s6 supervisor, `/data` volume, web port, smoke tests — _Req 1_
  - Leftover to remove in Task 6: HTTPS port 8443 and certificate preparation.

## Task 5

- [x] 5. Radio bridge as a build stage: trimmed bmcond fork (interim), emulator tests, ADR 0003 — _Req 3_
  - Check passed: `make test`, `make smoke ARCH=amd64` 186 ok / 0 FAIL.

## Task 5b

- [x] 5b. Bundle Homematic Manager — _Req 6_
  - Pinned add-on package with checksum; s6 service as the uid; lighttpd rule for `/addons/hmm/`;
    state on `/data`; login and lite-rpc token per ADR 0004 options; licence in NOTICE.
  - Verify: the Manager opens through the web port, lists devices, works with plain HTTP and
    no redirect; image size measured.
  - Done (ADR 0005): `hmm-ccu-<arch>-4.0.1.tar.gz` pinned with SHA256 (`make hmm`, part of `make build`), at
    `/opt/hmm`; s6 service `hmm` as the uid, profile `/data/hmm`; `prepare.sh` writes the `/addons/hmm/` rule; login
    is the system's session through the gate; lite-rpc token `hmm` (`rpc:admin meta:read`, 127.0.0.1) minted with
    `occulited token` at every start, the local token when the login is off and no account exists. Checked with
    Podman only (user decision): `tests/smoke-hmm.sh` uids 1000 and 4711 plus login off, 50 ok; `make test`,
    `make build` and `make test-image` for amd64 and arm64 pass. Image size: amd64 455.9 -> 624.1 MB (+168.1 MB),
    arm64 495.4 -> 663.7 MB (+168.3 MB). Not verified: a real device in the list, pairing and configuration
    (Task 7), the Manager running on arm64, Docker, a real browser.

## Task 6

- [x] 6. occulited container mode and the open unknowns — _Req 1, 2, 3.4, 4, 5_
  - Done 2026-12-27 (workflow `wf_c34e4f7a456f5888`, review APPROVED). Record:
    [ADR 0004](../../../docs/adr/0004-container-mode.md), evidence in `.kiro/specs/openccu-lite-container/evidence/task6-*.md`.
  - occulited rebuilt from commit `4f0a0cd4` (v3.0.2) with patches `patches/occulited/0001`–`0011`
    (GPL-3.0-only, written source offer in NOTICE/SOURCE.txt). Switch `--container-mode` /
    `OCCULITED_CONTAINER_MODE=1`. No privilege helper at all; services controlled through s6.
  - Dropped routes answer 501 `not-in-container`; UI pages hidden by an injected stylesheet
    (option C, user decision). HTTP only on `OPENCCU_HTTP_PORT` (8080); HTTPS and certificates
    removed. Classic RPC `OPENCCU_CLASSIC_RPC=on|off`, default on. Client registration networks
    `OPENCCU_LOCAL_NETWORKS` (container networks count as local by default). hmipserver opens the
    PTY; heap `OPENCCU_HMIP_HEAP_MB` or 60 % of the memory limit.
  - Backup create, download, restore and import of a (synthetic) OpenCCU `.sbk` work; restart after
    restore/import = container exit + engine restart policy (`--restart=always` required).
    Device firmware path on `/data/etc/config/firmware` works offline; real update needs Task 7.
  - Final check: clean-state chain amd64, podman uid 1000, 327 ok / 0 FAIL; `make test` 184 ok,
    `make lint` clean, `make test-image ARCH=amd64` ok. Not run on the final state: Docker,
    uid 4711, arm64, hadolint (Task 6a, Task 9, CI).
  - Left open: public repository URL for the source offer (Task 10); passkeys behind a TLS proxy
    are not supported (user decision); real OpenCCU backup import and `DropRPCConnections` with
    a stuck subscriber need hardware (Task 7). Token options for the Manager are in ADR 0004
    (input for Task 5b).

## Task 6a

- [x] 6a. arm64 build and image check — _Req 8.1_
  - `make fetch ARCH=arm64 && make build ARCH=arm64 && make test-image ARCH=arm64`. Must pass
    before Task 7 (the target host is arm64).
  - Done: fetch, build (bmcond and occulited cross compiled, no QEMU) and test-image for arm64 pass on an amd64 host, no script changes needed; image 495 MB; `make test` ok. No arm64 container smoke (host is amd64).

## Task 7 (task still open, see tasks.md)

- [ ] 7. HB-RF-USB-2 on real hardware (maintenance window on `pi-home.green`) — _Req 3, 4, 7_
  - Window 1 done 2026-12-30 (evidence/task7-2026-12-30.md): image runs on the Pi 5 (16 KiB), the backup's SGTIN
    initializes the module, 32 devices, events arrive, LEDs, hot unplug, copro tool read-only, rtprio work. rfbridge
    loses about 1.5 % of answers (bytes dropped at USB read boundaries) and wakes 538 times per second; bmcond's reset
    pulse fails on this board but it loses nothing. Next: fix rfbridge (Task 12), then a short re-test window.
  - Re-test 2026-12-30: rfbridge fixed (0 lost, 1.4 wake-ups/s). GUI load test (T-5 a/b) blocked by three login defects
    (OPENCCU_AUTH does not decide at start; the Manager gets only meta:read with the login off; browser sessions refused
    by lite-rpc with the login off), see the evidence file. Fix them, then a short re-test of T-5 a/b.
  - Re-test 2 2026-12-30: login fix and the Manager add-on confirmed on the Pi (32 devices, radio interface, no errors);
    GUI load does not affect the radio path. Open: cosmetic "Via HB-RF-ETH@bmcond" on the Interfaces page (patch 0009).
  - **POSTPONED (user, 2026-12-28) until Task 17 (userland rebuild) and Task 12 (own radio bridge) are implemented.** The release rootfs
    segfaults on the Pi 5's 16 KiB kernel ([ADR 0006](../../../docs/adr/0006-debian-userland.md)). Task 17's VM
    test is the gate before the Pi. Task 7's text below stays valid after that.
  - Added (2026-12-28): load measurement with the Homematic Manager and ioBroker admin open while devices
    switch: `cpu.pressure` (PSI) of the CCU cgroup and its neighbours, and the bridge's run delay from
    `/proc/<pid>/schedstat`, with and without load. Input for the priority decision (design section 12).
  - Reduced by the user (2026-12-28): ioBroker is not part of this round (no lights can be switched
    during the test), no 24 h soak, no device firmware update. Absolute minimum, about 1 hour.
  - Step A, no downtime: import the verified `.sbk` into a fresh container with `OPENCCU_RADIO=none`
    on any host; devices and keys must be listed. Do this before touching the module.
  - Step B, short window: stop `ccu.service` (old container and volume untouched), host udev rule for
    `10c4:8c07`, start the container with the imported `/data` and the module. Check: usbfs open as
    the uid, claim, reset, HMIPServer adapter handshake, HmIP devices listed by the Manager.
    Then stop the container and start the old system again (way back, about 5 minutes).
  - Deferred to a later round: hot-unplug, kernel driver bound case, device firmware
    update, ioBroker `hm-rpc` classic and openccu-lite daemon, 24 h soak.

## Task 8 (task still open, see tasks.md)

- [ ] 8. HB-RF-ETH — _Req 3_
  - Emulator test exists; community testers for real modules (checklist).

## Task 9

- [x] 9. Deployment examples — _Req 8.4, 5_
  - Runs the full smoke matrix again (Podman and Docker, uid 1000 and 4711), skipped in Task 6.
  - Quadlet rootless and rootful (`User=1000`), Compose; bridge network; classic RPC not
    published; optional proxy example; `loginctl enable-linger` note for rootless boot start.
  - Include the user's deployment style (user, 2026-12-29): a rootful Quadlet `.kube` unit with a
    clean Kubernetes pod YAML (no `io.podman` annotations; `runAsUser`/`runAsGroup`, read-only root,
    capabilities dropped, the radio device as `hostPath` `CharDevice` with `supplementalGroups`, like
    the user's zigbee2mqtt pod). The real-time limits for the radio bridge go into the `.kube` file:
    `[Service]` `LimitRTPRIO=10` and `LimitNICE=40` (tested, evidence/task12-step2.md "Rootful Podman").
    Network assignment in the `.kube` file as well (`Network=`).
  - Done 2026-12-31 (user decision; commit f8747ad on main): examples for 3.1.0, tested on nuc8: rootless Quadlet `.container`, Compose, `pod.yaml` with `kube play`.
    Evidence: `.agents/tasks/task9/report.md`. The full smoke matrix is covered by CI (`build-publish.yml`). The leftover, the rootful Quadlet `.kube` under systemd on the Pi,
    moved into the re-plug hardware test (`notes/replug-hardware-test-plan.md`, which uses a test `.kube`); the stable device path after a re-plug is Task 7 item (commit 2ddfc3e).

## Task 10

- [x] 10. Release pipeline and weekly refresh — _Req 8.3_
  - Registry decided by the user (2026-12-28): GitHub, ghcr.io.
  - Reuses `build/scripts/build-local.sh`, `build/lib/build-args.sh` and the `make test-image` checks of Task 19 (same Dockerfile, same build args as the local build); `docs/building.md` has the planned tag scheme.
  - Decided by the user (2026-12-28): the same release and refresh process as the user's
    `ioBroker.container-image` (/home/rainer/progs/src/ioBroker.container-image, `docs/building.md`
    "Versioning and release tags", workflows `build-publish.yml`, `release-promote.yml`,
    `base-refresh.yml`, `build/scripts/plan-release-tags.sh`). Here `<version>` is the openccu-lite
    version (`3.0.2`):
    - `<version>` or `<version>.<n>` (e.g. `3.0.2.1`): release signal pushed by hand, never built;
      automation creates the next `<version>-r<n>` tag.
    - `<version>-r<n>`: release build (immutable tag, plus `<version>` and `latest`), created by
      automation only; also bumped by the base refresh when the base image changes.
    - `<version>-dev-r<n>`: dev/test build pushed by hand, immutable tag only.
    - No `v` prefix; git tag and image tag are identical.
  - Decided by the user (2026-12-29): no reproducible pinning of the OS patch level. The base refresh
    exists to bring OS fixes (CVEs) into the image, as in ioBroker.container-image. So: the Debian base
    images (runtime base and build base) use the moving tag `debian:trixie-slim` (no digest pins in
    versions.env), apt installs from the normal Debian archive plus trixie-security (no
    snapshot.debian.org date), and the refresh compares the base's `created` time with the published
    image like `check-base-refresh.sh`. The rebuilt lighttpd must follow Debian's current trixie source
    (security updates included) with the openccu-lite patch applied, failing the build if it no longer
    applies, instead of a pinned Debian version. Upstream sources (openccu-lite, OpenCCU-Base, occulited,
    piVCCU, bmcond, Azul, s6, Homematic Manager) stay pinned: those are versions, not patch level.
  - Decided by the user (2026-12-29): the image tag (`<version>-r<n>`, or `<version>-dev-r<n>`) is
    baked into the image, as in ioBroker.container-image: build arg `IMAGE_TAG` (CI passes the pushed
    git tag; `build-local.sh` passes `IMAGE_VERSION_TAG`, default `local`; a plain build gets `unknown`),
    written to a file in the image and to the label `org.opencontainers.image.version` (today that label
    holds only the openccu-lite version). The entrypoint prints it at start in one line that is easy to
    find, as the first line of the container log, together with the openccu-lite version, for example
    `openccu-lite-container 3.0.2-r3 (openccu-lite 3.0.2, OpenCCU-Base 3.89.16)`.
  - Decided by the user (2026-12-29), refines the line above: the openccu-lite version is the only
    version input. CI takes it from the release signal tag (`3.0.2.x` gives `3.0.2`); a local build must
    be given it as a required parameter (no default; `build-local.sh` fails without it). A local build
    never changes versions.env. Everything else is derived at build time from openccu-lite's tag
    `v<version>`: the lite commit (the tag), OpenCCU-Base (`LITE-VERSION` `BASE=`, resolved to the
    upstream tag of OpenCCU/OpenCCU-Base), the occulited commit (`package/occulited/occulited.mk`), the
    Azul version (`package/java-azul/java-azul.mk`, checksum from Azul), detect_radio_module (the fork tag
    in `package/detect_radio_module`, mapped to the upstream piVCCU commit with an identical tree), the
    lighttpd patch (lite repo) and the Go toolchain (occulited's go.mod). Not from openccu-lite:
    s6-overlay is the latest release; the Homematic Manager is the latest release compatible with that
    openccu-lite version. How compatibility is determined: look in the Manager's docs and releases, in
    openccu-lite's docs, and in openccu-lite's add-on install code (occulited or the add-on manager may
    check a version or a minimum system version when it installs an add-on). If none of them defines
    compatibility, use the Manager's latest release (user, 2026-12-29). Checksums from their release
    pages. bmcond goes with Task 12; the VM test
    kernels stay test tooling. Every resolved version and commit goes into the build log and the image
    labels. versions.env shrinks to what is left (or goes away), and its header is corrected.
  - Done (2026-12-30, in the working tree, not committed): `build/scripts/derive-inputs.sh` (derivation, exit codes 3 to 6), `latest-lite-version.sh`,
    `check-lite-tag.sh`; `build-local.sh [single|multi] <version>` (version required, `IMAGE_VERSION_TAG`, `IMAGE_REF` replaces the old `IMAGE_TAG`
    variable); moving `debian:trixie-slim` and current apt archive, lighttpd rebuilt from Debian's current source (build stops when the patch does not
    apply), patch-failure messages in the `occulited` and `eq3` stages; `IMAGE_TAG` baked in (file, label, first log line through `banner.sh`),
    `openccu-container.*` labels and `inputs.txt`; `versions.env` keeps only the `VM16K_*` test tooling; workflows `ci.yml` (updated),
    `build-publish.yml`, `release-promote.yml`, `base-refresh.yml`; scripts `plan-release-tags.sh`, `check-base-refresh.sh`, `parse-release-tag.sh`,
    `decide-latest.sh`, `refresh-versions.sh`; `docs/building.md`, ADR 0008, README, NOTICE. Verified: `make test` (derivation, release scripts, base
    refresh decision, build-local parameter check, banner), `make lint` (shellcheck, hadolint v2.18.0, yamllint, actionlint), `build-local.sh single 3.0.2`
    with the derived inputs, `make test-image ARCH=amd64`, one start with Podman (first log line `openccu-lite-container local (openccu-lite 3.0.2,
    OpenCCU-Base 3.89.16)`); the derivation for 3.0.2 equals the old pins except the Go image (now the 1.26 line). Evidence and the assumptions to
    confirm: [release-pipeline.md](evidence/release-pipeline.md). **Not verified (needs GitHub):** the three workflows end to end, `RELEASE_PAT`
    triggering the build, the push to ghcr.io and `imagetools create`, the native arm64 runner, Podman and Docker smoke on the runners, the run
    time of the 16 KiB VM test in CI. No arm64 build was run locally.
  - CI results 2026-12-31 (`ci.yml` on GitHub): first run failed in shellcheck (Ubuntu 24.04's 0.9.0 reports info findings; `make lint` had skipped missing
    tools silently). Fixed with `.shellcheckrc` (SC2317, SC2015, SC2016 off), four small code fixes and `make lint-container` (the same four linters in Podman
    containers, versions as in CI). Then two start-up races in the smoke tests (`smoke.sh` waits for the VirtualDevices interface after an `OPENCCU_AUTH=off`
    start; `smoke-radio.sh` polls for the PTY fd). Result: both architecture builds, `make test-image` and the Podman and Docker smoke tests (uid 1000 and 4711)
    passed on the runners (about 26 min per architecture). Changed the same day: `ci.yml` merged into `build-publish.yml` (push to main, pull_request, tags;
    only tags publish; a tag run cancels the main run of its commit); the 16 KiB VM test removed (Task 17.9).
  - Pre-releases: openccu-lite keeps `VERSION=<track>` (3.1.0-rc) in LITE-VERSION for tag v3.1.0-rc.0; `lite_track()` in `build/lib/lib-pins.sh` handles it.
    Patches are version-aware: `patches/occulited/` (all versions) plus `patches/occulited/<major.minor>.x/` (selected by `build/lib/select-patches.sh`, duplicate
    number or gap fails the build). 0015 (shared radio module) is rebased for 3.1.x (upstream added a multimacd UDS radio mode in rc.0, off by default, no
    conflict at run time; both modes use a `unix:` loop master prefix, reconcile when patch 0001 of `patches/eq3` goes upstream).
  - First dev image published: `ghcr.io/fernetmenta/openccu-lite-container:3.1.0-rc.0-dev-r2` (amd64 and arm64, package public, tag on `f6bc12e`). `3.1.0-rc.0-dev-r1`
    was not published (VM job failure).

## Task 11 (task still open, see tasks.md)

- [ ] 11. Documentation and migration guide — _Req 7_
  - README quick start, migration from the OpenCCU container, limitations, compatibility
    table, issue templates, upstream proposal for the occulited patches.
  - 2026-12-31: mostly done for the user (README quick start, the user docs in `docs/`, `docs/migrating-from-openccu.md`). Dropped by the
    user: compatibility table (never defined), issue templates. The release step moved to Task 26.

## Task 12

- [x] 12. Own radio bridge in Go, GPL-2.0-or-later port of bmcond — _Req 9_
  - Licence and method changed by the user (2026-12-28): instead of a clean Apache-2.0 rewrite,
    a Go port based on the available sources, "do what is best for quality". bmcond is not assumed
    correct in any aspect; piVCCU (the kernel modules in production use) is the preferred source
    (user, 2026-12-28). Licence: GPL-2.0-or-later (bmcond, and the piVCCU files `hb_rf_eth.c`,
    `hb_rf_usb_2.c`, `generic_raw_uart.c` carry "version 2 ... or any later version" headers;
    checked in Step 1b, .kiro/specs/openccu-lite-container/evidence/task12-source-check.md). The bridge lives in
    its own directory with its own licence file; the rest of the repo stays Apache-2.0; bmcond's
    copyright and licence notices are kept and changes marked; NOTICE updated.
  - Order (user, 2026-12-28): after Task 17 and before Task 7, so the timing measurements of
    Task 7 run on the final bridge.
  - Step 1 (done 2026-12-28): `.kiro/specs/openccu-lite-container/designs/radio-protocol.md`, written without reading GPL sources; now a
    reference. Step 1b: settle its open points and the GPL-tagged facts against the sources
    (bmcond, RFNETHM, piVCCU), including the command-code conflict between `tests/fake-radio.py`
    and the RFNETHM notes (done 2026-12-28: spec checked, section 14 lists bmcond vs piVCCU;
    the command codes of `tests/fake-radio.py` are right, but its handshake reply is wrong and it
    lacks command-5 gating and command 6; fix it in Step 2). User decisions on the spec's open points (2026-12-28):
    (1) the bridge gets a mechanism to raise its own priority, because piVCCU runs its threads with
    real-time FIFO for a reason, independent of the Task 7 measurement on the user's host; it must
    work without capabilities (for example RLIMIT_RTPRIO / RLIMIT_NICE granted by the engine, with a
    clean fallback and a log line when not granted) and be documented for Quadlet/kube and Compose;
    Also (user): a higher CPU weight for the whole container and a raised nice value for every
    process in it except the bridge (spec section 15). Task 7 still measures with and without it. (2) The device authenticity check (signature for
    `8d81`, `8d91`, `8e4a`) is not ported. (3) LED control of the RPI-RF-MOD is in scope: the user
    switches the LEDs off today and must keep that option (at least on/off; whether occulited's
    status LED patterns drive them is decided in Step 2). (4) Diagnosis and logging of the bridge (user,
    2026-12-29; this is our own component): log levels (error, warn, info, debug, trace with frame hex
    dumps), periodic counters (frames and bytes each way, resets, reconnects, errors, latency, also
    used for the Task 7 comparison), the level changeable at runtime without a restart, logged into
    `/log` through Task 20's s6-log setup. Step 2: the Go port. Keep bmcond selectable next to the new bridge
    until Task 7 has compared both on the hardware; only then remove the bmcond build stage,
    patches, pin and NOTICE text.
  - Step 2 done 2026-12-29 (the task stays open until Task 7 has compared both bridges and bmcond is removed). `rfbridge/` (Go, GPL-2.0-or-later) with
    `rfmeasure`, image integration (`radio-bridge` service, formerly `bmcond`; `OPENCCU_RADIO_BRIDGE` is a development switch), LEDs, log levels with
    runtime change and trace frame dumps, stats line, priority mechanism, corrected emulator. Docs: `docs/radio.md`, `docs/priority.md`. Evidence:
    `evidence/task12-step2.md`. Tested: amd64, Podman, uid 1000, emulator only; arm64 only by build, `make test-image` and the 16 KiB VM test.
    **Not verified, Task 7 must test:** the real USB latch form (A or B) and polarity, the reset wait, `EMBED_EVENTS` on hardware, error codes on unplug,
    the LED lines (does a set line light the LED), a real HB-RF-ETH with a non-zero endpoint id and the command 5 gating, the priority effect (granted
    `SCHED_FIFO`; the dev host's hard limit is 0), the kube play ulimit annotation with a granted `rtprio`, and T-1 to T-7 for both bridges with `rfmeasure`.
    Also not verified: Docker engine, arm64 at run time on a real kernel, `shellcheck`, `hadolint` and `yamllint` (not installed here).
  - Closed 2026-12-30 (working tree, not committed): Task 7 compared both bridges on the Pi (evidence/task7-2026-12-30.md; ADR 0003, amendment of
    2026-12-30, has the results). bmcond is removed: Dockerfile stage, `patches/bmcond/`, `BMCOND_*` pins, NOTICE text, `OPENCCU_RADIO_BRIDGE` and every
    bmcond branch in the scripts and tests (`smoke-radio.sh` has no `BRIDGE_KIND`), docs. rfbridge is the only bridge.

## Task 13 (task still open, see tasks.md)

- [ ] 13. (optional) Clean UI filter — _Req 2.2_
  - After the whole system has been seen working: Svelte patch that filters the System menu
    by the `container` capability, UI rebuilt in a pinned Node build stage of
    `Containerfile.occulited`; replaces the injected stylesheet. Upstream candidate.

## Task 14 (task still open, see tasks.md)

- [ ] 14. HmIP-HAP / HmIPW-DRAP network mode — _Req 10_
  - No hardware available: design from the facts in Req 10, verify with community testers.
  - Find out how to route `224.0.0.0/24` over the LAN interface without `NET_ADMIN` (netavark
    network routes, macvlan as the only network, or host networking) and whether `hmipserver`
    needs ports 9293/9294 reachable from the access points.
  - Deliver: the network variant in the Task 9 examples, a test with a multicast sender on a
    macvlan or host network (emulated), docs and a community test checklist.

## Task 15 (task still open, see tasks.md)

- [ ] 15. BidCos-RF and classic Wired without a shared module — _Req 11_ (optional, later; the shared module is Task 25)
  - s6 services for `rfd` (HM-CFG-USB-2, HM-LGW gateways) and `hs485d` (HMW-LGW), as the uid;
    config on `/data`; LAN devices settings in container mode; emulated gateway tests if
    feasible; community testers for hardware.
  - Task 6 was told (2026-12-27) not to block this; ADR 0004 records what is still missing.

## Task 16

- [x] 16. Option to switch authentication off — _Req 5.6_
  - Decided by the user (2026-12-27) instead of a trusted-proxy setting for passkeys.
  - Decided (user, 2026-12-27): login is ON by default and can be switched off. No permanent
    warning in the UI while it is off (a line in the start log and the docs is enough).
  - Scope: keep it simple. If easy to implement, two separate switches: one for the web UI and
    one for the APIs and client registration (lite-rpc, XML-RPC over the web port, metadata API, used by
    ioBroker and Homematic Manager). Otherwise one switch for both. First find out how
    occulited handles authentication today (sessions, API tokens, the local token, client registration).
  - Off means: requests without credentials act as the administrator (UI) or with full API
    scopes (APIs); existing tokens keep working.
  - Done (2026-12-28). Finding: occulited already has `auth.mode off` (anonymous administrator, tokens still
    accepted) behind one gate for UI and APIs; two switches would split that gate by path and credential, so
    one switch. `OPENCCU_AUTH=on|off` (default `on`), patch 0012 `--auth-off`, start log lines in `prepare.sh`
    and occulited, tests `TestAuthSwitchDefaultAndOff`, `TestAuthOffFlag`, `tests/smoke.sh` cases. Details:
    ADR 0004 "Decision: authentication switch". The smoke cases have not run (host disk full while building
    the image); the Go tests and `make test` ran.
  - Amended 2026-12-30 (login defects of the Task 7 re-test, evidence/login-defects-2026-12-30.md): `OPENCCU_AUTH` now decides
    at every start in both directions (unset is on); patch 0013 stops 0012's override from reaching `occulited.json`, adds
    `--auth-on` (a stored `auth.mode off` becomes `local`) and lets the anonymous administrator call lite-rpc methods (the
    Manager's calls and the UI were refused). Smoke cases `run_auth_switch` in smoke.sh and smoke-hmm.sh ran on amd64/Podman
    (this also covers the Task 5b finding). Still to do: arm64 build and the short Pi re-test of T-5 a/b.
  - [ ] 16a. (optional, undecided) Skip the six-digit client registration step — _Req 5.3_
    - The user decides after trying the components; do not implement before that decision.
    - Option: registration requests from configured networks (for example the container
      network) are approved at once, without the code. Works with unmodified `hm-rpc` and
      Homematic Manager, which always ask for a token (the Manager falls back to classic RPC
      with callbacks without one). Catch: any program on those networks gets a token with the
      scopes it asks for, up to administrator.
    - Works today without a change: an API token created on System → Remote access and pasted
      into the client's token field (documented by upstream). The bundled Manager gets its token
      at start with `occulited token` (no step at all, Task 5b).

## Task 17

- [x] 17. Userland rebuild: Debian trixie-slim, eQ-3 daemons from source — _Req 1, 8.1, 8.2_
  - Design: [designs/design-debian-userland.md](designs/design-debian-userland.md), decision:
    [ADR 0006](../../../docs/adr/0006-debian-userland.md) (proposed; accept before starting). Replaces the release
    rootfs (ADR 0001 decision 1). Must come before Task 7. Same rules as everywhere: one uid, no capabilities,
    read-only root, amd64 and arm64 from one Containerfile set without QEMU, pinned inputs in `versions.env`.
  - Done (2026-12-28). Sizes (`podman images`): arm64 606 MB, amd64 580 MB (before: 664 MB and 624 MB; the design estimated 585 MB for arm64). The four review 4 items are fixed (design section 20, evidence section 12).
    VM test (`make test-vm16k ARCH=arm64`, evidence section 12): on the Debian 16 KiB kernel all programs of the image run as uid 1000 (`rfd`, `multimacd`, `hs485d`, `crypttool`, `eq3configcmd`, `lighttpd -tt`, `java`, `occulited`, `bmcond`, `node`, `s6-svscan`, `dlopen` of both serial libraries), `KernelPageSize: 16 kB`, the 0x1000 control binary segfaults (139); the same programs pass on the 4 KiB kernel. Level 2 (`make test-vm16k-full`, entrypoint with `OPENCCU_RADIO=none`): the API answers.
    Not verified: the serial library log line of R4 (the JVM does not start with `OPENCCU_RADIO=none`; Task 7 on the Pi), the arm64 smoke tests (the arm64 image was built, checked statically and run in the VM only), uid 4711, Docker, a real radio module, `hadolint` (not installed here, CI runs it), the arm64 userland on a real 16 KiB kernel (Task 7).
  - Known items for the implementation (review 4 of the design, 2026-12-28, verdict CHANGES_REQUESTED; the user ended the design loop with these unresolved; details in `.agents/tasks/userland-rebuild/review.md`):
    - HIGH: `restoreBackup.sh` and `cronBackup.sh` use `[[` under `#!/bin/sh`, which fails on Debian's dash; `triggerAlarm.tcl` is not accounted for.
    - HIGH: the HB look-ahead removal in `fetch-eq3.sh` matches 3 lines, not 4 (the `src/` line has `devicetypes/` inside the group), so the "exactly four" guard would always fail.
    - MEDIUM: no stage directory or merge order is defined for the non-ELF files of the Base tag and for the Azul tree.
    - NIT: "last three rows of scripts" is ambiguous, and the three comment-only lite scripts are not stated as skipped.
  - [x] 17.1 Spec and pins: amend Requirement 8.1; `versions.env` (`DEBIAN_*`, `EQ3_BASE_*`, `OPENCCU_LITE_VERSION`,
    `LITE_COMMIT` = commit of tag v3.0.2 (`git rev-parse v3.0.2^{commit}`), `LIGHTTPD_*`, `JAVA_*`, jar sha256);
    `patches/eq3/README.md`. **Before anything is removed**, write the baselines from the 3.0.2 rootfs into
    `.kiro/specs/openccu-lite-container/evidence/`: sha256 of the four jars and of the Zulu tree, the `/www` manifest (`tests/www-manifest.txt`),
    the member list and `firmware_version` of a `.sbk`, `/VERSION`, `/etc/passwd` and `/etc/group` (service users for `image/etc/passwd.add`, `group.add`), the `strace -f -e trace=execve` list of a smoke run, the lighttpd directive list.
    `fetch-release.sh` stays until 17.10.
  - [x] 17.2 `scripts/fetch-base.sh` and `Containerfile.userland`: Debian root export per arch, package delta resolved
    against the target dpkg status with `--no-install-recommends`, upgrade guard, maintainer-script guard
    (`userland-scripts-reviewed.txt`), slim doc/locale/man filter, dpkg status stanzas, `PACKAGES.txt`, prebuilt CA
    directory (lite's `ca-prebuilt.sh`).
    Check: arm64 built on the amd64 host; if apt refuses the foreign status, use the fallback in the design.
  - [x] 17.3 `scripts/fetch-eq3.sh` (runs after `fetch-lite.sh`, refuses without `build/lite-src-<LITE_COMMIT>.tar`; paths from lite's `openccu-base-paths.txt` with the HB look-ahead removed (exactly four lines, else fail; HB device types, descriptions and pictures are included); version pin agreement with
    `LITE-VERSION` and `openccu-base.mk` through `scripts/lib-pins.sh`, build fails on mismatch; Makefile `eq3` depends on `lite`; `crRFD.conf` without
    `Legacy.RemoveUnreachableClients` through `patches/eq3-config/` plus guard), `Containerfile.eq3`,
    `scripts/build-eq3.sh`: `rfd`, `hs485d`, `multimacd`,
    `crypttool`, `eq3configcmd` + libraries + `libbindlo.so`, cross compiled, no warnings, NEEDED allowlist,
    alignment check. Check: two builds give equal sha256 (`SOURCE_DATE_EPOCH`).
  - [x] 17.4 `scripts/fetch-java.sh` (Azul, sha256 pinned; compare once with `/opt/java-azul` of the 3.0.2 rootfs) and
    the jars, firmware and templates from the Base tag (`fetch-eq3.sh`), jar sha256 verified; byte-compare
    committed `firmware/{rftypes,hs485types}` with `bidcos-devicetype-strip` output, fall back to `-DBUILD_DEVICETYPES=ON` if any differ.
  - [x] 17.5 `scripts/fetch-lite.sh` (commit and pin checks) and the include list `scripts/lite-glue-paths.txt` (design section 2: overlay `base`, `base-openccu`, `RFD`, `lite`; a line matching nothing fails) that
    produces `build/lite-stage/` (lighttpd config, `etc/HMServer.conf`, `rfd.port`, `hs485d.port`, `multimacd.conf`, `crRFD.conf` link, `hmipserver.default`, templates, `lite-*` scripts, `restoreBackup.sh`, group pages); finalize the list from the 17.1 strace baseline;
    negative check in `image-static.sh` (no `etc/ssh`, `init.d`, `ld.so.cache`, `profile`, `fstab`). `Containerfile.www`: `/www` generation with HB pictures and descriptions included; `tests/www-manifest.txt` compared with the 3.0.2 rootfs once (HB entries are the expected difference).
  - [x] 17.6 `scripts/assemble-image.sh` (overlay list, dpkg database kept, shadow guard, foreign-arch ELF check,
    `etc/ssl/certs` link, merged `/usr`, `/VERSION`, `/etc/config` and related links, passwd/group merge; `.sbk` member and `firmware_version` comparison with the 17.1 baseline; `crRFD.conf` smoke check); `tests/test_assemble.sh`; `Containerfile` comments and licence label;
    `createBackup.sh` (bash, no Tcl line); check `occulited` for `/bin/tclsh` callers.
  - [x] 17.7 Services: `Containerfile.lighttpd` (Debian 1.4.79-2 source with the lite POST patch, cross build);
    `lighttpd -tt` and the lite configuration on 1.4.79 (directive diff in `.kiro/specs/openccu-lite-container/evidence/`, uid 1000 and 4711, a bodiless
    POST is not 411); closure test
    `tests/image-paths.sh` with `tests/required-paths.txt`; fix missing packages.
  - [x] 17.8 **arm64 ELF page-size check in `make test-image`:** `tests/elf-align.py` (with `tests/test_elf_align.sh`
    in `make test`) called by `tests/image-static.sh`. For every ELF in the image tar (ET_EXEC and ET_DYN): fail if any
    PT_LOAD alignment is below 0x4000 or an ELF is not aarch64. Inside the jars check only the members under
    `native/linux/ARM_64/` and `Linux/armv8_64/` (the other native libraries of `HMIPServer.jar` are reported as not
    loadable and ignored; fail if none is found); list every file
    below 0x10000 (the target is 0x10000 for all). amd64: machine type only. Also migrate the rest of `image-static.sh`
    and `make-sbk.sh` (design section 9).
  - [x] 17.9 16 KiB VM test: `tests/vm16k/` (pinned Debian 16 KiB and 4 KiB arm64 kernels, QEMU in a container,
    ext4 image without root), `make test-vm16k` level 1 (programs run, a 0x1000 control binary segfaults); `make test-vm16k-full` level 2
    (services, the log line of the loaded serial library) best effort. Optional if the user agrees: `nice -n 10` for the Manager in `hmm.sh`.
    **Removed 2026-12-31 (user decision):** `tests/vm16k/`, `make test-vm16k*`, the `VM16K_*` pins and the CI job are gone. First CI run: the job failed in the
    harness (Docker leaves root-owned work files) before any result. Reasons: the static ELF alignment check (`make test-image`, `elf-align.py`) covers the cause of the
    original crash on every build, the Pi 5 test is the real proof, and the VM test needed pinned Debian kernels and an apt snapshot. Residual risk: a program that
    assumes 4 KiB pages at run time (an allocator built for 4 KiB, e.g. jemalloc, Task 21).
  - [x] 17.10 Remove `fetch-release.sh` and `OPENCCU_LITE_BASE_URL` (baselines of 17.1 are in `.kiro/specs/openccu-lite-container/evidence/`). NOTICE, licence files and source offers (HMSL texts, LGPL-2.1, Debian `PACKAGES.txt`, Zulu `legal/`),
    image label; size measured and recorded in the ADR; docs updated (`design.md` components, README).
  - [x] 17.11 Full check: `make test`, `make lint`, `make build` and `make test-image` for amd64 and arm64,
    amd64 smoke with Podman uid 1000 under the process cap, then the VM test; Docker, uid 4711 and the arm64 smoke
    in Task 6a/9 as before.

## Task 18

- [x] 18. Split the documentation — _user, 2026-12-29_
  - After the BuildKit build rework. `docs/` holds only final documentation for users: what is
    built and why, in its current state, without task numbers or process history (like
    `docs/` of ioBroker.container-image). `docs/adr/` stays as it is.
  - Working documents move out of `docs/` to the project side (`.kiro/specs/openccu-lite-container/`,
    into `evidence/`, `drafts/`, `notes/` and `designs/`): the evidence and drafts directories, the environment note, the Task 7 test plan,
    the Debian userland design and the radio protocol (until the port exists), and links to them are fixed.
  - New `docs/architecture.md` (components, how they fit, why, current state), `docs/README.md` as
    the index; `docs/container-mode-scope.md` rewritten as "what the container does and does not do".
    The remaining user documents come with Tasks 9 and 11 into this structure.
  - Done 2026-12-29. Moved with plain `mv` (nothing staged), all under `.kiro/specs/openccu-lite-container/`:
    the former evidence directory of `docs` into `evidence/` (merged with `buildkit-equivalence.md`), the former drafts directory into
    `drafts/`, `environment.md`, `task7-minimal-test-plan.md` and `helper-root-operations.md` into `notes/`,
    `design-debian-userland.md` and `radio-protocol.md` into `designs/`.
    `helper-root-operations.md` is a working document (the Task 6 measurement table with its results), so it moved; the
    user-facing facts are in `docs/container-mode-scope.md`. New: `docs/README.md`, `docs/architecture.md`. Rewritten:
    `docs/container-mode-scope.md`. Cleaned of process history: `docs/building.md`, `README.md`. Links fixed in README, ADRs, specs,
    `Dockerfile`, `versions.env`, `build/`, `tests/` and the moved files. The `.agents/` task records keep their old paths (history).

## Task 19

- [x] 19. Build as one BuildKit multi-stage Dockerfile aligned with ioBroker.container-image — _user, 2026-12-29_
  - Design: [ADR 0007](../../../docs/adr/0007-buildkit-multistage.md), build guide [docs/building.md](../../../docs/building.md),
    evidence [buildkit-equivalence.md](evidence/buildkit-equivalence.md). (The number 18 was already taken by "Split the documentation".)
  - Decisions: `Dockerfile` at the repository root (`# syntax=docker/dockerfile:1`, heredocs); host entry scripts in `build/scripts/`,
    code and data used in stages and unit tests in `build/lib/`; `versions.env` stays the only source of pins (`build/lib/build-args.sh`
    passes the keys the Dockerfile declares as `ARG`); the Makefile is a thin wrapper. User decision (2026-12-29): `runtime` is
    `FROM` the pinned `debian:trixie-slim` with the userland installed by `apt-get` (QEMU for a foreign architecture, only in
    `runtime-base`); no verify stage; equivalence with the previous image is functional.
  - Done (2026-12-29): `build/scripts/build-local.sh multi` exit 0 (amd64 and arm64, 5 min 21 s on a warm cache, the only arm64
    `RUN` is `runtime-base`, 146 s under QEMU). `make test` 243 ok. `make test-image` passes for amd64 and arm64.
    `compare-rootfs.sh` against the old images: 6595 and 6589 members, 1 removed, 82 added, 16 changed on each architecture, all
    justified (dpkg database, empty package directories, build-time `/etc` files, `ld.so.cache`, `gshadow`, Debian's `shadow` group
    ownership of three files, `SOURCE.txt` texts); every program, jar, `/www` file and glue file is byte-equal. Smoke on amd64
    (Podman, uid 1000, `ulimit -u 2000`): `smoke.sh` 43 ok, `smoke-container.sh` 64 ok, `smoke-hmm.sh` 27 ok.
    `make test-vm16k ARCH=arm64` PASSED. `podman build` fails at `ADD --keep-git-dir is not supported`.
  - Not verified: arm64 smoke tests, Docker as smoke runtime, uid 4711, a real radio module, `.github/workflows/ci.yml` (not run;
    its hadolint step reports findings, see the evidence), hadolint itself (not installed), Podman as build engine (does not work),
    a cold `multi` build in one run.

## Task 20

- [x] 20. Logging to `/log` with s6-log — _user, 2026-12-29_
  - Before Task 12 Step 2, which builds on it. No patch of openccu-lite to show logs in its UI for now.
  - Every s6 service logs through `s6-log` into its own directory under `/log` (one directory per
    service, so no single file collects everything), with timestamps, rotation by size and a bounded
    number of files per service, and a copy on stdout/stderr so `podman logs` keeps working.
  - `/log` is written even when the host does not mount it (for example a `VOLUME ["/log"]` so the
    engine provides a writable anonymous volume under a read-only root; writable by any `--user`).
    `/log` is not part of `/data`, so logs never go into `.sbk` backups.
  - Log level: one variable for all services (for example `OPENCCU_LOG_LEVEL`) plus per-service
    overrides where a service supports levels.
  - Done 2026-12-29. s6-overlay logging pipelines: `<svc>-log` longruns (`consumer-for`, `pipeline-name`), the five
    services have `producer-for` and `exec 2>&1`, the user bundle lists `<svc>-pipeline`. `logger.sh` runs
    `s6-log -b nN sSIZE T 1 T /log/<svc>` (10 files of 1000000 bytes; the bridge will get 5000000) and falls back to the
    container output when `/log` is not writable. The oneshots write `/log/init/current` through `log()` (one rotation
    at 1000000 bytes). `/log` is a 1777 volume in the Dockerfile. `OPENCCU_LOG_LEVEL` is validated in `prepare.sh`;
    `OPENCCU_LOG_LEVEL_HMM` (trace becomes debug) reaches the Manager; occulited, lighttpd and Java have no level
    setting. `OPENCCU_LOG_SIZE` and `OPENCCU_LOG_FILES` exist for the tests only. `docs/logging.md`. Tested: amd64, Podman,
    uid 1000 and 4711, read-only root, `make test`, `make test-image ARCH=amd64`, `tests/smoke.sh`, the backup case in
    `tests/smoke-container.sh`. Not verified: Docker engine, arm64 at run time, `shellcheck`/`hadolint` (not installed).

## Task 21 (task still open, see tasks.md)

- [x] 21. jemalloc and malloc arena cap — _user, 2026-12-29_
  - After Task 20 and Task 12 Step 2 (both change the s6 run scripts). Same scheme as
    ioBroker.container-image (`IOB_USE_JEMALLOC`, `IOB_MALLOC_ARENA_MAX`, its Dockerfile comment and
    docs/environment-variables.md "Allocator memory retention").
  - Install Debian's `libjemalloc2`; `LD_PRELOAD` it into the Homematic Manager (Node.js) by default,
    opt-out with `OPENCCU_USE_JEMALLOC=false`. Not into HMIPServer until a measurement shows a benefit.
    Go programs (occulited, the bridge) are not affected.
  - `MALLOC_ARENA_MAX=2` by default (variable `OPENCCU_MALLOC_ARENA_MAX`, empty leaves glibc's default)
    for the processes that use glibc malloc, HMIPServer included.
  - Check that Debian's arm64 jemalloc works with 16 KiB pages (no "Unsupported system page size"):
    check it on the Pi 5 (16 KiB kernel) with the Manager running jemalloc preloaded (the VM test was removed 2026-12-31). Document both variables in docs/.
  - Later, on the Pi after the migration: compare HMIPServer's RSS over a few days with and without
    jemalloc to decide whether it gets jemalloc too.

  - Original open text, before the implementation of 2026-12-31:
    - [ ] 21. jemalloc and malloc arena cap — _user, 2026-12-29_
      - State: not started.
      - Remaining:
        - `libjemalloc2`, `LD_PRELOAD` into the Homematic Manager by default, opt-out `OPENCCU_USE_JEMALLOC=false`; not into HMIPServer until a measurement shows a benefit.
        - `MALLOC_ARENA_MAX=2` by default (`OPENCCU_MALLOC_ARENA_MAX`, empty leaves glibc's default), HMIPServer included.
        - Check Debian's arm64 jemalloc with 16 KiB pages on the Pi 5 (the VM test was removed 2026-12-31). Document both variables in `docs/`.
        - Later on the Pi: compare HMIPServer's RSS over a few days with and without jemalloc.
      - Decision that applies: same scheme as ioBroker.container-image (user, 2026-12-29).

  - Done 2026-12-31 (user): implemented in commit 0c2600b; checked on the Pi 5 (16 KiB kernel) with `3.1.0-rc.0-dev-r4` and `OPENCCU_RADIO=none`:
    start line `openccu: memory: MALLOC_ARENA_MAX=2, jemalloc in the Homematic Manager`, no page size message, the Manager (4.0.3) has jemalloc
    mapped and `MALLOC_ARENA_MAX=2`, no restart in 3 minutes, RSS 94.8 MB; lighttpd and occulited have `MALLOC_ARENA_MAX=2` and no jemalloc.
    Later (noted under Task 7): HMIPServer's environment in a window with the radio; HMIPServer's RSS over a few days with and without jemalloc.

## Task 22

- [x] 22. Drop the read-only root filesystem — _user, 2026-12-29_
  - Before the Task 7 window, so the window runs the configuration users get. The container runs
    with the normal writable layer: no `--read-only`, no `--tmpfs` mounts, no `emptyDir` for `/run`,
    `/var`, `/tmp` in docs and examples. Not kept as an option (fewer variants, fewer tests).
  - Because the writable layer keeps `/run` and `/var` across a restart of the same container
    (`--restart=always`, the restart after a restore), the entrypoint clears the runtime state at
    every start (s6 runtime, PTY link, sockets, lock and PID files, token files), so a restart
    behaves like a fresh start.
  - Tests and smoke suites run without `--read-only` and the tmpfs flags; one case restarts the same
    container (after an import and after `podman restart`) and checks that it comes up.
  - The start check that demanded the tmpfs mounts is adjusted (it may stay as a check that `/run`
    and `/var` are writable, with a message that no longer asks for tmpfs). Docs, README, ADRs
    (amendment), requirements 1.3 (done) and the Task 7 plan's start command are updated.
  - Done 2026-12-30: `entrypoint.sh` checks that `/run` and `/var` are writable (no tmpfs hint) and clears `/run` (not
    `.containerenv`), `/tmp` and `/var` (not `/var/lib/dpkg`) at every start; s6-overlay's preinit and `s6-rc-init` need an
    empty `/run`. `hmipserver.sh`: its `radio ready` helper got a time limit and stops with java (it blocked s6-overlay's
    last stage when the container stopped for a restore while HMIPServer started; seen with and without the read-only root).
    Smoke suites without `--read-only`/`--tmpfs`; new restart cases in `smoke.sh` (`podman restart`), `smoke-container.sh`
    (restore and import) and `smoke-radio.sh` R (restore and `podman restart` with the bridge, HMIPServer and the fake module).
    ADR 0001 to 0004 amended, README, architecture, logging, priority and the Task 7 plan updated. Verified: amd64, Podman,
    uid 1000 (`.agents/tasks/task22/results.md`); arm64 not yet.

## Task 23 (task still open, see tasks.md)

- [ ] 23. (later, to look into) Radio module firmware update through the container — _user, 2026-12-30_
  - Today out of scope (Requirement 2.1, 4.2): the coprocessor firmware of the RPI-RF-MOD is not
    flashed by the container. After the migration the user has no other system to flash it.
  - Look into: whether eQ-3's `hmip-copro-update.jar` (already in the image) can update the module
    over the bridge's PTY, as a mode of `rfbridge` or the service that is started on request and
    stops the normal bridge meanwhile. Read-only first step in the Task 7 window: does the tool
    identify the module and read its version over the PTY, without flashing anything.
  - Decide afterwards whether it becomes a feature (with a recovery path for a failed flash).

## Task 24

- [x] 24. Homematic Manager in openccu-lite's add-on menu, as on the appliance — _user, 2026-12-30_
  - The web UI's "Addons" dropdown and pinnable tabs are filled from `/api/system/v1/addons` (installed add-ons)
    and `/api/system/v1/nav` (nav.d drop-ins and add-on frontends). In container mode our patch answers the add-on
    list with 501 and nothing registers the bundled Manager, so it is not reachable from the UI.
  - User decision: it must look and behave as on the appliance (same tab, icon, name, session hand-over), so users
    can get support upstream. A plain nav.d link is not enough.
  - The bundled Manager is reported as an installed add-on (read-only: no install, update, remove or switch-off
    controls in container mode), with its frontend, icon and metadata as the appliance's add-on install would
    register them; pinnable as a tab. Everything else of the add-on manager stays off.
  - Check in a browser on the dev system (SSH tunnel), side by side with the appliance's look where known.
  - Done in the work tree (2026-12-30, not committed): see ADR 0005, "Amendment: the Manager is listed as an installed add-on",
    and `evidence/task24-hmm-addon.md`. The image's `prepare.sh` writes what the appliance's installer writes (rc.d entry with
    `info`, stored manifest and icon, `hm_addons.cfg`); occulited patch 0014 lets `GET /addons` and the add-on images through
    the container filter and takes the running state from s6; the other add-on routes stay 501. The Addons tab stays, the add-on
    manager's links are hidden and its pages redirect to the start page. Left for the user: the browser check through the
    tunnel (nuc8, 127.0.0.1:18080).

## Task 25 (task still open, see tasks.md)

- [ ] 25. BidCos-RF and HmIP on one DualCoPro module (shared module, Option A) — _Req 11_ — _user, 2026-12-30_
  - Why (user): the HM-CFG-USB-2 is discontinued, LAN gateways and a second RPI-RF-MOD are expensive, and many users
    still have BidCos devices. The user keeps their BidCos device (`hm-rpc.0`) if this works.
  - Investigation: `notes/eq3-char-loop-userspace-investigation.md`. Decisions (user, 2026-12-30):
    1. Option A: rfbridge replaces `eq3_char_loop` (loop master endpoint and two PTY slaves, Go, GPL-2.0-or-later);
       `multimacd` stays and gets one small HMSL patch, published in `patches/eq3/` as HMSL 3.2 requires. Correction
       (user, 2026-12-30): offer it upstream as a pull request to OpenCCU/OpenCCU-Base later, once it works on hardware.
       The patch adds a second transport for the loop master in `UpstreamCharConnection.cpp`: a `Loop Master Device`
       of the form `unix:<path>` connects to a Unix socket instead of opening `/dev/eq3loop`; the slave name and the
       events/state that today go through the two `ioctl`s travel as messages; data `read`/`write` and the default
       `/dev/eq3loop` path stay unchanged. The real-time patch is not needed (decision 2). Option B is not done.
    2. Shared mode requires real-time priority: when the container is configured for the shared module, the start check
       refuses to start without `rtprio` granted (no patch that ignores the refusal). Refined (user, 2026-12-30): a
       second multimacd patch makes it work with `rtprio=10` instead of 99. In `Sysutils::ThreadSetSchedulingPriority`
       (asks for `sched_get_priority_max(SCHED_RR)` minus 0, 2, 3, 5 or 10 per thread): try as today; only if the kernel
       refuses (`EPERM`), use the allowed `RLIMIT_RTPRIO` as the top with the same offsets, at least 1 (with 10: 10, 8, 7,
       5, 1). On the appliance (root) the first attempt succeeds, so nothing changes there; separate patch, also offered
       upstream. The start check then requires `rtprio` >= 10, the same value as for rfbridge (`LimitRTPRIO=10`).
    3. Module reset on a bridge reconnect (USB loss, ETH loss): restart the whole chain (radio bridge, multimacd, rfd,
       HMIPServer) cleanly through s6. It is an exception, not the normal path.
    4. HmIP-only stays the default; the shared module is an explicit setting (name to settle, e.g. `OPENCCU_RADIO_MODE`).
  - Stage 0 done 2026-12-30 (`notes/task25-stage0-spike.md`): GO. Patched multimacd, a user-space loop master and a real rfd
    run as uid 1000 without capabilities or kernel modules; HMIPServer reaches its adapter handshake through the patched path
    (the fake radio cannot answer HmIpStack command 0x19). The loop adds about 0.7 ms round trip (idle, amd64). New
    constraint: multimacd asks for SCHED_RR priorities up to 99; the second patch (decision 2) brings that down to 10.
    Draft patch: was `drafts/eq3/`, now final in `patches/eq3/` (stage 2). Estimate stages 1 to 3: about
    2 to 2.5 weeks.
  - Stage 1 done 2026-12-30 (in the working tree, not committed): `rfbridge/internal/loop` (socket server, PTY per slave with link, inotify
    open/close, flush at 0 to 1, hang-up, 4 channels), flags `--loop-socket` and `--loop-links` (off by default), loop counters in the stats
    line, exit status 75 after a reconnect in loop mode (chain restart, decision 3). Message format settled (design `radio-protocol.md`
    section 17, patch header). Re-run of the spike setup with the new bridge and the patched multimacd: both slaves created, rfd up.
    Left for stage 2: multimacd patches (0001 final with a buffer of bufLength + 1024, 0002 rtprio), s6 services and the restart wiring,
    `OPENCCU_RADIO_MODE`, occulited patch, image, user docs. Results: `.agents/tasks/task25-stage1/results.md`.
  - Open items carried from the stage 1 review (2026-12-30) into stage 2 and 3: (a) a 'D' message of 1024 bytes does not fit
    multimacd's partly filled 1024-byte buffer: the final patch makes the buffer bufLength + 1024 or caps the size; (b) the
    flush at the 0-to-1 open can drop bytes a client writes at the moment it opens: watch in stage 3; (c) possible: a 'D'
    between open and its detection is flushed as stale; check in stage 2 that multimacd writes only after seeing 'E' opened.
  - Stage 2 done 2026-12-31 (commit 0270120; details `designs/radio-protocol.md` section 18, results `.agents/tasks/task25-stage2/results.md`):
    `patches/eq3/0001` (loop master over a unix socket, buffer 2 x 1024, slave name cut at 63) and `0002` (SCHED_RR within `RLIMIT_RTPRIO`: 10, 8, 7, 5, 1);
    occulited patch 0015 (shared plan, `OCCULITED_RADIO_SHARED`, `OCCULITED_RADIO_CARRIER`); s6 services `multimacd` and `rfd` with log services, chain restart
    through the `finish` scripts; `OPENCCU_RADIO_MODE=hmip|shared` with the start check (soft `RLIMIT_RTPRIO` >= 10, radio not `none`, not `bmcond`);
    fake radio `--dual`, smoke cases S-a to S-e; user docs. Tested with the fake radio on amd64 (rootful for the rtprio cases), image build and ELF checks on arm64.
    Reply to HMIPServer's command 0x19: not found in the published sources (the jar was not decompiled, HMSL 3.4); the fake radio leaves it unanswered, and
    HMIPServer still opens `mmd_hmip` and logs `TRX adapter state 1: HMIP_TRX_App`. Item (c) of the stage 1 review: settled. By code, multimacd sets its upstream sink
    only after the master's `E` opened, and the trace log of the smoke case shows the first `mmd->slave` line after the first `slave opened` line on both channels
    (no fix in rfbridge). Item (a) is done in patch 0001; (b) stays open.
    Stage 3 must verify on hardware: the real reply to command 0x19 and HMIPServer's full start; a BidCos device switching (rfd `listBidcosInterfaces`
    CONNECTED, a command and its reply); AES, if the device uses it; chain restart on unplugging the module and on an ETH loss; latency of both protocols;
    the flush item (b) at the 0-to-1 open; nice and `SCHED_RR` values in the field; `multimacd` startup when the module is slow after a bridge restart.
  - Stage 3 done 2026-12-30 (evidence/task7-2026-12-30.md, last section): HmIP and BidCos-RF run together on the one module through
    rfbridge, the patched multimacd and rfd; the doorbell press reaches rfd and is acknowledged after 10 ms; the chain starts cleanly.
    Open: rfd logs to syslog; two multimacd warnings to check; a re-plug needs a container restart (the chain restart did not fire
    because the node changed); BidCos names not imported. The user does not use CCU rooms and functions (ioBroker has them).
  - Fixes of the stage 3 findings (2026-12-30, working tree, not committed; notes in `.agents/tasks/task25-fixes/coder-notes.md`): (1) rfd logs: the cause was not the
    destination (`rfd.sh` already passes `-c`, which overrides `Log Destination = Syslog`; measured) but the level: `LOGLEVEL_RFD=5` (errors only) is the template
    default. `rfd.sh` now logs one start line naming the level; `docs/logging.md` says how to raise it. (2) multimacd warnings: the port priority warning is a PTY
    answering `ENOTTY` to a driver ioctl, harmless, documented; the `Client mismatch` warning is fixed in the loop endpoint (an open and close that multimacd
    never heard of sends no `E`; `designs/radio-protocol.md` section 19). (4) BidCos names: a synthetic backup with a ReGa database names a BidCos-RF and an
    HmIP device and both names arrive (smoke-container case); no gap found in the container mode, so the cause on the user's backup is still open: see the
    note in `evidence/task7-2026-12-30.md`. Item (3), the re-plug, stays open (Task 9).
  - Stage 3 window (user, 2026-12-30): reserve a slot of about 15 to 20 minutes in which the user navigates the web UI
    freely and looks at what is there (Status, Control with rooms, functions and favorites from the imported backup, the
    Homematic Manager, the Interfaces page with the shared module), with the BidCos device included. Findings go into the
    evidence file. No measurements run during that slot.
  - Stages: 0 spike without hardware (patched multimacd and real rfd on the extended fake radio); 1 rfbridge loop endpoint
    and tests; 2 multimacd patches, s6 services for multimacd and rfd, occulited patch for the shared-module plan, docs;
    3 one hardware window on pi-home with the user's BidCos device.

## Task 27
- [x] 27. Refresh on new versions of the "latest" inputs — _Req 8.3_ — _user, 2027-01-02_
  - State: not started. `base-refresh.yml` rebuilds only when `debian:trixie-slim` is newer than the published image; the inputs derived as "latest"
    (Homematic Manager within its compatibility, s6-overlay, the Go minor line) are derived again only at such a rebuild. A new Manager release alone
    reaches the image only with the next base image or the next release.
  - Remaining: extend the weekly check: compare the versions the published `<version>-r<n>` image records (its `openccu-container.*` labels or
    `/usr/share/openccu-container/inputs.txt`) with what `build/scripts/derive-inputs.sh <version>` resolves today; a difference (Manager, s6-overlay,
    Go minor line) also creates the next `<version>-r<n+1>` tag. Say in the log and the release notes why the refresh happened. Same scheme question for
    ioBroker.container-image (it has the same gap if it derives "latest" inputs).
  - Done 2027-01-02 (commit eaf2a53): `check-base-refresh.sh` compares the Manager, s6-overlay and Go image of the published image with
    `derive-inputs.sh` of its tag; a difference creates the next tag; reasons in the log and the job summary; the image records its Go image as a label.
    Only GitHub shows it after the first release. The cosmetic "Via HB-RF-ETH@bmcond" item of Task 7 is obsolete (rc.2 shows "Via HB-RF-USB-2@rfbridge").
