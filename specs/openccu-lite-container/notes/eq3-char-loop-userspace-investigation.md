# Can eq3_char_loop move into rfbridge? Investigation

Date: 2026-12-30. Read-only. No repository file changed except this report. Fetched sources are in `/tmp/inv/`
(`piVCCU` at `f0d144136d25ae8bb9ab3af5175165602fb6b21c`, `OpenCCU-Base` at tag 3.89.16 = `26b0a7782522ea932b212dab1b687ce9a34c471d`,
`openccu-lite` v3.0.2 = `d557b777...`, `occulited` v3.0.2 = `4f0a0cd4...`). One throw-away experiment is in `/tmp/inv/exp/inotify_pty.py`.
Nothing ran on the Pi or on hardware. I did not remove the test container (not part of this step).

## 1. Summary

**Yes, the function of `eq3_char_loop` can be moved into userspace in rfbridge, without a host module, without capabilities and
without CUSE. But the PTYs alone are not enough: `multimacd` cannot talk to a PTY, so Option A needs a small patch to `multimacd`.**

* `eq3_char_loop` is a dumb byte loopback: 1 control node, 4 channels, two 1 KiB ring buffers per channel, no framing, no protocol
  (piVCCU `kernel/eq3_char_loop.c`). Its observable behaviour is small and can be reproduced in Go.
* The frame multiplexing is not in the kernel module. It is in `multimacd` (HMSL 2.0), which is a protocol proxy of about
  9 000 lines of own C++ code, not a demultiplexer. For HmIP it forwards frames with counter rewriting and answers some requests
  itself. For BidCos it translates the DualCoPro `LowLevelMac` frames to and from the legacy HM-MOD-RPI-PCB protocol that `rfd`
  speaks, including AES challenge handling, ACKs, wake-up handling, CSMA/CA and duty cycle.
* `multimacd` takes the loop master from configuration (`Loop Master Device`, `Loop Slave Device ...`), but it talks to it with
  `ioctl(EQ3LOOP_IOCSCREATESLAVE)` and `ioctl(EQ3LOOP_IOCGEVENTS)` (`UpstreamCharConnection.cpp:93,171`). A PTY, a socket or a
  FIFO answers `ENOTTY`. Without CUSE or a preload library the only way is to change `multimacd`.
* `rfd` and `HMIPServer` work with PTYs. `rfd` uses `open(O_RDWR)`, `tcgetattr/cfmakeraw/tcsetattr` (results not checked),
  `select`, `read`, `write` (`CCU2SerialPortWrapperLinux.cpp:140-160`); both paths are configurable (`ComPortFile`,
  `Adapter.1.Port`). HMIPServer already runs on the rfbridge PTY with a real module (task 7 evidence).

| | A: rfbridge replaces only eq3_char_loop, multimacd kept and patched | B: rfbridge replaces multimacd and eq3_char_loop |
| --- | --- | --- |
| New code | Go: loop-master endpoint, 2 PTY links with open/close detection, hang-up on master loss. C++: about 100 changed lines in `multimacd` | Go: DualCoPro codec and routing, HmIP proxy, init state machine, the whole BidCos MAC and the legacy BidCos protocol for `rfd` |
| HMSL patches | Yes, 2 small ones (loop transport, real-time failure). HMSL 3.2 allows them if the source is published under HMSL | None, but the new code reimplements HMSL code that we have read: derivative-work and licence question |
| Effort | **Medium**: 2 to 3 weeks including tests and one hardware window | **Large**: 2 to 3 months, hardware-only validation of timing and AES |
| Main risk | Module reset on reconnect leaves `multimacd` out of sync; a patched HMSL binary to carry | RF timing, AES, wake-up devices; GPL/HMSL mixing; we own a protocol stack that eQ-3 maintains |

**Recommendation: do not do B. Do A only if shared BidCos-RF/HmIP on one module is wanted. It is optional (Task 15, the user's only
BidCos device is being replaced), so it is a user decision.** Steps and open decisions are in section 7 and 8. Cheaper ways to get
BidCos without any of this are in section 7.

## 2. Q1: what eq3_char_loop does

