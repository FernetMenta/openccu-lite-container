# Task 25, stage 0 spike: Option A without hardware (2026-12-30)

Question: can a patched `multimacd` run against a user-space loop master, open the module through rfbridge's PTY, serve
`mmd_bidcos` and `mmd_hmip` PTY endpoints, and do the real `rfd` (and HMIPServer) come up on them, all as one unprivileged
uid, without capabilities and without kernel modules?

**Result: go for stage 1 to 3, with one new constraint (RLIMIT_RTPRIO 99) and one open item (a reply HMIPServer wants that the
fake radio cannot yet give).** Nothing was committed or staged. The production Pi was not touched.

## What was built

| Item | Where | Notes |
| --- | --- | --- |
| multimacd patch (draft) | `patches/eq3/0001-multimacd-loop-master-over-a-unix-socket.patch` (276 lines, `UpstreamCharConnection.cpp` and `.h`) | applies with `patch -p1` to the pinned OpenCCU-Base commit, builds in the repo's `eq3` stage without warnings (the stage fails on warnings) |
| Throw-away loop master | `.agents/tasks/task25-spike/loopmaster/main.go` (about 280 lines, Go standard library only) | Unix socket on one side, a PTY per slave on the other, `inotify` for open/close |
| Extended fake radio | `.agents/tasks/task25-spike/fake-radio.py` (copy of `tests/fake-radio.py`, new option `--dual`) | the original is unchanged |
| Round trip tool | `.agents/tasks/task25-spike/rtt/main.go` | |
| Run scripts | `run.sh` (host side), `inner.sh`, `more.sh`, `more-rtt.sh` in the same directory | logs in `logs/` |

### The patch (wire format)

`Loop Master Device = unix:<path>` selects the socket transport; anything else is opened as before. One `SOCK_SEQPACKET` message
is one type byte plus payload:

| Type | Direction | Payload | Replaces |
| --- | --- | --- | --- |
| `C` | multimacd to master | slave name | `ioctl(EQ3LOOP_IOCSCREATESLAVE)`; the master answers `R` and an int32 errno |
| `E` | master to multimacd | uint32, the bits of `IOCGEVENTS` (1 opened, 2 closed, 0x8000 slave is open) | `ioctl(EQ3LOOP_IOCGEVENTS)` and the `POLLPRI` test |
| `D` | both | data bytes | `read()` and `write()` on `/dev/eq3loop` |

The thread keeps the same event handling code for both transports (`slaveEvents`, `slaveOpen`, `ConsumeDownstreamBytes`). A
close of the socket by the master ends the thread, like a failed poll does today. One design choice to check with the user:
the type byte means data is not byte-identical to the device path (one extra byte per message). A stream socket plus a second
control socket would keep `read()`/`write()` untouched but needs two connections per slave. I chose the one-socket form because
the change stays small (the patch touches no other file). Not handled: Windows (`#ifdef WIN32` is dead code in this tree
anyway; the new function is inside `#ifndef WIN32` and the call in the thread is not, so a Windows build would fail).

## What ran

Host: amd64, Docker 29.8.1 (rootful daemon), image `openccu-lite-container:local` (the production image, unmodified). Only
the patched `multimacd` (`docker cp` from the `eq3` stage image) and the loop master were added, bind-mounted read-only.

```
# build, in the repo (BuildKit, patches/eq3/ copied into the stage; 40 s with warm caches)
BUILD_TARGET=eq3 IMAGE_TAG=spike-eq3:t25 PLATFORM=linux/amd64 build/scripts/build-local.sh single
docker create --name t25x spike-eq3:t25; docker cp t25x:/out/usr/bin/multimacd .agents/tasks/task25-spike/multimacd.patched
# loop master and tools
cd .agents/tasks/task25-spike/loopmaster && CGO_ENABLED=0 go build -o ../loopmaster.bin .
# run (the chain as uid 1000)
.agents/tasks/task25-spike/run.sh          # fake radio on the host, then:
docker run --rm --network=host --user 1000:1000 --cap-drop=ALL --security-opt no-new-privileges \
  --ulimit rtprio=99:99 --tmpfs /run:exec,uid=1000,gid=1000 --tmpfs /etc/config:uid=1000,gid=1000 \
  -v .agents/tasks/task25-spike:/spike:ro -e RADIO_PORT=<port> --entrypoint sh openccu-lite-container:local /spike/inner.sh
```

