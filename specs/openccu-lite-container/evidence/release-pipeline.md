# Release pipeline and derived inputs (Task 10): evidence and assumptions

Date: 2026-12-30. Work tree on `main`, nothing committed. User-facing description: `docs/building.md`, decision: `docs/adr/0008-derived-inputs-and-release.md`.

## Derivation for openccu-lite 3.0.2 against the old pins

`build/scripts/derive-inputs.sh 3.0.2` (about 42 s, exit 0) against `git show HEAD:versions.env`:

* Identical (30 keys): `LITE_COMMIT` d557b777, `EQ3_BASE_VERSION` 3.89.16 and `EQ3_BASE_COMMIT` 26b0a778, the four `EQ3_JAR_SHA256_*`,
  `OCCULITED_COMMIT` 4f0a0cd4, `JAVA_ZULU_BUILD` 21.54.201 and `JAVA_VERSION` 21.0.13.1 with both checksums (the checksum comes from
  `/zulu/packages/<uuid>`; the list endpoint has `sha256_hash: null` and also lists musl builds), `PIVCCU_COMMIT` 908d18fd and
  `PIVCCU_DRM_TREE` 52cc6f07 (newest piVCCU commit that changed `detect_radio_module/` with that tree), `S6_OVERLAY_VERSION` 3.2.3.2 and its three
  checksums, `HMM_VERSION` 4.0.1 and both checksums, and the repository and base URL keys.
* Different by design: `OCCULITED_GO_IMAGE` was the digest of golang 1.26.8, now `docker.io/library/golang:1.26-trixie` (same minor line, the
  patch level is current: go1.26.12 at the time of the build). The lighttpd Debian version is no longer a key; the build found
  1.4.79-2 (`+occ1`) as before, and the lighttpd patch sha256 c3424aeb... equals the old `LIGHTTPD_PATCH_SHA256`.
* New keys: `DRM_FORK_REPO`, `DRM_FORK_TAG` (v3.0.2), `DRM_FORK_COMMIT`.
* Removed: `DEBIAN_*`, `LIGHTTPD_*`, `USERLAND_PACKAGES` (now an `ARG` default of `runtime-base`).
* The newest stable openccu-lite tag is already 3.0.3 (`latest-lite-version.sh`); CI builds without a signal will build 3.0.3.

## Evidence behind the open points

* Manager compatibility: occulited's `docs/manifest-format.md` defines `requires.lite` (oldest openccu-lite version an add-on runs on; strict semver, a
  short value is zero-filled, absent or incomparable means no restriction). The catalogue points at the Manager's `apps/ccu-addon/files/openccu-lite.json`.
  The 4.0.1 manifest has no `requires.lite`; openccu-lite's `docs/addons.md` names no Manager version; so 3.0.2 gets the latest stable release (4.0.1).
  Releases with a pre-release flag are skipped (the GitHub list holds `v4.0.0-beta.N`).
* ioBroker.container-image has no tests for `plan-release-tags.sh` and `check-base-refresh.sh`; they were ported (source guards `CHECK_LIB`,
  `CHECK_BASE_REFRESH_LIB` kept) and tested here for the first time.
* Network failure: `derive-inputs.sh` retries three times, then exits 3 and names the URL or repository; a missing tag or file exits 4 and names it
  (`openccu-lite tag v9.9.9: not found: tag v9.9.9 in <repo>`). Under `GITHUB_ACTIONS` an `::error` annotation is added.
* Caching: derived inputs are not cached across runs (`.cache/inputs.env` locally, an artifact inside a CI run); no layer cache across runs, so apt sees
  the current archive. Within a run the builder of a job keeps its layers, so the image that is pushed is the one that was tested.
* `--pull` is passed to every `docker buildx build` (build-local, export-rootfs, www-manifest, and `pull: true` in CI). Without it the
  export build did not reuse the layers of the build: the image source op of an unpinned tag differs by resolve mode.

## Assumptions to confirm

1. Native arm64 runner `ubuntu-24.04-arm` (already used by `ci.yml`; free for public repositories). A private repository needs QEMU (documented).
2. `ci.yml` on push and pull request builds the newest stable openccu-lite version; `workflow_dispatch` takes `openccu_lite_version`.
3. Image name `ghcr.io/<lower case github.repository>`, no owner or repository name in any file.
4. The 16 KiB VM test runs in `build-publish.yml` on an amd64 runner with QEMU TCG (`timeout-minutes: 45`, run time not measured) and gates `publish`.
5. The rename `IMAGE_TAG` to `IMAGE_REF` for the reference of the loaded image (`IMAGE_TAG` is now the baked tag build arg).
6. The upgrade guard in `runtime-base` is removed (it fails whenever the archive is ahead of the base image); the simulated install is printed instead.
7. The GitHub Release of a signal tag uses generated notes (there is no CHANGELOG), no Slack step.

## Not verifiable without GitHub

The three workflows end to end; `RELEASE_PAT` triggering `build-publish`; the push to ghcr.io and `docker buildx imagetools create`; the availability
of `ubuntu-24.04-arm`; Podman and Docker smoke tests on the runners; the run time of the VM test in CI; the first-push package visibility. The
workflows were checked with actionlint and yamllint only, and the scripts they call by unit tests.
