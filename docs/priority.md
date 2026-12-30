# Process priority
The container sets no process priority that needs a capability. The HB-RF modules have no flow control and a UART is slow, so the bridge
asks for more priority than the rest. Every request has a fallback and a refusal never stops a service.
## Order
| Process | Nice value |
| --- | --- |
| radio bridge `rfbridge` | 0, and see below |
| `multimacd` (shared mode only) | 1 |
| `rfd` (shared mode only) | 2 |
| HMIPServer (Java) | 3 |
| `occulited`, lighttpd | 5 |
| Homematic Manager | 10 |
The bridge comes first. `multimacd` sits right behind it in the data path, and the answer windows of `rfd` (BidCos-RF) are tighter than those of HMIPServer. All values are positive, so they need no capability.
A nice value only counts against other processes that compete for the same CPU. A higher value means less CPU when the host is busy.
## The bridge
The bridge raises the priority of its I/O threads as far as the limits of the container allow, in this order:
1. `SCHED_FIFO` with priority `min(RLIMIT_RTPRIO, OPENCCU_RADIO_RTPRIO)` if `RLIMIT_RTPRIO` is above 0.
2. A lower nice value (down to `OPENCCU_RADIO_NICE`) if `RLIMIT_NICE` allows it.
3. Nothing.
The result is one `priority:` line at start, for example `priority: SCHED_FIFO 10` or
`priority: not granted (RLIMIT_RTPRIO=0, RLIMIT_NICE=0), running at nice 0`. The bridge works in all three cases.
The engine has to grant the limits. Rootful Podman grants them to an unprivileged container (`--user 1000`, `--cap-drop=ALL`); a rootless engine cannot grant more than the hard limit of the host user. `ulimit -Hr` and
`ulimit -He` show them. On a host where the hard limit is 0, `--ulimit rtprio=10:10` makes the container fail at start; raise the limit first
(for example `youruser - rtprio 10` in `/etc/security/limits.d/`) or use a rootful engine.
## `multimacd` in the shared mode
`multimacd` (see [radio.md](radio.md#sharing-the-module-between-bidcos-rf-and-hmip)) asks for `SCHED_RR` for its threads, from priority 99 downwards. Without
`CAP_SYS_NICE` that fails. The patched `multimacd` (`patches/eq3/`) then takes `RLIMIT_RTPRIO` as the top priority and keeps the distance between the
threads. With `rtprio=10` the threads run at the `SCHED_RR` priorities 10, 8, 7, 5 and 1. A container with a limit of 0 would run `multimacd` without
real-time priority, so `OPENCCU_RADIO_MODE=shared` is refused at start when the soft `RLIMIT_RTPRIO` is below 10. The message names `--ulimit rtprio=10:10` and
`LimitRTPRIO=10`.
A rootless engine cannot grant more than the hard limit of the host user. If `ulimit -Hr` shows 0, raise it (for example `youruser - rtprio 10` in
`/etc/security/limits.d/`) or use a rootful engine. Under systemd (a Quadlet `.kube` or `.container`) set `LimitRTPRIO=10` in the `[Service]` section.
### Granting the limits
Grant `rtprio` first. It is the setting that matters: a `SCHED_FIFO` thread preempts every normal process on the host (on a kernel without
`CONFIG_RT_GROUP_SCHED`, such as the Raspberry Pi OS kernel), whatever the CPU weight is. The `nice` limit is the fallback for a host
where `rtprio` is refused; grant both, the bridge uses the better one.
| Engine | How |
| --- | --- |
| `podman run`, `docker run` | `--ulimit rtprio=10:10 --ulimit nice=40:40` (the nice limit is 20 minus the lowest value allowed, so 40 allows -20) |
| Quadlet `.container` | `Ulimit=rtprio=10:10` and `Ulimit=nice=40:40` (`Ulimit=` exists for `.container` units only; a `.pod` file has no such key) |
| Quadlet `.kube` (recommended for a pod) | `LimitRTPRIO=10` and `LimitNICE=40` in the `[Service]` section of the `.kube` file. The containers inherit the limits of the service; the pod YAML stays plain Kubernetes. Works with rootful Podman under systemd, `runAsUser: 1000` and all capabilities dropped |
| plain `podman kube play` | no limit setting in the pod YAML. Start `podman kube play` from a systemd service that has `LimitRTPRIO=10` and `LimitNICE=40` (that is what a Quadlet `.kube` unit does), or run the container with `podman run --ulimit` |
| Compose | `ulimits: {rtprio: 10, nice: {soft: 40, hard: 40}}` |
## CPU weight (optional)
The weight only decides who gets the CPU among the groups that compete in the host's cgroup tree. Use it to favour the container (HMIPServer) over
other services of the host. It is not needed for the bridge. With `podman kube play` it is awkward: there is no field for it and the
slice name of the pod changes with every `kube play`.
The engine converts `--cpu-shares` (default 1024) into a cgroup `cpu.weight` (default 100). The conversion is not linear, and a value
below 1024 lowers the priority. Measured with Podman 5.7.0 (cgroups v2, `cat /sys/fs/cgroup/cpu.weight` in the container):
| `--cpu-shares` | `cpu.weight` |
| --- | --- |
| 512 | 59 (lower than the default) |
| 1024 | 100 (the default) |
| 2048 | 174 |
| 2500 | 204 |
| 4096 | 303 |
| Engine | How (example for a weight of about 200) |
| --- | --- |
| `podman run`, `docker run` | `--cpu-shares=2500`. Rootless Podman needs the `cpu` controller delegated to the user |
| Quadlet | `PodmanArgs=--cpu-shares=2500` in the `.container` or the `.pod` file |
| `podman kube play` | `resources.limits.cpu` is a quota, not a weight, and `requests.cpu` is not applied. Set the weight of the pod's systemd slice: `systemctl --user set-property user-libpod_pod_ID.slice CPUWeight=200` |
| Compose | `cpu_shares: 2500` |
