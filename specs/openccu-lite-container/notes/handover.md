# Handover for the next session (state of 2026-12-31)

Read this first, then `tasks.md` (open tasks and the working rules), `tasks-done.md` (closed tasks with their records and user decisions) and `requirements.md`.

## Repository
* `main` (code and user docs, pushed to github.com/FernetMenta/openccu-lite-container) and `specs` (these notes, worktree at
  `.kiro/`, pushed). Commit notes inside `.kiro/`, code in the main checkout. Commits only when the user asks; the user pushes.
* Old history: `~/backups/openccu-container-before-specs-split-2026-12-30.bundle`.
* One workflow `build-publish.yml` (lint, unit tests, build and test amd64 and arm64, publish on tags only); `ci.yml` is gone. `make lint-container` runs the CI linters in
  Podman. `gh` is logged in with the `workflow` scope; pushing over HTTPS: `git -c credential.helper= -c 'credential.helper=!gh auth git-credential' push https://github.com/FernetMenta/openccu-lite-container.git <ref>` (the user's SSH key needs a passphrase).

## Done
Tasks 1 to 6, 6a, 5b, 9, 10, 12, 16 to 20, 22, 24, 25 stages 0 to 3 (shared BidCos-RF/HmIP mode works on the Pi with the user's
doorbell), the user docs and deployment examples (`docs/`, tested on nuc8 with 3.1.0-rc.0), the release pipeline (signal tag `<version>.<n>`, release
`<version>-r<n>`, dev `<version>-dev-r<n>`, CHANGELOG.md for release notes).

## Next (in this order, user's plan)
1. Done 2026-12-31: CI green, dev image `3.1.0-rc.0-dev-r2` published (public). Still open: secret `RELEASE_PAT` (contents: write) for the release signal tags, Actions
   permissions for packages if a release run complains.
2. Done 2026-12-31 (HmIP-RF only, `evidence/iobroker-test-2026-12-31.md`): classic RPC and the openccu-lite daemon type work against the rc.0 image
   in shared mode on the Pi (pairing, switching, events, reconnect after a container restart). BidCos-RF over ioBroker skipped by the user for this
   round. Re-plug baseline recorded: recovery needs a container restart with the new node (fixed in 2ddfc3e, hardware test pending). Open findings: no pairing code in the
   hm-rpc dialog, the `groups` session warning, the Manager 503 start gap.
3. Next hardware step: the re-plug recovery test (implemented in commit 2ddfc3e, image `3.1.0-rc.0-dev-r3`): `notes/replug-hardware-test-plan.md` (Task 7 in `tasks.md`).
4. Before the first release: rename `## [WORK IN PROGRESS]` in CHANGELOG.md to `## [3.1.0.0] <date>`, push the signal tag `3.1.0.0`.

## Open, smaller
* Task 21 jemalloc for the Homematic Manager; the stable device path after a USB re-plug (implemented, hardware test pending; Task 7); Task 23 copro firmware update through the container (read-only test was positive);
  Task 25: occulited PR #3 (RADIO_BACKEND=external; the user replied in the PR 2026-12-31; patches 0009 and 0015 can shrink once it is released); offer the two multimacd patches upstream (OpenCCU/OpenCCU-Base) once proven; rfd default log level (5, the appliance's).
* HmIP-FWI: does assigning users to its channels work without the CCU's device page (HMIPServer parameters or ReGa)? Not
  investigated yet.
* Upstream (maintainer answered 2026-12-30): "Unassigned channels" and the Manager's room assignment will be fixed upstream;
  re-test with the next openccu-lite / Manager release (`notes/rooms-investigation.md`).

## Working rules of the user (also in the agent's memory)
Podman, uid 1000, amd64 while developing; only the tests a change touches; no long fixed sleeps (poll), keep the machine busy;
behaviour follows openccu-lite; no forks (original upstream at the version openccu-lite pins); user docs without history;
production Pi only in agreed windows, each phase approved, the old system always restored.
