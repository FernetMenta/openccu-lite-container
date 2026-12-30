# Task 12, step 1b: check of .kiro/specs/openccu-lite-container/designs/radio-protocol.md against the sources
Date 2026-12-28. Result is in [../designs/radio-protocol.md](../designs/radio-protocol.md); this file records how it was checked.

## Sources read
| Source | Version | Used |
| --- | --- | --- |
| bmcond `transport_eth.c/.h`, `transport_usb.c/.h`, `concentrator.c` (shim, reconnect), project patches 0003 to 0005 | `0734b98` (build/bmcond-src, equals the pin) | yes |
| tostmann/RFNETHM `firmware/src/sink_hbrfeth.c/.h`, README, `docs/intro.md`, `docs/diagrams/hbrfeth_protocol.mmd` | `9092276` (cloned to /tmp) | yes. It is an ESP32 re-implementation of the box, not the real firmware |
| alexreinert/piVCCU `kernel/hb_rf_eth.c`, `hb_rf_usb_2.c`, `generic_raw_uart.c` | `f0d1441` (cloned to /tmp) | yes, preferred source by user guidance; facts, no code copied |
| Linux `drivers/usb/core/devio.c` `usbdev_poll` | master | yes (O-8) |
| AN571, AN223, firmware of the real HB-RF-ETH | | not available / not read |

## Licence
The three piVCCU files carry the header "either version 2 of the License, or (at your option) any later version" and no SPDX line; they declare `MODULE_LICENSE("GPL")`. The README says "GPLv2". So piVCCU code taken over would not by itself force GPL-2.0-only. The port needs no piVCCU code; two small items (EMBED_EVENTS parser, chip configuration offsets) follow piVCCU structure (spec section 14, D-14 and D-18).

## Open points
Settled: O-1 (codes, handshake, commands 4 and 5, keep-alive 1 s, loss 5 s, no ack, resume by endpoint id, payload sizes), O-3, O-5 (as piVCCU: 50/50), O-8 (usbfs poll: `POLLOUT` completion, `POLLHUP` gone, `POLLERR` released).
Narrowed: O-2 (two latch forms: vendor 0x40 with `wIndex` = state<<8|mask, bmcond 0x41 with two data bytes), O-4 (listed with signature check in the vendor driver).
Still open, hardware: O-1 residual (real box with non-zero endpoint id, data gating by command 5), O-2 (which form the device accepts), O-5 (shorter wait), O-6, O-7, O-8 (error codes on unplug), O-9, O-12, O-13.

## tests/fake-radio.py verdict (file not changed)
Command codes 0, 1, 2, 4, 5, 7 are right: identical in piVCCU, bmcond and the `#define T_*` lines of RFNETHM. The conflicting list came from a stale comment in RFNETHM's `hbrfeth_protocol.mmd`.
The fake needs fixing: handshake reply bytes 3 and 4 (should be the request sequence and the box endpoint id; it sends constant 7 and echoes the host's byte), no gating of data by command 5, no command 6. A strict client (piVCCU checks length 7 and byte 3) rejects the fake; bmcond accepts it.

## Corrections to the first draft
Handshake reply layout; SET_MHS and SET_FLOW (not sent by piVCCU); latch request type and layout; `POLLHUP` not `POLLERR` on disconnect; payload limits (1 468 / 1 496, not 512 / 65 000); reset wait 50 ms; reset polarity read from the chip; EMBED_EVENTS; the retry rule for ECONNREFUSED (no source, removed); command 5 after every handshake.