Source: piVCCU `kernel/eq3_char_loop.c` (1074 lines, v1.3). The version in OpenCCU-Base `src/eq3_char_loop/eq3_char_loop.c` is v1.6
(`MODULE_VERSION`, changelog 1.6 of 2026-10-03). The differences are listed at the end of this section.
Licence: file header lines 1-19, "GNU General Public License ... version 2 ... or (at your option) any later version", author eQ-3
(Lars Reemts); `MODULE_LICENSE("GPL")` line 1073. The OpenCCU-Base copy has the same header and `licenses/licenses.md:17` lists it
as GPL-2.0+. So a Go reimplementation of the behaviour may be GPL-2.0-or-later, like rfbridge (GPL-2.0-or-later, per its sources).

**Devices.** `eq3loop_init` (1004-1042): `alloc_chrdev_region` for `EQ3LOOP_NUMBER_OF_CHANNELS + 1` = 5 minors (line 48 = 4 channels),
class `eq3loop`, creates the control node `/dev/eq3loop` (minor 0). Slave nodes are created on demand with `device_create` (line 849),
minor = 1..4, name given by the caller.

**How slaves are created.** The caller opens `/dev/eq3loop` (open on minor 0 does nothing, `eq3loop_open_ctrl` 894-897) and calls
`ioctl(fd, EQ3LOOP_IOCSCREATESLAVE = _IOW('L',1,uint32_t), "name")` (438-444, 824-892). The name is copied (max 63 bytes to the
buffer, 31 into the channel, line 847). The first free channel is taken (834-842); `-EINVAL` when all 4 are used. After success
**the same fd becomes the master of that channel** (`conn->read = eq3loop_read_master` ... 882-889). So there is one master fd per
slave, not one master for all.

**Open/close notification.** The slave side is the char node `/dev/<name>`:
* `eq3loop_open_slave` (899-954): `-ENODEV` when no master (909), **`-EBUSY` when already open (915)**, sets `EVENT_BIT_SLAVE_OPENED`
  (bit 0) and state bit 15 (930-931), and **resets the master-to-slave buffer** (933-934). It does not reset the slave-to-master
  buffer.
* `eq3loop_close_slave` (648-677): decrements the count, sets `EVENT_BIT_SLAVE_CLOSED` (bit 1), clears the state bit (664-665).
* The master learns this by `poll`: `POLLPRI` while an OPENED or CLOSED event is pending (759-762), and by
  `ioctl(EQ3LOOP_IOCGEVENTS = _IOR('L',2,uint32_t))` (475-494) that returns and clears the two event bits and reports the state
  bit (bit 15). multimacd treats close then open as a new session (`UpstreamCharConnection.cpp:167-197`).

**Buffering.** Per channel two circular buffers of `BUFSIZE` 1024 bytes (line 64): `master2slave` and `slave2master`. Usable
capacity 1023 (`CIRC_SPACE`). No framing, no message boundaries, a read returns what is there up to `count`.

**Read/write/poll.**

| Side | Call | Behaviour (piVCCU v1.3 unless noted) | Lines |
| --- | --- | --- | --- |
| slave | read | blocks until data or master gone; `O_NONBLOCK` gives `-EAGAIN`; `-ENODEV` when master gone | 113-190 |
| slave | write | blocks while the buffer is full; if the free space is less than `count`: `-EFAULT` (v1.6: `-EAGAIN`, and `count >= BUFSIZE` gives `-EMSGSIZE`) | 265-340 |
| slave | poll | `POLLIN` if data, `POLLOUT` if space, `POLLERR` if master gone (v1.6: `POLLERR\|POLLHUP`) | 771-806 |
| master | read | blocks only while a slave is open and there is nothing; **returns 0 when no slave is open** (199-209, 241-242) | 192-253 |
| master | write | same space rule as the slave write; **works without a slave** (data is only dropped at the next slave open, 933) | 342-410 |
| master | poll | `POLLIN`/`POLLOUT` only while a slave is open; `POLLPRI` on events | 727-769 |

**Ioctls.**
* Control fd (no channel yet): only `EQ3LOOP_IOCSCREATESLAVE`, everything else `-ENOTTY` (424-448).
* Master fd: only `EQ3LOOP_IOCGEVENTS` (450-499).
* Slave fd (501-626): emulated tty calls, all state-less stubs. `TCGETS/TCSETS/TCSETSW/TCSETSF` and the `TCGETS2/TCSETS2...` forms copy a
  per-channel `termios` in and out and never apply it. `TIOCINQ`/`TIOCOUTQ` give the byte counts. `TIOCEXCL`, `TCFLSH`, `TIOCMSET`
  do nothing. `TIOCMGET` returns `DSR|CD|CTS`. `TIOCSERGETLSR` returns `TEMT`. `TIOCGICOUNT` returns zeros. Anything else
  `-ENOTTY` with a log line.

