# Task 6, FEAT-001: what configuration alone achieves

Measured on 2026-12-27 with the image built from the unpatched occulited source
(`occulited --version` prints `4f0a0cd4e773888adf77abb9df01ad04ee2f3b92`, tag v3.0.2), amd64, podman.

## Setup

A throwaway container `occ-t6-cfg`, uid 1000, `--read-only --cap-drop=ALL --security-opt no-new-privileges`,
tmpfs `/run /var /tmp`, volume on `/data`, entrypoint replaced by
`sh -c 'mkdir -p /run/systemd && echo oci > /run/systemd/container && exec /usr/libexec/openccu-container/entrypoint.sh'`.
The container, its volume and the cookie jar were removed afterwards. An administrator account was created
with `POST /api/auth/v1/setup`. State-changing calls need the header `X-Occulite-Request: 1` next to the session cookie.

## What `/run/systemd/container` = `oci` fixes (HostManaged)

| Route | Answer |
| --- | --- |
| `GET network` | 200, `"host_managed":true` |
| `POST network` | 501 `host-managed`: "the network is managed by the host: this system is a oci container" |
| `POST time/clock` | 501 `host-managed`: "the clock is managed by the host" |
| `GET storage/shares` | 200, `"container":"oci"`, kinds `cifs` and `nfs` = `container` (not offered) |
| `GET backup/targets` | 200, `"container":"oci"`, kinds `cifs nfs share` = `container`; `directory`, `sftp`, `addon` stay offered |
| `GET system-update` | 200, `"container":"oci"`, feed disabled |
| status LED | log: `status LED: hardware available=false reason=container` |

The container is detected before any helper is needed, so no patch is required for the detection itself.

## What configuration alone does not fix

Log lines at start (all repeat every 30 s for the firewall):

```
privileges: unprivileged, no helper at /run/occulite/helper.sock - privileged operations will fail
init: no systemd - development mode: services and addons are read-only (no init control, no install or removal)
addon parents: a user other than root can change this directory ... path=/usr/local uid=0 gid=0 mode=1777 reason=link   (also /usr/local/etc, /usr/local/etc/config)
firewall: loading the rules failed err="ipv4: the rules do not load: iptables-restore -w 5 --noflush -t exited 1: iptables-restore: line 44 failed: Permission denied (you must be root)."
storage: the kernel log could not be read err="dmesg: exit status 1"
```

| Route or feature | Result with `oci` only | Cause |
| --- | --- | --- |
| `POST backup/run` | 500 `systemctl start: System has not been booted with systemd as init system` | service control calls systemctl |
| `POST backup/prepare` then `GET backup/prepare/{id}` | 202, state `ready`, size 10240 (works: runs in process) | the in-process path does not need the helper |
| `POST certificate/self-signed` | 500 `lighttpd reload ... systemctl reload-or-restart lighttpd.service` | systemctl; the container does no TLS, the page is to be dropped |
| `PUT ssh` `{"enabled":true}` | 500 `sshd restart: no init control: occulited runs without systemd (development mode)` | `ErrNoInit`, no sshd in the container |
| `PUT radio/connections` | 202 but log `radio connections: the change failed err="stopping hmipserver: no init control"` | `ErrNoInit`: hmipserver cannot be restarted from the API |
| `POST radio/restart` | 200 `{"stopped":[],"started":[]}`, nothing restarted | no init control |
| `POST reboot` `{"confirm":true}` | 501 `no addon manager` | there is nothing to reboot into; needs a container-specific restart (exit, engine restarts) |
| `POST halt` `{"confirm":true}` | 200 `{"halting":true}`, then log `power: halt failed cmd=/sbin/poweroff ... System has not been booted with systemd` | answers success, then fails |
| `PUT firewall`, `POST firewall/apply` | 200 / 422 (no draft), every change logs `iptables-restore ... Permission denied (you must be root)`; `GET firewall` shows the default rules (80, 443, "redirects to HTTPS") | firewall goroutine and rule loader run, the container owns no netfilter |
| `PUT remote-access` `{"classic":{"plain":true}}` | 422 `auth is none or password` | not measured further; the plan replaces the setting with an environment variable |
| `GET remote-access` | ports 2001/2010/9292 listed with `"open":false`; prepare.sh blanks `/var/etc/lighttpd_webui_remoteapi.conf` | image glue, not occulited |
| `POST firmware/check` | 202; log `firmware: run failed devices=0 err="no devices reported by any interface"` | no devices paired in the test, switch `firmware.enabled` is false; deploy path not measured here |
| `GET firmware` | 200, `"enabled":false`, `deployed:[]` | `firmware.enabled` and `system_update.enabled` are written as false at start (log `config: outbound switches written explicitly`) |
| `GET radio/connections` | 200, plan `hmipserver run:true "no HmIP module"`, `hmip_fatal code no-module`; options empty | discovery looks at sysfs/USB, the PTY of bmcond is not a module |
| `GET system` | 403 `this route has no scope` (log `auth: a route without a scope in the table was refused pattern=/`) | unrelated to container mode: the route `GET system/v1/system` does not exist; the probe used a wrong path |
| lighttpd | HTTPS is still on (certificate generated, firewall rules mention HTTPS) | image glue (FEAT-004) |

## Conclusion

`/run/systemd/container` makes the network, clock, shares, backup target kinds and system update container-aware.
It does not remove: the missing helper, `ErrNoInit` (every service control, so radio restart and connection changes),
the firewall loader and its error every 30 s, the kernel-log read, the add-on parent warnings, `reboot`/`halt`, the
SSH and certificate pages, and the classic RPC setting. A small patch series is needed (plan, item 3).
