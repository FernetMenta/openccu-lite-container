# Documentation
This project runs [openccu-lite](https://git.openccu-lite.de/openccu-lite/openccu-lite) as an unprivileged container for Podman and
Docker. The [repository README](../README.md) shows what it is and how to start it. These pages are the details.
## Using the container
- [Environment variables](environment-variables.md): every `OPENCCU_*` setting with default, allowed values and meaning.
- [Volumes](volumes.md): `/data` and `/log`, the user, bind mounts, and what a backup holds.
- [Networking](networking.md): the bridge network, the ports, classic RPC, client registration from other networks, reverse proxy and TLS.
- [Radio module](radio.md): `OPENCCU_RADIO`, USB and HB-RF-ETH, device access, LEDs, the shared BidCos-RF/HmIP mode, the radio bridge logs.
- [Backup, restore and import](restore-backup.md): make a backup, restore it, import the backup of an OpenCCU.
- [Upgrading](upgrading.md): pull a new image, what is kept, the way back.
- [Migrating from OpenCCU](migrating-from-openccu.md): what differs in the container, with a link to openccu-lite's own guide.
- [Examples](examples/README.md): Quadlet (rootful and rootless), `podman kube play` and Compose files.
## Background
- [What the container does and does not do](container-mode-scope.md): which openccu-lite features work, which are switched off, and what plain HTTP means for clients.
- [Architecture](architecture.md): the components, how they depend on each other, and why the image is built this way.
- [Process priority](priority.md): nice values, real-time priority for the radio bridge, CPU weight, and how to grant them with Podman, Quadlet, `kube play` and Compose.
- [Logging](logging.md): where each service writes its log, rotation, log levels and how to keep the logs on the host.
- [Building the image](building.md): the `Dockerfile`, how the inputs are derived from the openccu-lite version, local builds, the release process and CI, checks.
- [Architecture decision records](adr/): the reasons behind the main decisions, one file each.
## Directory guide
| Path | Purpose |
| --- | --- |
| `README.md`, `LICENSE`, `NOTICE`, `CHANGELOG.md` | Overview and quick start; the Apache-2.0 licence of the repository; the licences and notices of what the image contains; the changes of each release |
| `Dockerfile` | The one multi-stage build of the image, see [building.md](building.md) |
| `versions.env` | Pins of the test tooling only (the 16 KiB page size VM test); the image inputs are derived from the openccu-lite version |
| `Makefile` | Short names for build, test and smoke commands (`make help`) |
| `.dockerignore`, `.gitignore`, `.hadolint.yaml`, `.yamllint` | Build context, git and linter settings |
| `docs/` | Documentation for users: this guide |
| `docs/examples/` | Deployment files: Quadlet, `podman kube play`, Compose |
| `docs/adr/` | Architecture decision records: one file per decision, with context and consequences |
| `image/` | Files copied into the image as they are: the s6 service definitions (`etc/s6-overlay`) and the start scripts (`usr/libexec/openccu-container`) |
| `build/scripts/` | Programs you run: local build (`build-local.sh`), derivation of the inputs, the release scripts of the workflows, export of the image file system, comparison, web manifest |
| `build/lib/` | Helper code of the build: derivation helpers, agreement checks of the derived versions, assembling the root file system, eQ-3 file lists. Used by the `Dockerfile` and the scripts |
| `patches/` | Patches to upstream sources, one directory per source (`eq3`, `eq3-config`, `lighttpd`, `occulited`) |
| `rfbridge/` | The radio bridge `rfbridge` and the measuring tool `rfmeasure` (Go, GPL-2.0-or-later, own `LICENSE` and `README.md`) |
| `tests/` | Unit tests (`test_*.sh`), static image checks, the smoke tests that start the image, the radio emulator `fake-radio.py`, the 16 KiB page kernel test in `tests/vm16k/` |
| `.github/` | GitHub Actions workflows: CI, build and publish, release promotion, weekly base refresh |
| `.kiro/` | Project notes of the maintainers (requirements, design, task list, evidence, working notes, drafts). Not user documentation and not on `main`: it is the branch [`specs`](https://github.com/FernetMenta/openccu-lite-container/tree/specs), checked out as a git worktree at `.kiro/` (`git worktree add .kiro specs`) |
| `.cache/` | Local only, not in git: downloaded sources, exported file systems, test logs. `make clean` removes the exported trees |
| `.agents/` | Local only, not in git: working files of the AI agent workflows used during development (plans, reviews, logs) |
