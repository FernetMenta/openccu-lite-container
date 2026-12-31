# openccu-lite-container
[openccu-lite](https://git.openccu-lite.de/openccu-lite/openccu-lite) as a container that runs as one unprivileged user (rootless
Podman, Docker, Quadlet, Compose), without `--privileged`, without capabilities and without kernel modules on the host. For `amd64`
and `arm64`, including the 16 KiB page kernel of the Raspberry Pi 5.
Documentation: [docs/README.md](docs/README.md). What each folder of the repository is for: [directory guide](docs/README.md#directory-guide).
## Why
openccu-lite is distributed as a full system image for the Raspberry Pi and as a virtual machine; it provides no container image.
OpenCCU does provide one, but it must run with `--privileged` and loads kernel modules into the host. A privileged container has full
access to the host, which removes the isolation that is the reason to use a container in the first place.
Home automation today rarely uses a single protocol. A typical installation combines Homematic with Zigbee, Matter and others, each
served by its own system, with ioBroker or Home Assistant on top. Running each of them as its own container on one host keeps them
separate, easy to update and easy to replace. This project makes the Homematic part fit that model.
## Highlights
* **Unprivileged.** One uid (default 1000, any `--user` works), all capabilities dropped, `no-new-privileges`, no setuid file, no root
  process. The container uses the engine's normal writable layer: no read-only root file system and no tmpfs mounts are needed.
* **No kernel modules on the host.** The radio module (HB-RF-USB-2 or HB-RF-ETH) is bridged in user space by `rfbridge`. For USB you
  pass the one device node.
* **HmIP, and BidCos-RF on the same module.** HmIP by default. With `OPENCCU_RADIO_MODE=shared` one module with the DualCoPro firmware
  serves BidCos-RF and HmIP. No GPIO radio modules, no BidCos-Wired.
* **Homematic Manager included.** Device pairing, device configuration and direct links, listed in openccu-lite's add-on menu. Its
  settings are kept on the `/data` volume.
* **One web port, plain HTTP** (default 8080). TLS is the job of your reverse proxy. Login is on by default.
* **Two volumes.** `/data` holds the state and is the content of the `.sbk` backup, `/log` holds the logs and is not in a backup.
* **Import of an OpenCCU backup** (`.sbk`), and restore of a backup of this container.
* **Debian 13 (trixie-slim) userland, eQ-3 daemons built from source.** The daemons (`rfd`, `hs485d`, `multimacd`, `crypttool`,
  `eq3configcmd`) are built from the OpenCCU-Base source at the version that the openccu-lite release names. The glue files come
  from the openccu-lite repository at its release tag. The repository contains no eQ-3, openccu-lite or Debian binaries.
* **One version input.** Every source, commit and checksum of the build is derived from the openccu-lite version and verified. The
  image carries the list in `/usr/share/openccu-container/inputs.txt`.
## Quick start
```sh
podman run -d --name openccu --user 1000:1000 --cap-drop=ALL --security-opt no-new-privileges \
  --restart=always \
  -v openccu-data:/data -v openccu-log:/log \
  -e OPENCCU_RADIO=eth:192.168.1.50 \
  -p 8080:8080 \
  ghcr.io/fernetmenta/openccu-lite-container:3.1.0
```
Then open `http://<host>:8080`. The web UI asks for the first administrator on the first visit.
* Use a USB module instead with `--device /dev/openccu-radio:/dev/bus/usb/099/001 -e OPENCCU_RADIO=usb:10c4:8c07`, and install the udev rule that creates
  the symlink and gives access ([USB module](docs/radio.md#usb-module)).
* Publish only 8080, and only to a trusted network or behind a reverse proxy that adds TLS. The classic RPC ports 2001, 2010 and 9292
  are never published ([Networking](docs/networking.md)).
* A named volume at `/data` is writable by any uid. A bind mount must belong to the container uid ([Volumes](docs/volumes.md)).
* `--restart=always` (Quadlet: `Restart=always`) is needed: a restore or an import ends with a restart, which is the container exiting.
* The first line of the container log names the image tag and the versions of the parts:
  `openccu-lite-container 3.1.0-r1 (openccu-lite 3.1.0, OpenCCU-Base 3.89.16)`.
Ready-to-use files for Quadlet (rootful and rootless), `podman kube play` and Compose are in [docs/examples/](docs/examples/README.md).
## Configuration
All settings are environment variables. The container works without any of them: HTTP port 8080, no radio, login on, classic RPC off.
| Variable | Purpose |
| --- | --- |
| `OPENCCU_RADIO`, `OPENCCU_RADIO_MODE` | the radio module and the BidCos-RF/HmIP sharing |
| `OPENCCU_AUTH` | login on (default) or off |
| `OPENCCU_CLASSIC_RPC` | classic RPC off (default) or on |
| `OPENCCU_LOCAL_NETWORKS` | the networks that may register API clients |
| `OPENCCU_HTTP_PORT`, `OPENCCU_HMIP_HEAP_MB`, `OPENCCU_RADIO_LEDS`, `OPENCCU_LOG_LEVEL` and more | see the reference |
The complete list with defaults and allowed values: [docs/environment-variables.md](docs/environment-variables.md).
## Documentation
Start at [docs/README.md](docs/README.md). The main pages:
* [Environment variables](docs/environment-variables.md): every setting, with default and allowed values.
* [Volumes](docs/volumes.md): `/data`, `/log`, the user, and what a backup holds.
* [Networking](docs/networking.md): ports, classic RPC, client registration, reverse proxy and TLS.
* [Radio module](docs/radio.md): USB and HB-RF-ETH, LEDs, the shared BidCos-RF/HmIP mode, logs.
* [Backup, restore and import](docs/restore-backup.md) and [Upgrading](docs/upgrading.md).
* [Migrating from OpenCCU](docs/migrating-from-openccu.md): what differs in the container.
* [What the container does and does not do](docs/container-mode-scope.md), [Architecture](docs/architecture.md).
* [Process priority](docs/priority.md), [Logging](docs/logging.md), [Building and releasing](docs/building.md).
## Homematic Manager
The image carries [Homematic Manager](https://github.com/hobbyquaker/homematic-manager) (the official add-on package, pinned and
checksum verified). It is listed in the web UI's Addons tab, and you open it at `http://<host>:8080/addons/hmm/` after signing in. It uses
the system's login and needs no client registration. Its settings are kept in `/data/hmm`, so they stay across updates and are part of
a backup. With `OPENCCU_AUTH=off` it opens without a login. The Manager is the only add-on: the container has no add-on manager, so the
Addons tab lists it read-only. Design: [Architecture](docs/architecture.md#homematic-manager).
## Building and releasing
One `Dockerfile` (BuildKit). The only version input is the openccu-lite version.
```sh
make build OPENCCU_LITE_VERSION=3.0.3 ARCH=amd64    # derive the inputs, build openccu-lite-container:local
make test-image ARCH=amd64                          # static checks of the exported image
make smoke                                          # start the image with Podman and check it
make test                                           # unit tests
```
Release: push a signal tag `<version>` (for example `3.0.3`). The workflows build the multi-architecture image, run the tests and publish
`ghcr.io/<owner>/<repository>` with the tags `<version>-r<n>`, `<version>` and `latest`. Notes of each release are in
[CHANGELOG.md](CHANGELOG.md). All steps: [docs/building.md](docs/building.md).
## Tested and not tested
Tested on a Raspberry Pi 5 (16 KiB pages) with an HB-RF-USB-2 (RPI-RF-MOD board, DualCoPro firmware): HmIP with the import of an OpenCCU
backup (32 devices), BidCos-RF and HmIP on the shared module, LEDs, priority, and the Homematic Manager. The unit tests, the static
image checks, the smoke tests and the 16 KiB page test run in CI.
Not tested on hardware: the HB-RF-ETH (emulated module only), an update of device firmware, and passkeys behind a TLS proxy (they do not
work, see [Networking](docs/networking.md#reverse-proxy-and-tls)).
## License
Apache-2.0 for what is in this repository (see [LICENSE](LICENSE)). `rfbridge/` is GPL-2.0-or-later and the patches to occulited are
GPL-3.0-only (see their directories). Images contain eQ-3 components under the Homematic Software License 2.0 and other third-party
software (Debian packages, Azul Zulu, lighttpd and others), see [NOTICE](NOTICE). The HMSL 2.0 limits use and redistribution of the eQ-3
parts; read the NOTICE before you pass an image on.
