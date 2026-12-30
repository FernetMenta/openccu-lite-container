# Task 12, step 2: evidence notes (Go port of the radio bridge)

Working notes of the port. Sections are added as the steps are done. Dates are 2026-12-29 unless stated.
The protocol facts are in [designs/radio-protocol.md](../designs/radio-protocol.md).

## LEDs

### Decision

The module LEDs are a static setting of the bridge: `--leds on|off`, from `OPENCCU_RADIO_LEDS` in the image.
occulited's status LED patterns do not drive the module LEDs in the container, and occulited has no hook the
bridge could serve. Unset writes nothing (the state of bmcond).

### What the vendor stack writes (piVCCU `f0d1441`, read 2026-12-29)

`kernel/hb_rf_usb_2.c`

* The latch write is `hb_rf_usb_2_set_gpio_on_device(port, mask, value)`: request type 0x40, request 0xFF, `wValue` 0x37E1
  (`CP2102N_WRITE_LATCH`), `wIndex = value << 8 | mask`, no data stage (form A of U-26).
* `LED_GPIO_MASK` is `BIT(1) | BIT(2) | BIT(3)` = 0x0E and `RESET_GPIO_MASK` is `BIT(0)`. The LED lines are
  GPIO.1 to GPIO.3 of the CP2102N.
* `hb_rf_usb_2_gpio_names` names the three lines "R_LED", "G_LED", "B_LED", and `hb_rf_usb_2_get_led_gpio_index`
  returns `gc.base` for red, `gc.base + 1` for green, `gc.base + 2` for blue. So GPIO.1 is red, GPIO.2 green, GPIO.3 blue.
  Only chip types 0x20 to 0x22 have them (the function returns 0 for others).
* The gpio chip writes `gpio_value << 1` with mask 0x0E (`hb_rf_usb_2_gpio_set`, `..._set_multiple`). At probe it starts with
  `gpio_value = 0x03` and writes `LED_GPIO_MASK | RESET_GPIO_MASK` with `(0x03 << 1) | reset idle`: red and green set, blue clear.
* `kernel/rpi_rf_mod_led.c` creates the LED class devices `rpi_rf_mod:red`, `rpi_rf_mod:green` (trigger `default-on`) and
  `rpi_rf_mod:blue` (trigger `none`) and writes the line with `gpio_set_value(gpio, b == LED_OFF ? 0 : 1)`: a set line is a lit LED.

`kernel/hb_rf_eth.c`

* `hb_rf_eth_send_gpio` queues command 3 with the one byte `gpio_value` (`hb_rf_eth_queue_msg(3, &gpio_value, 1)`); the send thread
  copies the current `gpio_value` into the payload byte just before the datagram goes out. `gpio_value` starts at 0 at module load.
* Bit 0 is red, bit 1 green, bit 2 blue (`hb_rf_eth_gpio_names`: "HB-RF-ETH HM_RED", "HM_GREEN", "HM_BLUE";
  `hb_rf_eth_get_led_gpio_index` returns `gc.base`, `+1`, `+2`).

### What the port writes

| Setting | USB latch (form A, `wIndex`) | ETH command 3 payload |
| --- | --- | --- |
| `on` | mask 0x0E, state 0x06 (red and green, `wIndex` 0x060E) | 0x03 |
| `off` | mask 0x0E, state 0x00 (`wIndex` 0x000E) | 0x00 |
| unset | nothing | nothing |

`on` is the state the vendor stack gives a module after start (red and green lit, blue dark). The meaning of a line (set = lit)
comes from `rpi_rf_mod_led.c`; whether the real board and box light the LED on a high line is not tested (no hardware).

When it is written: USB after the reset pulse (so a reset does not undo it) and after every reopen, with the same form A or B that worked for the
reset; ETH after command 5 and after the command 4 wait, at every handshake, and a failed command 3 fails the attempt like the other commands.
The ETH box gates data on command 5 only (E-15), so command 3 never goes out before it. Chips of type 0x02 (CP2102) have no LED lines and get no write.

### occulited (commit `4f0a0cd` = `OCCULITED_COMMIT`, cloned from `OCCULITED_REPO`, read 2026-12-29)

Files and functions read:

* `internal/led/probe.go`, `Probe`: the first test is `root.Container() != ""`, which sets `Reason = ReasonContainer` ("the LED is the host's") and returns
  with `Available` false, before `/var/hm_mode` is looked at.
