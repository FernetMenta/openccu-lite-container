# ADR 0003: bmcond as a pinned, trimmed build stage (no rewrite)

Status (2026-12-30): **the Go port `rfbridge` is the only radio bridge. bmcond was removed from the image after the hardware comparison
(amendment of 2026-12-30 at the end).** The history below is kept: the technical recommendation of Task 5 was KEEP WITH
TRIMMING; the user decided on 2026-12-27 against bmcond as an upstream (no pull requests ever, a handful of commits, the last change months ago,
one author with unknown response to issues or PRs) and for an own bridge; on 2026-12-28 the clean-room rewrite became a GPL port. See the
amendment at the end for the current state. Where a statement of the sections "Decision", "Patches" and "Task 6 needs" names the service
`bmcond`, the service is now called `radio-bridge`.
Language and licence of the rewrite: see "Rewrite" at the end.

## Context
The container has no kernel module for the radio module (`hb_rf_usb_2`, `hb_rf_eth`) and no
`/dev/raw-uart`. [bmcond](https://github.com/tostmann/bmcond) (C, GPL-2.0-or-later, 6 commits, one
author) bridges an HB-RF-USB-2 (CP2102N, through libusb) or an HB-RF-ETH (UDP) to a pseudo terminal. The
question of Task 5 was whether to use it, and whether it needs a rewrite. The full upstream program also
holds an HTTP API on `0.0.0.0:9126` without authentication (reload, firmware flashing, config writes), a
JSON layer, a flasher and `avahi-browse` through `popen`. That is not wanted in a container.

## Decision
* Build bmcond in a build stage (Dockerfile stage `bmcond`) from the commit pinned in
  `versions.env` (`0734b98130b885f7a2f3acaaa9bac7a95e41fb8e`, version 2026.9.1) and apply five patches
  from `patches/bmcond/`. Debian trixie is pinned by index digest, the packages come from
  `snapshot.debian.org` at a fixed date, arm64 is cross compiled (no QEMU).
* The lean build (`-DBMCOND_LEAN`) keeps the USB and ETH transports and the PTY shim. The HTTP API, JSON,
  flashing, `-C`, `-B`, the capture file and mDNS are compiled out. Exactly one of `-U VID:PID` and
  `-E HOST[:PORT]` is required.
* The image runs it as the s6 service `radio-bridge` (called `bmcond` until 2026-12-29; `OPENCCU_RADIO`, default `none`, then the service stays
  down). The PTY link is `/run/openccu/raw-uart`. The service never passes `-C` or `-B`, unsets every
  `BMCOND_*` variable and sets `BMCOND_USB_DETACH=0`.
* Do not rewrite. Keep that option open (below).

## Evidence
All numbers come from the Task 5 logs; the key numbers and log excerpts are kept in [evidence/task5-bmcond.md](https://github.com/FernetMenta/openccu-lite-container/blob/specs/specs/openccu-lite-container/evidence/task5-bmcond.md) (amd64 on Podman 5.7.0 and Docker 29.8.1, uid 1000
and 4711, hardened containers, no `--device`, no bind of `/dev` or `/sys`).
* **Size of the needed code:** 1 229 of 6 647 code lines (without comments and blank lines, patched tree,
  evidence file). Binary: 34 944 B (amd64), 67 624 B (arm64), PIE, NEEDED only `libusb-1.0.so.0`
  and `libc.so.6` (and the loader). No compiler warning with `-Wall -Wextra`. The amd64 binary is
  reproducible (same sha256 after a rebuild from scratch). arm64 was built twice from the same inputs with
  the same sha256.
* **Idle CPU:** with no process holding the PTY open, upstream's binary used 300 ticks in 3 s (one core,
  evidence file). The patched binary used 0 or 1 tick in 3 s in every run
  (limit in the test: 30). That is the normal state while `hmipserver` is not running.
* **Bytes through the PTY:** 256 values (00 to ff) and 3 000 random bytes, both directions, identical
  (`cmp`), before and after a reconnect and after 200 garbage datagrams. The eQ-3 tool
  `/usr/bin/detect_radio_module --debug /run/openccu/raw-uart` opens the PTY without an error and its
  first frame (`fd ...`) arrives at the fake radio.
* **Reconnect:** after the fake HB-RF-ETH is killed, bmcond logs `reconnect attempt`, and `reconnect OK`
  when it returns on the same port. The process is the same one (same start time).
* **Stop:** SIGTERM, 0.2 to 0.7 s, exit code 0. The full image stops in 3.6 to 3.7 s (s6 grace time).
* **No listener:** the running bridge holds no listening socket, port 9126 refuses connections, the
  binary does not contain `api/firmware`.
