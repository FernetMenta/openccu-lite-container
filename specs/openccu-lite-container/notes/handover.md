# Handover for the next session (state of 2027-01-02)

Start with `notes/handover-soak-switch.md` (remaining work, in order). Then read this, then `tasks.md` (open tasks and the working rules), `tasks-done.md` (closed tasks with their records and user decisions) and `requirements.md`.

## Repository
* `main` (code and user docs, pushed to github.com/FernetMenta/openccu-lite-container) and `specs` (these notes, worktree at
  `.kiro/`, pushed). Commit notes inside `.kiro/`, code in the main checkout. Commits only when the user asks; pushes too (the agent pushes over HTTPS with gh when asked).
* Old history: `~/backups/openccu-container-before-specs-split-2026-12-30.bundle`.
* One workflow `build-publish.yml` (lint, unit tests, build and test amd64 and arm64, publish on tags only); `ci.yml` is gone. `make lint-container` runs the CI linters in
  Podman. `gh` is logged in with the `workflow` scope; pushing over HTTPS: `git -c credential.helper= -c 'credential.helper=!gh auth git-credential' push https://github.com/FernetMenta/openccu-lite-container.git <ref>` (the user's SSH key needs a passphrase).

## Done
Tasks 1 to 6, 6a, 5b, 9, 10, 12, 16 to 22, 24, 25 stages 0 to 3, the user docs and deployment examples, the release pipeline. On 2026-12-31: CI green
(one workflow `build-publish.yml`, a tag run cancels the main run of its commit), dev images up to `3.1.0-rc.0-dev-r4` (public), version-aware occulited
patches (`patches/occulited/<major.minor>.x/`), the ioBroker test (HmIP-RF; `evidence/iobroker-test-2026-12-31.md`), the re-plug recovery with its
hardware test (`evidence/replug-test-2026-12-31.md`; the udev rule `/etc/udev/rules.d/99-openccu-radio.rules` stays installed on the Pi), Task 21
(jemalloc, arena cap; checked on the Pi), classic RPC off by default, tasks.md split into tasks.md (open) and tasks-done.md.
## Next
1. occulited PR #3 (`RADIO_BACKEND=external`): Sebastian asked both projects to try `RADIO_EXTERNAL_PROBE_PATH` or the identity file on a real
   bridge (comments 59 and 60, 2026-12-31). Needs an image built with the PR's occulited (a build override for one commit) and a Pi window. Our
   analysis: `.agents/tasks/pr3-external-radio/report.md` (not versioned). Then shrink patches 0009 and 0015 when it is released (Task 25).
2. Open findings from today (Task 7 in tasks.md): Manager device pictures (fetched from port 80), no pairing code in the hm-rpc dialog, the
   `groups` session warning, the Manager 503 start gap; HMIPServer's MALLOC_ARENA_MAX in a window with the radio.
3. 24 h soak with an automated switch of the `hm-rpc` instances: `notes/handover-soak-switch.md`. The Pi is production: the soak waits until
   openccu-lite 3.1.0 is released (user, 2027-01-01); preparation (scripts, test on nuc8) can happen earlier.
4. First release when openccu-lite 3.1.0 is out (Task 26).
## Open, smaller
* Task 23 copro firmware update through the container (read-only test was positive); offer the two multimacd patches upstream once proven;
  rfd default log level (5, the appliance's).
* HmIP-FWI: does assigning users to its channels work without the CCU's device page? Not investigated yet.
* Re-test "Unassigned channels" and the Manager's room assignment with the next openccu-lite / Manager release (`notes/rooms-investigation.md`;
  rc.0 has the openccu-lite fix).
## Working rules of the user (also in the agent's memory)
Podman, uid 1000, amd64 while developing; only the tests a change touches; no long fixed sleeps (poll), keep the machine busy;
behaviour follows openccu-lite; no forks (original upstream at the version openccu-lite pins); user docs without history;
production Pi only in agreed windows, each phase approved, the old system always restored.
