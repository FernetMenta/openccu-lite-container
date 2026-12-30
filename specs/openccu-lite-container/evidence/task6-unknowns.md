# Task 6, FEAT-004: the open unknowns, measured

Measured on 2026-12-27 with the amd64 image built from occulited 4f0a0cd4 plus `patches/occulited/0001..0011`,
podman (rootless) and docker, uids 1000 and 4711, `--read-only --cap-drop=ALL --security-opt no-new-privileges`,
tmpfs `/run /var /tmp`, a volume on `/data`. The smoke cases named here are in `tests/smoke-container.sh`
(C), `tests/smoke-radio.sh` case I (R) and `tests/smoke.sh` (S); the numbers of the full run are in
`task6-smoke.md`. No real user backup was used, no host other than this test machine was contacted except
the public eQ-3 firmware search URL (one GET, see "Device firmware").

One section per row of `notes/helper-root-operations.md` that was "unknown" or "needed, not tested", plus the
questions FEAT-004 added.

## Backup create ("Back up now", download)

* `POST backup/run` answers `{"instance":"all","started":true}` and no longer logs
  `occulited -backup create: must run as root`. Cause of the old failure: patch 0006 lets `-backup create`
  run as non-root only in container mode, and the child did not know it (it gets no daemon flags).
  Fix: `occulited.sh` exports `OCCULITED_CONTAINER_MODE=1` as well (C).
* `POST backup/prepare` then `GET backup?prepared=<id>` give a `.sbk` (C).
* **Found and fixed:** the `.sbk` held only the symlink `usr/local -> /data` (107 byte `usr_local.tar.gz`),
  because `createBackup.sh` runs `tar -C / ... usr/local` and `/usr/local` is a symlink in the image.
  The image now ships `image/usr/bin/createBackup.sh`, the release script with one changed line
  (`tar -C /data --transform 's,^\.,usr/local,S' ... .`, same excludes, same member names `usr/local/...`).
  `scripts/assemble-image.sh` lets a file under `image/` replace the release member of the same name
  (unit test in `tests/test_assemble.sh`). Measured: 37 members, `usr/local/etc/config/...`,
  `usr/local/etc/occulite/users.json` included, the `.nobackup` directories' contents left out.

## Restore check, restore apply and the "reboot"

* `POST restore/check` (multipart upload of the downloaded file): `kind openccu-lite`, check `ok` (C).
* `POST restore/apply {"file","confirm":true}`: `"rebooting":true`; occulited runs `s6-svscanctl -t`,
  the container exits, the engine's `--restart=always` starts it again (restart count 0 -> 1). The oneshot
  `init-restore` logs `restore: restoring /data from the staged backup` and `restore: done`; occulited logs
  `boot history: why this boot began reason=restore`. A marker file is back at its backup value, a file made
  after the backup is gone, the administrator can log in (C, both engines, both uids).
* **Found and fixed:** `/usr/local/tmp` kept the uploaded `restore-*.sbk` and `usr_local.tar.gz` after the
  restore. The appliance's S06InitSystem empties it at boot; `prepare.sh` now does `rm -rf /data/tmp/*`
  (dotfiles stay: occulited carries its boot marker there).

## Import of an (Open)CCU backup (synthetic .sbk)