* **libusb without hardware:** `-U ffff:0001` in the hardened container (uid 4711, no
  capabilities; the test containers ran with a read-only root then) initialises libusb, prints `not found / no permission` and keeps retrying.
* `make smoke` runs 118 checks in `tests/smoke-radio.sh` (both engines, both uids) next to those of
  `tests/smoke.sh`, with no FAIL line.

### Does the Java serial layer accept the PTY? Yes, with one setting
Experiment (30 min box, uid 1000, full image, fake HB-RF-ETH, see the evidence file): HMIPServer
(`de.eq3.ccu.server.ip.HMIPServer`, command line of `hmipserver.sh`) with `Adapter.1.Port=/run/openccu/raw-uart`
in a copy of `crRFD.conf`.
* Without more: `NoSuchPortException`, error `LOCAL_ADAPTER_NO_SUCH_PORT`. NRJavaSerial only knows ports
  it enumerates by device name.
* With `-Dgnu.io.rxtx.SerialPorts=/run/openccu/raw-uart` on the JVM command line: the port opens, the lock
  file `/run/lock/LCK..raw-uart` is created, and an HMIP_TRX frame (`fd 00 03 fe 5e 04 d0 06`) arrives at the
  fake radio. The fake radio does not answer the adapter handshake, so the server then waits (VertxManager
  "pre-conditions ... not met"). The handshake with a real module was not tested.

## Patches (`patches/bmcond/`)
| Patch | Why | Upstream candidate |
| --- | --- | --- |
| 0001 lean target, `SOURCE_DATE_EPOCH` in `version.h` | small binary, reproducible build | yes |
| 0002 lean mode | removes the unauthenticated API, flasher, `popen`, capture file | build option only |
| 0003 no busy loop without a PTY client | 300 ticks per 3 s while idle | yes |
| 0004 exit 1 when `symlink()` fails | otherwise bmcond runs with an unreachable PTY | yes |
| 0005 `BMCOND_USB_DETACH=0` | upstream detaches a kernel driver unconditionally and would take the module away from a production CCU on the same host | yes |

## Things found
* The USB transport pulses the reset line (GPIO.0 of the CP2102N) on every open, also on a reconnect. The ETH
  transport sends the reset once, at the first open.
* The HB-RF-ETH protocol has no authentication and no encryption (same as the kernel module). Only the
  configured box can talk to bmcond (the UDP socket is `connect()`ed).
* Parsers of USB and UDP data are bounds checked. There are no tests and no CI upstream. `stop_flag` is not
  atomic and `eth_close()` closes an fd that the helper thread may still use (only at close).
* `OPENCCU_RADIO=usb:` accepts only the four HB-RF-USB-2 ids (`10c4:8c07`, `10c4:8d81`, `10c4:8d91`, `10c4:8e4a`).
  `eth:` accepts an IPv4 address or a name (bmcond uses `AF_INET`).

## Consequences
* Effort: patches and build stage 1 day, service 1 day, emulator tests 1.5 days, Task 7 hardware check 0.5 day
  (maintenance window). A rewrite limited to CP2102N, HB-RF-ETH and the PTY (Go, usbfs ioctls, no cgo) is
  estimated at 5 to 7 days plus its own tests, and it makes the project the only owner of that code.
* Risks: upstream is a one-person project and may change or disappear (the pin protects the build, the
  patches are ours to carry). Four of the five patches are small enough to propose upstream. Thread safety
  items above. Nothing is tested on real hardware yet.
* **What would change the decision to a rewrite:** Task 7 finds a fault whose fix needs more than about 150
  changed lines in the needed code; libusb cannot be initialised or claim the interface in the hardened
  container on the real host; the author abandons the project and a needed patch is refused for a year; a
  licence problem. What would make us keep the full upstream build: nothing, the API alone is a remote
  control surface we do not want.

## Task 6 (occulited and hmipserver) needs
* `occulited radio prep hmipserver` accepts only `/dev/raw-uart[N]` and, in the container, finds no module
  (`HMIP_DEVNODE=` empty, exit 1). Either patch occulited to accept a configured path, or have
  `hmipserver.sh` skip `radio prep` in direct mode: render `/var/etc/crRFD.conf` from the template with
  `Adapter.1.Port=/run/openccu/raw-uart`, write the environment, then `exec java`.
