# ADR 0008: Inputs derived from the openccu-lite version, moving Debian base, release pipeline

Status: accepted (2026-12-29). Date: 2026-12-29. Amends [ADR 0006](0006-debian-userland.md) and [ADR 0007](0007-buildkit-multistage.md)
(decisions 2, 4 and 6). Build and release guide: [docs/building.md](../building.md).

## Context

Every input of the image was a pin in `versions.env`: commits, checksums, a Debian image digest and a `snapshot.debian.org` date.
A new openccu-lite release meant editing about 40 values by hand, and the OS patch level of a published image was frozen at the day
of the pin, so security fixes needed a pin bump. The user's other project, `ioBroker.container-image`, publishes to ghcr.io with a tag
scheme, a promotion workflow and a weekly base refresh, and the user asked for the same here (2026-12-28 and 2026-12-29).

## Decision

1. **The openccu-lite version is the only version input.** CI takes it from the release signal tag (`3.0.2.1` gives `3.0.2`); a local
   build gets it as a required parameter (`build-local.sh` fails without it; there is no default) and never edits a file of the repository.
2. **Everything else is derived at build time** by `build/scripts/derive-inputs.sh` from the tag `v<version>` of openccu-lite: the lite
   commit, OpenCCU-Base (`BASE=` in `LITE-VERSION`, resolved to the tag and commit of OpenCCU/OpenCCU-Base, jar checksums from that
   commit), the occulited commit (`occulited.mk`), the Azul Zulu version (`java-azul.mk`, checksums from Azul's metadata API),
   `detect_radio_module` (the fork tag, mapped to the commit of the original piVCCU with an identical tree; no equal tree fails the
   build), the Go toolchain (the minor line of occulited's `go.mod`, as `golang:<minor>-trixie`) and the lighttpd patch (inside the build).
   Not from openccu-lite: s6-overlay is the latest release; the Homematic Manager is the newest stable release that is compatible with
   the openccu-lite version (`requires.lite` in the Manager's add-on manifest, see occulited's manifest format; the newest release when
   none declares a requirement). Checksums come from the release pages. Every resolved value is in the build log, the image labels
   and `/usr/share/openccu-container/inputs.txt`. `versions.env` keeps only the test tooling pins of the 16 KiB VM test.
3. **No reproducible OS patch level.** Both Debian bases use the moving tag `debian:trixie-slim`, apt reads the normal archive plus
   `trixie-security`, and there is no `snapshot.debian.org`. The lighttpd package is rebuilt from Debian's current source with the
   openccu-lite patch; a patch that no longer applies stops the build. The guard that failed the install when apt would upgrade a package
   of the base is removed (it fails whenever the archive is ahead of the base image); the simulated install is printed instead.
4. **A failure names what failed.** The derivation has its own exit codes (3 network after three tries, 4 missing upstream tag or file, 5 no
   compatible Manager, 6 inconsistent upstream) and each patch application in the Dockerfile reports the patch, the component and its version.
5. **The image tag is baked in.** Build arg `IMAGE_TAG` (CI: the pushed git tag; `build-local.sh`: `IMAGE_VERSION_TAG`, default `local`; a plain
   build: `unknown`) goes to `/usr/share/openccu-container/image-tag` and the label `org.opencontainers.image.version`. The entrypoint prints
   `openccu-lite-container <tag> (openccu-lite <version>, OpenCCU-Base <version>)` as the first line of the log.
6. **Release process as in ioBroker.container-image, on ghcr.io.** `<version>` or `<version>.<n>` is a release signal (never built);
   `release-promote.yml` creates `<version>-r<n+1>`; `build-publish.yml` builds both architectures on native runners, tests them, and pushes
   the immutable tag, `<version>` and (for the highest version) `latest`; `<version>-dev-r<n>` pushes the immutable tag only; there is no `v`
   prefix. `base-refresh.yml` runs weekly for the two newest minor lines and tags `<version>-r<n+1>` at the commit of `<version>-r<n>` when the
   `created` time of the base is newer than the one of the published image. The image name is `ghcr.io/<lower case github.repository>`.
7. **Layers are not cached between CI runs**, so apt always sees the current archive.

## Consequences

* A new openccu-lite version needs no edit: tag, derive, build, test, signal. Patches of this repository (`patches/*`) are the part that can
  need work, and the build says which one.
* Two builds of one version at different times can differ in Debian packages and in the Manager or s6-overlay "latest". `PACKAGES.txt` and
  `inputs.txt` record what a build contains. The refresh rebuild derives again.
* The refresh does not see a Debian update that arrives without a new `debian:trixie-slim` image.
* The derivation needs the network (GitHub, `git.openccu-lite.de`, Azul, Docker Hub); `INPUTS_FILE` lets a build run on a saved result.
* The 16 KiB VM test keeps pinned tooling (kernels from a snapshot) because it is test tooling, not part of the image.
* Not verifiable without GitHub: the three workflows end to end, `RELEASE_PAT` triggering the build, the push to ghcr.io, the availability of
  the arm64 runner and the run time of the VM test in CI.
