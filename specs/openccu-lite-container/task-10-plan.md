# Task 10 plan: release pipeline, weekly base refresh, build-time derivation of the inputs

Written 2026-12-29 by the planning step. Working tree: /home/rainer/progs/src/openccu-container, branch main. No worktree, no
`git commit`, `git add`, `git tag` or `git push`. Source of truth: tasks.md Task 10. Reference project: /home/rainer/progs/src/ioBroker.container-image.

## What was read (facts the plan rests on)

* Task 10 text (tasks.md lines 130-181), `versions.env` (75 lines), `Dockerfile` (956 lines), `Makefile`, `build/scripts/build-local.sh`,
  `build/lib/{build-args,lib-pins,lib-eq3,eq3-split}.sh`, `.github/workflows/ci.yml`, `.hadolint.yaml`, `docs/building.md`, ADR 0007, the entrypoint.
* The other project has `plan-release-tags.sh` (106 lines), `check-base-refresh.sh` (214 lines), workflows `release-promote.yml`,
  `base-refresh.yml`, `build-publish.yml`, and `docs/building.md` "Versioning and release tags". **It has no tests for those scripts**, so the
  tests here are new. The scripts have `CHECK_LIB=1` / `CHECK_BASE_REFRESH_LIB=1` source guards that make them unit-testable; keep them.