* `tests/make-sbk.sh` (POSIX sh, runs inside the image so that the image's `crypttool` signs it) builds the
  format occulited reads (`internal/system/radioimport.go walkSBK`, `backupreport.go`): outer tar with
  `usr_local.tar.gz`, `signature`, `signature.sha256`, `key_index`, `firmware_version` (`VERSION=3.83.6`, no
  `LITE=`). Content, made up: `crRFD/data/3014F711A0000EDA8994A1B2.ap` (256 random bytes), one `.dev`,
  `hmip_address.conf`, a marker file. No ReGa database, no keys.
* `restore/check`: `kind ccu`, `system CCU3`, HmIP identity `3014F711A0000EDA8994A1B2`, one HmIP device.
  `restore/apply` refuses it: 422 `not_openccu_lite` ("imported, not restored").
* `restore/import-devices {"confirm":true}`: **found and fixed** with patch 0010. It wrote the files and then
  failed `owner of crRFD: chown /etc/config/crRFD: operation not permitted` (the chown to the users
  `hmipserver`/`rfd`). In container mode the owner lookup now answers "no user". After the fix: accepted,
  the container restarts, the identity and address file are on `/data`, the marker file is not (the import
  takes only the radio files) (C).
* Untested: a real OpenCCU `.sbk` with a ReGa database (`homematic.regadom`, the names import logs
  `the backup has no ReGa database`), a backup protected by a security key, and the adapter exchange
  HMIPServer does with the imported identity on a real module (Task 7).

## Factory reset

Dropped: `POST factory-reset` answers 501 `not available in a container` (C). A fresh volume is the reset.

## Certificate, HTTPS redirect, HSTS, ACME

Dropped (the container serves HTTP only): `GET certificate`, `GET https` answer 501 (C).

## Drop RPC connections (`DropRPCConnections`, `pidfd_getfd`)

* With HmIP none, a listener that accepts and never answers (`sleep 300 | nc -l -p 4996`) registered with
  `init` on VirtualDevices (`127.0.0.1:39292/groups`): HMServer.jar calls `listDevices` on it and holds the
  connection, but it still delivers to occulited (PONG arrived, `last_activity` moved) and closes an idle
  connection after about 30 s. So the stall detection (`radio/subscribers/stalls`) found nothing in 10 minutes:
  HMServer.jar does not stall like HMIPServer.jar or rfd. The stall itself needs HMIPServer with a module
  (Task 7).
* The drop itself, run by hand inside the container as the same uid while the connection was established:
  `occulited rpc-drop <java pid> <fd>` -> `pidfd_getfd 1032/38: operation not permitted`. This host has
  `kernel.yama.ptrace_scope = 1` (the Debian/Ubuntu default): only an ancestor or a holder of
  `CAP_SYS_PTRACE` may take another process's descriptor, and occulited is not java's ancestor (s6-supervise
  is). Result: **the drop does not work in the container on hosts with ptrace_scope >= 1**; on
  `ptrace_scope = 0` it should (same uid, not measured). Docker's default seccomp profile is not measured.
  A stuck subscriber then has to be ended by restarting hmipserver (`POST radio/restart`, works through s6).

## Radio firmware (`FlashCoprocessor`, `LoadLEDModule`)

Dropped: `GET radio/firmware` answers 501 (C). Firmware updates of the radio module are not in scope.

## Device firmware (`GET firmware`, the deploy path, the download)

* `GET /api/system/v1/firmware`: 200, `enabled:false` (occulited writes `firmware.enabled=false` at the
  first start), `deployed`, `devices`, `transfers` (C).
* HMIPServer.jar logs `Firmware update directory is set to /etc/config/firmware`; `/etc/config` is
  `/usr/local/etc/config` = `/data/etc/config`. occulited deploys to the same directory. `prepare.sh` creates
  `/data/etc/config/firmware`; it is writable by the uid (C).
* Deploy, offline: a hand-made bundle (`info` with `TypeCode=9999`, `Name=OCC-T6-FAKE`,
  `FirmwareVersion=1.2.3`, one `.eq3` file) through `POST firmware/upload` lands in
  `/data/etc/config/firmware/9999/` and is listed in `GET firmware` (C). occulited's `Chown(final, 0, 0)` fails
  silently as the uid, which is right here.
* `PUT firmware/settings {"enabled":true}` and `POST firmware/check` work; the check ends
  `no devices reported by any interface` (no paired device here).
* **Found and fixed:** outbound HTTPS failed in the container (`curl` exit 77, `error adding trust anchors
  from file: /etc/ssl/certs/ca-certificates.crt`): `/etc/ssl/certs` points to `/var/etc/ssl/certs` on the
  tmpfs, which the appliance's `ca-certificates.service` fills at boot. `prepare.sh` now runs
  `/usr/libexec/occu/lite-ca-certificates` (120 certificates). Afterwards, as uid 1000 in the container:
  `https://ccu3-update.homematic.com/firmware/api/firmware/search/DEVICE?product=HmIP-eTRV-2&version=3.89.16`
  answers 200, certificate verified.
* The download of a real bundle by occulited needs a paired device of a type with an update (Task 7).
  `GET firmware/archive` (older HmIP firmware from GitHub) answers `not-archivable` without such a device.
* HMSL: the API gates only `system-update/install` (dropped) with the consent (`hmsl-required`); the device
  firmware routes have no HMSL check. `GET hmsl` serves the text; the shell's licence gate uses `GET auth/state`.
  The consent was not accepted in a test (it is the user's to give).
* Trust pins (`internal/trust`): only the purposes OIDC and ACME take pins; the firmware fetch uses the
  system CA bundle.

## Generic file operations

Resolved in FEAT-002 (patch 0002 test): `MkdirAll`, `WriteFile`, `Touch`, `Chmod`, `Rename`, `Symlink`,
`Remove`, `RemoveAll` work as the uid below its own directories. The smoke cases above exercise them
through the real routes (firmware deploy, backup, restore, import).

## Services and the radio plan through s6

* **Found and fixed** with patch 0011: `s6-svstat` of the image's s6 prints `up (pid N pgid N) S seconds`;
  patch 0003's parser expected `up (pid N) S seconds`, so `GET services` listed every service as not running
  and `POST radio/restart` answered `{"stopped":[],"started":[]}` without restarting anything. After the fix
  `radio/restart` restarts hmipserver (new java pid) (R).
* Radio plan with `OPENCCU_RADIO=eth:<fake radio>`: `tests/fake-radio.py --module` now also plays an
  RPI-RF-MOD behind the UART (answers the probe of `detect_radio_module`: identify, bootloader/app,
  MCU type 4, version 4.4.18, made-up addresses and SGTIN). `detect_radio_module` then prints
  `RPI-RF-MOD DA8994A1B2 3014F711A0000EDA8994A1B2 0xFFA1B2 0x12AB34 4.4.18`, the plan takes the PTY link as
  the HmIP module, s6 starts HMIPServer.jar, `GET radio` names `/run/openccu/raw-uart` (R).
* HMIPServer.jar on the PTY in the real service: it holds `/dev/pts/0` open, creates
  `/run/lock/LCK..raw-uart`, logs `TRX adapter state 1: HMIP_TRX_App`, and its first frame at the fake radio is
  `dst=fe cmd=04` (COMMON get SGTIN; the Task 5 experiment saw `fd 00 03 fe 5e 04 d0 06`, the same command).
  It then tries to set the radio address and waits; the rest of the module protocol is not emulated (Task 7).
* **Found and fixed (docker only):** on docker HMIPServer.jar could not open the port
  (`UnsatisfiedLinkError: /tmp/libNRJavaSerial_?_0/libNRJavaSerial.so: failed to map segment from shared
  object`, then `LOCAL_ADAPTER_NO_SUCH_PORT`). nrjavaserial unpacks its native library into
  `java.io.tmpdir` (`/tmp`), and docker mounts `--tmpfs /tmp` noexec by default (podman does not).
  `hmipserver.sh` now starts java with `-Djava.io.tmpdir=/run/openccu/java-tmp` (`/run` has to be `exec`
  for s6 anyway). Docker case I after the fix: 11 ok, 0 FAIL. A real module on docker would have failed the
  same way.
* Start order: bmcond's process starts before java (R). With `OPENCCU_RADIO=none` bmcond stays down and
  hmipserver still starts (S, case H).

## JVM heap

`--memory 1g`: `-Xmx614m` (60 % of 1024 MiB, `hmip_heap_mb`); with `OPENCCU_HMIP_HEAP_MB=512`: `-Xmx512m` (R).

## /boot/VERSION

HMIPServer.jar and HMServer.jar print one `java.io.FileNotFoundException: /boot/VERSION` trace at start
(`Init Hardware Info`), counted 1 per start (R). Harmless; not provided (no writable `/boot`, and nothing
points the JVM elsewhere). Left as it is.

## Pairing from the container network

* Two networks (podman 172.30.61.0/24 + 172.30.62.0/24, docker 172.30.63.0/24 + 172.30.64.0/24). A client
  container on both networks sends `POST /api/auth/v1/pairing/request` to the container on network a:
  accepted (202 with `poll`). With `OPENCCU_LOCAL_NETWORKS=10.99.0.0/16`: 403 and the log line
  `pairing: a request from outside the local networks refused address=<client ip>` (C).
* How the address is derived: lighttpd's `mod_proxy` (`proxy.forwarded "for"`) appends the peer address to
  `X-Forwarded-For` after `/etc/lighttpd/occulite-session-header.lua` removed any client-sent copy;
  `clientaddr.Of` takes the last element only on a connection from the loopback. So the address pairing
  sees is the TCP peer of lighttpd: the client container on a container network, the reverse proxy behind a
  proxy.

## Reverse proxy, Secure cookie, WebAuthn, trusted proxies

* A proxy container (the image's lighttpd, `setenv.add-request-header X-Forwarded-Proto: https`,
  `proxy.forwarded "for"`) in front of port 8080: login works through it (C).
* The session cookie is **not** marked Secure: lighttpd in the container strips the proxy's
  `X-Forwarded-Proto` and sets its own (`http`), and occulited's `secure(r)` reads only that header
  (`AuthAPI.Secure` is never set by a flag or config).
* A forged `X-Forwarded-For: 203.0.113.9` through the proxy is ignored: occulited logs `remote=<proxy ip>` (C).
* WebAuthn without a browser: `GET auth/v1/webauthn` through the proxy with `Host: occ-t6.example.test`
  answers `{"here":true,"name":"<container hostname>","offer":"autofill","passkeys":false,...}`. The ceremony
  sets `RPOrigins` to `scheme://Host` with the scheme from `X-Forwarded-Proto`; behind a TLS proxy that is
  `http://...` while the browser's origin is `https://...`, so a passkey ceremony behind a TLS proxy is
  expected to fail the origin check (not run, needs a browser and an authenticator). Registration also wants
  the system's full name as the host.
* `auth.trusted_proxies` (`occulited.json`, task 274, `clientaddr.Behind`) exists and is reachable in
  container mode (the config file is on `/data`); it applies to the login throttle only, not to pairing and
  not to the scheme.
* **Open decision (not changed):** to give Secure cookies and working passkeys behind a TLS proxy, the
  container would have to trust the proxy's `X-Forwarded-Proto` (lighttpd lua and `proxy.forwarded` in the
  image, ideally only from configured proxy addresses). That changes what the container trusts, so it is left
  for the user to decide.

## Tokens for Homematic Manager (Task 5b)

| Option | Command / route | Result |
| --- | --- | --- |
| CLI token at start, as the uid | `occulited token <name> --scope system:read --ip 127.0.0.1` | Works while the daemon runs; the secret is printed once, the running daemon accepts it (200 on `GET system/v1/radio` from inside the container), `--ip` limits it; `occulited token list` shows it without the secret. A start script can mint one for a bundled service and keep it in `/run` |
| API token | `POST /api/auth/v1/tokens {"name","scopes"}` (admin session) | Works, answers `"token":"olt_..."` once |
| Pairing | `POST /api/auth/v1/pairing/request` + approval in the UI | Works from the container network (above); needs a user's approval |
| Add-on token minting | `/run/occulite/addon-tokens/<id>.api`, `AddonTokens.ensureAPI` -> `auth.Store.MintAddonToken` | Driven by the installed add-ons (rc.d entries and their policy); the add-on manager is dropped in container mode, so nothing calls it. The pieces themselves (`writeOwned`: `WriteFile` + `Chown` to the add-on's uid) would work only for the container's own uid. Not usable without the add-on manager |
| `occulited admin` | `occulited admin --state-dir` | Administrator account tool, not a token source |

No secret was written to a log.

## Classic RPC from a second container

On a container network, ports not published: XML-RPC `system.listMethods` on `<container ip>:9292/groups`
answers (VirtualDevices); port 2010 answers HTTP 503 from lighttpd (no HMIPServer legacy backend without a
module, Task 7) (C). `OPENCCU_CLASSIC_RPC=off`: only 8080 listens (S).

## Still untested (needs hardware, Task 7)

The HMIPServer adapter handshake beyond the first frames, XML-RPC on 2010 with a module, a stalled
HMIPServer and the drop, the device firmware download for a paired device, a real OpenCCU backup.