**Error and reset behaviour.**
* There is **no module reset, no LED, no duty cycle** in this driver. Those are in `hb_rf_usb_2.c`, `rpi_rf_mod_led.c`, `generic_raw_uart.c`.
* v1.3 `eq3loop_close_master` (679-710): sets `created = 0`, wakes everybody, destroys the node if no slave is open. A slave that is
  still open stays open and may later attach to a new master without knowing it.
* v1.6 (OpenCCU-Base `eq3_char_loop.c:85,104,121-124,730,828-831`): a `generation` counter; when the master closes, all slave
  connections of that generation are hung up for good (`-ENODEV`, `POLLERR|POLLHUP`) and must be opened again. The test
  `src/eq3_char_loop/test/eq3loop_restart_test.c` documents the case: a stale slave could block for ever, even against SIGKILL.
  **rfd was changed for this**: `CCU2SerialPortWrapperLinux.cpp:99-104, 123-125, 169-174` treat `read()==0` and persistent errors
  as "not connected" and sleep 1 s.

## 3. Q2: how multimacd uses /dev/raw-uart and /dev/eq3loop

Source: OpenCCU-Base `src/multimacd/` (licence header in every file: "Licensed under the HMSL 2", `multimacd.cpp:1-7`).

**Paths come from configuration.** `multimacd.conf` keys (`multimacd.conf`, defaults in `multimacd.cpp:30-42`):
`Coprocessor Device Path` (also `-p`), `Loop Master Device = /dev/eq3loop`, `Loop Slave Device Bidcos = mmd_bidcos`,
`Loop Slave Device HmIP = mmd_hmip` (the openccu-lite template `RFD/etc/multimacd.conf` uses `mmd_hmip`, the built-in comment
default says `ttyS0` in the OpenCCU-Base `multimacd.conf`; the pinned openccu-lite overlay is the one occulited renders from).
`Subsystem::Start` (`Subsystem.cpp:90-100`) opens the loop master only if `Loop Master Device` is not empty; the
`Cmdline Pattern`/`Exe Pattern` keys are not read by any code in 3.89.16. Other options: `-f` config file, `-c` console log,
`-l` level, `-d` daemonize. Status file `StatusfileDir` (default `/var/status/`) gets `multimacd.status` with the pid when the init
sequence is done (`MultimacManager.cpp:72-79,105-123`).

**What it does with /dev/raw-uart.** It opens it twice:
* `MacController::OpenPort` `open(device, O_WRONLY)` (`MacController.cpp:111-120`): all writes to the module.
* `FastMacResponder::OpenPort` `open(device, O_RDWR)` (`FastMacResponder.cpp:86-95`): the only reader. It calls
  `ioctl('u',1)` `MXS_AUART_IOCSPRIORITY` (`:97-107`). The result is ignored (`:63-66`, `//return false`), so `ENOTTY` on a PTY is harmless.
  Against `generic_raw_uart.c:62-65,495-509` this priority is only the TX arbitration of the kernel driver (line 464, 767).
* No `termios`, no `poll/select` (blocking `read`), no reset ioctl (`IOCTL_IOCRESET_RADIO_MODULE`, `0x81`, never used).
  `grep -i reset` finds nothing in the multimacd transport code.
* Failure of the open is not fatal: `MultimacManager::Run` (`:64-65`) ignores the result of `Start`, so multimacd would run with no module.
  So rfbridge's raw PTY must exist before multimacd starts.
* Real-time: `FastMacResponder::ThreadFunction` calls `Sysutils::ThreadSetSchedulingPriority(0)` (SCHED_RR, `Sysutils.cpp:47-60`)
  and **if that fails it closes the fd and returns** (`FastMacResponder.cpp:115-119`): no receive path at all. The other threads
  (`MacController.cpp:567`, `SubsystemManager.cpp:118`, `SubsystemBidcos.cpp:631`, `SubsystemHmIp.cpp:292`) ignore the result.
  SCHED_RR without a capability needs `RLIMIT_RTPRIO` > 0 (the appliance unit has `LimitRTPRIO=99`, no capability). In the container
  that is `--ulimit rtprio=...`, which `docs/priority.md` says a rootless engine cannot always grant.

