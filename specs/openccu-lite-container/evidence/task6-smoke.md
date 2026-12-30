# Task 6, FEAT-004: smoke numbers

amd64 image `localhost/openccu-lite-container:3.0.2-amd64`, occulited 4f0a0cd4 + `patches/occulited/0001..0011`.
Suites: `tests/smoke.sh`, `tests/smoke-radio.sh` (cases A to I), `tests/smoke-container.sh` (new),
all in `make smoke`. Per the user's decision of 2026-12-27, Task 6 runs `SMOKE_UIDS=1000 SMOKE_ENGINES=podman`.
Docker and uid 4711 were run during FEAT-004 before that decision (results below); the full matrix comes
back in Task 9 and CI.

## Numbers

| What | Value | Source |
| --- | --- | --- |
| Image size | 456 MB (455 931 953 bytes, podman) | `podman image inspect` |
| Processes after start (s6, lighttpd, occulited, HMServer.jar, ...) | 17 | smoke.sh |
| Listening beyond loopback, classic RPC on | 2001 2010 8080 9292 | smoke.sh |
| Listening beyond loopback, `OPENCCU_CLASSIC_RPC=off` | 8080 | smoke.sh |
| `podman stop` of the full image | 3.6 to 3.7 s, exit 0 (limit now 5 s) | smoke.sh, both uids |
| Stop of bmcond alone | 0.3 to 0.7 s | smoke-radio.sh E |
| HMIPServer heap with `--memory 1g` | `-Xmx614m` (60 %) | smoke-radio.sh I |
| HMIPServer heap with `OPENCCU_HMIP_HEAP_MB=512` | `-Xmx512m` | smoke-radio.sh I |
| HMIPServer heap without a limit | `-Xmx3840m` | manual run (`ps`) |
| `/boot/VERSION` trace per JVM start | 1 (`FileNotFoundException`, harmless) | smoke-radio.sh I |
| Backup `.sbk` of a fresh system | 10 240 bytes, 37 archive members | smoke-container.sh |
| Restart after `restore/apply` | the container exits, `--restart=always` brings it back (restart count +1) | smoke-container.sh |

## Log excerpts

Start in container mode (no helper, s6):
```
level=INFO msg="privileges: container mode: operations as uid 1000, no helper"
level=INFO msg="init: container mode - services through s6 (s6-svstat, s6-svc), no addons"
```
Restore at start (init-restore) and occulited's view of it:
```
openccu: restore: restoring /data from the staged backup
openccu: restore: done
level=INFO msg="boot history: why this boot began" reason=restore
```
HMIPServer.jar on the PTY of bmcond, fake RPI-RF-MOD behind it (`tests/fake-radio.py --module`):
```
SYSTEM: Firmware update directory is set to /etc/config/firmware
HMIPTRXInitialResponseListener [RXTXPortMonitor(/run/openccu/raw-uart)] TRX adapter state 1: HMIP_TRX_App
HMIPTRXInitialResponseListener [RXTXPortMonitor(/run/openccu/raw-uart)] Try to set radio address ...
```
Pairing refused with `OPENCCU_LOCAL_NETWORKS=10.99.0.0/16`:
```
level=WARN msg="pairing: a request from outside the local networks refused" address=172.30.61.4
```
The 60 s log window (smoke.sh) has no `iptables`, `firewall`, `dmesg`, `systemctl` or `no init control` line.

## Runs

| Run | Result |
| --- | --- |
| podman, smoke.sh uids 1000 and 4711, smoke-radio.sh A to H (before the host OOM, 19:11) | 167 ok, 0 FAIL |
| docker, smoke-radio.sh A to I, uids 1000 and 4711, after the java.io.tmpdir fix | 70 ok, 0 FAIL (stopped after case I by the speed decision) |
| podman, smoke-container.sh uid 1000 (development runs) | 61 ok, 0 FAIL |
| podman, `(ulimit -u 2000; SMOKE_UIDS=1000 SMOKE_ENGINES=podman make smoke ARCH=amd64)` (final, image f44d4e95ec40, after the reboot at 19:34) | **143 ok, 0 FAIL**; log kept in `task6-smoke-run.log` |

The host had a global OOM at 18:46. Cause: a self-calling function in a broken edit of
`tests/smoke-radio.sh` (`frames() { [[ $(frames) -gt $n0 ]]; }`, a fork bomb through `wait_for`; 2,149 bash
processes). The block was rewritten (`java_frame`, `has_java_frame`), the scripts were scanned for
self-calling functions (none), and smoke runs now use a process cap (`ulimit -u 2000`).
