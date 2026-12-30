# Logging
Every service writes its log into its own directory under `/log`. The same lines also go to the container output, so
`podman logs` and `docker logs` keep working. Nothing in the web UI shows these files.
## What is written where
| Directory | Written by |
| --- | --- |
| `/log/occulited` | `occulited` (web UI backend and API) |
| `/log/lighttpd` | lighttpd (server messages) |
| `/log/hmipserver` | HMIPServer (Java) and its start script |
| `/log/radio-bridge` | the radio bridge (one line when `OPENCCU_RADIO=none`) |
| `/log/multimacd` | `multimacd`, shared radio mode only (`OPENCCU_RADIO_MODE=shared`) |
| `/log/rfd` | `rfd` (BidCos-RF), shared radio mode only |
| `/log/hmm` | Homematic Manager |
| `/log/init` | the two start steps (checks, `ready: ...` line) |
A service directory holds `current` (the file being written) and older files named `@<timestamp>.s`. Every line starts with a UTC
timestamp, for example `2026-12-29 15:15:59.288777399  openccu: ...`.
## Rotation
`s6-log` starts a new file when `current` reaches 1,000,000 bytes and keeps the 10 newest old files, so a service uses about
11 MB at most. The radio bridge writes more at `debug` and `trace`: its files are 5,000,000 bytes each, about 55 MB at most.
`/log/init` rotates once, at 1,000,000 bytes (`current` and `previous`). The files of one service never grow
without bound and no file collects the lines of all services.
## Levels
| Variable | Default | Meaning |
| --- | --- | --- |
| `OPENCCU_LOG_LEVEL` | `info` | `error`, `warn`, `info`, `debug` or `trace`, for every service that has a level |
| `OPENCCU_LOG_LEVEL_HMM` | value of `OPENCCU_LOG_LEVEL` | the Homematic Manager only. It has no `trace`; `trace` becomes `debug` |
| `OPENCCU_LOG_LEVEL_BRIDGE` | value of `OPENCCU_LOG_LEVEL` | the radio bridge only, see [Radio module](radio.md#logs) |
`rfd` and `multimacd` (shared radio mode) take their level from the openccu-lite log settings, not from these variables: `LOGLEVEL_RFD` and
`LOGLEVEL_MULTIMACD` in `/data/etc/config/syslog` (or the log level page of the web UI). `rfd` writes to the console whatever `Log Destination` its
`rfd.conf` names (the container has no syslog), so its lines reach `/log/rfd`. The default `LOGLEVEL_RFD=5` logs errors only; `rfd` starts with
one line in `/log/rfd` that names the level. For BidCos-RF diagnosis set `LOGLEVEL_RFD=2` (info) or `1` (debug) and restart the container.

A value that is not one of the five names stops the container with a message that names the variable. `occulited`, lighttpd and
HMIPServer have no level setting of the kind, so the variables do not change them.
## The volume
`/log` is a volume of the image (mode 1777, not under `/data`). The engine therefore provides a volume that any `--user` can write to. Backups contain only `/data`, so logs never go into a `.sbk` file ([Volumes](volumes.md)). An anonymous
volume stays on the host after `rm`; use `rm -v` to remove it with the container.
To keep the logs on the host, mount a directory or a named volume:
```sh
podman run ... --user 1000:1000 -v openccu-log:/log ...
# a host directory must belong to the container uid
mkdir -p /srv/openccu-log && chown 1000 /srv/openccu-log   # rootless Podman: podman unshare chown 1000 /srv/openccu-log
podman run ... --user 1000:1000 -v /srv/openccu-log:/log ...
```
Only the container uid can read the files (mode 0600 and 0700). If a later run uses another uid, it cannot read the old files.
## When /log is not writable
If the uid cannot write to `/log` (a bind mount that belongs to somebody else), the container still starts. Each service logs only
to the container output, and the start log says `/log is not writable by uid N`.