* `internal/led/controller.go`: every write path (`write`, the frame at line 546, the read back at line 557, the test and locate calls) is guarded by
  `c.hw.Available`. `write` ends in `system.Priv.WriteLEDs(c.join("sys/class/leds"), frame)`.
* `internal/led/resolve.go`: the LED names are `ChannelLEDs = rpi_rf_mod:red, rpi_rf_mod:green, rpi_rf_mod:blue` and `PWRLED = "PWR"`,
  both entries of `/sys/class/leds`, and the writes are LED class triggers and brightness values.
* `internal/led/probe.go`, `moduleKind`: for an adapter (`hb-rf-usb-2`, `hb-rf-eth`) occulited drives the LEDs of the module through the kernel LED class
  device of `rpi_rf_mod_led`, which reaches the adapter through the piVCCU gpio chip. That is the path of the full system; the bridge is not
  on it.
* `internal/priv/led.go`, `Local.WriteLEDs`: writes the trigger, brightness and pattern attributes of LED class entries below a class directory (`/sys/class/leds`). It writes
  nothing to a transport.
* `internal/system/container.go`, `Root.Container`: with `OCCULITED_CONTAINER_MODE` set (patch 0001) it returns "oci". The image sets it in
  `image/usr/libexec/openccu-container/occulited.sh` (`OCCULITED_CONTAINER_MODE=1`, `--container-mode`).
* `internal/system/sysconf.go`, `SetLEDsDisabled` and `ReadLEDs`: the other LED path (boot-time setting from `/var/hm_mode`, `HM_LED_*`). It is reached
  through the routes `/led` and `/leds`, which patch 0005 (`containerDropped`: `{"/led", false}, {"/leds", false}`) removes in container mode.
  The container has no `/var/hm_mode` with `HM_LED_*` entries.
* `patches/occulited/0001`, `0002`, `0005`, `0009`: container mode, the local privilege helper, dropped routes, the PTY link as the module. None touches LEDs
  except the route list of 0005.

Result: in the container there is no `/sys/class/leds/rpi_rf_mod:*` (no kernel module, no gpio chip), occulited's controller reports "container" and stands down,
and the LED routes are removed. occulited has no hook the bridge could serve and no patch is needed. The module LEDs are therefore the bridge's static setting.
A status LED that follows the CCU state would need an occulited patch (a new output towards the bridge); that is not part of this work (user: no patch of
openccu-lite at this time).

## USB transport: facts found while writing it

* The spec's example of the baud rate data stage in U-22 ("115 200 = `80 C2 01 00`") is wrong: 115200 is 0x0001C200, so the little endian bytes are `00 C2 01 00`.
  piVCCU sends the 32-bit value 115200 (`kmemdup(&baudrate, ...)`). The port sends `00 C2 01 00`; the spec text is corrected.
* A control request that fails with a stall (EPIPE) means "the device refused this request" (the wrong latch form, U-28), not "device gone". For bulk transfers
  EPIPE is a loss (U-41). The port uses two classifications: `goneCtl` (ENODEV, ESHUTDOWN, EPROTO) for control transfers and `isGone` (those and EPIPE) for URBs.
* usbfs ioctl numbers and struct sizes were printed by a C program that includes `linux/usbdevice_fs.h` (gcc on amd64) and are asserted in
  `internal/usb/usbfs_linux_test.go`: CONTROL 0xc0185500, GETDRIVER 0x41045508, SUBMITURB 0x8038550a, DISCARDURB 0x550b, REAPURBNDELAY 0x4008550d,
  CLAIMINTERFACE 0x8004550f, RELEASEINTERFACE 0x80045510, IOCTL 0xc0105512, DISCONNECT_CLAIM 0x8108551b; `usbdevfs_urb` is 56 bytes, `usbdevfs_ctrltransfer` 24.
  arm64 was not run on a device; the structs have no architecture dependent members on a 64-bit kernel.
