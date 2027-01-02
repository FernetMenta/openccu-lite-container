# occulited patches
The patches in this directory are licensed GPL-3.0-only, as derivative works of occulited. The rest of this repository is Apache-2.0.


occulited is built from source by the Dockerfile stage `occulited`, at the commit that `package/occulited/occulited.mk` of the
openccu-lite version names (derived by `build/scripts/derive-inputs.sh`, `OCCULITED_COMMIT`). The patches are applied
in order of their number with `git apply -p1` (the golang image has no `patch(1)`; the result is the same as
`patch -p1`), and the build fails on a reject, with a message that names the patch and the version. `test-packages` lists the Go packages that `gofmt`, `go vet`
and `go test` run on in the build stage (two upstream tests are skipped there, neither touches the patches: `TestAPIDocuments` fails on the unpatched
source with Go 1.26.8, "handler ... not found in the loaded packages"; `TestCounterRepairEdges` expects a
non-root user and fails as root, which the build stage is).
## Series folders
A patch that applies to every openccu-lite version is in this folder. A patch that applies to one series only is in the
folder named after the series, `3.0.x/` or `3.1.x/`. The series of a version is its major and minor number, a prerelease
suffix ignored: 3.0.3 and 3.0.4 are 3.0.x, 3.1.0-rc.0 and 3.1.0 are 3.1.x. `build/lib/select-patches.sh` (tested by
`tests/test_select_patches.sh`) selects what the build applies:
* the patches of this folder and of the series folder are merged and applied in order of their number;
* a number is in one place only (this folder or the series folder), else the build fails;
* the numbers run from 0001 without a gap, up to the highest number in this folder or in any series folder. A gap fails the
  build and names the missing number and the series. A new openccu-lite series without its series-specific patch therefore
  stops the build instead of building an image without that patch.
The image carries the patches that were applied, in `/usr/share/doc/occulited/patches`, and the source offer
(`/usr/share/licenses/occulited/SOURCE.txt`) points there.
To add a patch for a new series (for example 3.2.x), when the newest patch no longer applies: check out the occulited commit
of that version, apply the patches that apply, rebase the others, and commit the series on top. Write the series with
`git format-patch` (`git format-patch -o <dir> <upstream commit>..`) and keep the number and the name of the patch it replaces,
in `patches/occulited/3.2.x/`. A patch that applies to every series stays in this folder; one that needs different
contents per series is in each series folder with the same name, and not in this folder.
Every series that is built needs a complete set: when 3.2.x needs no change to 0015 (or 0009, 0013), move it to this folder
(`git mv`, after checking that it applies to every series that is built) instead of copying it.
The patches add the **container mode**: occulited as one process of an OCI container, one unprivileged
uid, no systemd, no helper, no firewall. It is off unless `--container-mode` or `OCCULITED_CONTAINER_MODE=1`
is given, so nothing changes for the appliance. Each patch carries its Go tests.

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
| 0009 radio path (`3.0.x/`), heap (`3.1.x/`) | 3.0.x: `radio.Detector.RawUART` (`--raw-uart-path`, default `/run/openccu/raw-uart`): the module is the PTY link without sysfs, HmIP only unless `OCCULITED_RADIO_SHARED=1` (0015); `crRFD.conf` and the JVM options name the link; `OCCULITED_HMIP_HEAP_MB` sets `-Xmx`. 3.1.x: only `OCCULITED_HMIP_HEAP_MB` (`radio.HeapFromEnv`, 128 to 65536 MB); the link and the HmIP-only plan are upstream's `RADIO_BACKEND=external` with `RADIO_HMIP_PATH`, `RADIO_BIDCOS_PATH` and `RADIO_EXTERNAL_PROBE_PATH` | Heap: yes. Radio path (3.0.x): maybe (needs an upstream view on container hardware access) |

