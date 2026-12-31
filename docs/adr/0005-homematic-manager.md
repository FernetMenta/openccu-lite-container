# ADR 0005: Homematic Manager in the image

Status: accepted (Task 5b, 2026-12-28). Checked on amd64 with Podman, uids 1000 and 4711
(`tests/smoke-hmm.sh`); arm64 is built and checked statically only.
Background: [container-mode-scope.md](../container-mode-scope.md) ("Homematic Manager in the image"),
[ADR 0004](0004-container-mode.md) (login, tokens), the token measurements in
[task6-unknowns.md](https://github.com/FernetMenta/openccu-lite-container/blob/specs/specs/openccu-lite-container/evidence/task6-unknowns.md).

## Context

Requirement 6: the image includes Homematic Manager from its official release package, checksum verified,
reachable through the web port; it reaches the interfaces through lite-rpc with a token, without a manual
client registration step if feasible, and without root. On openccu-lite the add-on manager installs the
package, runs its `rc.d` script as an add-on user, mints the add-on's API token from the manifest
(`/run/occulite/addon-tokens/hmm.api`) and copies its lighttpd fragment. The container has no add-on manager
(ADR 0004, patch 0005).

## Decisions

| Item | Chosen | Alternatives and why not |
| --- | --- | --- |
| Package | The release asset `hmm-ccu-<x86_64\|aarch64>-<version>.tar.gz` of [hobbyquaker/homematic-manager](https://github.com/hobbyquaker/homematic-manager/releases) v4.0.1, the same add-on package a CCU, OpenCCU or openccu-lite installs. Version and the SHA256 of each architecture (equal to the release's `.sha256` files) are pinned in `versions.env`; the Dockerfile stage `hmm` downloads it (`ADD --checksum`), checks the layout and stages it in `/opt/hmm` | The npm package `homematic-manager` (needs a Node.js of our own), the Docker image of the project (a second userland), building from source (a Node build stage for no gain) |
| What is staged | `/opt/hmm/bin/node` (the package's own Node.js), `/opt/hmm/app` (backend, built UI, device data), `/opt/hmm/versions`, unchanged. Not staged: the add-on manager's files (`rc.d`, `www` CGIs, `etc` templates, `update_script`, `update_addon`, monit) | `/usr/local/addons/hmm` as on the appliance: `/usr/local` is the volume, so the program would live in `/data` and not follow the image |
| Supervision | s6 longrun `hmm` (`image/usr/libexec/openccu-container/hmm.sh`), depends on `occulited`, runs as the container uid like every service. The script does what `rc.d/hmm start` does for openccu-lite: `--local --ccu 127.0.0.1 --base /addons/hmm --host 127.0.0.1 --no-issue-cookie --auth-mode occulite`, the package's node memory flags, state directory `/usr/local/hmm` (= `/data/hmm`), log to stdout | The package's `rc.d` script: it daemonises with `start-stop-daemon` and writes into the add-on tree |
| Web access | `prepare.sh` writes `/data/etc/config/lighttpd/hmm.conf` at every start: `/addons/hmm` redirects to `/addons/hmm/` (same scheme and port), `/addons/hmm/` is proxied to `127.0.0.1:8090` with WebSocket upgrade. lighttpd includes that directory after `conf.d/occulited.conf`, so the session gate (`occulite-gate.lua`) stays in front of it. The fragment passes `occulited -lighttpd-dropins` | Port 8090 published: a second port and no login |
| Login | The system's own login. The gate lets a request through only with a live session (cookie `occulite_gate`) and hands it to the Manager as `X-Occulite-Session`; the Manager (auth mode `occulite`) confirms it with `GET /api/auth/v1/state` on the web port (`--occulite-url http://127.0.0.1:<port>`). No login form of its own, no `settings.cgi`. With `OPENCCU_AUTH=off` the gate gets the anonymous administrator's session and the Manager opens without a login | The Manager's token cookie mode: needs `settings.cgi` (Tcl, ReGa) to hand it out |
| The Manager's socket token | Random per start (`openssl rand -hex 32`), in the environment (`HMM_TOKEN`) only. Without it the Manager makes one and prints it to the log | |
| Token for lite-rpc | **CLI token at start** (option (b) of the scope document): `hmm.sh` deletes the token named `hmm` and creates it again with `occulited token hmm --scope rpc:admin --scope meta:read --ip 127.0.0.1` at every start, and writes the secret to `/run/occulite/addon-tokens/hmm.api` (mode 600, under `/run`, cleared at every start). That is the file the Manager's `occulite-client` reads for the add-on `hmm`, so the Manager itself needs no change and moves its profile to lite-rpc once. `rpc:admin` and `meta:read` are what the package's manifest asks for (`runtime.api_scopes`, plus the local token's `meta:read`). The secret is never logged | (a) add-on token minting: driven by the add-on manager, which is dropped. (c) client registration with the six-digit code: a manual step, Requirement 6.2 asks for none. `POST /api/auth/v1/tokens`: needs an administrator's session at start |
| Before the first administrator | `occulited token` refuses until an account exists. `hmm.sh` logs once `hmm: waiting for the first administrator ...` and retries every 5 s; the Manager starts within seconds of the setup. Until then nobody could pass the gate anyway | Start the Manager without a token: it would choose the direct connection with callbacks and keep it |
| Login off without an account | With the login off (`OPENCCU_AUTH=off` or `auth.mode off`) the UI never asks for a setup, so no account appears. When the token cannot be made and `GET /api/auth/v1/state` says `auth_off`, `hmm.sh` writes the system's local token (`/usr/local/etc/occulite/local-token`) instead: with the login off occulited serves every request, token or not, as the administrator. Logged. After the login is switched on again (a container start, `OPENCCU_AUTH` decides at every start), `hmm.sh` runs again: it waits for the first administrator and makes the real token. With the login off and an account, the real token is made at once. Needs patch 0013: before it, the anonymous administrator was refused every lite-rpc method call (the Manager's token included) | |
| lite-rpc address | The Manager's local connection assumes the box's lighttpd on `http://127.0.0.1` (port 80). The container's web port is `OPENCCU_HTTP_PORT` (8080), and port 80 is not available to the uid. `hmm.sh` sets `connection.metaUrl` in `/data/hmm/config.json` to `http://127.0.0.1:<port>` at every start (the field the Manager provides for "a reverse proxy on a strange port") and writes `"rega": false` into a fresh profile (there is no ReGa in the container) | A second loopback socket on port 80: needs `net.ipv4.ip_unprivileged_port_start` |
| State | `/data/hmm`: `config.json`, caches, device images, owned by the uid. Survives a restart (measured); it lies under `/usr/local`, which the backup holds (not checked for this directory) | |
| Licence | `NOTICE` and the image label (`AGPL-3.0-or-later`); in the image `/usr/share/licenses/hmm/` holds the AGPL text, the device data's notice (HMSL 2.0), the Node.js licences and `SOURCE.txt` (package, checksum, source and offer) | |

## Measured (Task 5b, amd64, Podman)

* `tests/smoke-hmm.sh`, uids 1000 and 4711 and the login-off case: 50 ok, 0 FAIL. The Manager waits for the first
  administrator, then listens on `127.0.0.1:8090` only and runs as the uid. `GET /addons/hmm/` without a session
  answers 401 (the gate), with a session 200 with the Manager's page, over plain HTTP, without `Location` or HSTS
  header. The token `hmm` exists from 127.0.0.1 only, is accepted by `GET /api/rpc/v1/interfaces`, is not in the
  log; after a restart it is new and the profile is unchanged. Over the Manager's WebSocket through the web port
  (`/addons/hmm/api`, the gate's cookie): `interfaces.list` shows VirtualDevices connected through lite-rpc,
  `devices.list` answers a list (empty: no radio module, no virtual devices without ReGa).
* Image size: amd64 624.1 MB (podman `Size`), the rootfs tar before Task 5b was 455.9 MB: **+168.1 MB**.
  arm64: see [tasks-done.md](https://github.com/FernetMenta/openccu-lite-container/blob/specs/specs/openccu-lite-container/tasks-done.md) (Task 5b). Most of it is the package's Node.js binary (147 MB unpacked); the package
  is shipped unchanged, so it is not stripped.

## Not verified

* A paired device in the Manager's list, device pairing, configuration and direct links through the Manager:
  need a radio module (Task 7).
* The Manager on arm64 at runtime (built and checked statically; Task 7 runs on arm64).
* Docker (user decision for Task 5b: Podman only; Task 9 runs the full matrix).
* A browser session: the page and its WebSocket were driven with curl and the package's own `ws` client, not a
  browser.

## Consequences

* The image grows by the package (about 168 MB on amd64).
* The Manager version is derived at build time: the newest stable release that is compatible with the openccu-lite version, with the
  checksums of its release page ([ADR 0008](0008-derived-inputs-and-release.md)).
* The shell has the Addons tab with the Manager in it (amendment below). It is also reachable at
  `http://<host>:8080/addons/hmm/`.
* A token named `hmm` that a user made is replaced at the next start.
## Amendment: the Manager is listed as an installed add-on (Task 24)
Status: accepted (user decision, 2026-12-30: it must look and behave as on the appliance, so users can get support upstream; a
plain `nav.d` link is not enough). Checked on amd64 with Podman, uid 1000, login on and off (`tests/smoke-hmm.sh`).
### Context
The web UI's tab bar is `Status [pinned add-ons] Addons System`. The Addons dropdown is filled from `GET /api/system/v1/addons`
(installed add-ons: the `info` of each `rc.d` script, plus `hm_addons.cfg`) and `GET /api/system/v1/nav` (`nav.d` drop-ins and the
add-ons with a frontend, from their lighttpd rule). Patch 0005 answered the add-on list with 501 and hid the Addons tab, and nothing
registered the Manager.
### What the appliance writes (package hmm-ccu 4.0.1, `update_script`, `rc.d/hmm`, `openccu-lite.json`)
| Item | On the appliance | In the container |
| --- | --- | --- |
| Add-on id | `hmm` | same |
| `rc.d` entry | link `/usr/local/etc/config/rc.d/hmm` to the package's script; `info` prints `Info`, `Name: Homematic Manager`, `Version`, `Update`, `Config-Url`, `Operations: restart uninstall` | link to `/usr/libexec/openccu-container/hmm-rcd`; `info` prints the same `Info`, `Name` and `Version` (read from `/opt/hmm/versions`), and `Operations:` empty; no `Update` (the image is the update) and no `Config-Url` (`settings.cgi` is not in the image) |
| Add-on directory | `/usr/local/addons/hmm` (package) | `/usr/local/addons/hmm/VERSION` only (the program stays in `/opt/hmm`) |
| Manifest | the package's `openccu-lite.json`, stored by the install beside the add-on's policy as `addon-policy/hmm.manifest.json` | the same file (staged in `/opt/hmm/addon/`), without `ui.settings_url`, stored at every start |
| Icon | `ui.icon` = `hmm/www/icon.png`, stored as `addon-policy/hmm.image-icon` | the same file |
| `hm_addons.cfg` | the package's `hmm.cfg` (`-lite` variant: `CONFIG_URL` is `settings.cgi?cmd=config`) | the entry without `CONFIG_URL` |
| lighttpd rule | `etc/lighttpd.conf` of the package (proxy to port 8090) | `/data/etc/config/lighttpd/hmm.conf` (ADR above, unchanged) |
| Frontend in the nav list | made from that rule: `/addons/hmm/`, `source: addon`, `session_header: true` from the manifest | same, from the same code |
All of it is made by `prepare.sh` at every start, from files of the image, so a new Manager version needs nothing beyond the pin.
### Decisions
| Item | Chosen | Alternatives and why not |
| --- | --- | --- |
| How the entry gets in | Data only where possible (above) plus occulited patch 0014 | A `nav.d` link: no add-on row, icon, pin or session hand-over |
| Running state | `ContainerAddons` (patch 0014) takes `running` and the pid of every add-on from the s6 service of its id (`s6-svstat`). The service stays the process manager | Leave it not running: the UI shows the Manager as stopped |
| Read-only | `GET /addons` and `GET /addons/{id}/images/{kind}` pass the container filter; every other route below `/addons`, `/addonctl`, `/catalog` and `/early-start` still answers 501 `not-in-container` (checked in the smoke test, upload included). The list shows `operations: []`, so the UI has no uninstall and no restart of the add-on | A new flag in the add-on list: the UI has no notion of a bundled or read-only add-on (checked in `ui/src/lib/AddonMenu.svelte` and `AddonsPage.svelte`), so a flag would need a UI change |
| What the UI shows | The Addons tab and dropdown stay, with the Manager's row, its pin and ↗. The stylesheet hides the footer link "Manage addons" and the gear of a row without a settings page; the add-on manager and catalogue pages (`/addons`, `/catalog`, `/addon-settings/...`) redirect to the start page. The page of the add-on manager would otherwise show a "More actions" menu (restart, stop, disable at boot) that cannot work | Leave the page: its buttons would answer 501 one by one |
| Settings page | None. The appliance's Manager settings page (`settings.cgi`, login with a CCU user) belongs to the Manager's own login, which the container does not use (auth mode `occulite`) | Ship `settings.cgi`: needs Tcl and ReGa |
| Pinning | Stored with the account (`/api/auth/v1/me/preferences`) with the login on. With the login off the box has no account and answers 409 `no-account`; the web UI keeps the pins in the browser then. Nothing to add for the container | |
| Session hand-over | Unchanged: `session_header: true` in the manifest, so the shell opens `/addons/hmm/` without `?sid=` and lighttpd's gate hands the session to the Manager (`X-Occulite-Session`); with the login off the gate uses the anonymous administrator | |
### Not checked
* A browser (the dev host has none): the user checks it through an SSH tunnel. The tab, dropdown, icon and frame are read from
  the UI source and the API answers, not seen.
* Whether the same add-on row looks identical to an appliance's: the data is the package's own; the omitted fields (`Update`,
  `Config-Url`, `Operations`) only remove controls that cannot work here.
