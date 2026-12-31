# Handover for the next session (state of 2026-12-31)

Read this first, then `tasks.md` (task list with all user decisions) and `requirements.md`.

## Repository
* `main` (code and user docs, pushed to github.com/FernetMenta/openccu-lite-container) and `specs` (these notes, worktree at
  `.kiro/`, pushed). Commit notes inside `.kiro/`, code in the main checkout. Commits only when the user asks; the user pushes.
* Old history: `~/backups/openccu-container-before-specs-split-2026-12-30.bundle`.
* One workflow `build-publish.yml` (lint, unit tests, build and test amd64 and arm64, publish on tags only); `ci.yml` is gone. `make lint-container` runs the CI linters in
  Podman. `gh` is logged in with the `workflow` scope; pushing over HTTPS: `git -c credential.helper= -c 'credential.helper=!gh auth git-credential' push https://github.com/FernetMenta/openccu-lite-container.git <ref>` (the user's SSH key needs a passphrase).

## Done
Tasks 1 to 6, 6a, 5b, 10, 12, 16 to 20, 22, 24, 25 stages 0 to 3 (shared BidCos-RF/HmIP mode works on the Pi with the user's
doorbell), the user docs and deployment examples (`docs/`), the release pipeline (signal tag `<version>.<n>`, release
`<version>-r<n>`, dev `<version>-dev-r<n>`, CHANGELOG.md for release notes).

## Next (in this order, user's plan)
1. Done 2026-12-31: CI green, dev image `3.1.0-rc.0-dev-r2` published (public). Still open: secret `RELEASE_PAT` (contents: write) for the release signal tags, Actions
   permissions for packages if a release run complains.
2. ioBroker test: `notes/iobroker-test-plan.md` (fresh ioBroker 8.0.2 on nuc8, hm-rpc openccu-lite daemon type and classic
   RPC, HmIP-RF and BidCos-RF, login on; nuc8 and pi-home reach each other; window on pi-home with the user present). Use the
   3.1.0-rc.0 arm64 image `ghcr.io/fernetmenta/openccu-lite-container:3.1.0-rc.0-dev-r2` (rc.0 has the room / unassigned channels fix: re-test
   `notes/rooms-investigation.md` too) and the test volume `occ-t7-data` on the Pi (backup imported;
   `~/task7/real.sbk` is the user's backup copy there).
3. Before the first release: rename `## [WORK IN PROGRESS]` in CHANGELOG.md to `## [3.0.3.0] <date>`, push the signal tag.

## Open, smaller
* Task 21 jemalloc for the Homematic Manager; Task 9 leftovers (the stable device path after a USB re-plug: today a container
  restart with the new node is needed); Task 23 copro firmware update through the container (read-only test was positive);
  Task 25: offer the two multimacd patches upstream (OpenCCU/OpenCCU-Base) once proven; rfd default log level (5, the appliance's).
* HmIP-FWI: does assigning users to its channels work without the CCU's device page (HMIPServer parameters or ReGa)? Not
  investigated yet.
* Upstream (maintainer answered 2026-12-30): "Unassigned channels" and the Manager's room assignment will be fixed upstream;
  re-test with the next openccu-lite / Manager release (`notes/rooms-investigation.md`).

## Working rules of the user (also in the agent's memory)
Podman, uid 1000, amd64 while developing; only the tests a change touches; no long fixed sleeps (poll), keep the machine busy;
behaviour follows openccu-lite; no forks (original upstream at the version openccu-lite pins); user docs without history;
production Pi only in agreed windows, each phase approved, the old system always restored.
