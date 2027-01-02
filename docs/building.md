# Building the image

The image is built from one BuildKit `Dockerfile` at the repository root. The only version you give the build is the openccu-lite
version, for example `3.0.3`. `build/scripts/derive-inputs.sh` resolves every other input from the tag `v<version>` of openccu-lite
(commits, checksums, tool versions, see [How the inputs are derived](#how-the-inputs-are-derived)), `build/lib/build-args.sh` hands
the result to the build as `--build-arg`, and the build checks every download (`ADD --checksum`) and every git source
(`git rev-parse HEAD`) again. `build/scripts/build-local.sh` is the entry point. It follows the scheme of
[ioBroker.container-image](https://github.com/FernetMenta/ioBroker.container-image) (`Dockerfile`, `build/scripts/`, `build/lib/`,
`single` and `multi` modes, the same release process), so both projects are maintained the same way. The decisions are in
[ADR 0007](adr/0007-buildkit-multistage.md) and [ADR 0008](adr/0008-derived-inputs-and-release.md).

## TL;DR

```sh
# one architecture (default: the host's), loaded into docker as openccu-lite-container:local; the openccu-lite version is required:
make build OPENCCU_LITE_VERSION=3.0.3        # or: build/scripts/build-local.sh single 3.0.3
make build OPENCCU_LITE_VERSION=3.0.3 ARCH=arm64   # another architecture; needs QEMU, see Prerequisites
# linux/amd64 and linux/arm64, nothing loaded, nothing pushed:
make build-multi OPENCCU_LITE_VERSION=3.0.3  # or: build/scripts/build-local.sh multi 3.0.3
# static checks of the finished image (exports its file system first, uses the inputs of the last build):
make test-image ARCH=amd64
```

Neither build pushes anything, and neither changes a file of the repository: the derived inputs go to `.cache/inputs.env`.
Without the version, `build-local.sh` fails with exit code 1 (there is no default).

## How the inputs are derived

`derive-inputs.sh <version>` reads the tag `v<version>` of the openccu-lite repository and prints one `KEY=VALUE` line per build
argument (to `.cache/inputs.env` in `build-local.sh`). It prints a table of every resolved version and commit to the log (in CI also
to the job summary), and the image carries the same list in `/usr/share/openccu-container/inputs.txt` and in image labels.

| Input | Derived from |
| --- | --- |
| openccu-lite commit | the tag `v<version>` (the commit an annotated tag points at) |
| OpenCCU-Base version and commit | `BASE=` in `LITE-VERSION`, resolved to the tag of that name in OpenCCU/OpenCCU-Base and its commit |
| eQ-3 jar checksums | the four jars of OpenCCU-Base at that commit (`HMIPServer.jar`, `HMServer.jar`, `ESHBridge.jar`, `hmip-copro-update.jar`) |
| occulited commit | `package/occulited/occulited.mk` of openccu-lite |
| Go toolchain | `go` line of occulited's `go.mod`: the image `golang:<minor>-trixie`, so Go's patch level is current |
| Azul Zulu JRE version and checksums | `package/java-azul/java-azul.mk`; the sha256 comes from Azul's metadata API |
| `detect_radio_module` | the fork tag of `package/detect_radio_module`, mapped to the commit of the original upstream piVCCU whose `detect_radio_module/` tree is identical; no such commit fails the build, there is no fallback to the fork |
| lighttpd patch | `board/lite/patches/lighttpd/` of the openccu-lite tag, inside the build |
| Homematic Manager | the newest stable release that is compatible with this openccu-lite version, see below; checksums from the release's `.sha256` files |
| s6-overlay | the latest release; checksums from the release's `.sha256` files |

Homematic Manager compatibility: occulited's add-on manifest format has `requires.lite`, the oldest openccu-lite version an add-on runs
on (semver, a short version is zero-filled, a missing or unreadable value means no restriction). The Manager publishes its manifest
as `apps/ccu-addon/files/openccu-lite.json`. `derive-inputs.sh` reads it at the tag of each stable release, newest first, and takes the
first release that does not require a newer openccu-lite. When no release declares a requirement, that is the latest stable release.
Pre-releases are skipped. If every release requires a newer openccu-lite, the derivation fails.
What the derivation does not decide: the Debian base and the Debian packages (see [Moving base](#moving-base)).

### When something goes wrong

The derivation stops with `derive-inputs: ERROR ...` (in GitHub Actions also as an error annotation) and an exit code:

| Exit code | Meaning |
| --- | --- |
| 2 | usage: no version or a version that is not `X.Y.Z` |
| 3 | network: a host could not be reached after three tries; the message names the URL or repository |
| 4 | missing: an upstream tag, file or release that must exist is not there (for example `tag v9.9.9 in <repository>`); the message names it |
| 5 | no Homematic Manager release is compatible with this openccu-lite version |
| 6 | the upstreams disagree (for example `LITE-VERSION` of the tag names another version, or no piVCCU commit has the tree of the fork tag) |

Our patches (`patches/occulited`, `patches/eq3`, `patches/eq3-config`, `patches/lighttpd`) must apply to the derived sources. When one
does not, the build stops in that stage with a message that names the patch, the component and its version.
The occulited patches are version aware: `patches/occulited/` holds the patches for every version, `patches/occulited/<major>.<minor>.x/` the ones for one openccu-lite series, and the build applies both in the order of their number (`build/lib/select-patches.sh`, rules in `patches/occulited/README.md`). A missing number fails the build. The other patch directories are not split by series.
Nothing is cached between builds. Re-running the derivation with the same version gives the same result until an upstream moves
(the Manager and s6-overlay "latest", the Go minor line).

## Moving base

The image does not pin the operating system patch level. Both Debian bases, the runtime base and the build base, are the moving tag
`debian:trixie-slim`, and apt installs from the normal Debian archive (`trixie`, `trixie-updates`, `trixie-security`), with no
`snapshot.debian.org`. A build therefore has the OS fixes of the day it ran. The lighttpd package is rebuilt from Debian's current
`trixie` source with openccu-lite's patch; when the patch no longer applies, the build fails. The base refresh (below) rebuilds the
published images when `debian:trixie-slim` is newer than the image. `build-local.sh` passes `--pull` so that a local build does not
use a stale copy of the base.
Consequences: two builds of the same openccu-lite version at different times can differ in Debian packages, `PACKAGES.txt` lists
what a build contains, and the `apt-get -s install` simulation in the build log shows which packages of the base image the archive had
already replaced.

## Single vs multi

`build/scripts/build-local.sh` takes the mode and the openccu-lite version:

* `single` (default): builds the `runtime` stage for `PLATFORM` (default: the host) and loads it into the local docker image store.
* `multi`: builds `PLATFORMS` (default `linux/amd64,linux/arm64`). Buildx cannot load a multi-platform result, so this mode checks
  that both architectures build and leaves no local image.

All compile stages (`eq3`, `lighttpd`, `rfbridge`, `occulited`, `drm`) run on the build platform and cross compile for the target.
The only step that runs code of the target architecture is `runtime-base`, which installs the Debian userland with `apt-get` into
the target's `debian:trixie-slim`. On a host of the other architecture this step runs under QEMU.

## Versioning and release tags

The image version is driven by the git tag. There are three tag shapes:

| Git tag | Role | Pushed by | Builds and publishes? |
| --- | --- | --- | --- |
| `<version>-dev-r<n>` | dev build | you, by hand | yes: the immutable dev tag only |
| `<version>-r<n>` | release build | automation | yes: the immutable tag, `<version>` and `latest` |
| `<version>` or `<version>.<n>` | release signal | you, by hand | no: it triggers the promotion |

* `<version>` is the openccu-lite version, three numeric components (`3.0.3`). It is the only version input of the build.
* `-r<n>` is the image revision. It rises when the same openccu-lite version is built again (a new Debian base, a change of this
  repository) and starts at `-r1` for each `<version>`.
* `-dev-r<n>` is a dev build. It is the only tag you push by hand while testing.

There is no `v` prefix: the git tag and the image tag are the same string. The image is `ghcr.io/<owner>/<repository>` in lower case,
for example `ghcr.io/example/openccu-container:3.0.3-r3`; the workflows take the name from `github.repository`, so any repository name works.

### Dev builds

```sh
git tag 3.0.3-dev-r1 && git push origin 3.0.3-dev-r1
# -> ghcr.io/<owner>/<repository>:3.0.3-dev-r1   (no latest, no 3.0.3 alias)
```

A dev build derives its inputs from the tag's `<version>` like a release build, but publishes only its immutable tag, so users of the
released image never get a dev build by accident. The base refresh ignores dev tags. A pre-release openccu-lite version
(`3.1.0-beta.1`) can be built as a dev build only: `3.1.0-beta.1-dev-r1` builds, `3.1.0-beta.1-r1` fails with an error, and a
`3.1.0-beta.1` signal never starts a release.

### How to release

You do not create release tags by hand. Push a plain `<version>` signal tag; `release-promote.yml` reacts to it:

```sh
git tag 3.0.3   && git push origin 3.0.3      # release openccu-lite 3.0.3 (or release it again after changes here)
git tag 3.0.3.1 && git push origin 3.0.3.1    # a further signal for an already released version (the .1 is only a nudge)
```

The workflow (with `build/scripts/plan-release-tags.sh`) reduces the signal to `<version>` (`3.0.3.1` gives `3.0.3`), checks that
openccu-lite has the tag `v<version>`, and creates the next release revision of that version only: `<version>-r<highest+1>`, or
`<version>-r1` when only dev tags exist. It also creates a GitHub Release for the signal tag. Other versions are not
touched. The new release tag triggers `build-publish.yml`.

Before the signal, write the changes into [CHANGELOG.md](../CHANGELOG.md) under a header for the signal tag, for example
`## [3.1.0.0] <date>` (rename the `## [WORK IN PROGRESS]` section). The GitHub Release takes its notes from the section for
the exact signal tag, else from the section for `<version>` (`## [3.0.3]`), else GitHub's generated notes.

### What CI publishes

On a release tag (`3.0.3-r3`):

| Image tag | Kind | Points at |
| --- | --- | --- |
| `3.0.3-r3` | immutable | this build |
| `3.0.3` | moving | the newest revision of this openccu-lite version |
| `latest` | moving | the newest release; a rebuild of an older version does not take it (`build/scripts/decide-latest.sh`) |

On a dev tag (`3.0.3-dev-r2`) only the immutable tag is published.

### The image tag is baked into the image

The tag is passed to the build as `IMAGE_TAG` and written to `/usr/share/openccu-container/image-tag` and to the label
`org.opencontainers.image.version`. The entrypoint prints it as the first line of the container log, with the component versions:

```
openccu-lite-container 3.0.3-r3 (openccu-lite 3.0.3, OpenCCU-Base 3.89.16)
```

`build-local.sh` takes the tag from `IMAGE_VERSION_TAG` (default `local`); a plain `docker build` without `--build-arg IMAGE_TAG=...`
shows `unknown`. Every resolved version and commit is also in the labels `openccu-container.<component>.version` and `.commit` and in
`/usr/share/openccu-container/inputs.txt`. The label `org.opencontainers.image.source` (set by CI) names the repository, which is where the
source offers in `NOTICE` point.

### Automatic revision bumps (newer base image or changed inputs)
A scheduled workflow, `base-refresh.yml` (Mondays 03:17 UTC), keeps the two newest minor lines current:
1. It takes the highest `<version>` of each `X.Y` line from the existing `<version>-r<n>` release tags and keeps the two newest lines.
   Versions that only have dev tags are not refreshed.
2. For each, `build/scripts/check-base-refresh.sh` finds the highest revision and reads the labels of the published image (no pull).
   It refreshes when one of these holds:
   * the base from the label `org.opencontainers.image.base.name` (`debian:trixie-slim`) has a newer `created` time than the
     published image;
   * the Homematic Manager (`openccu-container.homematic-manager.version`), s6-overlay (`openccu-container.s6-overlay.version`) or
     Go image (`openccu-container.go.image`) recorded in the labels differs from what `derive-inputs.sh <version>` resolves today.
     The `derive-inputs.sh` of the tag `<version>-r<n>` runs, the same scripts the rebuild uses, so the rebuild ends the difference.
3. Then it creates and pushes `<version>-r<n+1>` at the commit of `<version>-r<n>`. That push triggers `build-publish.yml`, which
   rebuilds and publishes. The log and the job summary name the reason: the base image is newer, or the input, with the recorded
   and the new value. The `-r<n>` tags have no release notes of their own.
The pins that follow the tag `v<version>` of openccu-lite (lite commit, OpenCCU-Base, occulited, Azul JRE, detect_radio_module) are
not compared: they do not change for a released version. The Go image comes from the `go.mod` of that pinned occulited commit, so it
changes only if the derivation changes; it is compared because it is cheap. Images built before the label
`openccu-container.go.image` existed are not compared for the Go image.
The refresh only decides and tags. Comparing `created` times needs no stored digest. A security update that Debian ships to the
archive without a new `debian:trixie-slim` image is not seen by the check; the next base image, or the next release, brings it.
> **`RELEASE_PAT` makes automation-created tags publish by themselves.** This applies to `release-promote.yml` and `base-refresh.yml`.
> A tag pushed with the default `GITHUB_TOKEN` does not trigger other workflows, so `build-publish` would not start. Create a
> repository secret `RELEASE_PAT` (a fine-grained token with `contents: write`, or a classic token with `repo`). Without it the tag is
> still created, the job warns, and you run `build-publish` by hand.

`release-promote.yml` and `base-refresh.yml` also run by hand (`workflow_dispatch`) with a `dry_run` input that only reports what they
would tag (for `base-refresh.yml` with the reasons). A manual `release-promote.yml` run needs the `version` input (for example `3.0.3`).

## CI

| Workflow | Runs on | What it does |
| --- | --- | --- |
| `build-publish.yml` | push to `main`, pull requests, tags `<version>-r<n>` and `<version>-dev-r<n>`, manual | lint (shellcheck, hadolint, yamllint, actionlint); plan (parse the tag, or take the versions to build, see below; derive their inputs, `make test`); per version and architecture on a native runner: build, `make test-image`, smoke tests. All of this runs for every trigger. Only a tag then pushes by digest and creates the multi-architecture manifest with its tags. Other runs build `<version>-dev-r0` of each version and publish nothing. Lint does not gate the publish. |
| `release-promote.yml` | tags `<version>` and `<version>.<n>`, manual | signal to `<version>-r<n>` (above) |
| `base-refresh.yml` | weekly, manual | base refresh (above) |

A newer push to a branch or pull request cancels the running run of the same ref; a tag run is never cancelled. A tag run cancels the queued or running `main` run of the same commit, because it builds and tests the same things and more. Pull requests run with read-only permissions and never push.

amd64 builds run on `ubuntu-24.04`, arm64 builds on the native runner `ubuntu-24.04-arm` (free for public repositories). The runner image
brings Docker, Buildx and Podman. For a private repository, which has no free arm64 runner, change the runner of the arm64 matrix entry to `ubuntu-24.04`
and add `docker/setup-qemu-action` before the build; the build then runs `runtime-base` of arm64 under QEMU (slower, otherwise the same).
Layers are cached inside one job only: the Debian base moves, so a cache across runs would hide the current archive.
The image is pushed to `ghcr.io` with the workflow's `GITHUB_TOKEN` (`packages: write`). The first push creates the package; set it to
public in the package settings if the image is meant to be public.

### Which versions CI builds
A tag run builds the version of its tag. A manual run with a version builds that version. A push to `main`, a pull request and a manual run without a
version build the newest version of each of the two newest minor lines (`X.Y`) of openccu-lite, the same two lines that the weekly refresh keeps
current: the image has to build and pass its tests for both. A pre-release counts while it is newer than the newest stable version, so with the
tags `v3.0.3` and `v3.1.0-rc.2` CI builds 3.0.3 and 3.1.0-rc.2, and after `v3.1.0` 3.0.3 and 3.1.0 (the newest `3.1.x`). The build and test jobs run as a
matrix of version and architecture; lint and the unit tests run once. Each extra version doubles the build and smoke time of a run.

## Configuration (environment overrides)

`build/scripts/build-local.sh [single|multi] <openccu-lite-version>` reads these environment variables:

* `CONTAINER_ENGINE`: `docker` (default) or `podman`. See [Building with Podman](#building-with-podman).
* `IMAGE_REF`: reference of the loaded image (default `openccu-lite-container:local`).
* `IMAGE_VERSION_TAG`: the tag baked into the image (default `local`), see [above](#the-image-tag-is-baked-into-the-image).
* `INPUTS_FILE`: an inputs file written by `derive-inputs.sh` to use as it is, without the network (default: derive into
  `.cache/inputs.env`). `make test-image`, `make smoke` and `www-manifest.sh` read the same file.
* `BUILD_TARGET`: `Dockerfile` stage to build (default `runtime`). An unknown stage falls back to `runtime` with a warning.
* `PLATFORM`: `single` mode platform, for example `linux/arm64` (default: the host).
* `PLATFORMS`: `multi` mode platform list (default `linux/amd64,linux/arm64`).
* `BUILDX_BUILDER`: the Buildx builder (read by `docker buildx`). `multi` needs a `docker-container` builder.

Other scripts in `build/scripts/`:

* `export-rootfs.sh <amd64|arm64>` builds the stage `rootfs-tar` and writes `.cache/out-<arch>/image-rootfs.tar` (the file system of
  the image) and `.cache/out-<arch>/debian-base.tar` (the Debian base root). `make test-image` and `compare-rootfs.sh` read them.
* `compare-rootfs.sh OLD.tar NEW.tar [OLD.json NEW.json]` compares two file system tars member by member (type, mode, owner, link
  target, size, sha256; no mtimes) and, with the `inspect` JSON of both images, the image configuration.
* `derive-inputs.sh <version> [file]` derives the inputs (above); `make derive OPENCCU_LITE_VERSION=3.0.3` runs it.
* `lite-versions.sh` prints the openccu-lite versions that CI builds without a release signal (below); `newest-lines.sh <count> <version>...` is the
  one definition of "the newest minor lines", used by it and by `refresh-versions.sh`;
  `check-lite-tag.sh <version>` checks that the tag `v<version>` exists.
* The release scripts of the workflows: `parse-release-tag.sh`, `plan-release-tags.sh`, `decide-latest.sh`, `refresh-versions.sh`,
  `check-base-refresh.sh` (all covered by unit tests, `make test`).
* `www-manifest.sh` rewrites `tests/www-manifest.txt` from the generated reference `/www` (by hand, when a new openccu-lite or OpenCCU-Base version changes the web files).

Examples:

```sh
IMAGE_REF=openccu-lite-container:dev make build OPENCCU_LITE_VERSION=3.0.3
BUILDX_BUILDER=mybuilder build/scripts/build-local.sh multi 3.0.3
PLATFORM=linux/arm64 BUILDX_BUILDER=mybuilder build/scripts/build-local.sh single 3.0.3
```

## Stages

Stage names are lower case. "Build platform" stages cross compile or only handle files.

| Stage | Base | What it does |
| --- | --- | --- |
| `debian-build` | `debian:trixie-slim`, build platform | Base of all tool stages (the normal Debian archive) |
| `base` | `debian:trixie-slim` of the target architecture | The trixie-slim root of the target |
| `base-tar` | `debian-build` | `/out/debian-base.tar`, the base root as a tar (for the static tests) |
| `lite-src` | `debian-build` | Git source of openccu-lite at `LITE_COMMIT`, commit check, `git archive` of the glue paths, agreement check of the derived versions |
| `lite-glue` | `debian-build` | openccu-lite glue files: shebang and checksum rewrites, `bash -n`, shellcheck, bashism scan |
| `eq3-split` | `debian-build` | OpenCCU-Base at `EQ3_BASE_COMMIT`: path filter, jar checks, config patch, device type check |
| `eq3` | `debian-build` | Cross build of `rfd`, `hs485d`, `multimacd`, `crypttool`, `eq3configcmd`, their libraries and `libbindlo.so`; applies `patches/eq3/*.patch` (two `multimacd` patches) before the build and fails on a reject or a compiler warning |
| `lighttpd` | `debian-build` | Debian's current `lighttpd` source package with the patch of the openccu-lite tag (the build fails when it does not apply), cross built (`+occ1` packages, source, `SOURCE.txt`) |
| `www-gen` | `debian-build` | `/www` (device pictures, `DEVDB.tcl`, string table) from the filtered Base tree |
| `www` | `www-gen` | Compares the generated `/www` with `tests/www-manifest.txt` on every build |
| `www-ref` | `scratch` | The reference `/www`, only for `www-manifest.sh` |
| `java-<arch>`, `java-pkg`, `java` | `scratch`, `debian-build` | Azul Zulu JRE by `ADD --checksum` |
| `hmm-<arch>`, `hmm-pkg`, `hmm` | `scratch`, `debian-build` | Homematic Manager add-on package by `ADD --checksum`, layout check |
| `s6-<arch>`, `s6` | `scratch`, `debian-build` | s6-overlay (noarch and architecture tar) by `ADD --checksum` |
| `rfbridge` | Go image (`OCCULITED_GO_IMAGE`, derived), build platform | `rfbridge` and `rfmeasure` from `rfbridge/` (GPL-2.0-or-later): gofmt, vet, `go test`, static cross build without cgo |
| `occulited` | Go image (`OCCULITED_GO_IMAGE`, derived), build platform | `occulited` from `OCCULITED_COMMIT` with `patches/occulited` (parent folder and series folder): gofmt, vet, test, cross build |
| `drm` | `debian-build` | `detect_radio_module` from `PIVCCU_COMMIT`, cross built |
| `runtime-base` | `base` (target architecture) | Debian userland by `apt-get install` from the current archive, lighttpd `+occ1` packages, service users, links, CA directory; the only stage that runs target code |
| `assemble` | `debian-build` | `build/lib/assemble-rootfs.sh`: merges s6-overlay, the built programs, `/www`, jars, glue and `image/` into a delta over `runtime-base`; then writes the image tag and `inputs.txt` |
| `runtime` | `runtime-base` | `COPY --from=assemble`, labels (image tag, resolved versions and commits), environment, `USER 1000:1000`, entrypoint. This is the image. |
| `rootfs-tar-build`, `rootfs-tar` | `debian-build`, `scratch` | The file system of `runtime` as a tar, plus the base tar (`export-rootfs.sh`) |

## Taking a new openccu-lite version

1. `make test` (unit tests), then `make build OPENCCU_LITE_VERSION=<version>`. There is nothing to edit: the derivation reads the new
   tag. The build fails with a message when a patch of this repository no longer applies, a checksum differs or the upstreams disagree.
2. When the web files change, run `build/scripts/www-manifest.sh` and review the diff of `tests/www-manifest.txt`.
3. `make test-image` and `make smoke`.
4. A new minor line (`3.2.x`) needs its series in two places, otherwise the build or the tests fail on purpose:
   * Patches: `patches/<project>/3.2.x/NNNN-*.patch` for the patches that differ from the older series; the numbers run from 0001 without a
     gap (`build/lib/select-patches.sh`, `tests/test_select_patches.sh`).
   * Test expectations: the smoke scripts read the series from the label `openccu-container.openccu-lite.version` of the image
     (`tests/series.sh`). Add the series to `KNOWN_SERIES` there, and give every check that is guarded with `is_series 3.0.x` or `is_series 3.1.x`
     (grep for `is_series`) the expectation of the new series. An image of a series that is not in the list fails all smoke scripts at the start.
5. Release: push the signal tag (`<version>`), see [How to release](#how-to-release).


## Checks of the image

There is no separate gate stage (the image has no installer to check); the checks run on the finished image:

* In the build: stage `www` (the generated `/www` equals the release apart from the homebrew files), the agreement checks of the
  derived versions in `lite-src` and `eq3-split`, the ELF page-size checks of `eq3` and `drm`, `gofmt`, `go vet` and `go test` of `rfbridge`, the foreign-ELF and replace-a-package-file
  guards of `assemble`.
* `make test-image ARCH=<arch>` (also `make verify`) exports the file system and runs `tests/image-static.sh` (ELF machine type,
  licences and source offers, the image tag and `inputs.txt`, no setuid or setgid bit, links, `/var` layout, services, users and groups, no appliance files, CA
  bundle, ELF alignment of at least 0x10000 on arm64) and `tests/image-paths.sh` (required paths, every `NEEDED` library present).
* `make test` runs the unit tests of the shell scripts (no engine, no network): the derivation and the release scripts run against local repositories
  and a local HTTP server, the tag rules, the base-refresh decision runs against a stub registry, and the first log line.
  `make lint` runs shellcheck, hadolint, yamllint and actionlint (those installed). The Go tests of the bridge run in the build stage `rfbridge`, or by hand: `cd rfbridge && go vet ./... && go test ./...`.
* `make smoke` runs the image with Podman (and Docker with `SMOKE_ENGINES="podman docker"`): `tests/smoke.sh`, `smoke-radio.sh`, `smoke-container.sh`, `smoke-hmm.sh`.

## Building with Podman

Podman is the runtime for the smoke tests, not a build engine for this `Dockerfile`. `podman build` (5.7.0) fails at the first git
source with `ADD --keep-git-dir is not supported`: the git sources (`ADD --keep-git-dir=true <repo>#<commit>`) need BuildKit.
`CONTAINER_ENGINE=podman` in `build-local.sh` is therefore not supported.
To build with Docker and run with Podman: `make import` (`docker save | podman load`).

## Prerequisites

* Docker with Buildx (`docker buildx version`). `docker buildx build` handles `ADD --keep-git-dir` with a commit and heredoc `RUN`.
* `python3`, `bash`, `git`, `curl` and `jq` (the derivation, the helper scripts and the unit tests).
* For `multi`, a Buildx builder of the `docker-container` driver (`docker buildx create --name mybuilder --driver docker-container`).
* QEMU is needed only for the `runtime-base` step of a foreign architecture: register it with
  `docker run --privileged --rm tonistiigi/binfmt --install arm64` (or `all`), then restart the builder
  (`docker buildx stop mybuilder`) so that it lists the platform. A build for the host's own architecture needs no QEMU, and the
  compile stages need none on any host.
* For `make smoke`: Podman.
* Network access to `git.openccu-lite.de`, GitHub (`github.com`, `api.github.com`, `raw.githubusercontent.com`), `api.azul.com`,
  `cdn.azul.com`, `hub.docker.com`, Docker Hub and `deb.debian.org`. A build can run without the derivation when you give `INPUTS_FILE`.