* `ci.yml` already builds both architectures **natively** (`runs-on: ubuntu-24.04-arm` for arm64), so no QEMU anywhere.
* Derivation sources, all checked live on 2026-12-29 against v3.0.2:
  * `LITE-VERSION`: `VERSION=3.0.2`, `BASE=3.89.16`. `git ls-remote https://github.com/OpenCCU/OpenCCU-Base.git refs/tags/3.89.16` gives
    26b0a778... (today's pin). The four jars are at `raw.githubusercontent.com/OpenCCU/OpenCCU-Base/<commit>/opt/HMServer/{HMIPServer,HMServer}.jar`,
    `.../opt/HMServer/coupling/ESHBridge.jar`, `.../opt/HmIP/hmip-copro-update.jar`; their sha256 equal today's `EQ3_JAR_SHA256_*`.
  * `package/occulited/occulited.mk`: `OCCULITED_VERSION = <40-hex commit>` (4f0a0cd4..., today's pin), `OCCULITED_SITE`.
  * `package/java-azul/java-azul.mk`: `JAVA_AZUL_VERSION = 21.54.201-ca-jre21.0.13.1` gives `JAVA_ZULU_BUILD=21.54.201`, `JAVA_VERSION=21.0.13.1`.
    Azul: `GET https://api.azul.com/metadata/v1/zulu/packages/?java_version=..&distro_version=..&os=linux&arch=<x64|aarch64>&archive_type=tar.gz&java_package_type=jre&javafx_bundled=false&latest=true&release_status=ga&availability_types=CA`
    returns `package_uuid` but **`sha256_hash` is null in the list**; `GET .../zulu/packages/<uuid>` has it (x64 f38eaca7..., equal to today's pin). Pick the entry whose `name` ends in `linux_x64.tar.gz` / `linux_aarch64.tar.gz` (the list also holds musl).
  * `package/detect_radio_module/detect_radio_module.mk`: `DETECT_RADIO_MODULE_VERSION = v3.0.2` (tag of the fork `git.openccu-lite.de/openccu-lite/piVCCU.git`).
  * occulited at its commit: `go.mod` says `go 1.26.0`; `catalog/` and `docs/manifest-format.md` exist.
  * Homematic Manager compatibility: occulited's `docs/manifest-format.md` defines `requires.lite` in an add-on's manifest as "the oldest openccu-lite
    version the addon runs on" (strict semver, shortened minimum filled with zeros, absent or not comparable = no restriction). The catalogue
    (`catalog/catalog.json`) points to HMM's manifest `apps/ccu-addon/files/openccu-lite.json`; the one in tag v4.0.1 has no `requires.lite`. openccu-lite's
    `docs/addons.md` names no HMM version. GitHub `releases/latest` is v4.0.1 and the release list also holds prereleases (v4.0.0-beta.N). So the rule is:
    walk the stable (non-prerelease) HMM releases newest first, read `apps/ccu-addon/files/openccu-lite.json` at that tag, take the first release whose
    `requires.lite` is absent, not comparable or `<=` the openccu-lite version (a missing manifest file counts as absent). That is "latest" whenever nothing
    defines compatibility. If every release declares a higher minimum, fail with a message naming the versions.
  * s6-overlay: GitHub `releases/latest` (v3.2.3.2 today); checksums from `s6-overlay-{noarch,x86_64,aarch64}.tar.xz.sha256` release assets.
    HMM checksums from `hmm-ccu-{x86_64,aarch64}-<ver>.tar.gz.sha256`.
* Tools on this machine: docker 29.8.1 (buildx), podman, gh, jq. **Not installed:** actionlint, yamllint, hadolint, shellcheck. `/tmp/lintenv` is gone.

## Decisions (made here, with the reason)

1. **Derive on the host, not inside the Dockerfile.** New `build/scripts/derive-inputs.sh <openccu-lite-version>` resolves everything and writes a
   KEY=VALUE file under the **same key names the Dockerfile already declares** (`LITE_COMMIT`, `EQ3_BASE_*`, `OCCULITED_*`, `JAVA_*`, `PIVCCU_*`, `HMM_*`, `S6_*`,
   `OCCULITED_GO_IMAGE`, `LITE_REPO`, ...). `build-args.sh` then passes them as today. Reasons: one code path for local and CI; unit-testable with local
   git fixtures; a network or missing-tag failure happens before any build step; CI derives **once** per run and every job uses that file, so the amd64 job,
   the arm64 job and the publish job cannot see different "latest" values.
2. **Failure reporting of the derivation.** Exit codes: 2 usage, 3 network (every `curl`/`git ls-remote` retried 3 times, then "cannot reach <url>"),
   4 upstream thing missing (names the tag/file/URL and what asked for it, e.g. "openccu-lite has no tag v9.9.9 at <repo>"), 5 no compatible HMM, 6 inconsistent
   upstream (e.g. mk file has no 40-hex commit, tree of the fork's `detect_radio_module` has no equal upstream commit). Messages start with `derive-inputs: ERROR`;
   when `GITHUB_ACTIONS=true` also print `::error title=derive-inputs::...`. Patch failures happen in the Dockerfile stages and each gets its own
   message (see step 3).
3. **No caching of derived inputs across runs.** Derivation takes seconds; a stale cache would hide a new s6/HMM/lighttpd release. Within a run the file is an
   artifact. Locally it is written to `.cache/inputs.env` and `INPUTS_FILE=<file>` skips derivation. BuildKit layer cache: local as usual; in CI `type=gha`
   with `scope=<run_id>-<arch>` only (shared between the test build and the push build of one run, never between runs, because the apt layers must see the
   current archive).
4. **Moving Debian base, no snapshot.** `debian-build` is `FROM --platform=$BUILDPLATFORM docker.io/library/debian:trixie-slim`; `base` is
   `FROM --platform=$TARGETPLATFORM docker.io/library/debian:trixie-slim` (the `base-amd64`/`base-arm64` stages and the `DEBIAN_MANIFEST_*`,
   `DEBIAN_IMAGE`, `DEBIAN_APT_SNAPSHOT` ARGs go). apt uses the image's own sources (trixie, trixie-updates, trixie-security on deb.debian.org). Remove the
   "an upgrade of a base package fails" guard in `runtime-base` (it would fail whenever the archive is ahead of the base image); print the simulated `Inst`
   lines instead. The label `org.opencontainers.image.base.name=docker.io/library/debian:trixie-slim` already exists and is what `check-base-refresh.sh` reads;
   drop the `base.digest` label.
5. **lighttpd follows Debian's current source.** In stage `lighttpd`: `apt-get source --download-only lighttpd` (no version), version from
   `dpkg-parsechangelog -S Version`, `+occ1` suffix, written to `/out/VERSION`. The patch comes from `lite-src` (no `LIGHTTPD_PATCH_SHA256`); the existing
   `patch --dry-run` becomes `|| { echo "ERROR: openccu-lite's lighttpd patch does not apply to Debian lighttpd <ver>; ..." >&2; exit 1; }`.
   `runtime-base` reads the version from `/in/lighttpd/VERSION`; the static `image/usr/share/licenses/lighttpd/SOURCE.txt` becomes generated (written by
   `runtime-base` next to `PACKAGES.txt`, naming Debian version, `LITE_COMMIT` and the patch) because it names the version.
6. **Go toolchain**: `OCCULITED_GO_IMAGE=docker.io/library/golang:<major.minor of go.mod's go line>-trixie` (moving patch, `GOTOOLCHAIN=local` stays; go.mod
   needs `>= 1.26.0`, a 1.26.x image satisfies it). Derivation checks the tag exists (`docker buildx imagetools inspect`, or the Docker Hub tags API when no docker).
   go.mod is read from occulited at the derived commit (`git show <commit>:go.mod` after `git fetch --depth 1 <repo> <commit>`, as the Dockerfile's ADD does).
   Today's pin was `golang:1.26.8-trixie`; the comparison will say "same minor line, patch is the current one".
7. **detect_radio_module**: clone the fork tag `v3.0.2`, `git rev-parse HEAD:detect_radio_module` gives the tree; clone upstream
   `https://github.com/alexreinert/piVCCU.git` and take the newest commit of `git rev-list master -- detect_radio_module` whose `<c>:detect_radio_module` tree equals
   it (exit 6 if none; no silent fallback to the fork, per "avoid forks"). `PIVCCU_DRM_TREE` is emitted and still checked in the Dockerfile.
8. **Image tag**: `ARG IMAGE_TAG=unknown` in `assemble` (writes `/usr/share/openccu-container/image-tag`, validated `^[0-9A-Za-z._-]+$`) and in `runtime`
   (label `org.opencontainers.image.version`). It has a default, so `build-args.sh` ignores it; `build-local.sh` and CI pass `--build-arg IMAGE_TAG=...`
   explicitly. **Naming conflict:** `build-local.sh` and the Makefile use the env var `IMAGE_TAG` for the *loaded image reference*. Rename that to `IMAGE_REF`
   (default `openccu-lite-container:local`) and use `IMAGE_VERSION_TAG` (default `local`) for the baked tag, as the task says. Update docs/building.md.
9. **Labels and log of the resolved inputs**: `runtime` gets `openccu-container.<component>.version` / `.commit` labels (openccu-lite, openccu-base, occulited,
   detect_radio_module (piVCCU commit), java, hmm, s6-overlay, lighttpd (Debian version), go image) from the ARGs; `assemble` also writes
   `/usr/share/openccu-container/inputs.txt` with the same data and `cat`s it into the build log. `derive-inputs.sh` prints a table to stderr (visible in the CI log
   and `$GITHUB_STEP_SUMMARY`).
10. **Entrypoint banner**: new POSIX file `image/usr/libexec/openccu-container/banner.sh` with `image_banner` (reads `${OPENCCU_ROOT:-}/usr/share/openccu-container/image-tag`
    and `/VERSION`; prints `openccu-lite-container <tag> (openccu-lite <LITE>, OpenCCU-Base <VERSION>)`, `unknown` for what is missing). `entrypoint.sh` sources it and
    calls it as the first statement after `set -eu` (before the uid-0 refusal). `/VERSION` is written by `assemble-rootfs.sh` already (`VERSION=`, `LITE=`).
11. **`versions.env` shrinks to the test tooling**: `VM16K_*` plus a `VM16K_APT_SNAPSHOT` (today's `DEBIAN_APT_SNAPSHOT` value, the vm16k tests and
    `lite-glue.sh`'s text use it) and `VM16K_BUILD_IMAGE=docker.io/library/debian:trixie-slim`. Header rewritten: "test tooling only; build inputs are derived by
    build/scripts/derive-inputs.sh". `USERLAND_PACKAGES` is a choice of this repo, not an upstream version: move it into the Dockerfile as an `ARG USERLAND_PACKAGES="..."`
    with default (so `build-args.sh` skips it).
12. **Consumers of the derived values** (`tests/image-static.sh`, `tests/smoke-container.sh`, `build/lib/assemble-rootfs.sh`, `tests/test_assemble.sh`, `Makefile`):
    they `source versions.env` today. They will source `${INPUTS_FILE:-$root/.cache/inputs.env}` (written by `build-local.sh`/`export-rootfs.sh`; error text:
    "run build/scripts/build-local.sh single <version> first or set INPUTS_FILE"). `assemble` stage: replace `COPY versions.env` by ARGs
    (`S6_OVERLAY_VERSION`, `EQ3_BASE_VERSION`, `OPENCCU_LITE_VERSION`) and a `RUN printf` that writes `/work/versions.env`, so `assemble-rootfs.sh` stays unchanged.
    `export-rootfs.sh` and `www-manifest.sh` read the same file (they already call `build-args.sh`). `build-args.sh` takes `DOCKERFILE ENV_FILE...` (several env files, later wins).
13. **CI version for non-tag runs.** `ci.yml` (push to main, PR) has no signal tag. Assumption: it builds the **newest stable openccu-lite tag** (new
    `build/scripts/latest-lite-version.sh`: `git ls-remote --tags`, `^v[0-9]+\.[0-9]+\.[0-9]+$`, `sort -V`, last) and `workflow_dispatch` accepts an
    `openccu_lite_version` input. This is the only way a non-tag run can have the "single version input"; flag it to the user in the report.
14. **Image name** `ghcr.io/<lowercase github.repository>` (owner and repo name from the workflow context, so the repository can be named anything and
    NOTICE/labels stay right). The reference project uses a fixed name that differs from its repo; this is an assumption, the one place to change is the `IMAGE` step
    output in the three workflows. `org.opencontainers.image.source=https://github.com/${{ github.repository }}` is set by CI; NOTICE keeps naming the commits
    through the image's `SOURCE.txt` files and says the repository URL is the `org.opencontainers.image.source` label (the "public repository URL" left open in tasks.md).
15. **arm64**: native runner `ubuntu-24.04-arm` (free for public repositories; the existing ci.yml already assumes it). If the repository is private, replace `runs-on` by
    `ubuntu-24.04` plus `docker/setup-qemu-action` (documented in docs/building.md, not implemented). Per-architecture jobs push **by digest**, a `merge` job creates the
    manifest list with `docker buildx imagetools create` (the published image is built exactly once per architecture, no rebuild after the test).
16. **Tests in CI**: `ci.yml` (push, PR): lint (shellcheck, hadolint, yamllint, **actionlint added**), `make test`, then per architecture natively: `build-local.sh single`,
    `make test-image`, `make smoke` with podman and docker (as today; version from decision 13). `build-publish.yml` (tags `<v>-r<n>`, `<v>-dev-r<n>`; `workflow_dispatch` =
    everything except publishing): `plan` (parse tag, derive, `make test`), `build` matrix (build+load, `make test-image`, `make smoke` podman+docker, then the same
    build with push-by-digest from the warm cache; tar of `.cache/out-arm64` uploaded), `vm16k` (amd64 runner, downloads the arm64 rootfs tar, runs
    `tests/vm16k/run.sh arm64` level 1, `timeout-minutes: 45`; it uses QEMU TCG, not KVM, so its duration is unmeasured: assumption, stated in the notes), `publish` (needs build, vm16k;
    only on tags). Dev tags run the same tests.
17. **Release flow = the other project's**, with scripts moved out of YAML so tests cover them: `plan-release-tags.sh` and `check-base-refresh.sh` ported
    (messages say openccu-lite), new `parse-release-tag.sh <ref-name>` (replaces the inline `parse-tag` bash; prints `kind`, `version`, `image_tag`, `release_version`, `is_dev` as `key=value`; prerelease
    versions allowed only in dev tags, `<v>-r<n>` for a prerelease and anything else exits 1 with the same messages), `decide-latest.sh <version> <tag>...`
    (the "highest release version" logic of the Decide-latest step), `refresh-versions.sh <tag>...` (the "latest 2 minor lines" awk/sort pipeline). Workflows
    `release-promote.yml` (signals `X.Y.Z` and `X.Y.Z.N`, `workflow_dispatch` with `dry_run`, `RELEASE_PAT || github.token`, GitHub Release with `--generate-notes`; there is no CHANGELOG.md here, no
    Slack step) and `base-refresh.yml` (cron `17 3 * * 1`, `dry_run`, tags `<v>-r<n+1>` at the commit of `<v>-r<n>`). The base-refresh job
    works on the published image's `base.name` label and `created` time exactly as the reference.
18. **Local verification limits**: GitHub cannot run here. Verified locally: shell unit tests, linters, derivation against the real upstreams, one amd64 build, `make test-image`,
    one container start. Not verifiable: the three workflows end to end, `RELEASE_PAT` triggering, push to ghcr.io, native arm64 runner availability, the vm16k job's runtime, `docker buildx imagetools create`.
    Record this in tasks.md.

## Ordered steps

Everything under `Dockerfile`, `image/`, `patches/` and `build/lib/` is part of the Docker build context. **Finish those before starting the long build and do not touch
them while it runs.** Files outside the context that matter for the run (`build/scripts/*`, `tests/`, `docs/`, `.github/`) may be edited during the build.

- [ ] 1. `build/scripts/derive-inputs.sh` and its pure helpers (source guard `DERIVE_LIB=1`) in `build/lib/derive.sh`. Functions: `lite_version_field`, `mk_value`,
      `go_minor_from_gomod`, `semver_ge` (strict semver as in manifest-format.md, shortened minimum zero-filled, incomparable = true), `pick_hmm_release`, `map_drm_commit`,
      `azul_sha256`, `retry` wrapper. Output file via `INPUTS_FILE` (default `.cache/inputs.env`), table to stderr, exit codes of decision 2. Base URLs and repos overridable by env
      (`LITE_REPO`, `EQ3_BASE_REPO`, `EQ3_RAW_BASE`, `PIVCCU_REPO`, `GITHUB_API`, `AZUL_API`) for tests; uses `GITHUB_TOKEN` as bearer when set (API rate limit).
      Also `build/scripts/latest-lite-version.sh` (decision 13).
      Files: build/scripts/derive-inputs.sh, build/lib/derive.sh, build/scripts/latest-lite-version.sh
      Verify: `build/scripts/derive-inputs.sh 3.0.2` exits 0; `build/scripts/derive-inputs.sh 9.9.9` exits 4 with the tag named. Compare with `git show HEAD:versions.env` (step 12).

- [ ] 2. Build wiring: `build-args.sh` accepts several env files; `build-local.sh [single|multi] <openccu-lite-version>` (fails with a clear message and exit 1 without a version or with
      a malformed one, **before** looking for docker), derives (or reuses `INPUTS_FILE`), passes `--build-arg IMAGE_TAG=${IMAGE_VERSION_TAG:-local}`, renames the reference variable to
      `IMAGE_REF`; never edits `versions.env`. `export-rootfs.sh` and `www-manifest.sh` use `.cache/inputs.env`. Makefile: `make build OPENCCU_LITE_VERSION=3.0.2` (error if unset), `make derive`,
      new tests added to `make test`, help text, `IMAGE_REF`. Shrink `versions.env` (decision 11).
      Files: build/lib/build-args.sh, build/scripts/build-local.sh, build/scripts/export-rootfs.sh, build/scripts/www-manifest.sh, Makefile, versions.env, tests/test_build_args.sh (multi-file case)
      Verify: `tests/test_build_args.sh`; `build/scripts/build-local.sh single` prints the usage error and exits 1.

- [ ] 3. Dockerfile, image/ and build/lib changes (decisions 4, 5, 6, 8, 9, 10, 12). Header comment (no more "every input is pinned in versions.env"), `debian-build`/`base`, drop snapshot sources and
      `base.digest`, `lighttpd` stage, `runtime-base` (VERSION from stage, generated lighttpd SOURCE.txt, no upgrade guard, `USERLAND_PACKAGES` default), `assemble` (ARGs, image-tag, inputs.txt), `runtime` labels, new ARG list
      for the stages that read derived values (names unchanged). `lib-pins.sh` messages say "derived" instead of "versions.env pins" (tests/test_lite_glue.sh:98 and tests/test_eq3_paths.sh:128 grep these
      messages; update both). Wrap every patch application with a message that names patch, component, commit/version, and says "the patch must be updated": `patches/occulited` loop in stage `occulited`
      (`git apply`), `patches/eq3` in stage `eq3` (read how it applies them), crRFD in `patch_crrfd` (message exists), lighttpd. `lite-glue.sh` text: replace the snapshot mention. Add `banner.sh`, edit
      `entrypoint.sh`; delete `image/usr/share/licenses/lighttpd/SOURCE.txt`. `.hadolint.yaml` comments (DL3008 reason, line references). Check `docs`/`image`/`tests` for other readers with
      `grep -rn "snapshot\|DEBIAN_\|LIGHTTPD_\|versions.env" Dockerfile build image tests Makefile`.
      Files: Dockerfile, image/usr/libexec/openccu-container/{banner.sh,entrypoint.sh}, image/usr/share/licenses/lighttpd/SOURCE.txt (delete), build/lib/{lib-pins.sh,lite-glue.sh}, .hadolint.yaml, tests/test_lite_glue.sh, tests/test_eq3_paths.sh, tests/test_assemble.sh
      Verify: `make test` passes; `docker buildx build --check` is not enough, so the real build in step 4.

- [ ] 4. **START THE LONG BUILD NOW** (before steps 5 onward): `mkdir -p .cache; (build/scripts/build-local.sh single 3.0.2 > .cache/build-3.0.2.log 2>&1 &)`, record the PID. Poll with
      `sleep 20` loops and `tail -5 .cache/build-3.0.2.log` (upper bound 40 minutes), and look at the first minutes for derivation or Dockerfile errors. Fix only what the log shows; if a fix
      touches the context (Dockerfile, image/, build/lib/, patches/), stop the build, fix, restart.
      Verify: log ends with the image loaded as `openccu-lite-container:local`, the table of resolved inputs appears in the log.

- [ ] 5. While the build runs: release scripts (decision 17): `build/scripts/{plan-release-tags,check-base-refresh,parse-release-tag,decide-latest,refresh-versions}.sh`, ported from the reference with
      `openccu-lite` wording. Keep `chmod +x`, `set -euo pipefail`, shellcheck clean.
      Files: build/scripts/*.sh (five new)
      Verify: step 6.

- [ ] 6. Unit tests in the style of `tests/test_*.sh` (`ok`/`bad` lines, temp dirs, no network, no engine), each added to `make test` and to the shellcheck globs already in the Makefile/ci.yml:
      * `tests/test_release_tags.sh`: `signal_version` (`3.0.2`, `3.0.2.1` ok; `3.0`, `v3.0.2`, `3.0.2-r1`, `3.0.2-dev-r1`, `3.0.3-beta.0` rejected), `highest_release_rev` ignores dev tags and
        other versions (`3.0.2-r10` > `3.0.2-r9`), `next_release_tag` (none -> `-r1`; dev-only -> `-r1`; r3 -> `-r4`), the script's exit 1 on a bad signal, `parse-release-tag.sh` for all six tag shapes
        and the prerelease rules, `decide-latest.sh` (new highest, older version does not move latest, no tags), `refresh-versions.sh` (two newest minor lines, dev-only versions skipped).
      * `tests/test_check_base_refresh.sh`: `highest_revision`, `image_created_epoch_from_json` (single and per-platform map), `image_base_label_from_json`, `normalize_base_ref`, plus the
        decision with a stub `docker` first on `PATH` that prints fixture JSON: base newer -> prints `<v>-r<n+1>`; base older or equal -> prints nothing; unresolvable image/base/no label -> nothing, exit 0; no release tag -> nothing.
      * `tests/test_derive_inputs.sh`: helpers on fixture files copied from v3.0.2 (small excerpts under `tests/data/`: `LITE-VERSION`, three `.mk` excerpts, a `go.mod` head, HMM releases JSON, HMM manifests with and without `requires.lite`); `semver_ge` table
        (`1.1.0-dev.6` < `1.1.0-rc.1` < `1.1.0`, `1.1` = `1.1.0`, junk = compatible); `pick_hmm_release` (newest compatible; none declares -> newest; all too new -> exit 5; prereleases skipped);
        `map_drm_commit` and the full run of `derive-inputs.sh` against **local git repositories** created in the temp dir (lite with a tag, base with a tag, occulited, fork and upstream piVCCU with a tree-equal older commit) through the env overrides, with `file://` for the raw jars;
        failure cases: missing lite tag exits 4 and names the tag, unreachable repo exits 3, no equal tree exits 6.
      * `tests/test_build_local.sh`: no version -> exit 1 and message, malformed version -> exit 1 (use a `PATH` without docker to prove the check comes first).
      * extend `tests/test_entrypoint_lib.sh` or add `tests/test_banner.sh`: `image_banner` with a fixture `OPENCCU_ROOT` (tag + `/VERSION` present, tag missing -> `unknown`, `/VERSION` missing).
      Verify: `make test` all ok.

- [ ] 7. Workflows (decisions 14-17), written with `${{ github.repository }}`-based names and no hard-coded owner: `.github/workflows/build-publish.yml`, `release-promote.yml`, `base-refresh.yml`; update `ci.yml`
      (derive via `latest-lite-version.sh`/dispatch input, `actionlint` in the lint job, call `build-local.sh single "$VERSION"`). Pass `build-args` from `build/lib/build-args.sh` output (multi-line `$GITHUB_OUTPUT`
      or the artifact) plus `IMAGE_TAG=<image tag>`; labels from `docker/metadata-action`. Permissions: `contents: read` default, `packages: write` only in build push / merge, `contents: write` only in promote and refresh.
      Tag globs as the reference: `[0-9]+.[0-9]+.[0-9]+-r[0-9]+`, `...-dev-r[0-9]+`, `...-*-dev-r[0-9]+` and the signal globs in promote. Pin third-party actions by major version like the reference
      (`actions/checkout@v4`, `docker/setup-buildx-action@v3`, `docker/login-action@v3`, `docker/build-push-action@v6`, `docker/metadata-action@v5`, `actions/upload-artifact@v4`, `actions/download-artifact@v4`).
      Files: .github/workflows/{build-publish,release-promote,base-refresh,ci}.yml
      Verify: `yamllint -s .github` and `actionlint` (step 9); read each `run:` block that calls a script against the script's usage.

- [ ] 8. Docs and project notes (user docs carry no task numbers or history): `docs/building.md` (rewrite "Versioning and release tags" from "planned" to the real process like the reference: tag table, dev builds, how to release, what CI publishes,
      the baked tag and first log line, base refresh, the secrets `RELEASE_PAT`, native arm64 and the private-repo QEMU fallback; replace "Updating a pin" with "How the inputs are derived" (table: input -> source -> check) and the "no reproducible OS patch level" statement; update
      the stage table (debian-build, base, lighttpd), configuration list (`IMAGE_REF`, `IMAGE_VERSION_TAG`, `INPUTS_FILE`), prerequisites (`snapshot.debian.org` out, `api.azul.com`, `api.github.com`, `raw.githubusercontent.com`, `deb.debian.org`, `ghcr.io` in), CI table, Checks list);
      new `docs/adr/0008-derived-inputs-and-release.md` (decision, dated 2026-12-29, no task numbers) and an amendment line in ADR 0007 decisions 2 and 4 pointing to it; `docs/README.md` index; `README.md` (image name `ghcr.io/<owner>/openccu-lite-container`, tags, badge only if the reference README has one: `grep -n "badge\|shields" /home/rainer/progs/src/ioBroker.container-image/README.md`);
      `NOTICE` (source offer names the resolved commits through the image's SOURCE.txt and labels, repository URL = `org.opencontainers.image.source`); other readers: `grep -rn "snapshot\|versions.env\|pinned" docs README.md NOTICE`. Project side: `.kiro/specs/openccu-lite-container/evidence/release-pipeline.md` (derivation comparison, assumptions, not verified list), Task 10 in tasks.md marked `[x]` with the dated "Done" note and the "not verifiable without GitHub" list, and `design.md`/requirements 8.3 only if they contradict the pins text.
      Files: docs/building.md, docs/adr/0007-buildkit-multistage.md, docs/adr/0008-*.md, docs/README.md, README.md, NOTICE, .kiro/specs/openccu-lite-container/{tasks.md,evidence/release-pipeline.md}
      Verify: read-through; every command in the docs exists (`make -n derive`, script usage lines).

- [ ] 9. Linters in a throw-away environment: `python3 -m venv /tmp/lintenv && /tmp/lintenv/bin/pip install shellcheck-py yamllint actionlint-py`; hadolint from the same release URL ci.yml uses
      (`curl -fsSL -o /tmp/lintenv/bin/hadolint https://github.com/hadolint/hadolint/releases/download/v2.18.0/hadolint-linux-x86_64`, or `docker run --rm -i hadolint/hadolint < Dockerfile` with `.hadolint.yaml` mounted). Run with `PATH=/tmp/lintenv/bin:$PATH make lint` and `actionlint`.
      If a tool cannot be installed, say so in the report and the evidence file. Add `actionlint` to the ci.yml lint job (installed through `pip install actionlint-py` or the download script) and to `make lint`.
      Verify: no findings; or every finding fixed.

- [ ] 10. When the build of step 4 has finished: `make test-image ARCH=amd64` (reads `.cache/inputs.env`). Fix findings in `tests/image-static.sh` (it checks `LIGHTTPD_DEBIAN_VERSION`, `OCCULITED_COMMIT`, `PIVCCU_COMMIT`, `EQ3_BASE_COMMIT`, `HMM_*`, `LITE_COMMIT` from the sourced env: lighttpd version must now come from the image's dpkg status, compared with `/usr/share/openccu-container/inputs.txt`; add checks for the image-tag file, the label and `inputs.txt`).
      Verify: `make test-image ARCH=amd64` exit 0.

- [ ] 11. One start of the image (no smoke suites): `make import` (docker save | `REGISTRY_AUTH_FILE=/tmp/noauth.json podman load`), then
      `(ulimit -u 2000; REGISTRY_AUTH_FILE=/tmp/noauth.json podman run -d --name p10-banner --user 1000:1000 -e OPENCCU_RADIO=none openccu-lite-container:local)`; poll `podman logs p10-banner | head -3` for up to 30 s;
      the **first line** must be `openccu-lite-container local (openccu-lite 3.0.2, OpenCCU-Base 3.89.16)`; check `podman inspect` label `org.opencontainers.image.version` = `local`, and the `openccu-container.*` labels; `podman rm -f p10-banner`.
      Also `build/scripts/build-local.sh single` without a version must fail (done in step 6, repeat for the report).

- [ ] 12. Derivation comparison: run `build/scripts/derive-inputs.sh 3.0.2` and diff it with `git show HEAD:versions.env`: expected identical for `LITE_COMMIT`, `EQ3_BASE_VERSION/COMMIT`, the four jar checksums, `OCCULITED_COMMIT`, `JAVA_*` (both checksums), `PIVCCU_COMMIT`, `PIVCCU_DRM_TREE`,
      `S6_*`, `HMM_*`; different by design: `OCCULITED_GO_IMAGE` (moving 1.26 tag instead of the 1.26.8 digest), `LIGHTTPD_DEBIAN_VERSION` (now from the archive; report whether it is still 1.4.79-2). Put the table in the evidence file and in the final report.
      If any "identical" value differs, find out why before going on (that is a derivation bug or a changed upstream).

- [ ] 13. Final: `make test` and the linters once more, `git status` (nothing staged, nothing committed, `.cache/` ignored, no stray files in the repo; remove `/tmp/p10`).
      Report: what was verified, what could not be (item 18), and the assumptions to confirm with the user (decisions 13, 14, 15, 16-vm16k, the `IMAGE_TAG`/`IMAGE_REF` rename, dropping the upgrade guard).

## Digest (files, blocks, tests, what was checked)

| File | Block to change | Covering test | Checked now |
| --- | --- | --- | --- |
| `build/scripts/build-local.sh` (104 lines) | `IMAGE_TAG` var (line 40) and usage header; version arg after `MODE`; `build-args.sh` call (lines 64-73); `build_args` (line 89+) | new `tests/test_build_local.sh` | read in full |
| `build/lib/build-args.sh` (41 lines) | `versions=${2:-...}` and the `source "$versions"` / `grep "^${key}="` loop: accept several env files | `tests/test_build_args.sh` (3 cases today) | read in full |
| `build/lib/lib-pins.sh` | three `echo "error: ... versions.env pins ..."` messages | `tests/test_lite_glue.sh:98`, `tests/test_eq3_paths.sh:128` grep them | read in full |
| `build/lib/lib-eq3.sh` `check_jars` | message "no sha256 pinned ... in versions.env" | `tests/test_eq3_paths.sh:95-96` | read lines 1-30 |
| `Dockerfile` lines 19-23 | global ARGs: drop `DEBIAN_*`; keep `OCCULITED_GO_IMAGE` | build | read |
| `Dockerfile` 29-57 | `debian-build` snapshot sources, `base-amd64/arm64/base` | build, `make test-image` | read |
| `Dockerfile` 70-112 `lite-src` | ARGs `LITE_*`, `OPENCCU_LITE_VERSION`, `EQ3_BASE_VERSION` unchanged | build | read |
| `Dockerfile` 311-398 `lighttpd` | `LIGHTTPD_DEBIAN_VERSION`, `LIGHTTPD_PATCH_SHA256`, `apt-get source lighttpd=...`, `+occ1` file names, `/out/VERSION` | `tests/image-static.sh:153-158` | read |
| `Dockerfile` 638-694 `occulited` | `git apply` loop (line ~654), `OCCULITED_VERSION` | `tests/image-static.sh:62-66` | read |
| `Dockerfile` 696-756 `drm` | `PIVCCU_*` checks, SOURCE.txt text "identical to tag v3.0.2" must use the derived fork tag | `tests/image-static.sh:168` | read |
| `Dockerfile` 764-883 `runtime-base` | `DEBIAN_APT_SNAPSHOT`, sources swap, `Inst [` guard, lighttpd file names and version check, PACKAGES.txt header, `USERLAND_PACKAGES` default | `tests/image-static.sh` | read to line 830 (rest not needed) |
| `Dockerfile` 885-956 `assemble`, `runtime` | `COPY versions.env`; `IMAGE_TAG` ARG, `LABEL` block (`version`, `base.name`) | `tests/image-static.sh`, `make test-image` | read |
| `Dockerfile` java/hmm/s6 stages (459-590) | ARG names stay (`JAVA_*`, `HMM_*`, `S6_*`); `ADD --checksum` stays | build | grep only |
| `image/usr/libexec/openccu-container/entrypoint.sh` | banner call after `set -eu` (line 12) | new banner test; manual start | read |
| `image/usr/share/licenses/lighttpd/SOURCE.txt` | delete, generate in `runtime-base` | `tests/image-static.sh:157-158` | grep only |
| `versions.env` (75 lines) | keep `VM16K_*` (lines 66-75) and add `VM16K_APT_SNAPSHOT`, `VM16K_BUILD_IMAGE`; delete the rest | `tests/vm16k/run.sh` lines 12-50 read `DEBIAN_IMAGE`, `DEBIAN_APT_SNAPSHOT` | read in full |
| `tests/image-static.sh`, `smoke-container.sh`, `build/lib/assemble-rootfs.sh` | `source versions.env` lines (41, 13, 29) | themselves | grep only |
| `Makefile` | `include versions.env` (line 1), `build` target, `test` target list, help, `lint` | `make test` | read in full |
| `.github/workflows/ci.yml` (55 lines) | `build-local.sh single` calls get a version; `actionlint`; `unit` | none locally | read in full |
| `docs/building.md` (176 lines) | sections: CI table, Versioning and release tags, Configuration, Stages, Updating a pin, Checks, Prerequisites | read-through | read |

Build and test commands (from the Makefile and docs/building.md): `make test` (8 unit tests today, all pass offline), `build/scripts/build-local.sh single <version>` (new signature), `make test-image ARCH=amd64`,
`make lint`, `make smoke` (not run here beyond one start). Not run in this planning step: no build, no test (the step is read-only apart from this file); `/tmp/p10` holds shallow clones of openccu-lite v3.0.2 and occulited v3.0.2 used for the facts above.
