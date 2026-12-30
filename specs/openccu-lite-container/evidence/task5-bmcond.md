# Evidence for ADR 0003 (Task 5, 2026-12-27)

Copied from the Task 5 logs in `/tmp/occ-bmcond-*`, which do not survive a reboot. Source log
named for each item. Runs on amd64, Podman 5.7.0 and Docker 29.8.1, uid 1000 and 4711, all
capabilities dropped, read-only root, no `--device`, no bind of `/dev` or `/sys`. Most of it is
reproduced by `make smoke ARCH=amd64` (`tests/smoke-radio.sh`); exceptions are marked "manual".

## Size of the code that is needed (manual, `occ-bmcond-loc.log`)

Code lines without comments and blank lines, patched tree:

| File | Lines |
| --- | ---: |
| transport_usb.c | 558 |
| transport_eth.c | 343 |
| concentrator.c (lean part) | 253 |
| io_write.h | 32 |
| transport.h | 26 |
| transport_usb.h | 12 |
| transport_eth.h | 5 |
| **Lean build total** | **1 229** |
| All code lines (full build) | 6 647 |

## Binary (`occ-bmcond-build-*.log`, `occ-bmcond-sha1.txt`)

* amd64: 34 944 B, arm64: 67 624 B, PIE, stripped. NEEDED only `libusb-1.0.so.0`, `libc.so.6` and
  the loader. The build fails on any compiler warning (`-Wall -Wextra`) and on forbidden strings
  (`api/firmware`, `avahi-browse`, `bmcd-config`, `BMCOND_CAPTURE_FILE`).
* Reproducible: amd64 sha256 `5a96aca5a41536b4d065ca4cea68b86b2b4e103d3e441a0cc88bd1c410cf4ae2`
  after a rebuild from scratch. arm64 built twice with the same sha256.
* Build image: `debian@sha256:faa19aad47c2bab02ff384beff2e98af8a452d6a089015a639b502e123d48979`.

## Idle CPU (`occ-bmcond-unpatched-idle.log` manual; patched side in smoke case C)

* Upstream binary, PTY link created, no client: **300 ticks in 3 s** (one core busy).
* Patched binary: **0 ticks in 3 s** in every smoke run (limit 30).

## Smoke results (`occ-bmcond-smoke-final-podman-docker.log`)

186 `ok` lines, 0 `FAIL`, both engines, both uids. Representative lines:

```
ok   B: 3256 bytes PTY -> radio identical
ok   B: 3256 bytes radio -> PTY identical
ok   C: idle CPU 0 ticks in 3 s (limit 30)
ok   D: reconnect to the returning radio
ok   D after reconnect: 3256 bytes PTY -> radio identical
ok   D after garbage: 3256 bytes radio -> PTY identical
ok   E: SIGTERM, stop took 0.7s, exit code 0
ok   F: the running bridge holds no listening socket
ok   stop took 3.7s, exit code 0
```

3 256 bytes = all 256 byte values plus 3 000 random bytes. "Garbage" = 200 random datagrams.

## Java serial layer and the PTY (manual, `occ-bmcond-java-exp-*.log`)

HMIPServer started from the image's command line, `Adapter.1.Port=/run/openccu/raw-uart`, fake
HB-RF-ETH behind the bridge.

* Without extra JVM options, port refused:

  ```
  Error 'LOCAL_ADAPTER_NO_SUCH_PORT' while trying to open port '/run/openccu/raw-uart'
  Caused by: gnu.io.NoSuchPortException
  ```

* With `-Dgnu.io.rxtx.SerialPorts=/run/openccu/raw-uart`: the port opens, the lock file
  `/run/lock/LCK..raw-uart` is created, and the fake radio receives this first frame
  (`occ-bmcond-java-exp-rx.bin`, 8 bytes):

  ```
  fd 00 03 fe 5e 04 d0 06
  ```

  The fake radio does not answer the adapter handshake, so the server then waits:
  `pre-conditions ... still not met ... (still unfulfilled: [connector.open])`. The handshake with
  a real module is not tested (Task 7).