**What it does with the frames (the multiplexing).** Frame format (`SerialFrame/SerialFrame.cpp`, same as `tests/fake-radio.py`
`hm_frame`): `0xFD`, length (2 bytes), subsystem byte, counter byte, command byte, data, CRC16, with `0xFC` escaping. The routing key
is the subsystem byte (`SerialFrame.h`: Bootloader 0, TrxAdapter 1, HmIpStack 2, LowLevelMac 3, Router 0x0a, Backbone 0x0c,
Internal 0xf0, Common 0xfe).
* **Upstream (module to clients)** `SubsystemManager::ThreadFunction` (`SubsystemManager.cpp:112-170`) offers each frame to the
  subsystems. `SubsystemHmIp::CheckIfResponsibleForUpstreamFrame` (`SubsystemHmIp.cpp:21-37`) takes Bootloader, Common, HmIpStack,
  TrxAdapter, Internal, Router, Backbone. `SubsystemBidcos::CheckIfResponsibleForUpstreamFrame` (`SubsystemBidcos.cpp:37-49`) takes
  LowLevelMac and Internal. A response frame goes back to the subsystem that sent the request (open-frame map keyed by
  `subsystem<<8 | counter`, `MacController.cpp:165-178, 205-215`).
* **Downstream** each subsystem has its own sequence counter space; `MacController::GetNextDownstreamSequenceCounter`
  (`MacController.cpp:673`) gives one counter for the module, and `Subsystem::_mapFrameIdToSequenceCounter`
  (`Subsystem.cpp:165-169, 228`) restores the client's counter on the answer. **This counter rewriting is the multiplexing.**
* **multimacd owns the module state.** `MacController` runs the init state machine (`MacController.cpp:186-435`, `561-672`):
  Identify, start application if the bootloader answers, `GetVersion`, `GetSgtin`, `GetDefaultRfAddress`, `GetSerialNumber`,
  `GetTimestamp`, with `InitTimeout` 1000 ms and 2 retries. It **refuses a module that is not "DualCoPro_App"** (`:263-288`: logs
  "Please install DualCoPro Firmware" and exits). After that it polls the duty cycle every 10 s (`MacController.h:63`
  `DutyCyclePollInterval = 10000`, `TrxSubsystemResponseTimeout = 1000`, `OnTrxSubsystemTimer` `:678-710`).
* **For HmIP it answers itself**: Identify request, Start application/bootloader, GetSGTIN, TrxAdapter GetVersion, GetDutyCycle
  (`SubsystemHmIp.cpp:165-258`). Other HmIP frames are passed on with the counter changed (`:116-160`).
* **For BidCos it translates**: `rfd` speaks legacy frames (`HmLegacyFrameSystem`, `HmLegacyFrameBidcos`: SetAesKey, PeerAdd, TxTelegram,
  SetRfAddress, SetTime, CsmaCaControl, DutyCycleRequest, ... `SubsystemBidcos.cpp:124-300, 481-536`) and the module speaks
  `LowLevelMac`. `BidcosMacController` (1366 lines) does ACK generation, AES challenge/response with OpenSSL, wake-up flags,
  retransmission, CSMA/CA and the duty-cycle events (thresholds `SubsystemBidcos.cpp:24`).
* **No LED, no keep-alive, no module reset** in multimacd. The reset of the module is done outside it (kernel driver, or rfbridge's
  USB reset at every open, `docs/radio.md`).
* Sizes (lines, own code, without `tinythread`, `BinaryData`, tests): `Bidcos*` 2 696, `SubsystemBidcos` 711, `SubsystemHmIp` 337,
  `MacController` 890, `FastMacResponder` 240, `UpstreamCharConnection` 282, `Subsystem*` 546, `SerialFrame/` 6 276 (mostly one
  small class per frame type).