| 0010 device import owners | The OpenCCU device import (`restore/import-devices`) changes no owner in container mode: the radio files are the container uid's, and the chown to the daemons' users (rfd, hmipserver) failed with EPERM after the files were written (found by the FEAT-004 smoke test with a synthetic `.sbk`) | Yes |
| 0011 s6-svstat with pgid | `s6-svstat` of s6 2.13 prints `up (pid N pgid N) S seconds`; 0003's parser read every running service as not running, so `GET services` said not running and `POST radio/restart` did nothing (found by the FEAT-004 smoke test) | Belongs to 0003 |
| 0012 auth off | `--auth-off` / `OCCULITED_AUTH_OFF`: sets the existing `auth.mode off` for the run, whatever `occulited.json` says; the file is not changed. Start log: occulited's `auth.mode is off` line with `forced=true` | Yes |
| 0013 auth on (`3.0.x/` adds lite-rpc with the login off) | `--auth-on` / `OCCULITED_AUTH_ON`: an `auth.mode off` in the file is replaced by `local` and saved. `--auth-off` no longer changes the in-memory configuration, so no later save writes `off` into `occulited.json` (0012 did). 3.0.x only: the anonymous administrator (login off) may call lite-rpc methods, with an Authorization header or with the origin rule of the public principal (`MethodAnonymous`, `browserRefusal`); openccu-lite 3.1.0-rc.2 has this rule itself | Yes |

| 0014 the bundled add-on is listed | `GET /addons` and an add-on's images pass the container filter (every other add-on route stays 501); `ContainerAddons` takes `running` and the pid of an add-on from its s6 service; the shell keeps the Addons tab and dropdown (0005 hid the tab), hides the add-on manager's links, and redirects the add-on manager and catalogue pages to the start page. The image's `prepare.sh` writes the data the appliance's installer would (rc.d entry, stored manifest and icon, `hm_addons.cfg`) for the Homematic Manager | Maybe (the list and its s6 state; the data is the image's) |
| 0015 shared radio module (`3.0.x/`); rfd in the service list (`3.1.x/`) | `OCCULITED_RADIO_SHARED=1` (`Detector.Shared`, `Detection.ContainerShared`): the module on the PTY link carries BidCos-RF and HmIP, the plan runs multimacd and rfd; `Plan.LinkDir` (`/run/openccu`) holds `mmd_bidcos`/`mmd_hmip` for `rfd.conf` (`EditRFDConfAt`), `crRFD.conf` and the JVM options; `multimacd.conf` gets the link and `Loop Master Device = unix:/run/openccu/mmd.sock`; no `/dev/eq3loop`, no modprobe; commands log to the console (`-c`). `OCCULITED_RADIO_CARRIER` is the module's device type (`HB-RF-USB-2@rfbridge`) instead of `HB-RF-ETH@bmcond`. `multimacd` and `rfd` are s6 services when the mode is on. 3.1.x: only the service list; upstream's external backend (`RADIO_BACKEND=external`, `RADIO_BIDCOS_PATH`) covers the rest, and `S6Services` lists `rfd` when `RADIO_BACKEND=external` and `RADIO_BIDCOS_PATH` is not `none` (`multimacd` is never controlled in the external plan) | 3.0.x: maybe (needs the multimacd loop-socket patch in `patches/eq3`). 3.1.x: maybe |
No patch for trusted proxy or secure cookie handling: occulited sets the `Secure` flag and the WebAuthn
origin scheme from `X-Forwarded-Proto`, but the image's lighttpd removes every client-sent forwarding header
(`/etc/lighttpd/occulite-session-header.lua`) and sets its own (`proxy.forwarded "proto"`, scheme `http`).
Behind the user's TLS proxy the cookie is therefore not marked Secure and a passkey ceremony is checked
against `http://` (measured in FEAT-004, `.kiro/specs/openccu-lite-container/evidence/task6-unknowns.md`). Not changed: trusting a proxy's
`X-Forwarded-Proto` is an open decision. The login throttle's `auth.trusted_proxies` already exists.

Device firmware: `GET firmware` and `PUT firmware/settings {"enabled":true}` work as the container uid (measured with the patched binary); the deploy directory `/etc/config/firmware` lives on `/data` and is created on the first deploy. No patch is needed: the deploy of a hand-made bundle works as the container uid (smoke test), hmipserver reads the same directory. The download needs the CA bundle, which the image installs at start since FEAT-004.
