# occulited patches
The patches in this directory are licensed GPL-3.0-only, as derivative works of occulited. The rest of this repository is Apache-2.0.


occulited is built from source at the commit pinned in `versions.env` (`OCCULITED_COMMIT`, tag `v3.0.2`)
by the Dockerfile stage `occulited`. The patches in this directory are applied
in file name order with `git apply -p1` (the golang image has no `patch(1)`; the result is the same as
`patch -p1`), and the build fails on a reject. `test-packages` lists the Go packages that `gofmt`, `go vet`
and `go test` run on in the build stage (two upstream tests are skipped there, neither touches the patches: `TestAPIDocuments` fails on the unpatched
source with Go 1.26.8, "handler ... not found in the loaded packages"; `TestCounterRepairEdges` expects a
non-root user and fails as root, which the build stage is).

The patches add the **container mode**: occulited as one process of an OCI container, one unprivileged
uid, no systemd, no helper, no firewall. It is off unless `--container-mode` or `OCCULITED_CONTAINER_MODE=1`
is given, so nothing changes for the appliance. Each patch carries its Go tests. The series is generated with
`git format-patch 4f0a0cd..` from a work tree of the pinned commit.

| Patch | What it changes | Worth proposing upstream |
| --- | --- | --- |
| 0001 container mode switch | `--container-mode` and `OCCULITED_CONTAINER_MODE`; `Root.Container()` returns `oci`, so the existing host-managed code (network, clock, shares, system update, backup target kinds) follows | Yes, it is the base of the others and has no side effect when off |
| 0002 no helper | In container mode `system.Priv` and `firmware.Priv` are `priv.Local{}` as the daemon's uid; log line "container mode: operations as uid N, no helper" | Yes |
| 0003 s6 service control | `S6Services` (`s6-svstat`, `s6-svc` on `/run/service`) replaces `NoInit`; radio plan restarts work; units the container lacks (multimacd, rfd, rf-hardware detection) answer done | Maybe: useful for any s6 based image |
| 0004 quiet start | No firewall loader and its 30 s retry, no kernel-log read, no add-on parent check in container mode | Yes |
| 0005 not in a container | `httpapi.ContainerFilter`: firewall, network writes, ssh, clock, hardware, led, usb and shares, system update, journal and boot, add-ons, reboot, halt, factory reset, radio firmware and certificate routes answer 501 `not-in-container`. The shell page links one stylesheet (`/container-mode.css`) that hides the matching System menu entries, and the power menu's reboot and halt entries (0014 gives the Addons tab back). The built UI bundle is untouched | Route filter yes; the CSS injection is a stop gap (a proper filter of `SYSTEM_PAGES` in the Svelte source is the clean form, see ADR 0004 option A) |
| 0006 restart and backup without systemd | A restore or an OpenCCU import restarts through `s6-svscanctl -t` (the container exits, the engine restarts it); "Back up now" runs the create and deliver halves as children of the daemon; `-backup` no longer insists on root in container mode | Yes (the `Restart` hook and the spawner) |
| 0007 classic RPC | GET reports the plain marker and never TLS, PUT classic and classic-password answer 501 (`OPENCCU_CLASSIC_RPC` is the setting at start); every lighttpd reload or restart that stays reachable goes through `s6-svc -r` | Partly (the s6 reload) |
| 0008 pairing local networks | `--local-networks` / `OCCULITED_LOCAL_NETWORKS`: CIDR list that replaces the automatic local networks for pairing (loopback always local) | Yes, useful behind a NAT or a proxy |
| 0009 radio path | `radio.Detector.RawUART` (`--raw-uart-path`, default `/run/openccu/raw-uart`): the module is the PTY link without sysfs, HmIP only unless `OCCULITED_RADIO_SHARED=1` (0015); `crRFD.conf` and the JVM options name the link; `OCCULITED_HMIP_HEAP_MB` sets `-Xmx` | Maybe (needs an upstream view on container hardware access) |

