# ADR 0004: occulited container mode

Status: accepted (Task 6, 2026-12-27). amd64 only; arm64 is built and checked once before Task 7.
Evidence: [task6-config-only.md](https://github.com/FernetMenta/openccu-lite-container/blob/specs/specs/openccu-lite-container/evidence/task6-config-only.md), [task6-unknowns.md](https://github.com/FernetMenta/openccu-lite-container/blob/specs/specs/openccu-lite-container/evidence/task6-unknowns.md),
[task6-smoke.md](https://github.com/FernetMenta/openccu-lite-container/blob/specs/specs/openccu-lite-container/evidence/task6-smoke.md), [task6-final.md](https://github.com/FernetMenta/openccu-lite-container/blob/specs/specs/openccu-lite-container/evidence/task6-final.md).
Patches: [patches/occulited/README.md](../../patches/occulited/README.md).

> Terms: "pairing" in this document means **client registration** (an API client such as ioBroker
> `hm-rpc` or Homematic Manager gets its token through a six-digit code approved on the Status
> page), as in openccu-lite's docs. Pairing of Homematic devices is called **device pairing**.

## Context

occulited is the openccu-lite system service (GPL-3.0-only). It expects systemd, a root-owned privilege helper,
an iptables firewall and host-managed network, clock and storage. The container runs one unprivileged uid
(default 1000, 4711 works too), with all capabilities dropped, `no-new-privileges`, no setuid file and
writable `/data` and `/log` volumes (a read-only root with tmpfs `/run /var /tmp` was part of this until 2026-12-29, see the amendment at the end). The scope of what is dropped is in
[container-mode-scope.md](../container-mode-scope.md).

## Decisions

| Item | Chosen | Alternatives and why not |
| --- | --- | --- |
| Source | occulited built from commit `4f0a0cd4e773888adf77abb9df01ad04ee2f3b92` (tag v3.0.2) with a patch series, in a pinned Go stage | A binary from the release: cannot carry the patches. A fork: more to maintain than eleven small patches |
| Host-managed behaviour | Config first: writing `oci` to `/run/systemd/container` already turns network, clock, shares, system update and backup target kinds host-managed. That was measured and was not enough (helper, `ErrNoInit`, firewall, kernel log). Then patches, no wrapper | Wrapper scripts or fake binaries (`systemctl`, `iptables`): hide errors, do not make the API truthful |
| Switch | Flag `--container-mode`, with `OCCULITED_CONTAINER_MODE=1` as the same switch. The variable is needed because subcommands (`radio run`, `backup create`) do not parse daemon flags | Auto-detect: wrong on hosts that really are appliances |
| Privilege helper | None. In container mode `system.Priv` and `firmware.Priv` are `priv.Local{}` run as the uid (patch 0002) | Helper as container root: breaks "no uid 0". Helper as the same uid: a process and a socket that do nothing |
| Service control | `S6Services` through `s6-svstat` and `s6-svc` on `/run/service` (0003, 0011) | Keep `NoInit`: radio plan changes fail |
| Dropped routes | One filter in front of the auth middleware: HTTP 501 `{"error":"not-in-container","message":"not available in a container"}` (0005). Same answer for everybody | Per handler checks: scattered, easy to miss |
| Hiding UI pages | **Option C (decided by the user, 2026-12-27):** one injected same-origin stylesheet `/container-mode.css` hides the System menu entries, the Addons tab and the power menu items. The pages stay reachable by URL, their API answers 501 | **Option A (optional later):** patch the Svelte source so `SYSTEM_PAGES` follows the `container` field of `GET status`, rebuild the UI in a pinned Node stage. Clean, but adds a Node build to the image build. To be done after the whole system has been seen working |
| Restart after restore or import | `s6-svscanctl -t /run/service` after the answer is sent; the container exits and the engine's restart policy (`--restart=always`, `Restart=always`) starts it again. The oneshot `init-restore` applies the staged backup before `init-prepare` writes anything (0006) | Restart only the services: state of running JVMs is hard to reset. A reboot route: none exists in a container (501) |
| Classic RPC | `OPENCCU_CLASSIC_RPC=on\|off`, default `on` (amendment 2026-12-31: `off`). `prepare.sh` creates or removes `/data/etc/config/classicRpcPlain`, always removes `classicRpcTLS`, runs `lite-classic-rpc-conf`. The PUT routes answer 501 (0007) | A setting in the UI: it would need a lighttpd reload and live in `/data`, which makes the compose file lie |
| Web port | `OPENCCU_HTTP_PORT`, default 8080, one HTTP socket. `OPENCCU_HTTPS_PORT` is ignored with one log line. No TLS, no certificates, no `mod_openssl` | Keep HTTPS: the user's decision is TLS at the proxy |
| Pairing local networks | Measured unpatched: 10/8, 172.16/12, 192.168/16, 169.254/16, 100.64/10 and the interface networks are local, so a container network works. `OPENCCU_LOCAL_NETWORKS` (CIDR list) replaces the automatic list for pairing, loopback always local (0008) | Nothing: engines with public ranges and a deterministic "refused" test need it |
| Radio path | The module is the PTY link `--raw-uart-path` (default `/run/openccu/raw-uart`) when `OPENCCU_RADIO` is not `none`; sysfs is not read. `crRFD.conf` and the rxtx option follow the plan (0009) | Render the config in `hmipserver.sh`: the radio plan page would not tell the truth |
| Heap | `OPENCCU_HMIP_HEAP_MB` (128..65536) wins; else 60 % of the cgroup limit, cap 3840, floor 256; no limit: 3840 (`hmip_heap_mb` in `lib.sh`, unit tested). Handed to occulited as `OCCULITED_HMIP_HEAP_MB` | Upstream's 25 % of memory: too little for a 1 GiB limit |
| Authentication switch | `OPENCCU_AUTH=on\|off`, default `on`. `off` makes `occulited.sh` pass `--auth-off` (`OCCULITED_AUTH_OFF=1` is the same switch), which sets occulited's existing `auth.mode off` for the run without touching `occulited.json` (0012); anything else makes it pass `--auth-on` (0013, amendment below). One switch for UI and APIs, see "Decision: authentication switch". Start log: `prepare.sh` warns, occulited logs `auth.mode is off` | Two switches: not easy, see below. Writing `auth.mode` into the file: `/data` would hold the compose file's setting |
| Trusted proxy | **Not changed.** See the open decision below | |
| `/boot/VERSION` | Not provided. One harmless `FileNotFoundException` trace per JVM start | A writable `/boot`: nothing points the JVM elsewhere |

## The unknowns, answered

Each row of [helper-root-operations.md](https://github.com/FernetMenta/openccu-lite-container/blob/specs/specs/openccu-lite-container/notes/helper-root-operations.md) has its result there. Summary, with the evidence section in
[task6-unknowns.md](https://github.com/FernetMenta/openccu-lite-container/blob/specs/specs/openccu-lite-container/evidence/task6-unknowns.md):

| Unknown | Answer |
| --- | --- |
| Backup create, download | Works. Found and fixed: the `.sbk` held only the `/usr/local` symlink; the image ships `createBackup.sh` with one changed `tar` line. "Backup create" |
| Restore check, apply, restart | Works end to end with the engine restart. "Restore check, restore apply" |
| Import of an OpenCCU `.sbk` | Works with a synthetic file (patch 0010). A real backup with a ReGa database is untested. "Import of an (Open)CCU backup" |
| Factory reset, certificates, HTTPS | Dropped (501). A new volume is the reset |
| Drop RPC connections | Does not work where `kernel.yama.ptrace_scope` is 1 or higher (`pidfd_getfd` is refused for a non-ancestor). A stuck subscriber is ended with `POST radio/restart`. A real stall needs a module. "Drop RPC connections" |
| Radio firmware | Dropped (501) |
| Device firmware | Stays. `GET firmware` works; deploy directory `/data/etc/config/firmware`, the same one HMIPServer reads; a hand-made bundle deploys offline; outbound HTTPS to the eQ-3 firmware search answers 200 once the CA bundle is installed at start. HMSL consent gates only the dropped system update. A real download and update need a paired device (Task 7) |
| Generic file operations | `MkdirAll`, `WriteFile`, `Touch`, `Chmod`, `Rename`, `Symlink`, `Remove`, `RemoveAll` work as the uid |
| Radio plan and restart through s6 | Works, including with the fake module (`tests/fake-radio.py --module`) |
| Pairing from a container network | Accepted; refused with a foreign `OPENCCU_LOCAL_NETWORKS`. Behind a reverse proxy the address pairing sees is the proxy's, which is local, so every client of the proxy counts as local |
| Tokens for Homematic Manager | Options with measurements in "Tokens for Homematic Manager" (input for Task 5b): CLI token at start works as the uid, API token works, add-on minting is unusable without the add-on manager |
| Classic RPC | Port 9292 answers XML-RPC; 2001 and 2010 answer HTTP 503 until a module or rfd provides the backend (Task 7). Off: only 8080 listens |

## Decision: proxy, Secure cookie, passkeys (user, 2026-12-27)
Behind a TLS proxy the session cookie is not marked `Secure` and the WebAuthn origin is checked as `http://`.
The cause is the image's lighttpd, which removes the proxy's `X-Forwarded-Proto` and sets its own (`http`);
occulited reads only that header. **Decision: no trusted-proxy setting; today's behaviour stays.** Passkeys are
not a requirement for this container and are not supported behind a TLS proxy. A forged `X-Forwarded-For` is
ignored (measured).
The option to switch authentication off completely, like ioBroker's admin without login, is Task 16 (below).
## Decision: authentication switch (Task 16, user, 2026-12-27)
Login is on by default and can be switched off. No permanent warning in the UI; the start log and the docs say it.
**How occulited handles authentication today** (source at the pinned commit, `internal/httpapi/auth.go`):
* Sessions: account login (password, passkey, OIDC) gives a session id, sent as cookie (`/api`, plus a gate cookie for `/addons/`) or as Bearer. lighttpd's gate reads the session files that occulited mirrors to `--session-dir`.
* API tokens (`rpc:*`, `meta:*`, `system:*` scopes) are sent as Bearer. The local token (`<state>/local-token`) and the add-on and console tokens are the same kind.
* `Middleware` runs on every `/api/` route: session, then the route's scope from the scope table, default deny. lite-rpc, XML-RPC over the web port and the metadata API are routes of that table, so one gate guards the UI's API and the client APIs.
* Client registration: `POST /api/auth/v1/pairing/request` is open to the local networks; a six-digit code approved by a signed-in administrator on the Status page yields a token.
* occulited already has `auth.mode: "off"` in `occulited.json` (upstream task 29): `AuthAPI.Off`, every caller is the anonymous administrator (all scopes), the cookies and session file are set so that the gate works, passkeys are not offered. A request that carries a token is served too (as the administrator), so existing tokens keep working. Registration works as before: with the login off the confirmation is a ticket without a password (`TestPairingBackupAuthOff`). The user decided not to skip the code (Task 16a, open).
**Two switches are not easy.** The UI and the client APIs share one gate and one session type: the browser UI calls `/api/rpc/v1` and `/api/meta/v1` itself, so "UI on, APIs off" or the reverse splits one `session()` function by path and by credential, and the Control app, the shell stream and `/addons/` (lighttpd gate, session files) each need their own answer. Not simple, and a mistake leaves a half-open system. **One switch for both.**
**Exposure.** The existing convention is an `OPENCCU_*` variable validated in `prepare.sh` and handed to occulited by `occulited.sh`. `OPENCCU_AUTH=on|off`, default `on`, like `OPENCCU_CLASSIC_RPC`. `on` leaves occulited's setting alone (an administrator who set `auth.mode off` in the file or on the Security page keeps that); `off` overrides the file for this run. Patch 0012 is the override (a flag and its environment spelling, as 0001 and 0008), about 15 lines; the behaviour behind it is upstream's.
Checked by `TestAuthSwitchDefaultAndOff` and `TestAuthOffFlag` (patch 0012, run in the build stage) and `tests/smoke.sh` (`run_options`: default 401 and not authenticated, `OPENCCU_AUTH=off` 200 and administrator, both log lines, bad value refused). The smoke cases did not run in Task 16: the disk of the build host was full when the image was assembled (see [tasks-done.md](https://github.com/FernetMenta/openccu-lite-container/blob/specs/specs/openccu-lite-container/tasks-done.md), Task 16).
### Amendment (2026-12-30): the variable decides at every start, and the login-off session can call lite-rpc
The hardware test found three defects in the first form (evidence: `.kiro/specs/openccu-lite-container/evidence/login-defects-2026-12-30.md`). The decisions of Task 16 stand (login on by default, `OPENCCU_AUTH=off` switches it off, off means the anonymous administrator and full API scopes, tokens keep working, no UI warning). What changes:
* **`OPENCCU_AUTH` decides at every start, in both directions; unset is `on`.** The first form said `on` "leaves occulited's setting alone". That is replaced. Cause of the stuck login: patch 0012 set `auth.mode off` in the in-memory configuration, and occulited saves that same object whenever a setting changes (first-start defaults, firmware, catalog, HmIP diagrams), so `"mode": "off"` reached `occulited.json`, and a later start without `--auth-off` read it back.
* **Patch 0013** (a) keeps the override out of the configuration object (`runAuthMode`: off is a value of the run only, the file is never written with it), (b) adds `--auth-on` / `OCCULITED_AUTH_ON`, which `occulited.sh` passes whenever the variable is not `off`: an `auth.mode off` in the file is replaced by `local` and saved (log line `auth.mode off in the configuration file replaced by local`), `local` and `oidc` stay as they are. An administrator's Security-page choice `off` therefore no longer survives a container start; the variable is the setting. (c) lets the anonymous administrator call lite-rpc methods.
* **Existing data when switching.** Off to on: accounts, passwords, passkeys and tokens are untouched. With no account the normal first-administrator setup appears. The Manager (`hmm.sh`) waits for it, then gets its own token. On to off: nothing on `/data` changes; tokens still work, as the administrator.
* **Defect 3, cause and decision.** lite-rpc's browser rule (`browserRefusal`, `internal/httpapi/literpc.go`) lets an account session call methods only when the session id is the Bearer value. With the login off `session()` returns the one anonymous session for every request, token or not, so the Manager's token (and the local token) never equals the session id and every method call (the Manager's reads are POSTs) answered 403 "a browser session calls methods only with the session in the Authorization header". Not a design for anonymous browsers: upstream's tests cover the public principal (origin rule only) and account sessions, not auth off. Smallest change (0013): for the anonymous session, a request with an Authorization header passes (a program's), any other request keeps the origin rule of the public principal (`Sec-Fetch-Site`, `Origin` or the `X-Occulite-Request` header). The web UI sends the session id as Bearer and passes either way. The cross-site protection stays: a call with none of these is refused.
* **Defect 2** was the same refusal (the Manager's token request was refused, whatever scopes it carried), not a missing scope: the Manager reads the state of an off system as "full access". The local token stays what the Manager gets when the login is off and no account exists.
* The Task 5b finding (the Manager keeps the `meta:read` token after the login is switched on) is closed: the login can only change at a container start, and `hmm.sh` runs again then (it waits for the first administrator, or mints the real token). With the login off and an account it already mints the real token.
Checked by `TestRunAuthMode`, `TestAuthOffFlag`, `TestLiteRPCBrowserRulesAuthOff` (run in the build stage) and the cases `run_auth_switch` in `tests/smoke.sh` and `tests/smoke-hmm.sh` (off, unset, on, off on one volume).
### Amendment (2026-12-31): `OPENCCU_CLASSIC_RPC` defaults to `off`
Classic RPC has no login, and without ReGa it carries no device names: ioBroker `hm-rpc` in classic mode gets devices without names (seen on the Pi). The openccu-lite daemon type is the way for clients, so the default is `off`. `on` stays for clients that need it. The container-side default (`Dockerfile` ENV, `prepare.sh`) changed; patch 0007 only reads the marker and is unchanged.

## Decision: hiding UI pages (user, 2026-12-27)
Option C is a recorded user decision (relayed by the orchestrator during FEAT-002): an injected stylesheet hides
the dropped pages; pages reachable by URL answer 501. Option A (Svelte filter) is optional later work (Task 13),
after the whole system has been seen working.
## Patch list

| Patch | Subject | Upstream-worthy |
| --- | --- | --- |
| 0001 | container mode switch | yes |
| 0002 | no helper, `priv.Local` | yes |
| 0003 | s6 service control | maybe |
| 0004 | quiet start (no firewall loader, kernel log, add-on parents) | yes |
| 0005 | 501 route filter and UI stylesheet | filter yes, stylesheet is a stop gap |
| 0006 | restart and backup without systemd | yes |
| 0007 | classic RPC setting, s6 lighttpd reload | partly |
| 0008 | `--local-networks` | yes |
| 0009 | radio path (PTY link), heap override | maybe |
| 0010 | device import changes no owner | yes |
| 0011 | `s6-svstat` with pgid | folds into 0003 |
| 0012 | `--auth-off` / `OCCULITED_AUTH_OFF` | yes |
| 0013 | `--auth-on` / `OCCULITED_AUTH_ON`, the override no longer reaches the saved configuration, lite-rpc for the anonymous administrator | yes |

## What a later BidCos-RF or Wired step must add

BidCos-RF and classic Wired are optional later scope. v1 does not block them: `rfd`, `hs485d`, their
configuration paths (`/etc/config/rfd.conf`, `hs485d.conf` on `/data`) and the LAN device settings are not
removed, and "no BidCos module configured" is a configuration check, not a hard-coded rule. A later step adds:
an s6 service each for `rfd` and `hs485d` (S6Services answers "not part of the container" for them today, so the
id list there changes), their entries in the user bundle, the gateway settings (HM-CFG-USB-2, HM-LGW for
BidCos-RF without multimacd; HMW-LGW for Wired), and the radio plan's BidCos choice, which patch 0009 forces to
`none` when the PTY link is the only module. `multimacd` stays out, because it needs the `eq3_char_loop` kernel
module.

## What stays untested

Anything that needs a radio module or a paired device (Task 7): the HMIPServer adapter handshake beyond the
first frames, XML-RPC on 2010 with a module, a stalled HMIPServer and the drop, the device firmware download and
an update of one real device, a real OpenCCU backup with a ReGa database or a security key. Passkeys behind a TLS
proxy (browser needed). `pidfd_getfd` with `ptrace_scope` 0 and docker's seccomp profile. arm64 (before Task 7).
In Task 6 the final smoke suite ran on podman with uid 1000 only (user decision). Earlier runs covered parts of
the full matrix: FEAT-003 ran podman and docker with uids 1000 and 4711 (463 ok), FEAT-004 ran docker
smoke-radio only up to case I (70 ok). The full matrix (docker, uid 4711) of the final state has not run; it runs in
Task 9 and in CI.

## Consequences

* The image carries a patched occulited and must publish the patches and the source offer (see NOTICE).
* The next upstream release needs the series rebased; patches are small so that this is a review, not a rewrite.
* Task 5b settled the token source for the bundled Manager and its login without the add-on manager
  ([ADR 0005](0005-homematic-manager.md): CLI token at start, the system's session through the gate). The proxy and
  cookie decision above is unchanged (passkeys unsupported). For Task 7: the list above.

## Amendment (2026-12-29): no read-only root file system

User decision (Task 22): the container runs on the engine's normal writable layer. There is no `--read-only`, no `--tmpfs` and no
`emptyDir` for `/run`, `/var` or `/tmp` in the commands, README, docs and tests, and it is not kept as an option. Users would
otherwise have to know and mount the tmpfs paths, which no comparable container needs. All other hardening stays: one unprivileged
uid (any `--user`), all capabilities dropped, `no-new-privileges`, no setuid or setgid file, volumes `/data` and `/log`.