**Restart gap.** After a module reset (rfbridge pulses the reset line at every USB open and reconnect, ADR 0003 "Things found",
`docs/radio.md`) the module is in the bootloader again. multimacd only runs its init sequence once, at start; in state `Application` it does not re-identify (`OnInitSequenceTimeout`
only runs for `_coproState != Application`, `MacController.cpp:649-660`). With a kernel `raw-uart` the module is not reset behind its back. In rfbridge that is a design point (section 5).

## 4. Q3: what rfd and HMIPServer expect

**rfd** (`src/rfd/hm2/`). Reads `[Interface 0] Type = CCU2`, `ComPortFile`, `AccessFile`, `ResetFile`
(`CCU2BidcosRemoteInterface.cpp:376-400`); with `Improved Coprocessor Initialization = true` the access/reset files are not needed
(`CCU2SerialPortCommController.cpp:73-96`). occulited already rewrites the three lines (`internal/radio/rfdconf.go:176-184`: `ComPortFile =
/dev/mmd_bidcos`, `AccessFile = /dev/null`, `ResetFile = /dev/null`, adds `Improved Coprocessor Initialization = true`). The path is free text.
The port wrapper (`CCU2SerialPortWrapperLinux.cpp`):
* `open(O_RDWR)`, `tcgetattr`, `cfmakeraw`, 115200 8N1 no flow control, `tcsetattr(TCSANOW)`; return values of the termios calls are not checked (140-160).
* `select()` on the fd, `read(256)`, `write()` loop (43-139). `read()==0` and errors lead to "not connected" and `sleep(1)`.
* No other ioctl. **A PTY slave satisfies this.** rfbridge's PTY slave is already raw (spec P-03), and EIO on hang-up lands in the
  error path above.

**HMIPServer.** `Adapter.1.Port=` in `crRFD.conf` (template `etc/config_templates/crRFD.conf:3` `/dev/mmd_hmip`; occulited
`render.go:CrRFDConf` replaces it) plus `-Dgnu.io.rxtx.SerialPorts=<path>` (`render.go:181`) because NRJavaSerial only knows ports it is told
(`docs/adr/0003-bmcond.md` "Does the Java serial layer accept the PTY?"). This is already how the container runs it on the PTY with
the real module (`evidence/task7-2026-12-30.md`: RPI-RF-MOD, firmware 4.4.22, `listBidcosInterfaces` shows the access point). Through
`/dev/mmd_hmip` it speaks the same frames, with multimacd answering Identify/SGTIN/version/duty cycle as in section 3. On the
appliance the oracle test cases start HMIPServer with `-Dgnu.io.rxtx.SerialPorts=/dev/mmd_hmip`
(`openccu-lite/scripts/testcases/radio-oracle/*/daemons`), so no other flag is needed for the shared case.

**What a PTY cannot do, and the workaround** (all of this against eq3loop semantics in section 2):

| eq3loop behaviour | PTY | Workaround in rfbridge |
| --- | --- | --- |
| Master gets "slave opened/closed" events | none | `inotify` on `/dev/pts/N` (`IN_OPEN`, `IN_CLOSE_*`). **Tested here**, unprivileged: one `OPEN` per `open()`, none for `dup`, one `CLOSE` when the last duplicate closes, also for `O_WRONLY`; own holder open before the watch is not counted. Termios changes in packet mode (`TIOCPKT`) gave no event. Not yet tested inside a container (devpts there is a separate instance, the inode is the same for the watcher) |
| Exclusive open (`-EBUSY`) | cannot be enforced (`TIOCEXCL` would lock everybody out) | not needed: one rfd and one HMIPServer |
| Flush of old master data at slave open | stale bytes are delivered to the next opener | write to the PTY only while the open count is > 0, and `TCFLSH`/drain at the 0 to 1 transition. Same drop policy as P-07 |
| Hang-up when the master dies (v1.6) | holder (P-04) keeps the PTY quiet, no `EIO` | on loss of the loop master: close master and holder and create the PTY again at the same link, so clients get `EIO` and reopen (matches v1.6) |
| Slave-to-master buffer 1 KiB and `-EAGAIN` | about 20 KiB, `EAGAIN` on full | keep P-07 (drop and count). The fixed 1 KiB is a lower limit than the PTY, so nothing breaks |
| Emulated `TIOCMGET` etc. | real pty values, `TIOCMGET` works | none needed (rfd/NRJavaSerial run on PTYs already) |
| Persistent device node name | symlink in `/run/openccu/` | links `/run/openccu/mmd_bidcos`, `/run/openccu/mmd_hmip` (same as S-05) |

