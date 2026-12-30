# Operations that need root or the privilege helper
Input for task 6 (helper patch). The first measurement (columns "Result in this container") is from the unpatched image. Task 6 resolved every row: the "Task 6 result" column and [ADR 0004](../../../../docs/adr/0004-container-mode.md) hold the outcome, [evidence/task6-unknowns.md](../evidence/task6-unknowns.md) the measurements. Measured on 2026-12-27 with the 3.0.2 amd64 image run as uid 1000 and 4711,
all capabilities dropped, no helper (`occulited` logs `privileges: unprivileged, no helper at
/run/occulite/helper.sock - privileged operations will fail` and `init: no systemd - development mode`).
Test container with an admin session, routes under `/api/system/v1/` called with `X-Occulite-Request: 1`.
Class: **needed** = a container user will want it; **skip** = not meaningful in a container, can be turned off or ignored;
**unknown** = not tested, reason given (none are left after task 6; the last column of each row says what happened).
Task 6 classes: **works** (as the uid), **dropped** (501 `not available in a container`), **fixed** (patch or image change), **hardware** (needs a module or device, Task 7).
## Where the list comes from
* The helper's client methods: `strings occulited | grep -o 'internal/priv\.Client\.[A-Za-z0-9]*'` (about 80, grouped below).
* The units in `/usr/lib/systemd/system` (`ExecStartPre=+...` lines run as root; `occulited-helper.service`
  does `mkdir`, `chown -R occulite`, `chmod 0711` on `/usr/local/etc/occulite`).
