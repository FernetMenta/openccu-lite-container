# Login defects of the image (found in the Task 7 re-test, 2026-12-30)

Found in `task7-2026-12-30.md`, section "GUI load test (T-5 a/b) not done". Fixed on the dev system (amd64, Podman, uid 1000);
not yet on the Pi. Work tree of occulited at the pinned commit `4f0a0cd` with patches 0001-0013 applied (`/tmp/occ-work/src`,
not kept).

## Causes

1. **`OPENCCU_AUTH` did not decide at start.** Patch 0012 set `cfg.Auth.Mode = "off"` on the in-memory configuration
   (`forceAuthOff`, `cmd/occulited/main.go`). occulited saves that same object whenever a setting changes: the first-start
   write of the outbound switches (`config.SettleOutbound`, on every fresh volume), the firmware toggle, the daily catalog check,
   the HmIP diagrams switch. `"mode": "off"` was in `occulited.json` after the first off start, and a later start without
   `--auth-off` read it back as the file's mode (`auth.mode is off ... forced=false`).
2. **The Manager's calls were refused, not short of scope.** With the login off `session()` returns the one anonymous session
   for every request, whatever token it carries (the token is not looked at). lite-rpc's `browserRefusal` then saw a "browser
   session" that is not its own id in the Authorization header and refused every method call, because the Manager's reads are POSTs
   (`listDevices`, `getLinks`, `listBidcosInterfaces`). The local token and the real token behaved alike. Reproduced on the
   0012 image with `curl` (token + `X-Occulite-Request` header: 403 "a browser session calls methods only with the session in the
   Authorization header"; with the anonymous session id as Bearer: passes).
3. **Same refusal for the web UI side.** Not occulited's design for anonymous browser sessions: `browserRefusal` knows account
   sessions and the public principal (origin rule), and its tests do not cover auth off. The anonymous session fell into the
   account-session branch. The UI state of an off system is the administrator (`role admin`, `auth_off true`) in every probe on
   the 0012 image; what the user saw ("not admin", no devices) came from the file/stuck-login state of the volume and from the
   Manager's refused calls. No browser was available on the dev host, so the UI itself was checked through its API only.

## Fix

Patch `patches/occulited/0013-Container-mode-auth-on-the-variable-decides-at-every.patch`:
* `runAuthMode`: off never changes the configuration object (the file is not written with it); `--auth-on` /
  `OCCULITED_AUTH_ON`: an `auth.mode off` in the file becomes `local` and is saved, `local` and `oidc` stay.
* `browserRefusal`: for the anonymous session a request with an Authorization header passes; a request without one keeps the
  origin rule (Sec-Fetch-Site, Origin or `X-Occulite-Request`).
* `occulited.sh` passes `--auth-on` unless the variable is `off`. `hmm.sh` and `prepare.sh`: comments and log text only.

Decisions: an existing `auth.mode off` in `occulited.json` is replaced by `local` at a start with the login on (the variable
is the setting; the Security page's `off` no longer survives a start). Accounts, passwords, passkeys and tokens are never
changed when switching. With no account the normal first-administrator setup appears, the Manager waits and then gets the
real token. The Task 5b finding (Manager keeps `meta:read` after switching the login on) is covered: the login changes only at
a container start and `hmm.sh` runs again then.

Not feasible: the radio emulator with HMIPServer. `tests/fake-radio.py --module` answers the probe, but HMIPServer then sends
"set radio address" (dst=02 cmd=00) and waits for an answer the emulator does not give ("connector.open" never fulfilled,
HmIP-RF and VirtualDevices of HMIPServer stay down). Two guesses of the reply format did not help, the emulator is unchanged. The
cases use VirtualDevices (HMServer, no radio, after `PUT radio/connections {"hmip":"none"}`). `bidcos.interfaces` on
VirtualDevices answers with an interface error ("undecodable answer: EOF"), the same with the login on or off; the smoke case
accepts that and rejects any error about a token, scope or session.

## What ran
Image `openccu-lite-container:local` (amd64, built by `build/scripts/build-local.sh single`, BuildKit, rc 0; the build stage runs
gofmt, go vet and go test on the patched source, including `TestRunAuthMode`, `TestAuthOffFlag`, `TestLiteRPCBrowserRulesAuthOff`,
`TestAuthSwitchDefaultAndOff`), imported into Podman with `make import`. Podman 5.7.0, rootless, uid 1000.

| Command | Result |
| --- | --- |
| `go test ./cmd/occulited ./internal/httpapi ./internal/auth ./internal/config` in the patched source | pass, except `TestAPIDocuments` (known: fails on the unpatched source too, skipped in the build stage) |
| `make test` | rc 0, 305 ok, 0 FAIL |
| `build/scripts/build-local.sh single` | rc 0 |
| `make test-image ARCH=amd64` | rc 0, 311 ok, 0 FAIL |
| `tests/smoke.sh` (podman, uids 1000 and 4711, new `run_auth_switch`) | rc 0, 111 ok, 0 FAIL |
| `tests/smoke-hmm.sh` (podman, uids 1000 and 4711, new `run_auth_switch`) | rc 0, 73 ok, 0 FAIL |
| `tests/smoke-radio.sh` (podman) | rc 0, 119 ok, 0 FAIL |

New cases (one volume, four containers): a. off on a fresh volume: Manager's `interfaces.list`, `devices.list`, `links.list`,
`rpc.call listDevices` of VirtualDevices answer, `bidcos.interfaces` gives the interface's own error only (no token or session
error); a browser-like call (no token, `Sec-Fetch-Site: same-origin` and `X-Occulite-Request`) and a call with the local token pass,
a bare call is 403; `occulited.json` has no `off`, also not after a settings change that saves the configuration. b. unset: not
authenticated, setup required, lite-rpc 401, the Manager waits, after the setup it has the real token and its calls work. c. `on`:
login required, the account logs in, the Manager works; a file with `auth.mode off` is replaced by `local` (one log line). d. off
again: administrator, Manager works, token made in b still listed, a real Manager token even with the login off.

Reproduction on the 0012 image before the fix (curl, off, fresh volume): bare call 403, token with request header 403, anonymous
session id as Bearer passes the browser rule.

Manual container, left running: `occ-login-manual` (volume `occ-login-manual-data`), `OPENCCU_AUTH=off`, published on
`127.0.0.1:18080`, no radio emulator (see above), `PUT radio/connections {"hmip":"none"}` done so that VirtualDevices runs. Checked
by curl and the Manager's WebSocket: UI state `role admin`, `/addons/hmm/` 200, interfaces list with VirtualDevices connected,
`devices.list` and `links.list` answer (empty lists). Not checked in a real browser (none on the dev host).
Not done: arm64 build, the Pi re-test.