## 5. Q4: the two options

### Option A: rfbridge replaces eq3_char_loop, multimacd stays

Topology: radio, `rfbridge` (USB/ETH to PTY, unchanged byte path) -> `/run/openccu/raw-uart` -> `multimacd` -> loop master in
rfbridge -> two PTYs -> `rfd` and `HMIPServer`.

What must be implemented:
1. **multimacd patch 1, loop transport** (`UpstreamCharConnection.cpp`, about 80 lines). New form of `Loop Master Device`, for
   example `unix:/run/openccu/mmd.sock`: `connect()` an `AF_UNIX`/`SOCK_SEQPACKET` socket, send the slave name as the first
   message (replaces `IOCSCREATESLAVE`, line 93), and read two message kinds (data, and "events + state" replacing `IOCGEVENTS`,
   line 171 and the `POLLPRI` test, line 167). `write()` and `read()` of data stay as they are. The `/dev/eq3loop` path remains
   the default.
2. **multimacd patch 2, no fatal real-time failure** (`FastMacResponder.cpp:115-119`): continue after a refused
   `sched_setscheduler`. Without it the container needs `rtprio` in the ulimit and a failure kills the receive path.
3. **rfbridge** (Go, `internal/loop/` new, `internal/bridge` generalised from one PTY to a raw PTY plus a loop master):
   * Unix socket listener (`SOCK_SEQPACKET`, path in `/run/openccu/`, mode 0600, same uid) up to 4 channels, name check (`mmd_bidcos`, `mmd_hmip`).
   * Per channel a PTY with a link, built on `internal/pty` (`Open`, raw slave, holder). The event source is an `inotify` watcher
     on the slave node, giving open count and the OPENED/CLOSED events with the state bit 15 semantics (an OPENED event while the count
     goes 0 to 1, CLOSED when it goes to 0).
   * Data: master socket to PTY master (drop when the open count is 0 or the PTY is full), PTY master to the socket.
   * Hang-up on loss of the master connection (section 4 table).
   * Reset policy (see risk 1).
4. **Image and glue**: s6 services `multimacd` (after `radio-bridge`, `-c` console log, status file dir writable by the uid) and `rfd`
   (`ComPortFile`), `crRFD.conf` pointing at `/run/openccu/mmd_hmip`, `SerialPorts` flag, `ulimit` docs; occulited radio plan: patch 0009
   currently forces HmIP-only on the PTY link (`internal/radio/plan.go` lines 349-402 decide `Multimacd.Run`; `render.go:134-137`
   writes `Coprocessor Device Path`; the template has no `Loop *` change). A new occulited patch is needed to plan "shared module" in
   container mode with the three paths. The pinned `patches/eq3/README.md` is the place for the multimacd patches (currently empty);
   the build applies them with `patch -p1` and the rules there match HMSL 3.2.

HMSL: clause 3.2 permits modification if the changes are "published as source and free of charge" under the HMSL (`licenses/HMSL2.txt`
§3.2 a, b); `patches/eq3/README.md` already states this procedure. Clause 3.7 forbids adapting the software to operate hardware of
competitors of eQ-3, "especially with a commercial background". The HB-RF-USB-2 is a third-party board carrying an eQ-3 module, and
rfbridge already operates it; A does not change that exposure, but the user should know the clause is there (decision 6).

Licence of the new code: the loop master side is a behavioural re-implementation of GPL-2.0-or-later code, same licence as rfbridge.
No HMSL code is copied into rfbridge; the two programs only talk over a socket.

Effort: **medium**. Go part about 600 to 900 lines plus tests of the same size; multimacd patch about 100 lines; occulited patch,
services, docs and smoke tests. Two to three weeks of work, one hardware window.

Risks:
1. **Module reset on reconnect.** rfbridge pulses the reset line at every USB open (docs/radio.md) and after an ETH or USB loss. The module
   then reboots into the bootloader and multimacd does not re-init (section 3). Choices: (a) after the first start rfbridge reconnects
   without a reset when a client holds the raw PTY (needs a firmware-safe "resume"; not verified for USB), (b) rfbridge restarts multimacd,
   rfd and HMIPServer through `s6-svc` (same uid), (c) a third multimacd patch that re-runs init when the module sends a bootloader Identify.
   (b) is the only one that needs no further HMSL change.