* `ppoll` (not `poll`) is used for the wait because arm64 has no `poll` system call. It waits on the usbfs node and a wake pipe, without a timeout.
## Image integration (2026-12-29)
Dev host: podman 5.7.0, rootless, cgroups v2 with systemd, uid 1000. Image `openccu-lite-container:local` (amd64), built with `build/scripts/build-local.sh single`.
### Ulimits: does `podman kube play` apply them?
Host limits of the user: `ulimit -Hr -He` prints `0` and `0` (RLIMIT_RTPRIO and RLIMIT_NICE hard limit 0).
* `podman run --ulimit rtprio=10:10 --ulimit nice=30:30 ...` fails at start: `error setting rlimit type 14: operation not permitted`. A rootless container cannot raise a limit above the hard limit of the host user. Without the options the container has `Max nice priority 0` and `Max realtime priority 0`, and `rfbridge` logs `info priority: not granted (RLIMIT_RTPRIO=0, RLIMIT_NICE=0), running at nice 0` and keeps running (smoke case L). The granted case (`priority: SCHED_FIFO 10`) is not tested on this host: it needs a hard limit of 10 or more, for example `rainer - rtprio 10` in /etc/security/limits.d, or a rootful engine.
* `podman run --ulimit nofile=1234:1234` works (`/proc/self/limits` shows 1234). The option works the same way for rtprio and nice when the host allows it.
* `podman kube play --help` and `man podman-kube-play` (5.7.0) have no ulimit option. Test with a Pod yaml: the pod annotation `io.podman.annotations.ulimit: nofile=1111:1111` is applied to the containers (`/proc/self/limits` in the container: 1111). The per container form `io.podman.annotations.ulimit/c: nofile=2222:2222` is not applied (the container still got 1111). `podman kube generate` of a container started with `--ulimit nofile=3333:3333` writes the same pod annotation. So: kube play applies ulimits through the pod annotation `io.podman.annotations.ulimit` (comma separated list, for example `rtprio=10:10,nice=-5:-5`), for all containers of the pod. The annotation is not in the man page; it was found by `kube generate` and tested for nofile only.
* Quadlet (`/usr/libexec/podman/quadlet -dryrun -user`): `.container` has `Ulimit=rtprio=10:10` (becomes `--ulimit rtprio=10:10`). `.pod` has no `Ulimit` key (`unsupported key 'Ulimit' in group 'Pod'`).
* Compose: `docker compose config` (v2.33.0) accepts `ulimits: {rtprio: 10, nice: {soft: -5, hard: -5}}` and `cpu_shares: 512`. Not run on an engine.
### CPU weight
* `podman run --cpu-shares=512`: the container cgroup has `cpu.weight` 59 (default without the option: 100). The cpu controller is delegated to the user (`cpu memory pids` in `user@1000.service/cgroup.controllers`).
* `podman kube play`: `resources.limits.cpu: "1"` is applied as a quota (`cpu.max` becomes a quota), `resources.requests.cpu: "500m"` is not (the container `cpu.weight` stayed 100). There is no yaml field for the weight. The pod gets a systemd slice `user-libpod_pod_<id>.slice` (the id changes with every `kube play`). `systemctl --user set-property user-libpod_pod_<id>.slice CPUWeight=200` was applied (`/sys/fs/cgroup/<slice>/cpu.weight` is 200). This is the weight of the pod against other pods, not the weight inside the pod.
* Quadlet: `.container` and `.pod` have no CPU weight key; `PodmanArgs=--cpu-shares=512` is passed through in both (`--cpu-shares=512` appears in `podman run` and in `podman pod create`).
* Compose: `cpu_shares: 512` (see above).
* `podman pod create --cpu-shares` exists (man podman-pod-create).
Consequence for the docs: ulimits for kube play go through the pod annotation, for Quadlet through `Ulimit=` in the `.container`; CPU weight is `--cpu-shares` / `PodmanArgs=--cpu-shares=N` / `cpu_shares`, and for kube play only through a systemd property of the pod slice (or `cpu` limits).
### Results of the integration run
* `make test`: all ok (go test of rfbridge runs inside the image build, stage rfbridge: gofmt, vet, test, static check).
* `make test-image ARCH=amd64`: 310 ok lines, no FAIL (rfbridge and rfmeasure are static ELF x86-64, licence files, source offer).
* `tests/smoke-radio.sh`, rfbridge, podman, uid 1000, `ulimit -u 2000`: 74 ok, 0 FAIL (log `.cache/logs/feat004-smoke-rfbridge2.log`). Nice values seen with the s6 service: java 3, occulited 5, lighttpd 5, bridge 0; the Manager is not started in that container (nice 10 not checked there).
* Same file with `BRIDGE_KIND=bmcond` (service started with `OPENCCU_RADIO_BRIDGE=bmcond`): 63 ok, 0 FAIL, against the corrected `tests/fake-radio.py` (handshake reply `[2, S, B]`, data dropped before command 5). bmcond passes the handshake and the data gating (it sends command 5 after every handshake). Not run for bmcond: the rfbridge only cases J (signals), L (priority), and the LED, stats and /log checks of H.
* Case N (`rfmeasure --count 50 --interval 1ms`, fake box on loopback, so these are emulator numbers, not radio numbers): rfbridge p50 359 to 389 us, p99 569 to 1112 us; bmcond p50 1053 us, p99 15179 us (one run each, no conclusion).

