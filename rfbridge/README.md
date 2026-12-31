# rfbridge

rfbridge connects one Homematic radio module to a pseudo terminal (PTY). HMIPServer opens the
PTY like a serial port. It is the radio transport of the openccu-lite container. Go, standard
library only, no cgo, static, GPL-2.0-or-later (see `LICENSE` and `COPYRIGHT`, which names the
origin of the code). It follows the behaviour of the piVCCU kernel modules. The protocol facts are
in `.kiro/specs/openccu-lite-container/designs/radio-protocol.md` of the repository, and comments
in the code name the fact ID (S, M, P, U, E, D).

Supported: HB-RF-USB-2 over usbfs (CP2102N, with the chip's reset line) and HB-RF-ETH over UDP, and
the module LEDs on both (`--leds`). `cmd/rfmeasure` is a separate small tool that measures either bridge
through the PTY and `/proc`.

## Build and test

```
cd rfbridge
go vet ./... && go test ./... && gofmt -l .
CGO_ENABLED=0 go build ./cmd/rfbridge
GOOS=linux GOARCH=arm64 CGO_ENABLED=0 go build ./cmd/rfbridge
```

`go test -race ./...` needs cgo and is a test-only job.

## Command line

```
rfbridge (-U VID:PID | -E HOST[:PORT]) [options]
```

| Option | Meaning |
| --- | --- |
| `-U VID:PID` | USB module, hex ids |
| `-E HOST[:PORT]` | HB-RF-ETH box, UDP, IPv4, default port 3008. The name is resolved at every attempt |
| `--raw-uart=PATH` | link to the PTY slave, default `/run/openccu/raw-uart`. An existing symlink is replaced, any other file stops the bridge with status 1 |
| `--usb-detach` | with `-U`: detach a kernel driver from the interface (off by default) |
| `--log-level=LEVEL` | `error`, `warn`, `info` (default), `debug`, `trace` |
| `--stats-interval=D` | period of the `stats` line, seconds or a duration like `30s`, default 60 s, 0 = off |
| `--leds=on\|off` | module LEDs; without the option nothing is written. USB: latch lines GPIO.1 to 3 after the reset pulse and after every reopen. ETH: command 3 after command 5. `on` lights red and green (the vendor stack's state after start), `off` clears all three |
| `--rt-prio=N` | wanted SCHED_FIFO priority if `RLIMIT_RTPRIO` allows it, default 10, 0 = never |
| `--nice=N` | wanted nice value if `RLIMIT_NICE` allows it, default -20 (as low as allowed) |
| `--loop-socket=PATH` | loop mode, off by default: serve the multimacd loop master protocol on a `SOCK_SEQPACKET` socket and give every slave multimacd creates a PTY link. After a reconnect of the module the bridge stops with status 75 so that the supervisor restarts the chain. Design: `radio-protocol.md` section 17 |
| `--loop-links=DIR` | directory of the slave links in loop mode, must exist, default the directory of `--raw-uart` |

Exactly one of `-U` and `-E` is required, otherwise the exit status is 2 with a usage text on stderr.
`-h` prints the usage and exits with 0.

## Logging and signals

One line per event on stderr: `LEVEL message`, no timestamp (s6-log adds it). `SIGUSR1` makes the
log one level more verbose, `SIGUSR2` one level less; the change is logged. `SIGTERM` and `SIGINT`
stop the bridge within one second with status 0 and remove the link.

At `info` the bridge logs state changes (`connect attempt`, `handshake OK`, `reconnect attempt`,
`reconnect OK`), the priority it got, and one `stats` line per interval and at exit:

```
stats frames_rx=.. bytes_rx=.. frames_tx=.. bytes_tx=.. resets=.. reconnects=.. errors=.. drops=.. drop_bytes=.. bad=.. handshake_us=min/avg/max urb_us=min/avg/max
```

`rx` is radio to PTY, `tx` is PTY to radio. `drops` counts writes that lost data (PTY full or radio
link down), `bad` counts datagrams dropped for length or CRC. The latencies are in microseconds,
`-` without data. Bytes written to the PTY while the radio link is down are discarded, never queued.

## Priority

The bridge raises the priority of its I/O threads as far as the container engine allows, without
capabilities: SCHED_FIFO if `RLIMIT_RTPRIO` is above 0 (priority `min(limit, --rt-prio)`), else a
lower nice value if `RLIMIT_NICE` allows it, else nothing. The result is one `priority:` line at
start. A refusal never stops the bridge.

## USB
`-U VID:PID` matches exactly that id and nothing else. The nodes `/dev/bus/usb/BBB/DDD` are scanned at every
attempt (no `/sys` needed); the uid needs read and write access to the node. When no device matches or none can be
opened the bridge logs `not found / no permission (reason)` and retries every 2 s: the message appears at the
first failure, again when the reason changes, and then at most every 30 s. A kernel driver bound to the interface
makes the attempt fail with its name, unless `--usb-detach` is given (then it is detached and attached again at exit).
Each open resets the module (50 ms assert, 50 ms wait) on a CP2102N; a CP2102 gets the UART setup only. A lost
device (unplug, stall, transfer error) ends the session and the supervisor reopens it. Bytes go out in chunks of 11.
After every failed attempt the bridge also reads `/sys/bus/usb/devices` (the host's list, also visible in a container). When the module is there
under another bus and device number than the node it last matched, seen twice in a row (2 s apart), it stops with status 76 (a container
cannot open that node and has to be created again). The number of the node comes from its device number, not from its path.

## rfmeasure
```
rfmeasure [--count N] [--interval D] [--request identify|sgtin|version] PATH
rfmeasure --proc PID --seconds N
```
The first form opens the PTY like hmipserver, sends one module request frame, times the whole answer frame and prints
min, p50, p95, p99 and max in microseconds (default 1000 requests 20 ms apart). The second form samples `/proc/PID`:
CPU ticks, context switches per second, threads, RSS and scheduler run delay, summed over all threads.

## Layout

| Path | Content |
| --- | --- |
| `cmd/rfbridge` | command line, signals, wiring |
| `internal/bridge` | supervisor: PTY pump, reconnect loop |
| `internal/eth` | datagram codec and HB-RF-ETH session |
| `internal/usb` | HB-RF-USB-2: usbfs (`usbfs_linux.go` is the only file with `unsafe`), descriptor parser, CP210x requests, open sequence, run loop |
| `cmd/rfmeasure` | measuring tool: T-1 round trip through a PTY, T-4 `/proc` sample |
| `internal/pty` | PTY master and raw slave, link |
| `internal/prio` | priority mechanism |
| `internal/logx`, `internal/stats`, `internal/clock` | log levels, counters, clock for tests |
