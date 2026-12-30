# Task 24: Homematic Manager as an installed add-on (2026-12-30)
Not committed (work tree on main). Sources read: package hmm-ccu-x86_64-4.0.1 (`openccu-lite.json`, `hmm.cfg`, `update_script`,
`rc.d/hmm`, `etc/lighttpd.conf.in`, `www/icon.png`) and occulited at the pinned commit 4f0a0cd with patches 0001-0013.
## What the appliance registers
id `hmm`; rc.d link whose `info` prints Info/Name/Version/Update/Config-Url/`Operations: restart uninstall`; `hm_addons.cfg` entry
(`-lite`: CONFIG_URL settings.cgi?cmd=config); stored manifest (`ui.icon` hmm/www/icon.png, `ui.session_header` true,
`ui.settings_url`) and kept icon in `addon-policy/`; lighttpd rule (frontend `/addons/hmm/`, parsed from it by `AddonFrontends`).
## Open points
* occulited's UI has no system/bundled/read-only add-on notion (AddonMenu.svelte, AddonsPage.svelte: `hasMenu` is `admin`). Read-only is
  done by `operations: []`, 501 on the write routes, CSS hiding of the links and a redirect of the add-on manager pages.
* Pinning: account preferences (`/me/preferences`) with the login on (smoke: stored), browser storage with the login off (box answers 409 no-account).
## Changes
patch 0014, `prepare.sh`, `hmm-rcd`, Dockerfile hmm stage (manifest and icon in /opt/hmm/addon), tests, docs (ADR 0005 amendment).
## Runs (amd64, Podman, scope reduced by the user: only what the change touches)
| Command | Result |
| --- | --- |
| occulited unit tests (build stage, `./cmd/occulited ./internal/system ./internal/httpapi ./internal/radio ./internal/ui ./internal/backuptarget`) | pass (inside `build-local.sh single`) |
| `make test` | 305 ok, 0 FAIL |
| `PLATFORM=linux/amd64 build/scripts/build-local.sh single` | built |
| `make test-image ARCH=amd64` | 316 ok, 0 FAIL |
| `tests/smoke-hmm.sh` (uid 1000, login on and off, with the new add-on cases) | 74 ok, 0 FAIL |
| `tests/smoke.sh`, `tests/smoke-container.sh` (full, run before the scope change) | 111 ok / 138 ok, 0 FAIL (smoke-container edited: addons GET moved to kept routes) |
| `tests/smoke-radio.sh`, arm64 | not run |
Note: first smoke-hmm run (uid 1000+4711) had 15 FAIL from the test itself (GET with body, `session_header` expected in the add-on list); fixed in the test.
## Browser (nuc8)
`occ-login-manual` replaced by the new image on 127.0.0.1:18080 (OPENCCU_AUTH=off, same data volume). Checked by the user in a browser (2026-12-30, through an SSH tunnel): looks good.
