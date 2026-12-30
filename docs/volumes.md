# Volumes
**Short version:** mount a volume at `/data` for everything that must survive, and a volume at `/log` if you want to keep the logs.
Everything else in the container is disposable: it is rebuilt at every start.
| Path | What is in it | In the `.sbk` backup |
| --- | --- | --- |
| `/data` | All state: configuration, paired devices, keys, users and tokens, the Manager's profile | yes (except `/data/tmp`) |
| `/log` | The logs of every service, see [Logging](logging.md) | no |
Both paths are declared as volumes in the image, so an engine creates an anonymous volume when you mount nothing. Always name them
yourself, otherwise the data is hard to find and an update starts with an empty system.
## The user
The container runs as one unprivileged uid, default 1000. Any uid works: pass `--user UID:GID` (Podman, Docker) or `runAsUser` (Kubernetes).
The container never runs as root; it stops with a message if it is started as uid 0. It needs no capability, so you can use
`--cap-drop=ALL` and `--security-opt no-new-privileges`. The root file system is the engine's normal writable layer: do not
use `--read-only`, and no `tmpfs` mounts are needed.
The uid must be able to write to `/data`. A **named volume** is writable by any uid. A **bind mount** must belong to the uid:
```sh
mkdir -p /srv/openccu/data && chown 1000 /srv/openccu/data
# rootless Podman: the owner is a uid inside the user namespace
podman unshare chown 1000 /srv/openccu/data
```
If `/data` is not writable, the container stops and says which uid it runs as. Data that an earlier run created as another uid
(`/data/etc` belongs to a different uid) also stops the container. Start it with the uid of the data, or change the owner of the volume.
## `/data`
`/data` is the CCU's user file system (`/usr/local` on an appliance, which is a link to `/data` in the container). The parts you may
meet:
| Path | Content |
| --- | --- |
| `/data/etc/config` | Device and interface configuration, paired devices and keys (HmIP identity), firmware for HmIP devices (`firmware/`), and in the shared mode the BidCos-RF files (`rfd.conf`, `keys`, `ids`, `rfd/`) |
| `/data/etc/occulite` | The configuration of `occulited` (`occulited.json`), accounts, passkeys, API tokens |
| `/data/hmm` | The profile of the Homematic Manager (its settings) |
| `/data/tmp` | Temporary files and staged uploads. Emptied at every start and never part of a backup |
The container creates what is missing at every start. Do not edit files here by hand while the container runs.
### What the backup holds
A backup (`.sbk`, from the web UI's Backup page) is the content of `/data` except `/data/tmp`, directories that carry a `.nobackup` file,
`lost+found` and the files that start with a dot in the top directory. So it contains the configuration, the paired devices and keys,
the accounts and tokens, and the Manager's profile. It does not contain the logs, the image, or the environment variables of the container.
Restore, import and the way back: [Restoring a backup](restore-backup.md).
## `/log`
`/log` has mode 1777, so any uid can write to it when the engine provides a fresh volume. One directory per service, written by `s6-log`
with a size limit and a fixed number of files. The logs are not in any backup. If the uid cannot write to `/log`, for example with a
bind mount that belongs to somebody else, the container still starts and logs to the container output only. Details, rotation and a
bind mount example: [Logging](logging.md#the-volume).
## Everything else
`/run`, `/var` and `/tmp` are in the writable layer. The entry point empties them at every start, so a restart of the same container
behaves like a new one. Nothing there needs to be kept. Recreating the container (for example for a new image) drops the layer; the
volumes stay.
## Examples
Podman, named volumes:
```sh
podman run -d --name openccu --user 1000:1000 --cap-drop=ALL --security-opt no-new-privileges \
  --restart=always -v openccu-data:/data -v openccu-log:/log -p 8080:8080 \
  ghcr.io/<owner>/<repository>:<version>
```
Complete files for Quadlet, `podman kube play` and Compose are in [examples/](examples/README.md).