`inner.sh` starts, all as uid 1000: `rfbridge -E 127.0.0.1:<port> --raw-uart=/run/openccu/raw-uart`, the loop master
(`/run/openccu/mmd.sock`, links `/run/openccu/mmd_bidcos` and `mmd_hmip`), `multimacd -f ... -c -l 1` with
`Coprocessor Device Path = /run/openccu/raw-uart` and `Loop Master Device = unix:/run/openccu/mmd.sock`, then `rfd -c` with
`ComPortFile = /run/openccu/mmd_bidcos`, then HMIPServer (command line of `hmipserver.sh`, `Adapter.1.Port` and
`-Dgnu.io.rxtx.SerialPorts` on `/run/openccu/mmd_hmip`). No `--device`, no `/dev` bind, no capability, no kernel module.

## What worked

1. **Patched multimacd starts and creates both slaves** through the socket (`mmd_hmip`, `mmd_bidcos` appear as links to PTYs
   of the container's devpts; the loop master logs `created`). `multimacd.status` is written.
2. **DualCoPro init through rfbridge's PTY, all steps answered:**
   ```
   <Debug> C>: #0 COMMON Identify DualCoPro_App       <Info> Copro application running.
   <Info> Vapp=040412 Vbl=000000 Vhmos=000000          <Info> SGTIN=30 14 F7 11 A0 00 0E DA 89 94 A1 B2
   <Info> RF address=16753074                          <Info> Serial Number=EQ31234567       <Info> Timer= 4660
   <Debug> C<: #6 TRX GetDutyCycle   (every 10 s)      <Debug> C>: #6 TRX Response Ack 05
   ```
3. **The open/close events work** (inotify on the devpts node, unprivileged, inside a container): `UpstreamCharConnection slave
   device mmd_bidcos opened`, loop master `mmd_hmip: slave opened/closed`. NRJavaSerial opens and closes the node several times
   at start (port probe); each pair produced an `E` message and the last state was open.
4. **Real `rfd` comes up on `mmd_bidcos`** with `Improved Coprocessor Initialization = true`:
   ```
   rfd: CCU2CommController::improvedInit() - Coprocessor is in application.
   rfd: Coprocessor Firmware Version is: 4.4.18     Default interface is now EQ31234567     Got BidCoS-Address donation: 0xFFA1B2
   multimacd: A<: #0 HmSystem Identify Co_CPU_App ... A>: #8 HmBidcos SetRfAddress FF A1 B2   (multimacd translates to its own answers)
   curl listBidcosInterfaces (port 32001): ADDRESS=EQ31234567 CONNECTED=1 DEFAULT=1 DUTY_CYCLE=2 FIRMWARE_VERSION=4.4.18 TYPE=CCU2
   ```
   rfd sent an LLMAC TX frame (`#8 LLMAC TX ... [10k,WOR,NoCCA]`) which reached the fake radio unmodified: the BidCos data path
   is complete in both directions.
5. **HMIPServer opens `mmd_hmip` and starts its adapter handshake through multimacd**, which answers Identify
   (`TRX adapter state 1: HMIP_TRX_App`) and GetVersion itself:
   ```
   HMIPTRXInitialResponseListener [RXTXPortMonitor(/run/openccu/mmd_hmip)] TRX adapter state 1: HMIP_TRX_App
   ... No NWK, try to set address ... Try to set radio address 12380179...   Set max send attempts for 3014F711A0000EDA8994A1B2 to 3
   ... Application version 4.4.18   Bootloader version 0.0.0   hmos version 0.0.0
   ```
   The fake radio now answers "set radio address" (HmIpStack frame dst=02 cmd=00 gets a Response (type 6) with an ack byte) and
   cmd 0x0d (set send attempts) the same way. This is the item that stopped the earlier attempt.
6. **Latency of the loop hop** (`rtt`: Identify request on `mmd_hmip`, which multimacd answers itself; so one round trip is
   PTY write, loop master, socket, multimacd, socket, loop master, PTY read; 300 samples each, idle host, 3 runs):
   min 96 to 144 us, **p50 about 0.68 ms, p95 about 0.78 ms, max 0.85 ms**. Not measured under CPU load, not on the Pi.

## What did not work, and why

1. **HMIPServer does not finish its start.** After the version step it sends a HmIpStack request with command byte 0x19 (not in
   multimacd's `HmIpStackFrame` enum, whose last value is 0x17; it goes through multimacd as an unknown HmIpStack frame with the
   counter rewritten) and logs `Adapter error response: ACK` for the reply (a bare ack, and ack plus four zero bytes, both tried).
   `connector.open` stays unfulfilled, 22 of 29 verticles deploy, `listBidcosInterfaces` on port 32010 gives no answer. The
   reply layout of a real module for 0x19 is not known here; it needs a trace of a real module (stage 3 has one) or a look into
   the HMIPServer classes. This is a gap of the fake radio, not of the loop path: HMIPServer reached the same step through
   multimacd as it would through the kernel loop. It also means the earlier "not feasible" verdict for HMIPServer on the fake
   moved one step further but is not resolved.
2. **`SCHED_RR` priority: `rtprio=10` is not enough, 99 is needed.** First run with `--ulimit rtprio=10:10` (the value rfbridge
   uses): `multimacd: Could not set scheduling priority: Operation not permitted`, and the FastMacResponder (the only reader of the
   radio) returns without a receive path, so init stalls: `Error No Coprocessor detected!!!` and exit after 6 s.
   `Sysutils::ThreadSetSchedulingPriority` asks for `sched_get_priority_max(SCHED_RR) - n` (99 minus 0, 2, 3, 5 or 10 for the
   threads), and without a capability the kernel refuses a priority above `RLIMIT_RTPRIO`. With `rtprio=99:99` all threads
   succeed. **Decision 2 (shared mode requires rtprio) therefore means rtprio 99, not "some".**
3. **Rootless Podman cannot grant it on this host.** `ulimit -Hr` is 0 for uid 1000, so `podman run --ulimit rtprio=99:99`
   cannot work rootless. The spike used the rootful Docker daemon (which sets the limit for the container). Rootful Podman
   (`sudo podman`) was not tried but is the same mechanism. The start check of the container must test for `RLIMIT_RTPRIO` >= 99
   (not just > 0) when shared mode is on.
4. **HMIPServer needs `/var/lock` (symlink to `/run/lock`) and a writable `/etc/config`** (`hmip_address.conf`). That is what
   the real entrypoint (`prepare.sh`) sets up; the spike's own container had to do it by hand. No finding for Option A.

## Also observed

* The pinned multimacd opens `/dev/raw-uart` twice (write and read); the rfbridge PTY served both. `FastMacResponder could not
  set port priority: Inappropriate ioctl for device` is harmless, as the investigation said.
* After multimacd exits (SIGTERM or error) the loop master sees EOF on its socket, logs it and removes the link; the PTY pairs
  die with it. The v1.6 hang-up semantics (clients get `EIO`/`POLLHUP`) are therefore met by closing the PTY master, but the
  spike did not test the clients' reopen behaviour. The chain restart through s6 (decision 3) does not rely on it.
* The sticky-bit `/var` and the s6 `prepare.sh` settings are unchanged; the patched binary has the same NEEDED libraries.

## Recommendation: go

Option A works as designed: one small multimacd patch, one user-space loop master, one uid, no capability, no kernel module.
Both clients (real `rfd`, real HMIPServer up to its handshake) work through the patched path. The loop hop adds about 0.7 ms
round trip on an idle amd64 host.

Updated effort (the earlier estimate was 2 to 3 weeks for the whole of A):

| Stage | Estimate | Content |
| --- | --- | --- |
| 1 rfbridge loop endpoint | 4 to 6 days | `internal/loop` (socket server, PTY per slave with link, inotify counter, flush at 0 to 1, hang-up, 4 channel limit), unit tests with `clock.Fake`, design section in `radio-protocol.md`. The spike's 280 lines are the core; the rest is tests, errors, the reset policy hook and the generalised bridge |
| 2 patch, services, plan | 4 to 5 days | patch 0001 final (review, unit-style test with the fake), s6 services `multimacd` and `rfd`, `OPENCCU_RADIO_MODE`, start check for `rtprio` 99, occulited patch for the shared-module plan, docs, smoke test with `fake-radio.py --dual` (this spike's fake, extended to answer what HMIPServer needs) |
| 3 hardware window | 1 day on pi-home, plus preparation | real DualCoPro firmware, the BidCos device, HMIPServer handshake with a trace of 0x19 and the rest, reset policy, timing |

Total about 2 to 2.5 weeks, in line with the earlier figure. Stage 2 needs the real reply for 0x19 first, or the smoke test cannot
cover HMIPServer.

## Open points

1. **Reply for HmIpStack command 0x19** (and whatever HMIPServer sends after it). Capture it in stage 3, or find it in the
   HMIPServer jar, then extend `fake-radio.py --dual`. Until then HMIPServer through the fake radio cannot finish its start.
2. **rtprio 99** must be requested and checked. A rootless engine on a host with a hard limit of 0 cannot run shared mode. The
   docs need a sentence; the start check must give a clear message.
3. **Draft patch in `patches/eq3/`**: the Dockerfile `eq3` stage applies every `*.patch` there, so the next image build carries
   the draft (the default `/dev/eq3loop` path is unchanged, the new code is unused). The README says so. If a build must stay
   free of it until stage 2, move the file out. The licence text written by the Dockerfile (`Patches: ... there are none at present`) is then wrong.
4. **Message format** (type byte per message vs. a second control socket): one choice for the upstream pull request. Also
   decide the maximum payload (multimacd's buffers are 1024 bytes, the patch limits a message to 1 + 1024).
   **Settled in stage 1 (2026-12-30):** type byte per message, one socket per slave, host byte order, `C` name 1 to 63 bytes, `D` 1 to 1024
   bytes, errno list for `R`; text in `designs/radio-protocol.md` section 17.2 and the patch header. One item left for the final patch
   (stage 2): the thread's receive buffer must hold bufLength + 1024 bytes.
5. **Settled in stage 1, tests in `rfbridge/internal/loop` (design section 17.6).** Was: loop master behaviour not yet covered: a client that dies with the slave open (no CLOSE until inotify
   sees it, it does), a second opener (eq3loop gives `EBUSY`, a PTY cannot), open/close storms, flush of stale master-to-slave
   bytes at the 0 to 1 transition (done in the spike with `TCFLSH`, untested), a full PTY.
6. **Module reset on reconnect** (decision 3, chain restart through s6): bridge side done in stage 1 (exit status 75 after a
   reconnect in loop mode, loop sockets closed first; section 17.4). The s6 side is stage 2.
7. **Latency under load and on the Pi** is not known. 0.7 ms idle on amd64 is small against the 12 ms tail already seen with
   real-time priority, but BidCos answer windows have not been tested.
8. Test policy: amd64 only; arm64 was not built or run.

## Files (not committed)

`patches/eq3/0001-multimacd-loop-master-over-a-unix-socket.patch` (the draft was moved into the build in stage 2), this note, and under
`.agents/tasks/task25-spike/` (ignored by git): `loopmaster/`, `rtt/`, `fake-radio.py`, scripts, `multimacd.patched`, `logs/`.