| 0010 device import owners | The OpenCCU device import (`restore/import-devices`) changes no owner in container mode: the radio files are the container uid's, and the chown to the daemons' users (rfd, hmipserver) failed with EPERM after the files were written (found by the FEAT-004 smoke test with a synthetic `.sbk`) | Yes |
| 0011 s6-svstat with pgid | `s6-svstat` of s6 2.13 prints `up (pid N pgid N) S seconds`; 0003's parser read every running service as not running, so `GET services` said not running and `POST radio/restart` did nothing (found by the FEAT-004 smoke test) | Belongs to 0003 |
| 0012 auth off | `--auth-off` / `OCCULITED_AUTH_OFF`: sets the existing `auth.mode off` for the run, whatever `occulited.json` says; the file is not changed. Start log: occulited's `auth.mode is off` line with `forced=true` | Yes |
| 0013 auth on, lite-rpc with the login off | `--auth-on` / `OCCULITED_AUTH_ON`: an `auth.mode off` in the file is replaced by `local` and saved. `--auth-off` no longer changes the in-memory configuration, so no later save writes `off` into `occulited.json` (0012 did). The anonymous administrator (login off) may call lite-rpc methods: with an Authorization header, or with the origin rule of the public principal | Yes |

| 0014 the bundled add-on is listed | `GET /addons` and an add-on's images pass the container filter (every other add-on route stays 501); `ContainerAddons` takes `running` and the pid of an add-on from its s6 service; the shell keeps the Addons tab and dropdown (0005 hid the tab), hides the add-on manager's links, and redirects the add-on manager and catalogue pages to the start page. The image's `prepare.sh` writes the data the appliance's installer would (rc.d entry, stored manifest and icon, `hm_addons.cfg`) for the Homematic Manager | Maybe (the list and its s6 state; the data is the image's) |
| 0015 shared radio module | `OCCULITED_RADIO_SHARED=1` (`Detector.Shared`, `Detection.ContainerShared`): the module on the PTY link carries BidCos-RF and HmIP, the plan runs multimacd and rfd; `Plan.LinkDir` (`/run/openccu`) holds `mmd_bidcos`/`mmd_hmip` for `rfd.conf` (`EditRFDConfAt`), `crRFD.conf` and the JVM options; `multimacd.conf` gets the link and `Loop Master Device = unix:/run/openccu/mmd.sock`; no `/dev/eq3loop`, no modprobe; commands log to the console (`-c`). `OCCULITED_RADIO_CARRIER` is the module's device type (`HB-RF-USB-2@rfbridge`) instead of `HB-RF-ETH@bmcond`. `multimacd` and `rfd` are s6 services when the mode is on | Maybe (needs the multimacd loop-socket patch in `patches/eq3`) |
No patch for trusted proxy or secure cookie handling: occulited sets the `Secure` flag and the WebAuthn
origin scheme from `X-Forwarded-Proto`, but the image's lighttpd removes every client-sent forwarding header
(`/etc/lighttpd/occulite-session-header.lua`) and sets its own (`proxy.forwarded "proto"`, scheme `http`).
Behind the user's TLS proxy the cookie is therefore not marked Secure and a passkey ceremony is checked
against `http://` (measured in FEAT-004, `.kiro/specs/openccu-lite-container/evidence/task6-unknowns.md`). Not changed: trusting a proxy's
`X-Forwarded-Proto` is an open decision. The login throttle's `auth.trusted_proxies` already exists.

Device firmware: `GET firmware` and `PUT firmware/settings {"enabled":true}` work as the container uid (measured with the patched binary); the deploy directory `/etc/config/firmware` lives on `/data` and is created on the first deploy. No patch is needed: the deploy of a hand-made bundle works as the container uid (smoke test), hmipserver reads the same directory. The download needs the CA bundle, which the image installs at start since FEAT-004.
