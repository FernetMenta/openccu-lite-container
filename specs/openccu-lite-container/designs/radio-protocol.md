# Radio bridge: protocol specification (Task 12, step 1)
Status: checked against bmcond, RFNETHM and the piVCCU modules on 2026-12-28 (step 1b). It contains no code.
The bridge connects one radio module to a pseudo terminal. It is a Go program (no cgo, static) that replaces the
trimmed bmcond fork of [ADR 0003](../../../../docs/adr/0003-bmcond.md) (Requirement 9). Since the amendment of 2026-12-28 it is a port based
on bmcond and is licensed GPL-2.0-or-later. This document records each fact with the file it comes from, so the port can be
checked against it. The source list is in section 11.
## 1. How to read this document
Every fact has an ID and a source tag in the last column of its row. The tags are:
| Tag | Source | Licence of the source |
| --- | --- | --- |
| `[BMC]` | bmcond at the pinned commit `0734b98` (`BMCOND_COMMIT` in `versions.env`): `transport_eth.c`, `transport_eth.h`, `transport_usb.c`, `transport_usb.h`, `concentrator.c` (function `run_raw_uart_shim`, `transport_reconnect`) and the project patches 0003 to 0005 | GPL-2.0-or-later |
| `[RFN]` | `tostmann/RFNETHM` at `9092276`: `firmware/src/sink_hbrfeth.c`, `sink_hbrfeth.h`, `docs/diagrams/hbrfeth_protocol.mmd`, README, `docs/intro.md`. This is a re-implementation of the box on an ESP32, not the HB-RF-ETH firmware | GPL-2.0-or-later |
| `[PIV]` | `alexreinert/piVCCU` at `f0d1441`: `kernel/hb_rf_eth.c`, `kernel/hb_rf_usb_2.c`, `kernel/generic_raw_uart.c`. Facts only, no code taken | file headers: GPL "version 2 or (at your option) any later version", `MODULE_LICENSE("GPL")`; the README says "GPLv2" |
| `[HW]` | Open hardware files of the HB-RF-USB-2 board in `github.com/alexreinert/PCB` (netlist `HB-RF-USB-2.net` and the CP2102N configuration file, rev 1.0, 2020) | CC BY-NC-SA 4.0 (only facts are used) |
| `[KERN]` | Linux UAPI header `linux/usbdevice_fs.h`, `ioctl_tty(2)`, `pty(7)`, man pages as installed on the dev host (man-pages 6.17), and `usbdev_poll()` in `drivers/usb/core/devio.c` (Linux master, read 2026-12-28) | kernel |
| `[MIT]` | `Cp21xxSerialDriver.java` of `github.com/mik3y/usb-serial-for-android` (MIT), read earlier for the CP210x request codes | MIT |
| `[WEB]` | public pages: FHEMWiki "HM-MOD-RPI-PCB", README of `alexreinert/HB-RF-ETH` (firmware of the box) | wiki / CC BY-NC-SA (facts only) |
| `[OWN]` | this project: ADR 0003, `.kiro/specs/openccu-lite-container/evidence/task5-bmcond.md`, `.kiro/specs/openccu-lite-container/notes/environment.md`, `.kiro/specs/openccu-lite-container/notes/task7-minimal-test-plan.md`, requirements 3 and 9, `image/` scripts, `tests/smoke-radio.sh` | Apache-2.0 / project |
| `[EXP]` | experiment of 2026-12-28, [evidence/radio-pty-experiments.md](../evidence/radio-pty-experiments.md) | project |
| `[DEC]` | decision taken in this spec, with the reason next to it, for lack of a source | project |
Where two sources disagree the row says so and names the one the port follows. The result of the source check is in
[evidence/task12-source-check.md](../evidence/task12-source-check.md).
The Silicon Labs application notes AN571 (CP210x interface) and AN223 (runtime GPIO) were not available. The CP210x request
codes are now confirmed by two independent drivers (`[BMC]` and `[PIV]`), so no AN571 check is needed before the first hardware test.
## 2. Scope and interface
Goals: HB-RF-USB-2 (CP2102N behind usbfs), HB-RF-ETH (UDP), a PTY that is byte-transparent.
Non-goals: HTTP or any listening socket, firmware flashing, mDNS or other discovery, config
generation, LED control, BidCos multiplexing. One bridge process serves one module.
| ID | Fact | Source |
| --- | --- | --- |
| S-01 | The service selects the module with `OPENCCU_RADIO`: `none`, `usb:VID:PID`, `eth:HOST[:PORT]` (default port 3008). `lib.sh` validates it; the bridge receives `-U VID:PID` or `-E HOST:PORT` and `--raw-uart=PATH`. The bridge keeps this command line | `[OWN]` |
| S-02 | USB ids accepted by the service: `10c4:8c07`, `10c4:8d81`, `10c4:8d91`, `10c4:8e4a` (Requirement 3.1). The bridge itself accepts any VID:PID it is given and matches it exactly | `[OWN]` |
| S-03 | Only `10c4:8c07` is confirmed as an HB-RF-USB-2: it shows as "Silicon Labs HB-RF-USB-2" in `lsusb` on the user's host, and the board configuration sets VID 0x10C4, PID 0x8C07, product string "HB-RF-USB-2". `8d81`, `8d91`, `8e4a` are listed in the vendor driver as boards with a device signature check (O-4). The vendor driver also lists `1b1f:c020` (eQ-3 HmIP-RFUSB), which the service does not accept | `[OWN]`, `[HW]`, `[PIV]` |
| S-04 | Exactly one of `-U` and `-E` is required. A missing or malformed value exits with status 2 and a usage message on stderr | `[DEC]` (usual CLI convention; no existing rule) |
| S-05 | The PTY link path is `/run/openccu/raw-uart` (passed with `--raw-uart`). The link is a symlink to the slave in `/dev/pts`. `/dev` is not writable for the container uid | `[OWN]` |
| S-06 | The bridge never detaches a kernel driver unless started with the option `--usb-detach`. The service never passes it. With a driver bound the bridge fails with a clear message and retries (section 5.3) | `[OWN]` (Requirement 3.3), option name `[DEC]` |
| S-07 | The bridge reads no `BMCOND_*` variable and has no configuration file. Logging goes to stderr, one line per event | `[DEC]` |
| S-08 | SIGTERM and SIGINT: stop within one second, exit status 0, remove the link. The smoke test accepts up to 5 s, Requirement 3.2 says 1 s | `[OWN]` |
| S-09 | The bridge opens no listening socket, needs no capability and runs as a non-root uid with `/run` writable (the read-only root was dropped on 2026-12-29, Task 22) | `[OWN]` |
| S-10 | Build: `CGO_ENABLED=0`, static, amd64 and arm64 by cross compilation. Licence GPL-2.0-or-later with bmcond's copyright notice, own directory with licence file, module path and name decided in step 2 | `[OWN]` (ADR 0003, amendment of 2026-12-28) |
| S-11 | Log lines that tests grep (the contract of `tests/smoke-radio.sh`): `handshake OK` (ETH, after the first successful handshake), `reconnect attempt` (ETH, when the link is judged lost), `reconnect OK` (ETH, after a later successful handshake), `not found / no permission` (USB, when the device cannot be found or opened). These strings are kept so the existing suite runs unchanged | `[OWN]` |
## 3. Process model
| ID | Fact | Source |
| --- | --- | --- |
| M-01 | One goroutine per direction per transport plus one supervisor. All blocking waits are `poll`-style (no sleeping loops shorter than 1 s while idle). Timers only exist while a transport is connecting or connected | `[DEC]` (Requirement 3.2 "no CPU use while idle") |
| M-02 | Radio to PTY and PTY to radio never wait for each other. A full PTY must not stall the radio reader (section 4, P-07) | `[DEC]` |
| M-03 | While the transport is down, bytes written by a PTY client are discarded and counted. Nothing is queued across an outage, so a stale command never reaches the module after a reconnect | `[DEC]` (a real UART loses them too) |
| M-04 | The supervisor owns reconnect. A transport reports "lost" once; the supervisor closes it fully and opens a fresh one | `[DEC]` |
| M-05 | The bridge sets no process priority, no real-time class, no affinity. Whether that is enough is measured in Task 7 (section 10, O-9) | `[OWN]` (design section 12) |
## 4. PTY shim
| ID | Fact | Source |
| --- | --- | --- |
| P-01 | Open `/dev/ptmx` read-write without controlling terminal, unlock the slave with `TIOCSPTLCK`, read its number with `TIOCGPTN`, slave is `/dev/pts/N` | `[KERN]` |
| P-02 | An unprivileged caller owns the slave it creates (observed owner uid 1000, mode 0600). The smoke test A checks that the owner is the bridge uid | `[EXP]`, `[OWN]` |
| P-03 | A slave with default (cooked) termios is not transparent: 0 of 256 byte values arrive master to slave, 491 bytes instead of 256 arrive slave to master. After switching the slave to raw (no input or output processing, 8 bits, no echo, no signals, no canonical mode) all 256 values pass both ways. The bridge sets the slave raw once at creation. Clients may change it afterwards | `[EXP]` |
| P-04 | The bridge opens the slave itself and keeps that descriptor until exit. Reason: when the last slave descriptor closes the master reports hang-up and every `read` fails with `EIO` at once, which makes a poll loop spin. With a holder the master stays quiet when idle (no event in 300 ms). This is the "no busy loop" requirement | `[EXP]` |
| P-05 | The holder also keeps the slave termios alive between client opens | `[DEC]` |
| P-06 | Link creation: remove an existing symlink at the path, create the new one. If the path exists and is not a symlink, or the link cannot be created, log the reason and exit with status 1. The link is created only after the PTY is ready, and removed on exit | `[OWN]` (ADR patch 0004: exit 1 when `symlink()` fails), details `[DEC]` |
| P-07 | Writing to the master when nothing reads the slave accepts about 20 480 bytes and then returns `EAGAIN`. The master is non-blocking; on `EAGAIN` the bridge drops the rest of that write, counts it and logs at most once per second. Data written before the first client opens (up to that limit) is delivered to that client | `[EXP]`, drop policy `[DEC]` |
| P-08 | Bytes are never inspected, split on frame boundaries, translated or reordered. Acceptance: 256 byte values plus 3 000 random bytes, both directions, identical, before and after a reconnect and after 200 garbage datagrams | `[OWN]` (ADR, smoke B and D) |
| P-09 | The Java serial layer needs `-Dgnu.io.rxtx.SerialPorts=/run/openccu/raw-uart` and the path as a symlink; this is configured in `hmipserver.sh`, not in the bridge | `[OWN]` |
| P-10 | The eQ-3 tool `detect_radio_module --debug /run/openccu/raw-uart` opens the link without an error and its first frame (starts with byte 0xFD) reaches the radio side | `[OWN]` |
## 5. USB transport (HB-RF-USB-2)
### 5.1 The board
| ID | Fact | Source |
| --- | --- | --- |
| U-01 | The board has one CP2102N (QFN20 in the configuration file), one USB interface (number 0, class 0xFF vendor specific), two bulk endpoints: OUT 0x02 and IN 0x82, 64 bytes maximum packet size, full speed. The bridge reads the real descriptors and picks the first bulk IN and bulk OUT endpoint of the interface instead of using these numbers | `[HW]`, parsing rule `[DEC]` |
| U-02 | Only the CP2102N pins TXD and RXD go to the module header. RTS and CTS are not connected. Flow control is therefore off | `[HW]` |
| U-03 | UART line settings towards the module: 115 200 baud, 8 data bits, no parity, 1 stop bit | `[WEB]` (FHEMWiki, the module's 115200 8N1) |
| U-04 | GPIO.0 drives the module reset through an NPN transistor (S8050) with a pull-up to 3.3 V on the module side. GPIO.0 high pulls the module reset line low (reset asserted). GPIO.0 low releases it. The configuration file sets the power-on latch of GPIO.0 to 0 (push-pull), so the module runs after plug-in | `[HW]` |
| U-05 (see 16.1) | GPIO.1 and GPIO.3 drive the red and blue LED lines of the module header. The bridge never writes them (mask bit 0 only), so LEDs keep their power-on state. This is a known difference from the kernel driver and is accepted | `[HW]`, scope `[OWN]` (ADR "Rewrite" scope lists no LED handling) |
| U-06 | The device is found by VID:PID by reading the descriptors of the nodes `/dev/bus/usb/BBB/DDD`. The bridge must not need `/sys` (test containers have no `/dev` or `/sys` bind). The container needs the node at the same path (`--device /dev/bus/usb/BBB/DDD`), and the uid needs read and write access. DDD changes at every re-plug | `[OWN]` (ADR Task 7 checklist, smoke G) |
| U-07 | The node returns the descriptor bytes in USB wire layout. On the two target CPUs (amd64, arm64, both little endian) host and wire order are the same, so no byte swapping is needed | `[DEC]` (open point O-7 to confirm on the host) |
### 5.2 usbfs operations
All operations are ioctls on the opened node. Names are those of `linux/usbdevice_fs.h`.
| ID | Operation | Use | Source |
| --- | --- | --- | --- |
| U-10 | `USBDEVFS_GETDRIVER` (interface number) | tells whether a kernel driver is bound; an error "no data" means free | `[KERN]` |
| U-11 | `USBDEVFS_CLAIMINTERFACE` (interface number) | claim; fails with "busy" while a driver is bound (`hb_rf_usb_2`, `cp210x`) | `[KERN]`, `[OWN]` (Task 7 checklist) |
| U-12 | `USBDEVFS_DISCONNECT_CLAIM` (interface, flags, driver name) | only with `--usb-detach`: detach and claim in one call. Needs no `CAP_SYS_ADMIN` in the user's test plan; to be measured (Task 7) | `[KERN]`, `[OWN]` |
| U-13 | `USBDEVFS_CONTROL` (request type, request, value, index, length, timeout ms, data) | vendor requests of 5.3 | `[KERN]` |
| U-14 | `USBDEVFS_SUBMITURB`, `USBDEVFS_REAPURBNDELAY`, `USBDEVFS_DISCARDURB` with URB type bulk | data path. Asynchronous URBs, as the vendor driver (it never blocks on a transfer), not `USBDEVFS_BULK`. One IN URB of 256 bytes is resubmitted as soon as it completes. One OUT URB at a time. The node becomes writable (`POLLOUT`) when a URB has completed, so one `poll` serves all waits, an idle bridge sleeps in the kernel, and cancel on shutdown is `DISCARDURB` | `[KERN]` for names and poll, `[PIV]` for sizes and flow, choice `[DEC]` |
| U-15 | `USBDEVFS_RELEASEINTERFACE` | release at close. `USBDEVFS_CLEAR_HALT` is not used: a stall means "lost" (U-41), as in bmcond | `[KERN]`, `[BMC]` |
| U-16 | Not used: `USBDEVFS_RESET` (it re-enumerates the device and changes DDD), `USBDEVFS_SETCONFIGURATION` | | `[DEC]` |
### 5.3 CP210x vendor requests
Request type 0x41 (host to device, vendor, interface) unless stated. `wIndex` is the interface number (0 on this board). All
multi-byte values are little endian. Both bmcond and the vendor driver use these codes; where they differ the row says which one the port follows.
| ID | Name | bRequest | wValue | Data stage | Source |
| --- | --- | --- | --- | --- | --- |
| U-20 | IFC_ENABLE | 0x00 | 0x0001 enable, 0x0000 disable | none | `[BMC]`, `[PIV]` |
| U-21 | SET_MHS (modem lines) | 0x07 | 0x0303 | none | **Not sent.** Only `[BMC]` sends it. The vendor driver does not, and RTS and DTR are not wired (U-02) |
| U-22 | SET_BAUDRATE | 0x1E | 0 | 4 bytes, baud rate as 32-bit little endian. 115 200 = `00 C2 01 00` (0x0001C200; the text before 2026-12-29 said `80 C2 01 00`, which is 115 328) | `[BMC]`, `[PIV]` |
| U-23 | SET_LINE_CTL | 0x03 | 0x0800 (8 data bits, no parity, one stop bit) | none | `[BMC]`, `[PIV]` |
| U-24 | SET_FLOW | 0x13 | 0 | 16 bytes `01 00 00 00 40 00 00 00 80 00 00 00 40 00 00 00` | **Not sent.** Only `[BMC]` sends it. The earlier all-zero value came from `[MIT]` and is dropped. A chip that another driver left with flow control on is a Task 7 observation (O-12) |
| U-25 | PURGE | 0x12 | 0x000F (receive and transmit queues) | none | `[BMC]`, `[PIV]` (`PURGE_ALL`). The vendor driver sends it at stop, bmcond at start; the port does both |
| U-26 | WRITE_LATCH (GPIO), form A (vendor driver) | 0xFF, request type **0x40** (vendor, device) | 0x37E1 | none. `wIndex` = state in the high byte, mask in the low byte. GPIO.0 high: `wIndex` 0x0101. GPIO.0 low: 0x0001 | `[PIV]` (`hb_rf_usb_2_set_gpio_on_device`), same layout as the public pyusb example `[WEB]` |
| U-27 | WRITE_LATCH, form B (bmcond) | 0xFF, request type **0x41** (vendor, interface) | 0x37E1 | 2 data bytes `[mask, state]`, `wIndex` = interface. GPIO.0 high: `01 01`. GPIO.0 low: `01 00` | `[BMC]` (`cp210x_gpio_write`) |
| U-28 | Which latch form | | | The port follows the vendor driver: form A. If the control transfer fails it tries form B once and logs which form worked. A form that the device accepts without effect cannot be detected here; Task 7 checks with the module's reply after the pulse (O-2) | `[PIV]`, `[DEC]` for the fallback |
| U-29 | EMBED_EVENTS | 0x15 | 0x00FF (the escape byte) | none | **Not sent** (changed after Task 7, 2026-12-30). `[PIV]` sends it after IFC_ENABLE 1 and parses `FF 00`, `FF 01 s [d]`, `FF 02 s [d]`. On the HB-RF-USB-2 (CP2102N, type 0x22) the chip sent a data byte 0xFF unescaped, so the parser dropped the 0xFF and the byte after it (and, with the state kept across transfers, the first byte of the next transfer): about 1.5 % of the answers lost bytes. bmcond does not send it and lost nothing. The bridge now treats the IN stream as plain data. See evidence/task7-2026-12-30.md, "Cause and fix" |
### 5.4 Open sequence
Order of one open attempt. Every step failing ends the attempt, closes the node and the supervisor
retries (5.6).
| Step | Action | Source |
| --- | --- | --- |
| 1 | Scan `/dev/bus/usb/*/*`, read descriptors, keep nodes with the given VID:PID. None: log `not found / no permission` (also when the node exists but cannot be opened) | `[OWN]` (smoke G text), scan `[DEC]` |
| 2 | Open the node read-write. Parse configuration 1, find interface 0 and its bulk endpoints (U-01). A device without both endpoints is a failed attempt, not a crash | `[DEC]` |
| 3 | `GETDRIVER`. Driver bound and no `--usb-detach`: log the driver name and "interface is held by kernel driver X, not detaching (start with --usb-detach on a test host)" and fail the attempt. With `--usb-detach`: `DISCONNECT_CLAIM` | `[OWN]` (Requirement 3.3) |
| 4 | `CLAIMINTERFACE` | `[KERN]` |
| 5 | LINE_CTL 8N1 and SET_BAUDRATE 115 200, then IFC_ENABLE 1 (the order of `hb_rf_usb_2_init_uart` and `start_connection`; EMBED_EVENTS is not sent, U-29). SET_MHS and SET_FLOW are not sent (the vendor driver does not send them, RTS and CTS are not wired) | `[PIV]`. bmcond sends IFC_ENABLE, SET_MHS, LINE_CTL, SET_FLOW, BAUDRATE, PURGE and no EMBED_EVENTS (section 14) |
| 6 | PURGE 0x0F, then arm the IN URB. The vendor driver purges only on stop, bmcond at start; the port does both, because a purge at start is harmless and drops bytes the module sent before the bridge ran | `[BMC]`, `[PIV]` |
| 7 | Reset pulse (5.5) | |
| 8 | Report the transport as up. Start serving the PTY | `[DEC]` |
The reset happens on every open, also on a reconnect after unplug (ADR "Things found"). Purge comes before
the reset so that bytes the module sends after the reset are kept.
### 5.5 Reset pulse
| ID | Fact | Source |
| --- | --- | --- |
| U-30 | Assert: WRITE_LATCH (U-26) sets GPIO.0 to the assert level (U-31). Hold 50 ms. Release: GPIO.0 to the idle level. Wait 50 ms. The vendor driver's consumer opens the device later and retries, so a module that needs longer to boot goes unnoticed there. bmcond waits 200 ms and notes in a comment, without a measurement, that the module needs about 150 ms until its first frames. The port follows the vendor driver (50/50) and keeps the wait value in one constant. Task 7 measures the time from release to the first frame (T-3) and raises the wait if the first request is lost | `[PIV]` (`hb_rf_usb_2_reset_radio_module`), `[BMC]` (`usb_reset_pulse`) for the other value |
| U-31 | Polarity: the vendor driver reads the chip configuration and inverts the levels when the board sets a flag (U-34). Not inverted: assert is GPIO.0 high, idle is low (U-04). Inverted: assert low, idle high. bmcond hard-codes "not inverted". The port reads the configuration as the vendor driver does and falls back to "not inverted" when the chip type is not 0x20 to 0x22 or the read fails | `[PIV]`, `[HW]`, `[BMC]` |
| U-32 | On close the latch is left at the idle level (module running). A failed pulse is logged and the open continues. Each failed CP210x setup request ends the attempt. The vendor driver holds the module in reset between plug-in and its first reset; the port does not (the board's power-on latch is 0, U-04) | `[BMC]` (`usb_open_op`), `[PIV]` (`probe`), `[DEC]` |
| U-33 | Reset only when the chip type is a CP2102N (0x20, 0x21, 0x22). A CP2102 (type 0x02, the eQ-3 HmIP-RFUSB `1b1f:c020`) has no reset line and gets the UART setup only. Any other chip type fails the attempt with a message. bmcond decides by a table of VID:PID (four ids reset, `1b1f:c020` does not) | `[PIV]` (`probe`), `[BMC]` (`usb_radio_quirks`) |
| U-34 | Chip type: control read, request type 0xC0, request 0xFF, `wValue` 0x370B, 1 byte. Configuration: same request with `wValue` 0x000E, 0x2A6 bytes. Inverted reset: byte 587 bit 3 for types 0x20 and 0x21, byte 586 bit 0 for type 0x22. Not ported: the vendor driver also checks a hash of the manufacturer string for `8c07` and a device signature (public key, device serial) for `8d81`, `8d91`, `8e4a`, and refuses a device that fails when the check is enforced. That is an authenticity check of the vendor; the port accepts these ids without it (user to confirm, O-4) | `[PIV]` |
### 5.6 Run, failure, reconnect
| ID | Fact | Source |
| --- | --- | --- |
| U-40 | IN data goes to the PTY in the order received. Bytes written by PTY clients go out as bulk OUT transfers of at most 11 bytes each, in order, one at a time; the next one is submitted when the previous one completed (11 bytes per 1 ms USB frame is about the UART rate of 11.5 kB/s). bmcond sends what one PTY read returned, up to 1 024 bytes, and retries a 1 s timeout. The port follows the vendor driver and keeps the chunk size in one constant; Task 7 compares both (O-13) | `[PIV]` (`TX_CHUNK_SIZE`, `tx_chunk_size`), `[BMC]` (`tx_thread`) |
| U-41 | Device gone: an error "no such device" or "broken pipe" (stall) from an IN or OUT URB, from any ioctl, or `POLLHUP` on the node. The kernel sets `POLLHUP` when the device is gone, `POLLERR` when the node was released, and `POLLOUT` when a URB has completed. The port closes the node and the supervisor retries. The PTY and its link stay in place and the PTY client sees no hang-up (P-04) | `[KERN]` (`usbdev_poll`), `[BMC]` (IN: no device or pipe means reconnect) |
| U-42 | Any other error of an OUT URB is also "lost" (U-41). bmcond does not do this: it stops both worker threads and never tells the main loop, so the bridge stays up with a dead transport. The port must not copy that. An unknown IN error is retried after 10 ms (as bmcond) at most 100 times in a row, then "lost" (bmcond retries without limit) | `[BMC]` for the retry, `[DEC]` for the limit and for the OUT rule |
| U-43 | Retry period for a missing or failed device: every 2 s, no backoff. The message is logged on the first failure, again when the reason changes, and then at most every 30 s. bmcond backs off 1 s, 2 s, 4 s up to 30 s, which makes a re-plug wait up to 30 s; the port is deliberately faster (T-3 compares recovery) | `[DEC]` (smoke G needs the message within 15 s and retries after it) |
| U-44 | Shutdown: discard URBs, PURGE and IFC_ENABLE 0 (the vendor driver does both on stop; bmcond does neither), release the interface, close the node. A kernel driver is attached again only when the bridge itself detached it (as bmcond does) | `[PIV]`, `[BMC]` |
| U-45 | The bridge does not touch any other USB device. The host also has a CP210x Sonoff dongle (`10c4:ea60`) which must stay untouched: match VID:PID exactly, never "any CP210x" | `[OWN]` (environment.md) |
## 6. Ethernet transport (HB-RF-ETH)
The box exposes the module's UART on UDP port 3008. The three sources agree on the datagram format and on all command codes:
`hb_rf_eth.c` of piVCCU is the client that talks to a real box (`[PIV]`), `transport_eth.c` of bmcond is its port to user space
(`[BMC]`), and `sink_hbrfeth.c` of RFNETHM is the box side as an ESP32 re-implementation (`[RFN]`). The firmware of the real box
(`alexreinert/HB-RF-ETH`) was not read. The implementation keeps all codes and timings in one table.
### 6.1 Datagram
| ID | Fact | Source |
| --- | --- | --- |
| E-01 | Layout: 1 byte command, 1 byte sequence, payload (0 or more bytes), 2 bytes CRC, big endian. Minimum length 4. A shorter datagram or one with a wrong CRC is dropped | `[PIV]`, `[BMC]`, `[RFN]` |
| E-02 | CRC16 covers command, sequence and payload. Initial value 0xD77F, polynomial 0x8005, bits processed most significant first, no reflection, no final xor. Check values: empty input gives 0xD77F, the ASCII text `123456789` gives 0xD2D4 | `[PIV]` (`hb_rf_eth_calc_crc`), `[BMC]`, `[RFN]`; check values computed again on 2026-12-28 |
| E-03 | Test vectors (full datagrams, hex): command 0 sequence 1 payload `02 00`: `00 01 02 00 26 3c`. Command 2 sequence 5: `02 05 7f 13`. Command 7 sequence 9 payload `61 62`: `07 09 61 62 01 d6`. Command 1 sequence 3: `01 03 75 07` | computed from E-02 |
| E-04 | The same CRC16 is used for the HmIP serial frames the module speaks (start byte 0xFD, escape byte 0xFC). The bridge does not parse them (byte transparent) and the PTY never sees datagram framing | `[OWN]` (emulator `--module` and detect_radio_module test) |
| E-05 | Sequence byte: the vendor driver uses one counter for every datagram it sends (handshake, keep-alive, data, reset, start), increments it before use (the first datagram carries 1) and lets it wrap at 255. bmcond sends 0 in control datagrams and counts data datagrams separately. The box side ignores the sequence of received datagrams and only mirrors the handshake one (E-10). The port uses one counter like the vendor driver | `[PIV]` (`hb_rf_eth_send_msg`), `[BMC]`, `[RFN]` |
### 6.2 Commands
| ID | Cmd | Direction | Payload | Meaning | Source |
| --- | --- | --- | --- | --- | --- |
| E-10 | 0 | host to box and back | host: `[2, E]` (protocol version 2, endpoint id E). Reply: `[2, S, B]`: version 2, S = the sequence byte of the request, B = the box's endpoint id. A reply datagram is 7 bytes | handshake. E is 0 for the first handshake of a process and the last B afterwards. A reply is accepted when its length is exactly 7, byte 0 is 0, byte 2 is 2 and byte 3 equals the request sequence. The port stores byte 4 as E. bmcond checks only length at least 7, byte 0 and byte 2. Following the vendor driver means `tests/fake-radio.py` must be fixed first (6.4) | `[PIV]` (`hb_rf_eth_try_connect`), `[BMC]` (`eth_handshake`, whose comment calls bytes 3 and 4 "ourEID" and "boxEID"), `[RFN]` (reply built in `T_CONNECT`) |
| E-11 | 1 | host to box | empty | disconnect. Sent once at shutdown, best effort. The box then forgets the client. No reply | `[PIV]`, `[BMC]`, `[RFN]` |
| E-12 | 2 | both | empty | keep-alive. The host sends one per second. The box sends one per second too. The host accepts any sequence | `[PIV]` (send thread), `[BMC]`, `[RFN]` (`keepalive_tick`) |
| E-13 (see 16.1) | 3 | host to box | 1 byte | LED/GPIO write of the module. The port never sends it (scope). Received from the box: counted and ignored | `[PIV]`, `[RFN]` |
| E-14 | 4 | host to box | empty | reset of the module. The box pulses the module reset line. The host waits 100 ms after sending it. Sent once at the first connect of the bridge process, not on reconnect | `[PIV]` (`hb_rf_eth_send_reset`), `[BMC]` (`eth_reset_pulse`), `[RFN]` |
| E-15 | 5 | host to box | empty | start the UART tunnel. The box forwards data only after it. A new handshake clears this state in `[RFN]`, so command 5 follows every successful handshake | `[BMC]`, `[RFN]` (`started` flag), `[PIV]` (sends it when a user opens the device) |
| E-16 | 6 | host to box | empty | stop the UART tunnel. The vendor driver sends it when the last user closes the device. The port does not send it | `[PIV]`, `[RFN]` |
| E-17 | 7 | both | UART bytes | data. No acknowledgement and no retransmission exist in any of the three sources (the comment in the RFNETHM diagram mentions an ack; the code sends none). Host to box: at most 1 468 bytes per datagram (the vendor driver's chunk size; its buffer holds 1 496 payload bytes). bmcond sends at most 1 024. Box to host: up to 1 496 payload bytes. The port reads datagrams into a 2 048 byte buffer | `[PIV]` (`TX_CHUNK_SIZE`, `BUFFER_SIZE`), `[BMC]` (`ETH_BUF_SIZE`), `[RFN]` |
| E-18 | other | both | | ignored without any effect, no log spam (the garbage test sends commands 3, 6, 9, 255 with valid CRC). The vendor driver dumps them in hex, the box counts them | `[OWN]` (smoke D), `[PIV]`, `[RFN]` |
### 6.3 Sessions and behaviour
| ID | Fact | Source |
| --- | --- | --- |
| E-20 | Name resolution: IPv4 only; the name is resolved on every connect attempt, so a changed address is picked up. The UDP socket is `connect()`ed to the box: datagrams from other sources are never read. A fresh socket (new ephemeral source port) is made for each attempt. The box frees a slot of the same IP address when a client connects from a new port | `[BMC]` (`eth_connect_socket`), `[PIV]` (new socket per try), `[RFN]` (`find_or_create`) |
| E-21 | Handshake attempt: send command 0 (E-10), wait for the reply, one try per attempt. The vendor driver waits 50 ms (its receive timeout is 100 ms); bmcond waits 500 ms and gives a measurement: ICMP round trips over WLAN reached 267 ms at p99.9. The port waits 500 ms, because the box may be an RFNETHM on WLAN and the cost is only a longer wait for an absent box. Success logs `handshake OK` (first time) or `reconnect OK` (after an outage) | `[PIV]`, `[BMC]`, log text `[OWN]` |
| E-22 | After the first handshake of the process the host sends command 5, then command 4 and waits 100 ms. After a reconnect it sends command 5 and no command 4 (a reset would throw away the module's running state). The vendor driver sends 4 at connect (and when a user asks for a reset), and 5 when a user opens the device, so in production the module is reset after 5; this is also bmcond's order, and `[RFN]` drops data before 5, so the module's boot output is only kept in that order | `[PIV]`, `[BMC]` (`eth_open`, `eth_reconnect`), `[RFN]` |
| E-23 | Keep-alive: the host sends command 2 every 1 s while connected, also while it sends data. It is timed with a monotonic clock | `[PIV]`, `[BMC]` |
| E-24 | The link is lost when no valid datagram with command 2 or 7 has arrived for 5 s (the vendor driver counts those two; bmcond counts any valid datagram). The box drops the client after 5 s without any valid datagram from it. `ECONNREFUSED` on the socket is not special in any source: the port ignores that error (no log line more than once per second, no busy loop) and lets the 5 s rule decide. The window is shorter than the 20 s that smoke D waits for `reconnect attempt` | `[PIV]`, `[BMC]`, `[RFN]` (`KA_TIMEOUT_US`), 20 s `[OWN]` |
| E-25 | On loss: log `reconnect attempt`, close the socket, then loop: new socket, handshake with the last B as E (a resume hint for a box that rebooted: `[RFN]` adopts a non-zero E), on failure wait a fixed 500 ms (vendor driver; bmcond doubles it up to 5 s). No limit. On success log `reconnect OK`. After the handshake the port sends command 5 (E-15). The vendor driver does not, because its tunnel state belongs to the device open; bmcond does. Command 5 is idempotent in `[RFN]` and needed there after every handshake; the real box is not known (O-1). Smoke D allows 30 s after the box is back | `[PIV]`, `[BMC]` (`eth_reconnect`), `[RFN]`, 30 s `[OWN]` |
| E-26 | Data rules: datagrams that are shorter than 4 bytes, fail the CRC or carry an unknown command are dropped and counted. Valid command 7 payload goes to the PTY. Sequence numbers of received datagrams are not checked, no duplicate removal, no re-ordering | `[PIV]`, `[BMC]` (none of them looks at the received sequence) |
| E-27 | Host to box data uses command 7 with the counter of E-05 | `[PIV]` |
| E-28 | The bridge makes no retransmissions. UDP loss is not repaired. The firmware README states that the box does not reconnect on its own after a restart, which is why the host must re-handshake | `[WEB]` (HB-RF-ETH README, known limitations) |
| E-29 | Shutdown: send command 1 once, close, exit | `[PIV]`, `[BMC]` |
| E-30 | No authentication and no encryption. Anything that reaches the box's address and port can talk to it. The bridge only talks to the configured box | `[OWN]` (ADR "Things found") |
| E-31 | Bytes written by a PTY client while the link is down are discarded and counted (M-03). bmcond keeps them in a socket pair and sends them after the reconnect, so a stale command can reach the module. The port deliberately does not | `[BMC]` (comment in `eth_thread_fn`), `[DEC]` |
### 6.4 Check of `tests/fake-radio.py` against the sources
Result of step 1b. `tests/fake-radio.py` is not changed by this step.
| Point | fake-radio.py | Sources | Verdict |
| --- | --- | --- | --- |
| Command codes 0, 1, 2, 4, 5, 7 | as listed | identical in `[PIV]`, `[BMC]` and in the `#define T_*` lines of `[RFN]` `sink_hbrfeth.c` | correct for a real box. The earlier conflict came from the comment at the top of `docs/diagrams/hbrfeth_protocol.mmd` (0 keep-alive, 1 connect v1, 2 disconnect, 8 connect v2), which contradicts the RFNETHM code. There V1 and V2 are payload shapes of command 0 (`[1]` and `[2, ep]`), not command codes. The diagram is stale |
| Handshake reply payload | `[2, 7, E]`: byte 3 constant 7, byte 4 the host's E | byte 3 is the mirror of the request's sequence byte, byte 4 is the box's endpoint id (assigned when E is 0, adopted when E is not 0) | wrong in two bytes. A strict client such as the vendor driver rejects it. bmcond accepts it because it checks neither byte. Because the fake echoes E = 0, a non-zero endpoint id never goes back to the box in the test, so the resume path is not tested |
| Command 6, and data before command 5 | cmd 6 unknown, cmd 7 data accepted at any time | `[RFN]` forwards data only after command 5 and clears that state at every handshake | missing. The test cannot catch a port that forgets command 5 after a reconnect |
| Keep-alive | echoes a received command 2 with sequence 0, sends none by itself | box sends one per second, the host sequence is ignored | acceptable: the host sends one per second, so the echo is one per second as well |
| No timeout of the host session | never forgets the host | `[RFN]` forgets a client after 5 s | acceptable for the tests |
Needed change (Task 12 step 2, when `tests/` is open, before the port is tested against it): reply `[2, S, B]` with S the request's sequence byte and B nonzero (assigned 7 for E = 0, E otherwise); drop command 7 before the first command 5 after each handshake and handle command 6. Without this change the strict reply check of E-10 fails against the fake.
## 7. Error and edge cases
| Case | Behaviour | Source |
| --- | --- | --- |
| Link path unwritable or occupied by a non-link | exit 1 with a message | `[OWN]` |
| USB device absent, no permission, or driver bound | keep running, retry (U-43) | `[OWN]` (smoke G) |
| ETH box absent at start | keep running, handshake retries as in E-25, without the `reconnect` words: log `connect attempt` | `[DEC]` |
| 200 garbage datagrams (random 0 to 39 bytes, 3 000-byte random, bad CRC command 7, valid CRC unknown commands) | all dropped, process keeps running, next transfer identical | `[OWN]` (smoke D) |
| PTY client closes and reopens | no effect on the radio side, no spin | `[EXP]` |
| Radio returns with different address | next attempt re-resolves the name (E-20) | `[DEC]` |
| Two bridges for one module | not detected. USB: the second claim fails with "busy" and the message names the holder | `[KERN]` |
## 8. bmcond stays selectable next to the new bridge until Task 7 has compared both
Closed 2026-12-30: the comparison is done (evidence/task7-2026-12-30.md) and bmcond, `OPENCCU_RADIO_BRIDGE` and the start check against bmcond are removed from the image
(ADR 0003, amendment of 2026-12-30). The text below is the history of the decision.
User decision of 2026-12-28 (tasks-done.md, Task 12). Nothing in the image changes in step 1; this section is what
step 2 must provide and what Task 7 must measure.
### 8.1 What step 2 provides
1. Both binaries are in the image. The new one has its own name; bmcond keeps its path and its
   patches until Task 7 is done.
2. A selector for the radio bridge service (named `radio-bridge` since 2026-12-29; first drafted for `bmcond`). Implemented as `OPENCCU_RADIO_BRIDGE=rfbridge|bmcond`, a development switch that user docs do not mention, default `rfbridge`. Proposal `[DEC]`: `OPENCCU_RADIO_BRIDGE=bmcond|own`, default `bmcond` until the
   user decides after Task 7 (then the default flips, then bmcond is removed with its stage, patches, pin and NOTICE text). Both
   engines get the same arguments (S-01) and the same link path.
3. `tests/smoke-radio.sh` takes the binary path and its marker strings from variables so one run covers
   either engine (`BRIDGE_BIN`, and a flag that skips the checks that name `BMCOND_USB_DETACH`). A `make smoke` run
   passes for both before Task 7 starts.
### 8.2 Measurements, identical for both engines
Run each engine on the same host, same module, same board, same cabling, same kernel, back to back (A, B, A, B), at least 3 rounds. The
module is the HB-RF-USB-2 for USB. For ETH, run the emulator numbers only (no HB-RF-ETH in the inventory, O-1). A small
measuring tool (step 2 writes it, `tests/` or `tools/`, Go) opens the PTY like `hmipserver` does and records with a monotonic clock.
| # | Measurement | Method | Report |
| --- | --- | --- | --- |
| T-1 | Frame round trip PTY to module and back | The tool writes one module request frame (the identify or firmware-version request that `detect_radio_module` sends) to the PTY and times until the full answer frame has been read. 1 000 repeats, 20 ms apart | min, p50, p95, p99, max in microseconds |
| T-2 | Module to PTY and PTY to module, separately | Timestamps of the USB events from `usbmon` (kernel text interface on the host, read only) and of the PTY events from the tool, same monotonic clock source. Per frame: PTY write to OUT submit, and IN completion to PTY readable. 200 frames per engine | p50, p95, max |
| T-3 | Reset and reopen | (a) start the bridge: time from process start to the first answer frame, number of resets seen on the reset line (count of WRITE_LATCH pulses in `usbmon`); (b) hot unplug and re-plug: time from re-plug to the first answer frame, resets seen, whether the PTY client needed to reopen; (c) kill and restart the bridge while the client holds the PTY open; (d) `hmipserver` behaviour after (b): recovers or not, seconds to `connected` | seconds, counts, yes/no |
| T-4 | CPU use | `utime + stime` from `/proc/<pid>/stat` over 60 s in three states: no client; client open and idle; client sending 10 frames/s. Also voluntary and involuntary context switches per second from `/proc/<pid>/status`, threads, RSS, binary size | ticks per minute, switches per second |
| T-5 | Behaviour under CPU load | Repeat T-1 with (a) the Manager GUI open in the container and clicked through for 5 minutes, (b) ioBroker admin open in the other container, (c) a synthetic load of one busy loop per core in the CCU container. Record `cpu.pressure` (PSI) of the CCU cgroup and of the neighbours and the bridge's run delay per second from `/proc/<pid>/schedstat`, with and without load | T-1 percentiles per condition, PSI, run delay in ms/s |
| T-6 | Integrity | 30 minutes of normal operation with devices switching: bad-CRC frames and drops counted by the bridge (new bridge only) and by the consumer log | counts |
| T-7 | Error paths | wrong permission, driver bound without detach, disconnect during transfer: message text, exit behaviour, time to recover | observation |
Acceptance for choosing the new bridge `[DEC]`: T-1 p99 not worse than bmcond's by more than 5 ms, T-4 not above bmcond's, T-3 shows one reset
per open on both and recovers in (b) at least as fast, T-5 run delay under load below 5 ms per second (the design section 12 criterion of "a few
milliseconds"). Numbers go to `.kiro/specs/openccu-lite-container/evidence/task7-*.md`.
## 9. Acceptance tests the rewrite must pass
### 9.1 Existing emulator suite (carries over, `tests/smoke-radio.sh` with `tests/fake-radio.py`)
Run for both engines, uids 1000 and 4711, Podman and Docker.
| Case | What it requires of the bridge |
| --- | --- |
| A | every process runs as the uid, no capabilities, link points into `/dev/pts`, slave owned by the uid |
| B | 3 256 bytes identical both ways through the PTY; `detect_radio_module` opens the PTY, its first frame (0xFD...) arrives at the radio |
| C | idle CPU below 30 ticks in 3 s with no client; no listening socket |
| D | radio killed: `reconnect attempt` within 20 s; radio back: `reconnect OK` within 30 s; same process; transfers identical after reconnect and after 200 garbage datagrams |
| E | SIGTERM: stop under 5 s (Requirement 1 s), exit 0; start again recreates the link |
| F | no listening socket, nothing on 9126, no firmware API string in the binary |
| G | `-U ffff:0001` as uid 4711 in a hardened container: message `not found / no permission`, keeps retrying, no `/dev/bus/usb` in the container, no init error |
| H | the s6 service passes `-E host:port --raw-uart=link`, runs as the uid; `none` keeps it down; an invalid value stops the container with a message |
| I | HMIPServer opens the PTY with the `--module` emulator behind it, reads the adapter state, holds the PTY, starts after the bridge |
`tests/fake-radio.py` must also be fixed in step 2 before the port runs against it (6.4: handshake reply bytes 3 and 4, command 5 gating, command 6).
Tests that need editing in step 2 (they name bmcond): binary path, the `BMCOND_USB_DETACH=0` environment check in H, the log markers if they change.
### 9.2 New unit tests the spec implies (`go test ./...`, no hardware, no root)
| Area | Cases |
| --- | --- |
| CRC and datagram codec | check values of E-02 and vectors of E-03; short, long, flipped bit, wrong command; round trip of random payloads |
| ETH session logic with a fake clock and an in-process box | handshake success; reply with wrong version; no reply; keep-alive cadence; loss by 5 s silence; loss by "connection refused"; fixed 500 ms retry; re-resolve per attempt; `reconnect OK` wording; reset sent once per process only; garbage list of section 7; data in both directions; sequence wrap at 255 |
| USB request builder | each request of 5.3 produces the exact type, request, value, index and data bytes (table test); SET_BAUDRATE 115 200 gives `00 C2 01 00`; latch form A `wIndex` 0x0101 and 0x0001, form B data `01 01` and `01 00`; inverted polarity swaps the levels; IN data is passed on unchanged: the answers of the trace of 2026-12-30 with 0xFF in the CRC (sequence numbers 0x5A, 0xA6) and every byte value cut at any position across two URBs; no EMBED_EVENTS request is sent; wake-ups of the run loop are counted |
| Descriptor parser | fixture built from the board's descriptor bytes in `[HW]` with PID 0x8C07 (synthetic, say so in the test); wrong class, missing endpoint, truncated, extra interfaces |
| USB open sequence with a fake usbfs | order of calls of 5.4; driver bound without detach fails with the message; detach option; ENODEV mid-run leads to reopen and a second reset pulse; reset pulse timing 50 ms and 50 ms on a fake clock; shutdown order of U-44 |
| PTY | real `/dev/ptmx` in the test: raw slave, 256 values both ways; idle with no client uses no CPU (CPU time over 1 s below 10 ms); client close and reopen does not spin; write to a PTY with no reader hits the 20 KiB limit, drops and keeps going; link replaced, non-link refused, unwritable directory exits 1 |
| Shutdown | SIGTERM during connect, during run and during retry exits 0 in under 1 s; no goroutine left (leak check) |
| Build | `CGO_ENABLED=0 go build` for linux/amd64 and linux/arm64; `go vet`; the race detector needs cgo, so run `go test -race` as a separate test-only job, never for the product binary |
## 10. Open points
Settled by evidence in this step: P-03 to P-07 (PTY behaviour, [evidence](../evidence/radio-pty-experiments.md)); reset polarity (U-04, board netlist); the points marked "settled" below (step 1b, sources in section 11).
| ID | Open point | State after step 1b | How the rest is settled |
| --- | --- | --- | --- |
| O-1 | HB-RF-ETH session protocol | **Settled from sources**: command codes (E-10 to E-18), handshake payload and reply layout (E-10), commands 4 and 5 (empty payloads, E-14, E-15, order in E-22), keep-alive 1 s and loss at 5 s (E-23, E-24), no acknowledgement (E-17), reboot resume by sending the last box endpoint id (E-25), largest payload (E-17), the command-code conflict (6.4). **Still open, needs a real box**: what the real firmware does with a non-zero E after its own reboot (only `[RFN]` shows an adopt rule), and whether it also gates data on command 5. No HB-RF-ETH in the inventory | optional capture (`tcpdump` on UDP 3008) between a real box and a working piVCCU; not blocking |
| O-2 | request type and layout of the latch write | **Narrowed**: two forms exist (U-26, U-27). The vendor driver uses type 0x40 with the value in `wIndex`, bmcond type 0x41 with two data bytes. The port follows the vendor driver (A) and falls back to B (U-28) | Task 7 on hardware: which form the device accepts, checked with `usbmon` and the module's reply after the pulse |
| O-3 | CP210x request codes and the PURGE value | **Settled**: codes and values of U-20 to U-25 agree between `[BMC]` and `[PIV]`; PURGE is 0x000F in both. They differ in which requests are sent (SET_MHS, SET_FLOW, EMBED_EVENTS, section 14) | none |
| O-4 | what ids `8d81`, `8d91`, `8e4a` are | **Partly settled**: the vendor driver lists them next to `8c07` and `1b1f:c020`. For these three it checks a signature of the device (public key in the driver, device serial) and enforces the check, and for `8c07` it checks the manufacturer string hash (U-34). bmcond treats all four alike (CP2102N, GPIO.0 reset, active high). Whether their reset polarity is inverted (the vendor driver reads that from the chip) is not shown | a user with such a board runs it and reports; the port may later read the chip configuration (U-34) |
| O-5 | module reset timing | **Settled as the vendor driver does it**: 50 ms assert, 50 ms wait (U-30). bmcond waits 200 ms on the strength of an unmeasured comment (module boot about 150 ms) | Task 7 (T-3) measures the time to the first module frame; raise the wait to bmcond's 200 ms if the first request is lost |
| O-6 | firmware type of the module (DualCoPro or HmIP only) and whether it sends anything after reset that the first PURGE/read order loses | open (module not inspected) | Task 7, first frames after reset |
| O-7 | the node returns descriptors in host order on both target CPUs | open | check on the dev host and a Pi during Task 7 (one `od` of the node against `lsusb -v`) |
| O-8 | `POLLOUT`, `POLLHUP` and URB errors of the usbfs node | **Settled from the kernel source**: `usbdev_poll` returns `POLLOUT` when a URB completed, `POLLHUP` when the device is gone, `POLLERR` when the node was released (U-41). bmcond's URB error handling is in U-41 and U-42. The earlier text "POLLERR on disconnect" was wrong. **Open**: what error codes a URB gets on unplug (expected "no such device"; shutdown and protocol errors also possible) | hardware test with unplug; treat any of ENODEV, EPIPE, ESHUTDOWN, EPROTO as lost. Fallback `USBDEVFS_BULK` with 250 ms timeouts if `poll` misbehaves |
| O-9 | Does the bridge need a process priority? Design section 12 says no and leaves it to Task 7 (T-5). The vendor driver runs its threads with a real-time FIFO class (`sched_set_fifo`), bmcond sets none | open, measured only on hardware | T-5; if run delay stays below a few ms, stop; otherwise follow design section 12 item 3 and 4 |
| O-10 | Stale data at the first client open (P-07). Project patch 0003 drops radio bytes while no client has the slave open; the holder design of P-04 cannot see client opens | open | accepted for now. If hmipserver logs bad frames at start, add a flush when the first byte from the client arrives, or use the patch 0003 approach (poll `POLLHUP`, 50 ms sleep on `EIO`) |
| O-11 (see 16.1) | LEDs of the RPI-RF-MOD stay in their power-on state (U-05). The vendor drivers drive them (GPIO.1 to 3 on USB, command 3 on ETH), bmcond does not | by scope | user to confirm |
| O-12 | Chip state left by another owner. The port does not send EMBED_EVENTS (U-29, changed after Task 7), so a chip left in the embedded-event mode by `hb_rf_usb_2` could still escape 0xFF and the bridge would not undo it; whether the CP2102N keeps that mode over IFC_ENABLE 0/1 is not known. Flow control left on by the `cp210x` driver is not cleared (SET_FLOW is not sent) | open | Task 7: start the bridge after `cp210x` and after `hb_rf_usb_2` had the device; check a frame with 0xFF bytes and a long transfer. Re-test after the fix: start after `hb_rf_usb_2` had the device and check the 0xFF bytes of the answers |
| O-13 | Transmit chunk size: the port uses the vendor driver's 11 bytes per URB, bmcond up to 1 024 (U-40) | open | Task 7: T-1 with a long request frame and T-4 (wake-ups); compare both sizes |
## 11. Sources
Which file each fact comes from. Read on 2026-12-28 unless noted. The licence of the port is GPL-2.0-or-later (ADR 0003, amendment).
| Source | Version | Licence | Used? | What it supplies |
| --- | --- | --- | --- | --- |
| bmcond `transport_eth.c`, `transport_eth.h` | `0734b98` (pin) | GPL-2.0-or-later | yes, base of the port | E-01, E-02, E-10 to E-15, E-17, E-20 to E-26, E-29, E-31; wait and backoff values; log texts |
| bmcond `transport_usb.c`, `transport_usb.h` | `0734b98` | GPL-2.0-or-later | yes, base of the port | U-20 to U-25, U-27, U-41, U-42, S-02 (ids), descriptor scan rule |
| bmcond `concentrator.c` (`run_raw_uart_shim`, `transport_reconnect`) and patches 0003 to 0005 | `0734b98` | GPL-2.0-or-later | yes | PTY shim (raw termios, link handling, write policy), reconnect loop, driver-detach option |
| bmcond `api.c`, `confgen.c`, `eq3_image.c`, `sources.c`, `copro_query.c`, `radio_dualcopro.c`, `transport_tcp.c`, `transport_uart.c`, `transport_rfnethm.c`, `hardware.c` | `0734b98` | GPL-2.0-or-later | only listed, nothing taken | out of scope (section 13) |
| `tostmann/RFNETHM`: `firmware/src/sink_hbrfeth.c`, `.h` | `9092276` | GPL-2.0-or-later | yes | command codes as `#define`s, handshake reply shape, 5 s and 1 s timers, `started` flag, resume rule (E-10, E-12, E-15, E-24, E-25, 6.4) |
| `tostmann/RFNETHM`: README, `docs/intro.md`, `docs/diagrams/hbrfeth_protocol.mmd` | `9092276` | GPL-2.0-or-later | read; the diagram's code list is stale (6.4) | UDP port 3008, 1 Hz keep-alive, source port per attempt, mDNS name (not used) |
| piVCCU `kernel/hb_rf_eth.c` | `f0d1441` | file header "GPL v2 or any later version" | yes, preferred source (section 14) | E-05, E-10, E-14 to E-17, E-21, E-23 to E-25, D-1 to D-9 |
| piVCCU `kernel/hb_rf_usb_2.c` | `f0d1441` | same header | yes, preferred source (section 14) | U-23 to U-26 (latch form A), U-29, U-30 to U-34, U-40, D-12 to D-22, O-4 |
| piVCCU `kernel/generic_raw_uart.c` | `f0d1441` | same header | yes | when the vendor driver sends reset and start (E-22, E-14), 11-byte chunking (U-40) |
| Linux `drivers/usb/core/devio.c` (`usbdev_poll`) | master, 2026-12-28 | GPL-2.0 (kernel) | read for facts | U-41, O-8 |
| `.kiro/specs/openccu-lite-container/evidence/radio-pty-experiments.md` | 2026-12-28 | project | yes | P-03 to P-07 |
| `tests/fake-radio.py`, `tests/smoke-radio.sh` | in repo | project | read | acceptance suite, 6.4 |
| Board files `alexreinert/PCB`, FHEMWiki, `alexreinert/HB-RF-ETH` README, `mik3y/usb-serial-for-android` | earlier steps | CC BY-NC-SA, wiki, MIT | yes | U-01 to U-05, U-03, E-28, former U-20 to U-26 values (now confirmed or replaced) |
| Silicon Labs AN571, AN223; firmware source of the real HB-RF-ETH (`alexreinert/HB-RF-ETH`, other than its README) | | | not available / not read | would settle the remainder of O-1 and O-2 |
Licence consequence. The port is based on bmcond, so it is GPL-2.0-or-later with bmcond's copyright notice. Following piVCCU as the preferred source (section 14) takes over
values and behaviour, which are not code. Two items follow piVCCU code structure closely (D-18 the configuration offsets); they are small, and the port writes them
in Go from the described byte layout. The headers of all three read piVCCU files say "version 2 or (at your option) any later version" and carry no SPDX line, so even derived
code can stay GPL-2.0-or-later. GPL-2.0-only would apply only if a file without "or later" were taken; the piVCCU README says "GPLv2" for the kernel folder, so the ADR's remark is the cautious reading. The user decides which reading the NOTICE uses.
## 12. Fact register
87 numbered facts (S, M, P, U, E rows). A fact with two tags counts under both. The tag of a row is read from its last column; rows whose source is written as plain text (computed values, the E-03 vectors) count under none.
| Tag | Facts |
| --- | ---: |
| `[BMC]` bmcond at the pin | 34 |
| `[RFN]` RFNETHM | 16 |
| `[PIV]` piVCCU kernel modules | 37 |
| `[HW]` open hardware files | 6 |
| `[KERN]` kernel UAPI, man pages, `devio.c` | 8 |
| `[MIT]` MIT-licensed driver source | 1 |
| `[WEB]` public pages | 3 |
| `[OWN]` project documents and measurements | 26 |
| `[EXP]` own experiment | 4 |
| `[DEC]` decision in this spec | 19 |
Facts that rest on a single source: see the rows tagged only `[PIV]` or only `[BMC]` in U-21 to U-34 and E-10 to E-25. All sources are listed in section 11, the differences between bmcond and piVCCU in section 14.
## 13. bmcond compared with this spec (step 1b)
### 13.1 What bmcond does that the first draft missed, and the port needs
| # | Item | Where |
| --- | --- | --- |
| 1 | Handshake reply byte 3 is a sequence mirror, byte 4 the box endpoint id; E is stored and sent again | E-10 |
| 2 | Command 5 after every handshake, command 4 only at the first connect, command 4 followed by 100 ms | E-14, E-15, E-22 |
| 3 | Keep-alive is sent by the host every second also during data; loss at 5 s; reconnect every 500 ms | E-23 to E-25 |
| 4 | One sequence counter for all datagrams | E-05 |
| 5 | bmcond's SET_MHS and SET_FLOW are not needed (the vendor driver omits them); the vendor driver's EMBED_EVENTS and its escape parser are **not** usable on the HB-RF-USB-2: they lost bytes (Task 7, 2026-12-30) | U-21, U-24, U-29, 5.4 |
| 6 | Reset decided by chip type, polarity from the chip configuration; a failed pulse is not fatal; failing setup requests end the attempt | U-31 to U-34 |
| 7 | A kernel driver the bridge detached is attached again on close | U-44 |
| 8 | Socket buffer 2 048 bytes; payload limits from the vendor driver | E-17, U-40 |
| 9 | Errors: IN "no device" or "pipe" means reconnect; a timeout is not an error; OUT timeout is retried | U-41, U-42 |
| 10 | `SIGINT` and `SIGTERM` stop the loop (it wakes at least once a second); the link is removed at exit | S-08, P-06 |
| 11 | The vendor driver's PURGE and IFC_ENABLE 0 on stop | U-44 |
### 13.2 What bmcond does and the port deliberately does not
| # | bmcond behaviour | Port | Reason |
| --- | --- | --- | --- |
| 1 | HTTP API on port 9126 (`api.c`), JSON, capture file (`-C`), `BMCOND_*` variables, `sources.json` | none | scope of ADR 0003: no HTTP API, no listening socket (smoke F) |
| 2 | Inline flashing of the module, `eq3_image.c`, the flash-busy file `/var/run/bmcd-flash-busy` | none | scope: no flashing |
| 3 | mDNS and discovery (`transport_usb_discover`, `sources.c`) | none | scope: no mDNS |
| 4 | `confgen.c`, `copro_query.c`, `hw_identify`, `boot_to_app`, `radio_dualcopro.c`, HMID, serial and firmware defaults | none | scope: no config generation, the bridge is byte transparent |
| 5 | Transports TCP, UART, RFNETHM with its HTTP reset API (`transport_tcp.c`, `transport_uart.c`, `transport_rfnethm.c`) | none | only USB and ETH are in scope |
| 6 | FTDI HB-RF-USB v1 (`0403:6f70`) and the eQ-3 HmIP-RFUSB (`1b1f:c020`) quirk entries | none. The reset follows the chip type (U-33) | not in Requirement 3.1 |
| 7 | Stops both USB workers on an OUT error without telling the main loop | any lost transport goes to the supervisor | would leave a dead transport running (U-42) |
| 8 | Bytes sent while the link is down are queued in a socket pair | discarded | M-03, E-31 |
| 9 | Reconnect delay doubling to 30 s for the shim; ETH doubling 500 ms to 5 s | 2 s fixed for USB, a fixed 500 ms for ETH (vendor driver) | faster recovery after re-plug (U-43), E-25 |
| 10 | Writes to a full PTY wait up to 2 s (`io_write_all`) | drop at once and count | the radio reader must not stall (M-02, P-07) |
| 11 | No holder descriptor for the slave: patch 0003 sleeps 50 ms on `EIO` | holder descriptor, event driven | zero wake-ups when idle (P-04) |
| 10 | Hard-coded reset polarity and VID:PID table for the reset | chip type and chip configuration (vendor driver) | U-31, U-33 |
| 11 | Unlimited retry of unknown IN errors every 10 ms | at most 100 in a row | no endless spin (U-42) |
## 14. bmcond compared with piVCCU (differences and what the spec follows)
Rule of the user (2026-12-28): piVCCU, whose kernel modules run in production, is the preferred source; bmcond is not assumed correct. Where they differ the spec follows piVCCU unless there is evidence against it.
Column "Port of piVCCU code?" says whether the port takes the fact as a value or behaviour written fresh (no), or whether it follows structure of piVCCU code closely enough that it counts as derived from it (yes, small). Licence: the headers of `hb_rf_eth.c`, `hb_rf_usb_2.c` and `generic_raw_uart.c` grant "version 2 or (at your option) any later version" and none has an SPDX line, so derived code could stay GPL-2.0-or-later, not only -only. The piVCCU README says "GPLv2" for the kernel folder, so the cautious reading (-only) is the user's call and is only forced if a "yes, small" item is kept and the user wants that reading.
| # | Fact | bmcond | piVCCU | Spec follows | Why | Port of piVCCU code? |
| --- | --- | --- | --- | --- | --- | --- |
| D-1 | Handshake reply check | length at least 7, bytes 0 and 2 | length exactly 7, bytes 0, 2, and byte 3 = request sequence | piVCCU | production code; the fake box must be fixed (6.4) | no, a check of four values |
| D-2 | Handshake wait | 500 ms | 50 ms deadline, 100 ms socket timeout | bmcond | evidence: 267 ms p99.9 round trip over WLAN, box may be an RFNETHM | no |
| D-3 | Sequence byte | 0 for control, own counter for data | one counter for everything, first value 1 | piVCCU | production code; box mirrors only the handshake one | no |
| D-4 | Order of commands 4 and 5 | 5, then 4 | 4 at connect, 5 when a user opens the device, the user's own reset after that | bmcond (equal to piVCCU in effect) | in production the reset comes after 5; `[RFN]` drops data before 5 | no |
| D-5 | Command 5 after reconnect | sent | not sent | bmcond | `[RFN]` requires it and it is idempotent there; real box not known (O-1) | no |
| D-6 | Command 4 after reconnect | not sent | not sent (only on connect and on user request) | both | | no |
| D-7 | Reconnect delay (ETH) | 500 ms doubling to 5 s | fixed 500 ms | piVCCU | production code; the load of an attempt is one datagram | no |
| D-8 | Liveness datagrams | any valid datagram | command 2 and 7 only | piVCCU | production code | no |
| D-9 | Largest host payload | 1 024 | 1 468 | piVCCU | production code | no |
| D-10 | Box address | name, resolved each attempt, port from the command line | dotted IPv4 only, port 3008 | bmcond | `OPENCCU_RADIO=eth:HOST[:PORT]` (S-01) needs names and ports | no |
| D-11 | Cmd 3 (LED) and cmd 6 | not sent | sent for LEDs and when the last user closes | bmcond | scope (no LED control); the bridge has no per-user open | no |
| D-12 | Latch write | type 0x41, `wIndex` interface, 2 data bytes | type 0x40, `wIndex` = state<<8 or mask, no data | piVCCU, bmcond form as fallback | production code, agrees with the public pyusb example | no, a request layout |
| D-13 | SET_MHS and SET_FLOW | sent | not sent | piVCCU | RTS/DTR not wired; fewer requests | no |
| D-14 | EMBED_EVENTS and the escape parser | not sent, no parser | sent, parser in `process_read_urb` | **bmcond** (changed after Task 7, 2026-12-30) | On the HB-RF-USB-2 the chip sends a data 0xFF unescaped, so the parser dropped bytes (1.5 % of the answers); bmcond lost nothing. The embedded events also woke the bridge without data (538 against 11 wake-ups per second, probable cause). Lost: the log of UART line errors and the chip state guarantee of O-12 | no |
| D-15 | PURGE | at start | at stop | both | harmless at start, useful at stop | no |
| D-16 | Setup order | IFC_ENABLE, MHS, LINE_CTL, FLOW, BAUDRATE, PURGE | LINE_CTL, BAUDRATE, IFC_ENABLE (EMBED_EVENTS dropped, D-14) | piVCCU | production code | no |
| D-17 | Reset timing | 50 ms hold, 200 ms wait | 50 ms hold, 50 ms wait | piVCCU | bmcond's 150 ms figure is an unmeasured comment; Task 7 measures (O-5) | no |
| D-18 | Reset polarity | fixed active high | read from the chip configuration | piVCCU | production code; some boards invert | yes, small: offsets 586/587 and the config read follow `hb_rf_usb_2_probe` |
| D-19 | Which chips reset | table of four ids | chip type 0x20 to 0x22 | piVCCU | production code | no |
| D-20 | Device authenticity check (manufacturer hash, signature) | none | done, enforced for `8d81`, `8d91`, `8e4a` | bmcond (not ported) | not needed to move bytes; user to confirm (O-4) | not ported |
| D-21 | TX chunk | up to 1 024 bytes | 11 bytes, next after completion | piVCCU | production code; one constant, Task 7 compares (O-13) | no |
| D-22 | IN buffer and URBs | 512 byte reads | one 256 byte URB, resubmitted at once | piVCCU | production code | no |
| D-23 | URB errors | IN: no device or pipe means reconnect, others retried; OUT: error stops workers silently | status ignored, resubmit; disconnect callback ends it | spec rule U-41/U-42 | usbfs has no disconnect callback, so errors and `POLLHUP` must carry that role | no |
| D-24 | Stall handling | pipe error means reconnect | no clear-halt either | both | | no |
| D-25 | Shutdown | releases interface, re-attaches a driver it detached | purge, IFC_ENABLE 0, kill URBs | union | | no |
| D-26 | Bytes written during an outage | queued in a socket pair, sent after reconnect | queue of 32 entries; the sender keeps sending into a missing socket (logs an error) | neither: discarded (E-31) | stale commands must not reach the module | no |
| D-27 | Thread priority | none | FIFO real-time class for both ETH threads | open (O-9) | design section 12 says measure first | no |
| D-28 | PTY | `openpty`, raw termios, link by symlink, master in a select loop | char device `/dev/raw-uart` of the kernel with its own open count, reset ioctl and rx buffer | bmcond shim and the spec's experiments | piVCCU has no PTY; the interface to hmipserver is the PTY | not applicable |

## 15. User decisions after step 1b (2026-12-28)
* O-9 / D-27, priority: the bridge gets a mechanism to raise its priority (piVCCU uses a real-time FIFO class
  for a reason), without capabilities: use what the engine grants (RLIMIT_RTPRIO for SCHED_FIFO, RLIMIT_NICE for
  a lower nice value), fall back cleanly with a log line, document the engine settings. Task 7 measures with and
  without it. Check whether the host kernel has `CONFIG_RT_GROUP_SCHED` (then the container cgroup also needs an
  RT runtime budget).
* Priority, combined approach (user, 2026-12-28), in addition to the bridge's own mechanism above:
  (a) the whole container gets a higher CPU weight than other containers (cgroup v2 `cpu.weight`, set in the
  host unit: Quadlet/kube, Podman `--cpu-shares`, Compose `cpu_shares`; check how it works with `podman kube play`),
  and (b) inside the container every process except the bridge starts with a raised nice value from its s6 run
  script (raising nice needs no privilege), so the bridge wins inside the cgroup without any grant. Suggested
  order for step 2 to confirm: bridge (nice 0, or real-time if granted) > hmipserver (it handles every frame) >
  occulited, lighttpd > Homematic Manager (the existing nice 10 of Task 17). Task 7 measures the effect.
* O-4 / D-20, device authenticity check: not ported (agreed).
* O-11 / D-11, LEDs: in scope. The user switches the module LEDs off today and wants to keep that; at least on and
  off (GPIO.1 to 3 on USB, command 3 on ETH, as the vendor driver does). Whether occulited's status LED
  patterns drive them is decided in step 2.

### 15.1 Facts from the target host (pi-home, read-only check, 2026-12-28)
* Kernel 6.18.65+rpt-rpi-2712: `CONFIG_RT_GROUP_SCHED` is **not set**, `CONFIG_FAIR_GROUP_SCHED=y`,
  `CONFIG_CFS_BANDWIDTH=y`, `CONFIG_SCHED_AUTOGROUP=y`; `kernel.sched_rt_runtime_us` = 950000 (global RT throttling
  at 95 %). So SCHED_FIFO allowed by RLIMIT_RTPRIO needs no RT budget for the container cgroup on this host.
* cgroup v2 controllers at the root: `cpuset cpu io pids`.
* The containers of a `podman kube play` pod do **not** run in the Quadlet unit's cgroup
  (`/system.slice/ccu.service`, which holds only the service side) but under
  `/machine.slice/machine-libpod_pod_<pod id>.slice/libpod-<ctr id>.scope/container`. A `CPUWeight=` in the
  `.kube` unit therefore does not reach the CCU's processes. The weight that competes with other containers is the
  one of the pod slice (`machine-libpod_pod_*.slice`) under `machine.slice`; all are 100 today. Step 2 must find how
  to set it with kube play (pod-level resources, annotations, or a systemd drop-in for the slice) and with Compose.
## 16. Decisions of step 2 (2026-12-29)
### 16.1 LEDs (O-11, D-11)
* The LEDs are a static setting of the bridge, `--leds on|off`, set in the image by `OPENCCU_RADIO_LEDS`. Unset writes nothing.
  occulited's status LED does not drive the module LEDs in the container and has no hook the bridge could serve: its `Probe` stands down
  for `Root.Container() != ""`, its writes go to `/sys/class/leds/rpi_rf_mod:*` (which the container does not have), and patch 0005 drops the
  routes `/led` and `/leds`. Evidence with file and function names: [evidence/task12-step2.md](../evidence/task12-step2.md), section "LEDs".
* USB (U-05 is replaced): GPIO.1 red, GPIO.2 green, GPIO.3 blue, latch mask 0x0E, a set line is a lit LED. `on` writes state 0x06 (red and green lit,
  blue dark, the state of the vendor stack after start: `gpio_value` 0x03 shifted by one), `off` writes state 0x00. Form A has `wIndex` 0x060E and
  0x000E, form B has the data `0E 06` and `0E 00`. The write comes after the reset pulse and after every reopen, with the latch form that worked for
  the pulse. Chip type 0x02 has no LED lines.
* ETH (E-13 is replaced): command 3 with one payload byte, bit 0 red, bit 1 green, bit 2 blue. `on` sends 0x03, `off` 0x00. It goes out after command 5 and
  after the command 4 wait, on every handshake. A real box was not available: whether the box lights an LED on a set bit is taken from piVCCU, not tested.
### 16.2 USB transport
* The USB transport is `internal/usb`. The `Device` and `Bus` interfaces hide usbfs; `usbfs_linux.go` is the only file with `unsafe`. The wait is one
  `ppoll` on the node and a wake pipe (arm64 has no `poll`), no timeout.
* Control transfers: a stall (EPIPE) is "refused" (this is how the wrong latch form shows), only ENODEV, ESHUTDOWN and EPROTO mean "gone". For URBs EPIPE
  also means "gone" (U-41).
* The chip type and the configuration are read after the claim and before the UART setup, as the vendor probe does before its init. A failing type read assumes
  a CP2102N with normal polarity (U-31); an unknown type fails the attempt (U-33).
* A write from the PTY side queues up to 4 KiB for the OUT endpoint, which sends 11 bytes at a time. A full queue blocks the writer (a UART is as slow);
  a lost link releases it with an error and the supervisor counts the drop.
* The USB message for a failed attempt starts with `usb VID:PID:` and for no match reads `not found / no permission (reason)`, where the reason is
  the missing `/dev/bus/usb`, the open error, or the number of nodes scanned.

### 16.3 Image integration and priority
* Names: the s6 service is `radio-bridge` (renamed from `bmcond` on 2026-12-29; occulited's service list is our patch 0003); `OPENCCU_RADIO_BRIDGE` = `rfbridge` (default) or `bmcond`, a development switch for the hardware comparison, not in the user docs; `OPENCCU_RADIO_LEDS`, `_STATS_INTERVAL`,
  `_RTPRIO`, `_NICE`; level from `OPENCCU_LOG_LEVEL_BRIDGE`. Log files of the bridge rotate at 5,000,000 bytes, 10 files, in `/log/radio-bridge`.
* Priority without capabilities (D-priority): `SCHED_FIFO` if `RLIMIT_RTPRIO` > 0, else a lower nice if `RLIMIT_NICE` allows, else nothing; one log line. Nice order in
  the image: bridge 0, java 3, occulited 5, lighttpd 5, hmm 10 (user decision: every process except the bridge gets a raised nice value).
* Ulimits (tested 2026-12-29 on podman 5.7.0, rootless): `podman run --ulimit rtprio=10:10` fails at start when the hard limit of the host user is 0. `kube play` has no
  ulimit option; the pod annotation `io.podman.annotations.ulimit` applies (tested with `nofile`). Quadlet `.container` has `Ulimit=`, `.pod` has not. Details in
  [evidence/task12-step2.md](../evidence/task12-step2.md).
* Trace level logs every chunk between PTY and radio as hex (first 64 bytes), so frame dumps exist (user request 4, 2026-12-29).
* The ETH emulator was corrected (handshake reply `[2, S, B]`, data dropped before command 5, command 6, command 3 logged); bmcond passes it too.

## 17. Loop endpoint for the shared BidCos-RF and HmIP mode (Task 25, stage 1)
Code: `rfbridge/internal/loop`. Sources of the behaviour: `notes/eq3-char-loop-userspace-investigation.md`, section 2 (eq3_char_loop, with lines), and
`notes/task25-stage0-spike.md`. This section replaces the draft wire format of stage 0; the header of `patches/eq3/0001-*.patch` carries the same text.
### 17.1 Switch and processes
* Off by default. `--loop-socket=PATH` turns it on; `--loop-links=DIR` (default: the directory of `--raw-uart`) says where the slave links go. Without the flag
  rfbridge behaves as before. `--loop-links` alone is a usage error.
* In loop mode rfbridge serves the raw PTY (`raw-uart`, for multimacd's coprocessor side) and the loop socket next to each other. multimacd (patched, `Loop Master
  Device = unix:PATH`) connects once per slave device; rfd and HMIPServer open the links.
* The socket is `SOCK_SEQPACKET`, mode 0600. A stale socket file at the path is replaced; any other file there stops the start (exit 1). The link directory must exist.
### 17.2 Wire format (settled; answers open point 4 of the spike)
One message per `sendmsg`, first byte the type, then the payload. Integers are in host byte order (both ends run on the same machine). The largest message is 1025 bytes.
| Type | Direction | Payload | Replaces |
| --- | --- | --- | --- |
| `C` | multimacd to master | slave name, 1 to 63 bytes, letters, digits, `_`, `-`, `.`, not starting with `.`; no NUL | `ioctl(IOCSCREATESLAVE)` (63 bytes as in `eq3loop_ioctl_ctrl`) |
| `R` | master to multimacd | int32 errno, 0 = created; the only answer to `C` | the ioctl result |
| `E` | master to multimacd | uint32: 1 opened, 2 closed, 0x8000 slave is open | `ioctl(IOCGEVENTS)` and `POLLPRI` |
| `D` | both ways | 1 to 1024 bytes | `read()` and `write()` of the device |
Reasons: the type byte keeps one socket per slave (a second control socket would need two connections and ordering between them); 1024 is `BUFSIZE` of
eq3_char_loop and the size of multimacd's buffers; one extra byte per message is the only cost. A name is a file name in the link directory, hence the character set.
Errors in `R`: `EINVAL` bad name, `EBUSY` name in use, `EMFILE` all 4 channels in use (eq3loop answers `EINVAL` for this; `EMFILE` makes the log line clear),
`EEXIST` a file that is not a link is at the link path, `EIO` PTY, link or inotify failure. After an error reply the connection is closed.
The first message must be `C`, within 5 s (a connection that says nothing is closed). Afterwards only `D` of 1 to 1024 bytes is valid from multimacd; anything else
(unknown type, `E`, a second `C`, a `D` above 1024) is logged, counted as an error and ends the connection.
Open item for the final patch (stage 2): multimacd reads a `D` into the free part of its 1024-byte buffer and treats a larger message as invalid. A read of the
device would return a short count. The patch must give the thread a buffer of bufLength + 1024 bytes, or the master would have to know multimacd's fill level.
### 17.3 Behaviour (what eq3_char_loop does, and what a PTY does instead)
| eq3_char_loop (investigation, section 2) | Loop endpoint |
| --- | --- |
| up to 4 channels, `EINVAL` when full | 4 connections; the fifth gets `EMFILE` |
| one master fd per slave, node removed when the master closes | one connection per slave; PTY, link and inotify watch go with the connection |
| slave open/close counted by the driver (one open at a time, a second open gets `EBUSY`) | inotify (`IN_OPEN`, `IN_CLOSE_*`) on the pts node counts the openers. A PTY cannot refuse a second opener: it is allowed, logged as a warning, and both share one stream. `E` is sent only for 0 to 1 and 1 to 0 |
| events are bits that stay set until `IOCGEVENTS` reads them | the bits are kept until an `E` is sent; transitions that happen before that make one message (an open/close storm of 1000 pairs gives few messages, the last one has the right state) |
| state bit 15 while the slave is open | `0x8000` in every `E` while at least one opener is left |
| the master-to-slave buffer is reset at an open (`eq3loop_open_slave`, 933) | `TCIFLUSH` on the slave at the 0 to 1 transition, before the event is queued. The pty driver also drops bytes that are in flight towards the master in that instant: a client that writes in the same microsecond as it opens can lose its first bytes. The slave-to-master side is not reset, as in the module |
| buffers of 1023 usable bytes per direction, a full buffer blocks the slave writer, a write that does not fit fails | the PTY queue (about 4 KiB, up to 20 KiB in flight) is the buffer. multimacd to slave never blocks: what does not fit is dropped, counted (`drops`, `drop_bytes`) and logged at most once a second. A full slave-to-master direction blocks the client's write, like the module |
| master write works without a slave; the data is dropped at the next open | same (written, flushed at the next open) |
| the event is delivered before data that the opener writes | the data path applies the queued inotify events and sends the pending `E` before it sends a `D` (test `TestOpenComesBeforeData`) |
| client killed with the slave open: the close of the file is the event | same: inotify reports the release, no special case (test with a killed `sleep`) |
| master closes: v1.6 hangs up all slave connections for good (`ENODEV`, `POLLERR|POLLHUP`) | the PTY master is closed: clients get hang-up (`read()` returns 0 or `EIO`, `POLLHUP`), the link is removed, the name is free again. Clients must reopen. rfd treats `read()==0` as "not connected" (investigation, section 2) |
| no module reset in the driver | none either (see 17.4) |
Inotify on devpts works for an unprivileged user inside a container (spike, point 3; the unit tests run it as uid 1000 without capabilities).
### 17.4 Reconnect and chain restart (Task 25 decision 3)
* The shared mode keeps the module state in multimacd (coprocessor initialisation, keys, adapter sessions). A reconnect of the transport (USB loss, ETH loss) resets
  the module, so multimacd and its clients no longer match it.
* In loop mode `rfbridge` stops with **exit status 75** as soon as the transport has been reopened after a loss (`bridge.Config.OnReconnect`). It first closes the loop
  sockets and hangs up the slaves (the same shutdown as for SIGTERM), so multimacd sees the end of the connection, rfd and HMIPServer see a hang-up. The log has one
  warning line and `rfbridge stopped for a chain restart`. SIGTERM and SIGINT still give status 0, an error gives 1, a usage error 2.
* Why at the reconnect and not at the loss: during an outage the chain would restart into a module that is not there. At the reconnect the module has just been reset
  and the chain starts from a clean state. While the module is away the bridge keeps the PTYs and the loop endpoint up and discards writes, as it does today.
* Without the flag nothing changes: a reconnect is only counted (`reconnects=`) and HMIPServer carries on.
* What stage 2 must do in s6: the services `radio-bridge`, `multimacd`, `rfd` and HMIPServer must restart together when `radio-bridge` ends. Status 75 is not an error to
  report louder than the others; the `finish` script of `radio-bridge` can simply exit. Dependencies in s6-rc do not restart dependents by themselves, so either
  (a) `multimacd` ends when its socket closes (the patched thread stops; to be checked: whether the process exits) and its `finish` script brings rfd and HMIPServer down, or
  (b) the `finish` script of `radio-bridge` runs `s6-svc -t` or `-r` on the dependants. The test for it belongs to the smoke test of stage 2 (`fake-radio.py --dual`
  muted for more than the 5 s loss time, then answering again).
### 17.5 Logging, counters, priority
* Levels as the rest of the bridge: info for create, open, close and shutdown; warn for refusals, protocol errors, drops and a second opener; debug for each `E` message;
  trace dumps every chunk as hex (first 64 bytes), `loop: NAME: slave->mmd N bytes: ...` and `mmd->slave`.
* The periodic `stats` line gets one group per channel, appended only in loop mode: `loop[mmd_hmip] to_mmd_frames= to_mmd_bytes= to_slave_frames= to_slave_bytes= opens= closes=
  drops= drop_bytes= errors=`. `to_mmd` is slave to multimacd. The counters survive a channel that ended.
* Priority: the I/O goroutines of the endpoint (socket reader, PTY reader, inotify wait, event sender) call the same `Pin` as the bridge threads, so they run with the granted
  `SCHED_FIFO` (default 10) or nice value. In the stage 1 check of the spike's setup the log shows
  `priority: SCHED_FIFO 10` with `--ulimit rtprio=99:99`.
### 17.6 Edge cases of spike open point 5 and where they are tested (`internal/loop/loop_test.go`)
| Case | Test |
| --- | --- |
| client dies with the slave open | `TestClientKilledWithSlaveOpen` |
| second opener | `TestSecondOpener` |
| open/close storm | `TestOpenCloseStorm` (1000 pairs) |
| flush at 0 to 1 (and none at 1 to 2) | `TestFlushAtZeroToOne` |
| full PTY | `TestFullPTYDropsAndKeepsWorking` |
| master disconnects | `TestMasterDisconnectHangsUpSlave`, `TestStopRemovesEverything`, `TestPartnerOfOtherChannelUnaffected` |
| 4 channel limit, bad names, duplicate name | `TestChannelLimit`, `TestCreateErrors`, `TestExistingFileAtLinkIsRefused` |
| protocol violations, message size | `TestInvalidMessagesEndTheConnection`, `TestDataBeyondMaxIsAProtocolError`, `TestFirstMessageMustBeCreate` |
| handshake timeout (fake clock) | `TestHandshakeTimeout` |
| process level: start, stop, status 75 after a reconnect | `cmd/rfbridge` `TestLoopModeServesAndStops`, `TestLoopModeReconnectExits75` (about 7 s), `TestLoopModeSocketErrorIsFatal` |

## 18. Shared module: services and plan (Task 25, stage 2)
Code: `image/usr/libexec/openccu-container/{multimacd,rfd,hmipserver,radio-bridge,prepare,logger}.sh`, `image/etc/s6-overlay/s6-rc.d/{multimacd,rfd,*-log,radio-bridge/finish}`,
`patches/eq3/`, `patches/occulited/0015-*`.
### 18.1 Services and dependencies
`OPENCCU_RADIO_MODE=hmip|shared` (default `hmip`; any other value stops the container, naming the variable). In `shared` mode `radio-bridge` runs with `--loop-socket=/run/openccu/mmd.sock
--loop-links=/run/openccu`. New longruns `multimacd` and `rfd`, each with a `-log` service and a `-pipeline` bundle entry as `radio-bridge`. Dependencies: `multimacd` after `radio-bridge`,
`rfd` after `multimacd`, `hmipserver` after `radio-bridge`, `occulited`, `multimacd`, `rfd`. In `hmip` mode the four new services end with `exec s6-svc -Od .`, print nothing and
create no `/log/multimacd` or `/log/rfd`, so the process list and `/log` listing stay as before (four idle `s6-supervise` processes are new).
### 18.2 State marker and the plan
`occulited radio run` probes the raw PTY, so it must run while nothing else holds it. In `shared` mode `multimacd.sh` runs it (after the PTY and the loop socket exist), `rfd.sh` and
`hmipserver.sh` only `radio prep`. `/run/openccu/multimacd.state` is `starting`, `ready` or `unused`. `ready` is written by a helper once `/var/status/multimacd.status` holds the
multimacd pid and both links exist. `unused` means the plan needs no multimacd (the service then stays down). `rfd.sh` and `hmipserver.sh` wait up to 120 s for `ready` or `unused`,
then exit 1 and s6 retries. Without a module in the plan `multimacd.sh` waits 10 s and exits 1.
### 18.3 Chain restart
`radio-bridge/finish` (shared mode, any exit, so 75 after a reconnect too) removes the marker and sends `s6-svc -t` to `multimacd`. `multimacd/finish` removes the marker and sends `-t` to
`rfd` and `hmipserver`. The services stay wanted up, so s6 starts all four again in dependency order. A `multimacd` crash restarts `rfd` and HMIPServer too, because their slave connections are
hung up. In the `unused` state nothing restarts (the service is down).
### 18.4 Nice order and rtprio
bridge 0, `multimacd` 1, `rfd` 2, java 3, `occulited` and lighttpd 5, hmm 10. `multimacd` follows the bridge in the data path; `rfd`'s BidCos answer windows are tighter than HMIPServer's. All values are
positive, so no capability is needed. `multimacd` asks for `SCHED_RR`; patch 0002 uses `RLIMIT_RTPRIO` as the top (10, 8, 7, 5, 1). `prepare.sh` refuses `shared` when the soft limit
(`Max realtime priority` in `/proc/self/limits`, `unlimited` counts) is below 10, when `OPENCCU_RADIO=none`, or (until 2026-12-30) when the bridge was `bmcond`; that case went with bmcond.
### 18.5 Config paths
Templates and rendering as openccu-lite: `/var/etc/multimacd.conf` (`Coprocessor Device Path` = the raw PTY, `Loop Master Device = unix:/run/openccu/mmd.sock`), `/var/etc/rfd.conf` from the persistent
`/data/etc/config/rfd.conf` (`ComPortFile = /run/openccu/mmd_bidcos`), `/var/etc/crRFD.conf`. Persistent: `/etc/config/{rfd.conf,keys,ids,rfd/}`. The commands are `multimacd -f ... -c -l N` and `rfd -f ... -c -l N` (`-c`: log to the console).
multimacd finds rfd by `Bidcos Exe Pattern` (`*/bin/rfd`), not by a command line pattern, so the argument order of rfd does not matter.
### 18.6 occulited patch 0015
Env `OCCULITED_RADIO_SHARED=1` selects the shared plan (HmRF and HmIP on the one module, `Multimacd.Run`, `Plan.LinkDir`, extra s6 names `multimacd` and `rfd`). `OCCULITED_RADIO_CARRIER`
(`HB-RF-USB-2@rfbridge`, `HB-RF-ETH@rfbridge`) replaces the device type `HB-RF-ETH@bmcond` of patch 0009 in the detection (also in `hmip` mode, which fixes the Via text). `plan.json` and `modules.json`
carry the decision (`link_dir`, `container_shared`). Patches 0001 to 0014 are unchanged.
### 18.7 Open points for the hardware test
* Reply to HmIpStack command 0x19: not found in published sources; HMIPServer's full start is unconfirmed.
* A BidCos device switching, AES if the device uses it, latency of both protocols, flush item (b).
* Chain restart on unplugging the module and on an ETH loss; the 120 s wait and the 10 s retry of `multimacd.sh` with a real module.
## 19. Loop endpoint: events for an open that multimacd never saw (Task 25 fixes, 2026-12-30)
Hardware (stage 3): `Subsystem 1 refusing upstream disconnect. Client mismatch.` three times while HMIPServer opened and closed `mmd_hmip` at its start.
Cause, from multimacd's `UpstreamCharConnection::ThreadFunction` and `Subsystem::UpstreamDisconnect`: on an `E` message with the close bit and the state
closed, multimacd calls `UpstreamDisconnect(this)`; `UpstreamDisconnect` logs the warning when the sink is not the caller's, that is when multimacd never
connected. That happens when the bridge sends an `E` with both bits (opened and closed, state closed) because the open and the close came before the sender
ran: multimacd then handles the close first, and skips the open because the state is closed. The kernel module has the same coalescing; the warning is harmless
(no state changes). Change in `rfbridge/internal/loop`: the sender sends no `E` when multimacd was last told "closed" and the pending bits are an opened and a closed
with the state closed (`reported`, `held`). If the client wrote bytes in that short session, the data path still sends the pair before the bytes, as before, so
the order open, data, close stays visible (`TestOpenComesBeforeData`). A close and a new open before the sender runs (state open) is unchanged: multimacd logs
`refusing upstream connect. Already connected` for it; not seen on hardware. Test: `TestOpenAndCloseBeforeReportIsSilent`.
`FastMacResponder could not set port priority: Inappropriate ioctl for device`: `FastMacResponder::Start` opens the coprocessor device and calls the ioctl
`MXS_AUART_IOCSPRIORITY` of the i.MX serial driver; a PTY answers `ENOTTY`. The code ignores the result (`//return false`), the thread starts, and the priority is a
latency hint of that driver. Harmless; documented in `docs/radio.md`, no patch.
