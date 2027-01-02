# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/). Versions follow openccu-lite: the
first three components are the openccu-lite version the image is built from, a fourth component counts releases of
the image for the same openccu-lite version (the signal tag, see [docs/building.md](docs/building.md)).

<!--
    Placeholder for the next version (at the beginning of the line):
    ## [WORK IN PROGRESS]
-->

## [WORK IN PROGRESS]

### Added

- First release: openccu-lite as a container that runs as one unprivileged user, without `--privileged`, without
  capabilities and without kernel modules on the host, for amd64 and arm64 (including the 16 KiB pages of the
  Raspberry Pi 5).
- Debian trixie-slim userland; the eQ-3 daemons built from OpenCCU-Base source at the version openccu-lite uses.
- Radio module through occulited's external radio backend: the Interfaces page shows the hardware and serial number of the module; without `OPENCCU_RADIO` the container runs with virtual devices only.
- Radio bridge `rfbridge` for HB-RF-USB-2 and HB-RF-ETH, with real-time priority when the engine grants it, log levels
  and counters.
- BidCos-RF and HmIP on one DualCoPro radio module (`OPENCCU_RADIO_MODE=shared`).
- Homematic Manager bundled and shown in openccu-lite's add-on menu as on the appliance.
- Login on by default, switchable off with `OPENCCU_AUTH=off`.
- Import of an OpenCCU backup (`.sbk`), logging to `/log` with rotation, the image tag in the first log line.
- Classic RPC for existing `hm-rpc` instances, off by default (`OPENCCU_CLASSIC_RPC=on` switches it on; it carries no device names), client registration limited to local networks
  (`OPENCCU_LOCAL_NETWORKS`), the JVM heap of HMIPServer (`OPENCCU_HMIP_HEAP_MB`).
- Multi-architecture images (amd64, arm64) on `ghcr.io`, tagged `<version>-r<n>`, `<version>` and `latest`, with a weekly rebuild
  when the Debian base image is newer.
- Documentation for users: environment variables, volumes, networking, backup and restore, upgrading, migration from OpenCCU and
  deployment examples.