* Routes called in a running container, and the occulited log (WARN and ERROR lines).
## Observed at every start or periodically (log noise)
| Operation | Evidence | Class | Note |
| --- | --- | --- | --- |
| Firewall load (`FirewallLoad`, `FirewallInput`, ...) | `firewall: loading the rules failed ... iptables-restore ... (you must be root)`, at start and about every 30 s | skip, **dropped** (patch 0004) | The host firewall and published ports apply. No loader, no log lines (60 s log window in smoke). `GET firewall/counters` answers `iptables-save ... Permission denied`. |
| Kernel log | `storage: the kernel log could not be read: dmesg: exit status 1` | skip, **dropped** (0004) | |
| Add-on parent directories | `addon parents: a user other than root can change this directory` for `/usr/local`, `/usr/local/etc`, `/usr/local/etc/config` | skip, **dropped** (0004) | Add-ons are not supported in v1. `TightenAddonParent`, `OwnTree` are not reached. |
| State dir ownership/mode | `chown -R occulite`, `chmod 0711 /usr/local/etc/occulite` in `occulited-helper.service` | needed (done) | `prepare.sh` creates `/data/etc/occulite` as the container uid, mode 0711. |
## Routes tried without the helper
| Operation (helper method) | Route or step | Result in this container | Class | Task 6 result |
| --- | --- | --- | --- | --- |
| Backup create (`BackupHook`, `BackupTag`, `StoreCopy`, `BackupEstimate`) | `POST backup/run` | 500: `systemctl start: System has not been booted with systemd` (`occu-backup-create@.service` runs `occulited -backup create`, which says `must run as root`) | needed | **fixed**: works (children of the daemon, patch 0006; `createBackup.sh` fixed to archive `/data`) |
| Backup prepare (download) | `POST backup/prepare` | 202, wrote a `.sbk` in `/usr/local/tmp` as the container uid | needed, works | works |
| Backup targets (`NetMount`, `NetMountRemove`, `NetUnmount`, `ShareList`, `ShareOpen`) | `GET backup/targets` | 200 empty; mounting NFS/CIFS needs root | skip (use volumes) | directory and sftp kinds work; NFS/CIFS/share kinds are refused (host-managed). Route not dropped |
| Restore check | `POST restore/check` | 404 `no such backup target` (needs an uploaded backup); not exercised further | unknown: no valid backup could be produced (`backup/run` fails) | works (`openccu-lite` and synthetic `ccu` kinds) |
| Restore apply + "reboot" | `POST restore/apply` | Needs `confirm: true` and a staged backup. On the appliance it writes `/usr/local/.doBackupRestore` and `usr_local.tar.gz`, then reboots; `S05CheckBackupRestore.script` unpacks it at boot as root (`tar --no-same-owner`). Reboot itself fails here (next row). The unpack step as the container uid looks possible (all files are the uid's own) | needed: a start-time step in the container that does what the script does, and "reboot" mapped to a process restart. Not tested. | **fixed**: works. Staged files, `init-restore` at start, internal restart with `s6-svscanctl -t` (0006) |
| Reboot | `POST reboot {"confirm":true}` | 501 `no addon manager` | needed (map to container restart, task 6 design) | **dropped** (501) |
| Halt | `POST halt {"confirm":true}` | 200 `halting`, then `power: halt failed cmd=/sbin/poweroff ... not booted with systemd`; the API says `ok:true` although nothing happened | needed (map to stop of s6) | **dropped** (501) |
| Factory reset | `POST factory-reset` | 400 until the host name is typed; the action itself was not run | unknown: needs the file operations (`RemoveAll`, `RemoveCCURemnant`) and a restart; test in task 6 | **dropped** (501). A new volume is the reset |
| Self-signed certificate (`WriteCertificate`, `RemoveCertificate`, `ReadCertificate`) | `POST certificate/self-signed` | 500 `lighttpd reload: ... S50lighttpd: reload -> systemctl reload-or-restart lighttpd.service` | needed. The file would be writable (the uid owns `/data/etc/config`); the reload must become an s6 signal (`s6-svc -h /run/service/lighttpd`) | **dropped** (501) |
| Certificate upload, CSR, ACME | `POST certificate/manual`, `certificate/csr`, `certificate/issue` | 403 `this route has no scope; nobody reaches it` for manual and csr (no scope in this build without the helper). `issue` not run (needs the Internet) | needed (HTTPS with an own certificate); unknown for ACME | **dropped** (501) |
| HTTPS redirect, HSTS (`/var/etc/lighttpd_*.conf`) | `PUT https` | GET works; the five include files exist empty. Writing them and reloading was not run | needed; same reload as above | **dropped** (501); the container serves HTTP only |
| Network settings (`SetIPv6Conf`, hostname, DHCP, DNS) | `PUT network`, `PUT network/ipv6` | 403 `no scope` | skip (the container engine owns the network) | **dropped** (501 on writes; GET stays for the read-only page) |
| Clock (`PUT time/clock`) | | 403 `no scope` | skip | **dropped** (501) |
| Hardware (`GET hardware`, `hardware/button`) | | 403 `no scope` | skip | **dropped** (501) |
| Services list / control | `GET services` | `{"services":[],"systemd":false}` | needed for radio services, see next row | **fixed**: `S6Services` (0003, 0011) |
| Radio choice | `PUT radio/connections {"hmip":"none"}` | choice stored, then `radio connections: the change failed: stopping hmipserver: no init control`. The image's hmipserver service polls `radio prep` and starts java | needed: replace "no init control" by s6 control (`s6-svc`) so the change applies at once | **fixed**: applies at once through s6 (0003, 0011) |
| Radio restart | `POST radio/restart` | 200, `{"stopped":[],"started":[]}` (nothing to control) | needed (same s6 control) | **fixed**: restarts hmipserver (0011) |
| Radio prep/ready/stopped | `occulited radio run`, `radio prep hmipserver`, `radio ready hmipserver` | work as the container uid, write under `/run` and `/var` | works | works |
| Drop RPC connections (`DropRPCConnections`, uses `pidfd_getfd`) | `POST radio/subscribers/drop` | 422 `not-stuck` (no stuck subscriber to drop); the call itself was not reached | unknown: needs a stuck subscriber; same uid so `pidfd_getfd` may work | works as the same uid except where `kernel.yama.ptrace_scope` >= 1 (`pidfd_getfd` refused); a real stall needs HMIPServer (**hardware**) |
| Radio firmware (`FlashCoprocessor`, `LoadLEDModule`) | `radio/firmware/*` | not run | unknown until task 7 (radio module) | **dropped** (501) |
| Add-on install, policy, users (`AddAddonUser`, `RemoveAddonUser`, `ImportAddons`, `AddonPolicyFile`, `AddonProfile`, `AddonDeviceData`, `SetAddonEnabled`, `RemoveAddon*`, `ReadAddon*`) | `POST addons/install/local`, `PUT addons/{id}/policy` | 401 install token required; 501 `addon policies need the systemd product` | skip (no add-ons in v1; creating users needs root) | **dropped** (501) |
| SSH (`SetRootPasswordHash`, `SSHKeyOnly`, `WriteAuthorizedKeys`, `ReadAuthorizedKeys`, `EndSSHSession`) | `PUT ssh`, `PUT ssh/keys` | 500 `sshd restart: no init control`; 403 `no scope` | skip (no sshd) | **dropped** (501) |
| Journal, boot timeline | `GET journal`, `GET boot` | 501 `not-systemd` / `needs systemd` | skip (logs go to stdout) | **dropped** (501) |
| LED, bootloader, HDMI, USB format/eject, smartctl, voltage (`WriteLEDs`, `SetHDMI`, `StageBootloader`, `CleanBootloader`, `USBFormat`, `USBEject`, `Smartctl`, `VoltageLog`, `Throttled`, `SetUserfsMount`, `SetIOAccounting`) | `GET led`, `led/locate`, `hardware/bootloader` | `available:false`; `led/locate` 501 `no status LED`; bootloader `no-eeprom` | skip | **dropped** (501) |
| System update (`StageBootloader`, update scripts) | `POST system-update/install` | 422 `hmsl-required` (consent) before any root step | skip (images are replaced, not updated) | **dropped** (501) |
| Firmware catalog / checks | `GET firmware`, `GET system-update` | 200, disabled | `system-update`: skip. **`firmware`: unknown, not skip.** Probably the HmIP *device* firmware catalogue, which is required (see docs/container-mode-scope.md, "Firmware: two different things"). Re-test in task 6. | **resolved, stays**: `GET firmware` 200, deploy dir `/data/etc/config/firmware` (the one HMIPServer reads), offline deploy works, CA bundle installed at start so the eQ-3 firmware search answers 200. A real download and update need a paired device (**hardware**). `system-update`: dropped |
| Process and socket lookup (`ProcExe`, `SocketOwners`, `ListLogFiles`, `ListDir`, `Open`, `ReadFile`, `WriteFile`, `MkdirAll`, `Chmod`, `Chown`, `Rename`, `Remove`, `RemoveAll`, `Symlink`, `Touch`, `WriteTest`, `Run`, `RunAs`) | generic file and command operations the helper performs under an allowlist | not reached by the routes above | unknown per call. In a container the uid owns all of `/data`, so most direct file writes would work once the code path does not require the helper; `Chown` to another uid, `RunAs` and `Run` of root-only commands cannot | **works**: `MkdirAll`, `WriteFile`, `Touch`, `Chmod`, `Rename`, `Symlink`, `Remove`, `RemoveAll` as the uid. `Chown` to other uids, `RunAs`, mounts are only in dropped features |
## What the entrypoint does instead of root steps
| Appliance step (root) | Container |
| --- | --- |
| `S06InitSystem` / tmpfiles create `/var/*`, `/run/occulite/*` | `prepare.sh`, as the uid, on the tmpfs |
| `S50lighttpd` certificate, five `lighttpd_*.conf` files | no certificate (no TLS); `prepare.sh` writes the include files the container needs, as the uid |
| lighttpd binds 80/443 with `CAP_NET_BIND_SERVICE`, drops to `www-data` | lighttpd on 8080 (HTTP only) as the uid |
| `lighttpd` start via `lighttpd-angel` | `lighttpd -D` under s6 |
| `ExecStartPre=+occulited radio prep ...` | `hmipserver` service script, as the uid |
| `occulited-helper.service`, `occulited.service` `User=occulite` | one uid, no helper (`priv.Local`) |
| `S05CheckBackupRestore` (restore on boot) | oneshot `init-restore` (`restore.sh`), as the uid |