* Add `-Dgnu.io.rxtx.SerialPorts=/run/openccu/raw-uart` to the JVM options (see above).
* `/var/lock` must stay writable (`/run/lock`, made by `prepare.sh`) for the serial library's lock file.
* Order the services: `hmipserver` after `radio-bridge` once `OPENCCU_RADIO` is not `none`. Today there is no
  dependency on purpose.
* `/dev` is not writable for the uid, so the link stays at `/run/openccu/raw-uart`.

## Task 7 (HB-RF-USB-2 on hardware) checklist
Maintenance window, `ccu.service` stopped, a fresh backup (`.sbk`) first.
* `libusb_init` and the sysfs enumeration inside the container.
* `libusb_open_device_with_vid_pid(10c4:8c07)` needs `/dev/bus/usb/BBB/DDD` at the same path in the container
  (pass `--device /dev/bus/usb/BBB/DDD` unchanged; a udev symlink is not enough). DDD changes at every re-plug,
  so the container must be restarted. The uid needs read and write access (udev rule with `GROUP` or
  `TAG+="uaccess"`, `--group-add keep-groups` or `--userns=keep-id`).
* `libusb_kernel_driver_active`: with `BMCOND_USB_DETACH=0` the open must fail cleanly while `hb_rf_usb_2` or
  `cp210x` holds the interface. With `1` (test host only) `libusb_detach_kernel_driver` must work without
  `CAP_SYS_ADMIN`.
* `libusb_claim_interface`; the CP210x control sequence (IFC_ENABLE, SET_MHS, SET_LINE_CTL, SET_FLOW,
  SET_BAUDRATE 115200, PURGE) and the reset (`0xFF`, value `0x37E1`, 50 ms pulse, 200 ms settle).
* The reset on every reopen: hot-unplug and re-plug re-pulses the module while hmipserver runs. Check that the
  JVM recovers.
* `rx_thread` on `LIBUSB_ERROR_NO_DEVICE`; 115200 8N1 and flow control; the first real HmIP frames and the
  adapter handshake with the key server.
* The ModemManager ignore rule (`ID_MM_DEVICE_IGNORE`) on the host; power budget.

## Not tested
USB (no way to emulate a USB device without root and kernel modules), real radio hardware, execution of the
arm64 binary (it is built and its ELF type checked), the adapter handshake of HMIPServer.

## Rewrite (decided 2026-12-27)

Scope, from the measurements above: HB-RF-USB-2 (CP2102N over usbfs: claim, the CP210x control
sequence, GPIO.0 reset pulse, bulk in/out), HB-RF-ETH (UDP 3008, its session protocol and
reconnect), and the PTY shim (byte-transparent, no busy loop, link at `/run/openccu/raw-uart`).
No HTTP API, no flashing, no mDNS, no config generation. Unit tests for the protocol code and the
emulator tests of Task 5 (`tests/fake-radio.py`, `tests/smoke-radio.sh`) carry over as the
acceptance suite. The existing service interface (`OPENCCU_RADIO`, the PTY link path) stays.

Language and licence (decided by the user, 2026-12-27):

* **Go**, no cgo: usbfs ioctls instead of libusb, `/dev/ptmx` for the PTY, one static binary,
  plain cross-compilation for arm64. Same language as `occulited`.
* **Apache-2.0, clean rewrite.** No code is copied, translated or closely paraphrased from bmcond
  (GPL-2.0-or-later) or from the piVCCU kernel modules (GPL-2.0). The implementation is written
  from a protocol specification (`.kiro/specs/openccu-lite-container/designs/radio-protocol.md`) that records each fact (USB ids,
  CP210x vendor requests and values, reset timing, HB-RF-ETH packet format and session
  handling) with its source. Facts from Task 5's own measurements and this ADR may be used.

## Amendment (2026-12-28): GPL port instead of a clean rewrite
Decided by the user: the code is published anyway, so the bridge follows what the licence demands
and is written for quality from the available sources. The Go bridge is a port based on bmcond
(GPL-2.0-or-later) and may use RFNETHM and, where needed, the piVCCU modules (GPL-2.0-or-later
headers, see the refinement below). It is licensed accordingly, lives in its own directory with its
licence file and bmcond's copyright notice, and is listed in NOTICE; the rest of the repository stays
Apache-2.0 (separate program, aggregation). The clean-room rules of the section "Rewrite" no longer
apply. `.kiro/specs/openccu-lite-container/designs/radio-protocol.md` (written before this decision without reading GPL sources) stays as a
reference and is checked against the sources. Go, no cgo, usbfs, `/dev/ptmx`, the scope and the
service interface stay as decided on 2026-12-27.