### Rootful Podman (2026-12-29, dev host, Podman 5.7.0, run by the orchestrator)
The setup of the user's Pi (rootful Podman, `runAsUser`), tested with `debian:trixie-slim`:
* `sudo podman run --rm --user 1000:1000 --cap-drop=ALL --read-only --security-opt no-new-privileges --ulimit rtprio=10:10 --ulimit nice=40:40`:
  `/proc/self/limits` shows `Max realtime priority 10 10` and `Max nice priority 40 40`; `chrt -f 5` as uid 1000 gives
  `SCHED_FIFO` priority 5; `nice -n -5` gives nice -5. So a rootful engine grants both limits without any capability.
* `sudo podman kube play` with the pod annotation `io.podman.annotations.ulimit: rtprio=10:10,nice=40:40` and
  `securityContext.runAsUser: 1000`: the container shows the same two limits, and `chrt -f 5` as uid 1000 runs with
  `policy 1` (SCHED_FIFO) in `/proc/self/sched`. The annotation therefore works for rtprio and nice, not only for nofile.
* Note: in a pod YAML `command`, Podman turns `$$` into `$` (Kubernetes variable syntax), so shell `$$` does not work there.
## Full verification and the rename (2026-12-29)
Baseline: `make test` passed before any change of this step. All runs on the dev host (amd64, Podman 5.7.0 rootless, uid 1000, `ulimit -u 2000`
around the smoke runs). Logs under `.cache/logs/feat005*.log`.
### Before the service rename (logs `feat005-*.log`)
| Command | Result |
| --- | --- |
| `build/scripts/build-local.sh multi` | exit 0 (linux/amd64 and linux/arm64) |
| `make export test-image ARCH=amd64` | exit 0, 310 ok, 0 FAIL |
| `make export test-image ARCH=arm64` | exit 0, 309 ok, 0 FAIL; `elf-align arm64: 914 ELF files ... 0 below 0x10000, 0 failures` (rfbridge and rfmeasure included) |
| `make test` | exit 0, 305 ok |
| `tests/smoke.sh` | exit 0, 59 ok, 0 FAIL |
| `tests/smoke-container.sh` | exit 0, 65 ok, 0 FAIL |
| `tests/smoke-hmm.sh` | exit 0, 27 ok, 0 FAIL |
| `tests/smoke-radio.sh` (rfbridge) | exit 0, 74 ok, 0 FAIL; case N p50 465 us, p99 934 us |
| `BRIDGE_KIND=bmcond tests/smoke-radio.sh` | exit 0, 63 ok, 0 FAIL; case N p50 428 us, p99 9596 us |
| `make test-vm16k ARCH=arm64` | exit 0, 34 ok, `PASSED`; `16k: rfbridge` and `4k: rfbridge` ok |
| `make lint` | shellcheck, hadolint and yamllint not installed: all three skipped |
bmcond against the corrected emulator (handshake reply `[2, S, B]`, data dropped before command 5, endpoint id 7 resume in case K): passes
every case that runs for it (63 ok). The cases J (signals), L (priority), M (LEDs) and the stats and `/log` checks of H run for rfbridge only,
because bmcond has none of these features. The rfmeasure numbers are emulator numbers on loopback, one run each, not radio numbers.
### Trace frame dumps
`trace` now logs every chunk between the PTY and the transport as hex (`rx N bytes: ...`, `tx N bytes: ...`, at most 64 bytes shown), in
`internal/bridge`. User request (4) of Task 12 asked for frame hex dumps at trace; the earlier steps had only trace lines for dropped datagrams.
### CPU weight conversion (Podman 5.7.0, crun, `cat /sys/fs/cgroup/cpu.weight` in the container)
`--cpu-shares` 512 -> 59, 1024 -> 100, 2048 -> 174, 2500 -> 204, 3000 -> 236, 4096 -> 303, 5218 -> 368. The formula
`1 + (shares - 2) * 9999 / 262142` (cgroup v1 to v2 linear map) does not match these values: crun uses a non-linear conversion on this
version. The docs therefore give the measured table and `--cpu-shares=2500` for a weight of about 200.
### kube play ulimit annotation, rootless
`podman kube play` (rootless) with `io.podman.annotations.ulimit: "rtprio=10:10,nice=40:40"` fails at start with `error setting rlimit type 14:
operation not permitted`, the same as `podman run --ulimit` on this host (hard limit 0). With `rtprio=0:0,nice=0:0,nofile=777:777` the container
shows `Max open files 777`. So the annotation reaches the runtime; the grant works with rootful Podman (section "Rootful Podman").
### Rename of the s6 service to radio-bridge
`bmcond` (s6 service, logger, pipeline, run script, `/log` directory) became `radio-bridge`: `image/etc/s6-overlay/s6-rc.d/radio-bridge{,-log}`,
bundle entry `radio-bridge-pipeline`, `hmipserver/dependencies.d/radio-bridge`, `image/usr/libexec/openccu-container/radio-bridge.sh`,
`logger.sh` maps `radio-bridge` to the bridge rotation (10 x 5000000 bytes). occulited patch 0003 `DefaultS6Names` and its test, patch 0009
comments. The binary `bmcond`, its stage and patches keep their names. `OPENCCU_RADIO_BRIDGE` is a development switch, not in the user docs.
Found by the rebuild: the gofmt check of the occulited stage failed on the realigned test map in patch 0003 (fixed), and the rfbridge test
`TestGarbageIsDropped` failed once in the build (`bad 75, want 149`): it read the counter while the run loop still handled the last
datagrams. The test now waits for the counter; 50 runs pass.
* Quadlet `.kube` under systemd (rootful, the user's deployment style): a temporary `/etc/containers/systemd/occ-ulimtest.kube`
  with `Yaml=` pointing to a pod YAML with the same annotation, `runAsUser: 1000`, `readOnlyRootFilesystem: true` and
  `capabilities.drop: [ALL]`, started with `systemctl start`. In the container: `Max realtime priority 10 10`,
  `Max nice priority 40 40`, `chrt -f 5` gives `policy 1` (SCHED_FIFO), `CapPrm` and `CapEff` are 0, uid 1000. So the
  user's Quadlet `.kube` setup grants the bridge real-time priority through the annotation in the YAML. The test unit and
  YAML were removed afterwards.
* Without any annotation in the pod YAML (user preference: keep the Kubernetes YAML free of `io.podman` annotations), two
  ways in the Quadlet `.kube` unit both work (rootful, same pod settings, test files removed afterwards):
  * `[Service]` `LimitRTPRIO=10` and `LimitNICE=40`: systemd sets the limits on `podman kube play`, and the container
    inherits them (Podman puts no rtprio or nice rlimit into the OCI spec). In the container: both limits, SCHED_FIFO works, uid 1000.
  * `[Kube]` `ContainersConfModule=` pointing to a file with `[containers]` `default_ulimits = ["rtprio=10:10", "nice=40:40"]`:
    same result. Explicit in Podman's own configuration, but one more file.
### After the rename (logs `feat005r-*.log`)
| Command | Result |
| --- | --- |
| `make test` | exit 0 |
| `make build ARCH=amd64` (occulited stage with patch 0003 tests, rfbridge stage with go test) | exit 0 |
| `make test-image ARCH=amd64` | exit 0, 310 ok, 0 FAIL |
| `tests/smoke.sh` | exit 0, 59 ok, 0 FAIL (`/log/radio-bridge/current` has timestamped lines) |
| `tests/smoke-container.sh` | exit 0, 66 ok, 0 FAIL (new check: the services API lists `s6:radio-bridge`) |
| `tests/smoke-radio.sh` (rfbridge) | exit 0, 74 ok, 0 FAIL |
| `BRIDGE_KIND=bmcond tests/smoke-radio.sh` | exit 0, 63 ok, 0 FAIL |
Not re-run after the rename (not affected, run before it on the same rfbridge code apart from the test fix): `build-local.sh multi`, `make test-image ARCH=arm64`,
`make test-vm16k ARCH=arm64` (they check binaries, not service names), `tests/smoke-hmm.sh`.
