# Environment variables
**Short version:** the container works without any variable. It serves the web UI on port 8080, has no radio module and asks for a
login. Set `OPENCCU_RADIO` to connect a radio module, and nothing else is needed for a normal installation.
Every variable is read at the start of the container. Change a variable by recreating the container with the new value. A value that
is not valid stops the container at start with a message that names the variable.
## Overview
| Variable | Default | Allowed values |
| --- | --- | --- |
| [`OPENCCU_HTTP_PORT`](#openccu_http_port) | `8080` | port number, 1 to 65535 |
| [`OPENCCU_HTTPS_PORT`](#openccu_https_port) | ignored | any |
| [`OPENCCU_AUTH`](#openccu_auth) | `off` | `on`, `off` |
| [`OPENCCU_CLASSIC_RPC`](#openccu_classic_rpc) | `on` | `on`, `off` |
| [`OPENCCU_LOCAL_NETWORKS`](#openccu_local_networks) | automatic | comma separated networks (CIDR) |
| [`OPENCCU_HMIP_HEAP_MB`](#openccu_hmip_heap_mb) | 60 % of the memory limit | whole number, 128 to 65536 |
| [`OPENCCU_USE_JEMALLOC`](#openccu_use_jemalloc) | `true` | `true`, `false` |
| [`OPENCCU_MALLOC_ARENA_MAX`](#openccu_malloc_arena_max) | `2` | whole number, 1 to 1024, or empty |
| [`OPENCCU_RADIO`](#openccu_radio) | `none` | `none`, `usb:VID:PID`, `eth:HOST[:PORT]` |
| [`OPENCCU_RADIO_MODE`](#openccu_radio_mode) | `hmip` | `hmip`, `shared` |
| [`OPENCCU_RADIO_LEDS`](#openccu_radio_leds) | unset | `on`, `off` |
| [`OPENCCU_RADIO_STATS_INTERVAL`](#openccu_radio_stats_interval) | `60` | seconds, 0 to 86400 |
| [`OPENCCU_RADIO_RTPRIO`](#openccu_radio_rtprio) | `10` | 0 to 99 |
| [`OPENCCU_RADIO_NICE`](#openccu_radio_nice) | `-20` | -20 to 19 |
| [`OPENCCU_LOG_LEVEL`](#openccu_log_level) | `info` | `error`, `warn`, `info`, `debug`, `trace` |
| [`OPENCCU_LOG_LEVEL_HMM`](#openccu_log_level_hmm) | value of `OPENCCU_LOG_LEVEL` | same |
| [`OPENCCU_LOG_LEVEL_BRIDGE`](#openccu_log_level_bridge) | value of `OPENCCU_LOG_LEVEL` | same |
## Web and login
### `OPENCCU_HTTP_PORT`
The one port that the container listens on, in the container. Plain HTTP, no TLS. Default `8080`. The image exposes 8080. When you
change the value, publish the new port (`-p 8080:9000` for `OPENCCU_HTTP_PORT=9000`). Use a port above 1023 unless you know that
your engine lets an unprivileged uid bind a lower one. See [Networking](networking.md).
### `OPENCCU_HTTPS_PORT`
Ignored. If it is set, the start log says so. The container does not do TLS; put a reverse proxy in front of it
([Networking](networking.md#reverse-proxy-and-tls)).
### `OPENCCU_AUTH`
`on` (default): the web UI and the APIs need a login. `off`: no login at all, for the web UI and the APIs together. Everyone who reaches
the web port is the administrator. Use `off` only on a trusted network, or behind a proxy that does the authentication.
* The variable decides at every start, in both directions, whatever an earlier start used. An `auth.mode: off` that the Security page of
  the web UI saved is replaced by `local` when the variable is `on` or unset.
* Accounts, passkeys and API tokens stay on `/data` when you switch. With `off` they are not asked for (a token still works, as the
  administrator).
* If no account exists when the login goes on, the web UI asks for the first administrator.
* Client registration (the six-digit code) is the same in both modes.
* With `off` the start log has a `WARNING` line.
### `OPENCCU_CLASSIC_RPC`
`off` (default) or `on`. Classic RPC is the XML-RPC interface of a CCU on the ports 2001 (BidCos-RF), 2010 (HmIP) and 9292 (virtual
devices). It has no login. Switch it on for existing `hm-rpc` instances in classic mode. Classic RPC carries no device names (openccu-lite has no ReGa); the openccu-lite daemon type of `hm-rpc` does not need it. Port 2001 has a backend only with
`OPENCCU_RADIO_MODE=shared`. **Never publish these
ports.** Without publishing, only containers on the same container network can reach them. See
[Networking](networking.md#classic-rpc).
### `OPENCCU_LOCAL_NETWORKS`
Comma separated networks, for example `172.30.0.0/24,fd00::/8` (CIDR notation, IPv4 or IPv6, no blanks). They are the networks from which
[client registration](networking.md#client-registration) is accepted: a program such as ioBroker or the Homematic Manager asks for an API
token with a six-digit code that an administrator approves. The variable has no effect on the web UI login or on classic RPC.
Unset (default): the private ranges 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 169.254.0.0/16 and 100.64.0.0/10, and the container's own
networks. A request from another address gets 403. If you set the variable, it replaces that list; loopback is always local.
## Radio module
Details of each setting are in [Radio module](radio.md).
### `OPENCCU_RADIO`
The radio module.
| Value | Meaning |
| --- | --- |
| `none` (default) | no radio bridge, no radio. HMServer runs with virtual devices only (the Interfaces page lists VirtualDevices and nothing else) |
| `usb:10c4:8c07` | HB-RF-USB-2, by USB id. The ids `10c4:8c07`, `10c4:8d81`, `10c4:8d91` and `10c4:8e4a` are accepted |
| `eth:HOST[:PORT]` | HB-RF-ETH, by IPv4 address or name. Default port 3008 |
For `usb:` also pass the device node, see [USB module](radio.md#usb-module).
The container derives the `RADIO_*` variables of occulited (`RADIO_BACKEND`, `RADIO_HMIP_PATH`, `RADIO_BIDCOS_PATH`, `RADIO_EXTERNAL_PROBE_PATH`,
`RADIO_EXTERNAL_LABEL`) from `OPENCCU_RADIO` and `OPENCCU_RADIO_MODE`. Do not set them: the image overwrites them.
### `OPENCCU_RADIO_MODE`
`hmip` (default): the module serves HmIP only. `shared`: BidCos-RF and HmIP share one module with the DualCoPro firmware (`multimacd`
and `rfd` run). `shared` needs `OPENCCU_RADIO` other than `none` and `RLIMIT_RTPRIO` of at least 10 (`--ulimit rtprio=10:10`,
`LimitRTPRIO=10`); without them the container stops at start with a message. See
[Sharing the module](radio.md#sharing-the-module-between-bidcos-rf-and-hmip) and [Process priority](priority.md).
### `OPENCCU_RADIO_LEDS`
`on` or `off`. `on` lights the red and the green LED of the module and leaves the blue one dark. `off` darkens all three. Unset: the bridge
does not touch the LEDs.
### `OPENCCU_RADIO_STATS_INTERVAL`
Seconds between two `stats` lines of the radio bridge. Default 60. `0` switches the lines off.
### `OPENCCU_RADIO_RTPRIO`
The real-time priority (`SCHED_FIFO`) that the radio bridge asks for, if the container's `RLIMIT_RTPRIO` allows it. Default 10, `0` = never.
See [Process priority](priority.md).
### `OPENCCU_RADIO_NICE`
The nice value that the radio bridge asks for if it gets no real-time priority and `RLIMIT_NICE` allows it. Default -20 (as low as the
limit allows), up to 19.
## Memory
### `OPENCCU_HMIP_HEAP_MB`
The Java heap of HMIPServer in MB, 128 to 65536. Unset: 60 % of the container's memory limit, at least 256 MB and at most 3840 MB. Without
a memory limit the heap is 3840 MB.
### `OPENCCU_USE_JEMALLOC`
`true` (default) loads the jemalloc allocator (Debian's `libjemalloc2`, in the image) into the Homematic Manager, a Node.js program.
glibc's `malloc` keeps freed memory in its arenas and gives it back to the system slowly, so the memory of a long-running Node.js process
can grow over days while its heap stays flat. jemalloc returns freed pages sooner. `false` runs the Manager with glibc's `malloc`.
HMIPServer and the other programs do not use jemalloc.
### `OPENCCU_MALLOC_ARENA_MAX`
Limits the number of memory arenas of glibc's `malloc` (`MALLOC_ARENA_MAX`) in every program of the container that uses it: HMIPServer
(Java), the eQ-3 daemons, lighttpd and the Manager if jemalloc is off. glibc allows up to 8 arenas per CPU core, and each keeps its freed
memory. The default `2` lowers the resident memory at a small cost in lock contention. An empty value (`-e OPENCCU_MALLOC_ARENA_MAX=`)
leaves glibc's default. The start log has one `memory:` line with the effective setting.
## Logging
Logs go to `/log` and to the container output, see [Logging](logging.md).
### `OPENCCU_LOG_LEVEL`
One level for every service that has a level setting: `error`, `warn`, `info` (default), `debug` or `trace`. `occulited`, lighttpd and
HMIPServer have no such setting; `rfd` and `multimacd` take theirs from the openccu-lite log settings.
### `OPENCCU_LOG_LEVEL_HMM`
Level of the Homematic Manager alone. The Manager has no `trace`; it runs `trace` as `debug`.
### `OPENCCU_LOG_LEVEL_BRIDGE`
Level of the radio bridge alone.
## Variables for tests
`OPENCCU_LOG_SIZE`, `OPENCCU_LOG_FILES`, `OPENCCU_LOG_DIR` and `OPENCCU_ROOT` exist for the test suite of this repository. Do not set them.