Refinement (user, 2026-12-28): bmcond is not assumed correct in any aspect. piVCCU (the kernel modules in
production use) is the preferred source and every fact is cross-checked against both. The used piVCCU
files carry GPL-2.0-or-later headers, so the bridge is GPL-2.0-or-later (Step 1b).
## Amendment (2026-12-29): the Go port is implemented, bmcond is a development comparison
Current state, which replaces the statements above where they differ:
* **The bridge.** The Go port exists as `rfbridge/` (GPL-2.0-or-later, standard library only, no cgo, usbfs instead of libusb, with its own `LICENSE` and
  `COPYRIGHT`). piVCCU was the preferred source, bmcond the second. It is the default bridge of the image. The "Rewrite" section's Apache-2.0
  clean-room rule no longer applies (see the amendment of 2026-12-28).
* **bmcond.** It stays in the image (build stage, patches, pin, NOTICE text) only so that both bridges can be measured on the same hardware
  with `rfmeasure` (Task 7). After that comparison its stage, patches, pin and NOTICE text are removed. It is not a feature for users.
* **Selector.** `OPENCCU_RADIO_BRIDGE=rfbridge|bmcond` is a development switch, default `rfbridge`. It is not a user setting and is not in the
  user documentation; it is described in `designs/radio-protocol.md`, section 8.
* **Service name.** The s6 service is named `radio-bridge` (it starts rfbridge or, for the comparison, bmcond), with logs in `/log/radio-bridge`.
  occulited's list of service names is our own patch 0003, so the name is ours to choose. The binary and the build stage keep the name `bmcond`.
* **Behaviour that bmcond lacked.** Log levels with a change at run time, a `stats` line, module LEDs (`OPENCCU_RADIO_LEDS`, a static setting: occulited's
  LED control stands down in the container), and the HB-RF-ETH handshake as the piVCCU module does it (endpoint id, data only after command 5).
* **Priority.** The bridge raises its I/O threads without a capability: `SCHED_FIFO` if `RLIMIT_RTPRIO` allows it, else a lower nice value, else nothing, with
  one log line. The other services get nice 3 (HMIPServer), 5 (occulited, lighttpd) and 10 (Homematic Manager). The engine must grant the limits, see
  [priority.md](../priority.md).
* **Tests.** Both bridges pass the corrected emulator `tests/fake-radio.py`. Neither has run on real hardware.

## Amendment (2026-12-29): no read-only root file system

The hardened test container of the libusb check ran with a read-only root. The container no longer uses one (see the amendment in [ADR 0002](0002-supervisor.md)); the other hardening of that check is unchanged.
## Amendment (2026-12-30): bmcond is removed
The two bridges were compared on a Raspberry Pi 5 (16 KiB pages) with an RPI-RF-MOD on a CP2102N, uid 1000, no capabilities (evidence:
`.kiro/specs/openccu-lite-container/evidence/task7-2026-12-30.md`). rfbridge got `SCHED_FIFO 10` from `--ulimit rtprio`; bmcond ran without priority.
* **Reset pulse.** rfbridge's latch form A (vendor request type 0x40) worked on the board; bmcond's form failed (`GPIO assert failed`, `GPIO release
  failed`). This confirmed the choice of piVCCU's form over bmcond's (spec D-12).
* **Wake-ups and lost requests.** The first rfbridge run lost 15 of 1000 requests (T-1) and made 538 voluntary context switches per second against
  11 for bmcond. Cause: rfbridge asked the CP2102N for embedded events (`EMBED_EVENTS`); bmcond does not. After removing the request: T-1 lost 0 of 1000
  (p50 5.43 ms, p99 7.91 ms, bmcond p50 5.42 ms, p99 5.60 ms); T-5 c lost 0 of 500; 1.42 context switches per second, 0.00 CPU ticks per second.
* **HMIPServer.** Same result with both bridges: `Adapter with Access Point id ... initialized`.
* **Shared mode.** bmcond has no loop endpoint and cannot serve BidCos-RF next to HmIP; rfbridge does (Task 25).
rfbridge is therefore the only bridge. Removed: the Dockerfile stage `bmcond`, `patches/bmcond/`, `BMCOND_*` in `versions.env`, the bmcond text in
`NOTICE` (rfbridge keeps bmcond's copyright notice, it is a port), the development switch `OPENCCU_RADIO_BRIDGE` and its branches in the scripts and
tests. The image has no `bmcond` binary, `/usr/share/licenses/bmcond` or `/usr/share/doc/bmcond`. The text of the earlier sections stays as history.
The patches are in the git history before this change.
