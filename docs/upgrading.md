# Upgrading
**Short version:** make a backup, pull the new image, recreate the container with the same volumes. The state stays on `/data`, the
logs on `/log`. The container itself is disposable.
```sh
podman pull ghcr.io/<owner>/<repository>:<version>
podman stop openccu && podman rm openccu
podman run -d --name openccu ... -v openccu-data:/data -v openccu-log:/log ghcr.io/<owner>/<repository>:<version>
```
With Compose: `docker compose pull && docker compose up -d`. With a Quadlet unit: pull the image and restart the unit
(`systemctl restart openccu`), or change the tag in the unit file first. Podman pulls from `ghcr.io` need no login for a public package.
## The image tags
| Tag | Meaning |
| --- | --- |
| `<openccu-lite version>-r<n>`, for example `3.1.0-r2` | One build. Never changes |
| `<openccu-lite version>`, for example `3.1.0` | The newest build of that openccu-lite version |
| `latest` | The newest release |
`-r<n>` rises when the same openccu-lite version is built again, for example when a newer Debian base image is available (a weekly job
checks) or when this repository changed. Use the immutable tag in your unit or Compose file to decide yourself when to move, or
`<version>` to follow the fixes of one version. The first line of the container log names the tag and the versions of the parts:
```
openccu-lite-container 3.1.0-r1 (openccu-lite 3.1.0, OpenCCU-Base 3.89.16)
```
## What is kept and what is not
| Kept | Replaced |
| --- | --- |
| `/data`: configuration, paired devices, keys, accounts, tokens, the Manager's profile and settings | The program files, the userland, the eQ-3 daemons, the Homematic Manager and its version |
| `/log` | The container's writable layer (`/run`, `/var`, `/tmp`) |
The container reads its settings from the environment at every start, so a new container takes the variables you give it, not those of
the old one. Write them in the unit or Compose file, not only on the command line.
The web UI cannot update the system. The update pages answer "not available in a container": the image is the update.
## Before you upgrade
1. Make a backup on the web UI's Backup page and download it ([Backup, restore and import](restore-backup.md)).
2. Optionally copy the volume as well, so that the way back is exact:
   ```sh
   podman volume export openccu-data --output openccu-data-backup.tar
   ```
3. Read the release notes in [CHANGELOG.md](../CHANGELOG.md). A new major version of openccu-lite comes with a new HMIPServer of eQ-3.
   Read the notes of openccu-lite as well.
## After you upgrade
* Check the first line of the log for the tag you wanted, and that the services came up (`podman logs openccu`).
* Open the web UI. Existing API clients (ioBroker) keep their tokens and reconnect by themselves.
* The Homematic Manager is part of the image and is updated with it. Its settings stay in `/data/hmm`.
## The way back
Start the old tag with the same volumes:
```sh
podman stop openccu && podman rm openccu
podman run -d --name openccu ... -v openccu-data:/data -v openccu-log:/log ghcr.io/<owner>/<repository>:<old tag>
```
This works while the new version did not change the files in `/data` in a way that the old version cannot read. A newer openccu-lite
version may migrate its configuration at its first start, and the container does not undo that. If the old tag does not start cleanly on
the volume, create a fresh volume from the copy or the backup you made before:
```sh
podman stop openccu && podman rm openccu
podman volume rm openccu-data
podman volume create openccu-data
podman volume import openccu-data openccu-data-backup.tar      # the volume copy, or:
# start the old tag with the empty volume and restore the .sbk on the Backup page
```
Keep the old image (`podman images`) until you are sure you do not need it.