2. We carry two HMSL patches for every `EQ3_BASE_VERSION` bump.
3. Real-time latency: BidCos answers must stay inside the radio protocol windows. The bridge adds one PTY hop and one socket hop. Not measurable
   without hardware (section 6). Evidence so far: max 12 ms tail with RT, 25 ms without under full CPU (task 7 decisions).
4. HMIPServer behind a second proxy: not tested, same frames as on the appliance.
5. `inotify` events on devpts inside a container: tested on the host only.

### Option B: rfbridge replaces multimacd and eq3_char_loop

What must be implemented, in Go:
* DualCoPro frame codec (escape, CRC16, `fake-radio.py` already has a Python version) and the routing by subsystem byte. Small.
* Counter remapping and the open-frame table. Small to medium.
* The init state machine, duty-cycle polling, HmIP request answering (about 1 200 lines of C++ to read: `MacController`, `SubsystemHmIp`). Medium.
* **The BidCos side:** the legacy BidCos protocol for `rfd` (HmLegacyFrame* about 30 frame types), the MAC controller (ACKs, AES challenge/response and
  key slots, peers, wake-up and burst handling, CSMA/CA, repetition, duty-cycle events): about 3 400 lines of C++ (`Bidcos*`,
  `SubsystemBidcos`, `HmLegacyFrame*`). Large. It needs `crypto/aes` and exact timing.
* PTY endpoints, hang-up (see section 4). Same as in A, but with no socket and no events, because the Go code is the multiplexer.

HMSL patches: none to HMSL files. But the behaviour and structure would be taken from HMSL sources that we have read. The HMSL does not
grant a licence to re-licence derived code under the GPL, and its clause 3.2 requires derived software to stay under the HMSL. A clean-room
approach (a spec written from traces by someone who has not read the source) is the only safe way, and then every frame layout has to be
reverse-engineered from traces. That is the larger cost, not the typing. Needs the user's decision and probably a lawyer, not me.

What PTYs cannot do: same table as A.

Effort: **large**. Two to three months, because the BidCos MAC cannot be tested without real RF devices. Risk: wrong ACK timing or wrong AES
handling breaks pairing and secure devices, and nobody but eQ-3 maintains the reference. Nothing in the project's tests can show correctness
against real devices (section 6).

Advantages over A: one process less, no HMSL patches to carry, control of reset and reconnect (the bridge knows when the module resets and can
redo init). These do not outweigh the cost.

## 6. Q5: tests

**Without hardware (CI, `make smoke`).**
* Go unit tests for the loop master and PTY endpoints in rfbridge, in the style of `internal/pty/pty_test.go` and `internal/bridge/bridge_test.go`
  with `clock.Fake`: a test client plays multimacd on the socket (create slave, open/close events, data both ways, 1 KiB limit, full buffer, 4 channel
  limit, hang-up and re-open), a test process plays rfd with `open/tcsetattr/select/read/write` on the link, and the `inotify` counter is tested for
  `O_WRONLY`, dup, fork and open-close-open storms.
* The **real `multimacd` binary** (built in the image) against rfbridge with an extended `tests/fake-radio.py --module`:
  the fake now answers the `detect_radio_module` probe and says `HMIP_TRX_App` (`fake-radio.py:105-125`). For multimacd it has to say
  `DualCoPro_App` (else multimacd exits, `MacController.cpp:277-288`) and answer `TrxAdapter GetVersion`, `LowLevelMac GetDefaultRfAddress`,
  `GetSerialNumber`, `GetTimestamp`, `TrxAdapter GetDutyCycle` (every 10 s), plus `Common GetSgtin`. That is about 60 lines of Python on the
  existing frame helpers. Then check: `multimacd.status` appears, `Vapp=` line, HMIPServer or a small test client on `mmd_hmip` gets the Identify
  and SGTIN answers, and a restart test (kill multimacd: PTYs hang up, clients reopen).
* The real **`rfd`** with `ComPortFile` on the PTY link against the same fake: `rfd` initialises (identify, time, RF address, serial) and
  `listBidcosInterfaces` on port 32001 reports the interface connected. A scripted fake BidCos device (a `LowLevelMac` RX telegram, no AES) can produce a
  `newDevices` call and a frame ACK; the wire layout of those frames has to be taken from multimacd's `LowLevelMacFrame*`, so it is a test fixture
  derived from HMSL code: a small licence note for the user (decision 6).
* Existing suites keep running (`tests/smoke-radio.sh`, 118 checks) since the HmIP-only mode stays the default.

**Needs hardware on the user's side.**
* The real DualCoPro firmware on the HB-RF-USB-2: init sequence, reset on reconnect (risk 1), firmware 4.4.22 specifics.
* A real BidCos-RF device (pairing, ACK timing, AES secured device, a burst/wake-up device like a thermostat, a device with
  `Flag_WakeMeUp`), with HmIP traffic at the same time on the same module.
* Duty cycle numbers on both subsystems, CSMA/CA under load, USB latency of the CP2102N with two clients, RT priority (the Pi was measured only for HmIP).
* Long runs: restart of rfd, HMIPServer, multimacd and the bridge at random, USB re-plug.

## 7. Q6: recommendation

1. **Decide first whether shared BidCos-RF + HmIP on one radio module is wanted at all.** The user's own note (`tasks.md:436`) says BidCos is not
   needed for the migration, Task 15 is optional, and Requirement 11 offers two ways that need none of this work: an HM-CFG-USB-2 stick for `rfd`, or a
   BidCos LAN gateway (HM-LGW), both without `multimacd` (Requirement 11, acceptance 1; `occulited` plan lines 351-362 say the same).
2. If yes: **Option A**, staged so each stage can stop the project cheaply:
   * Stage 0, spike (2 to 3 days, no hardware): patch `multimacd` locally, write a throw-away loop master, run real `multimacd` and `rfd` on the
     fake radio extended as in section 6. This answers "does it start and does rfd come up" and costs almost nothing.
   * Stage 1: rfbridge `internal/loop`, tests, Go only, GPL-2.0-or-later, behaviour documented in a new design section next to `radio-protocol.md`.
   * Stage 2: multimacd patches in `patches/eq3/`, build, image services, occulited patch for the shared-module plan, docs.
   * Stage 3: one hardware window with the real firmware and a real BidCos device, including the reset policy (risk 1).
3. **Do not start with Option B.** It adds a protocol stack with no way to prove it without a lab, and it raises a licence problem that A avoids.
4. Keep the byte-transparent HmIP-only mode as the default (`OPENCCU_RADIO` unchanged); shared mode is a new, explicit setting.

## 8. Open decisions for the user

1. Is shared BidCos-RF/HmIP on the RPI-RF-MOD wanted, or are an HM-CFG-USB-2 or a LAN gateway enough?
2. If shared: accept A, with two small published HMSL patches to `multimacd` (`patches/eq3/`)? Or ask OpenCCU/eQ-3 upstream for a configurable loop transport first?
3. Real-time failure: require `ulimit rtprio` for multimacd, or take the patch that ignores the refusal (A, patch 2)?
4. Module reset policy once multimacd runs: restart the whole chain through `s6-svc` on a bridge reconnect (my suggestion), or try a no-reset reconnect, or a third patch?
5. Is a BidCos device and a maintenance window available for stage 3, and is the same Pi suitable?
6. Licence stance: is it acceptable that tests use frame layouts derived from HMSL code, and is HMSL clause 3.7 a concern for this hardware? (Option B would need a clean-room decision, A does not.)
7. Name and path of the new settings (for example `OPENCCU_RADIO_MODE=hmip|shared`) and of the links `/run/openccu/mmd_bidcos`, `/run/openccu/mmd_hmip`.

## 9. What was and was not verified

Verified by reading code: everything cited with a file and line; the HMSL text in `licenses/HMSL2.txt`; the `inotify` behaviour on a devpts slave
(experiment, kernel 7.0.0-48, unprivileged uid 1000).
Not verified: a running `multimacd` against an rfbridge PTY (never executed), `inotify` inside a container, any hardware behaviour, the
effort numbers (my estimates from line counts and the earlier effort figures in ADR 0003), the legal reading of the HMSL (not legal advice), and that
the pre-built binaries in `OpenCCU-Base/bin/` match the source. The piVCCU v1.3 driver is not the one OpenCCU 3.89.16 ships (v1.6): the semantics
in section 2 give both.
