# Task 10 notes: what was run and what it showed

Working tree on `main`, nothing staged, committed, tagged or pushed. Plan: `task-10-plan.md`. Evidence and assumptions:
`evidence/release-pipeline.md`. User documentation: `docs/building.md`, `docs/adr/0008-derived-inputs-and-release.md`.

## Run and results

| Check | Result |
| --- | --- |
| `build/scripts/derive-inputs.sh 3.0.2 .cache/inputs.env` | exit 0, 42 s; table printed |
| `derive-inputs.sh 9.9.9` | exit 4: `openccu-lite tag v9.9.9: not found: tag v9.9.9 in <repo>` |
| `LITE_REPO=https://127.0.0.1:9/x.git derive-inputs.sh 3.0.2` | exit 3 after three tries, names the repository |
| `derive-inputs.sh abc` | exit 2 |
| `build-local.sh single` and `single 3.x` | exit 1, "the openccu-lite version is required (and has no default)" |
| `make test` | 518 ok, no FAIL (new: `test_derive_inputs.sh` 92, `test_release_tags.sh` 56, `test_check_base_refresh.sh` 33, `test_build_local.sh` 15, `test_banner.sh` 8) |
| `build/scripts/build-local.sh single 3.0.2` (amd64) | exit 0; build log prints the resolved inputs (`== image local: resolved inputs ==`) |
| `make test-image ARCH=amd64` | exit 0, 336 ok, 0 FAIL, after the last change (the static lighttpd SOURCE.txt of `image/` is deleted, the stage `lighttpd` generates it) (new checks: rebuilt lighttpd `+occ1`, image-tag file `local`, `inputs.txt`, banner script); `image-paths.sh` 147 entries |
| `podman run --user 1000:1000 -e OPENCCU_RADIO=none` (one start) | first log line `openccu-lite-container local (openccu-lite 3.0.2, OpenCCU-Base 3.89.16)`; label `org.opencontainers.image.version=local`, `openccu-container.*` labels present |
| `make lint` tools (shellcheck-py 0.12, hadolint v2.18.0, yamllint, actionlint, in `/tmp/lintenv`) | hadolint: clean; yamllint -s .github: clean; actionlint: clean (it runs shellcheck on the workflow scripts); shellcheck: clean for all new and changed files. Remaining findings are in code I did not touch and come from the newer shellcheck: `tests/smoke*.sh` (SC2337, SC2016), `tests/test_entrypoint_lib.sh` (SC1007), `tests/image-static.sh:175` (SC2337), `image/.../lib.sh` (SC2018, SC2019) |
| Derivation for 3.0.2 against `git show HEAD:versions.env` | 30 keys identical (all commits, jar, Java, Manager, s6 checksums and versions, piVCCU commit and tree); only `OCCULITED_GO_IMAGE` differs by design (golang 1.26.8 digest to `golang:1.26-trixie`, now go1.26.12); lighttpd still Debian 1.4.79-2, patch sha256 unchanged |

Not run: arm64 build (no check needed it), the smoke suites beyond one start, the VM test.

## Open points, answered

* Repository name and owner: nothing hard-coded. `ghcr.io/${GITHUB_REPOSITORY,,}`, `org.opencontainers.image.source=https://github.com/${{ github.repository }}`.
* arm64: native runner `ubuntu-24.04-arm` (assumed free for public repositories; `ci.yml` already used it). Private repository: QEMU fallback documented.
* Tests in CI: `ci.yml` lint (with actionlint), `make test`, per architecture build, `make test-image`, `make smoke` (podman and docker). `build-publish.yml`:
  plan with `make test`, per architecture the same build, `test-image` and smoke, the 16 KiB VM test (amd64 runner, QEMU TCG, 45 min limit, unmeasured), then push by digest and
  `imagetools create`.
* Network failure and missing tag: exit codes 3 and 4 of `derive-inputs.sh` with the URL or tag named; 5 no compatible Manager; 6 inconsistent upstream.
* Caching: none across runs (inputs and layers), see the evidence file.

## Not verifiable without GitHub

The three workflows end to end, `RELEASE_PAT` triggering `build-publish`, the push to ghcr.io, `docker buildx imagetools create`, the arm64 runner, Podman and Docker
smoke on the runners, the VM test run time in CI. actionlint and yamllint pass; the scripts the workflows call are unit tested.

## Decisions to confirm (also in the evidence file)

`IMAGE_TAG` renamed to `IMAGE_REF` (reference of the loaded image); `ci.yml` builds the newest stable openccu-lite version on push and pull request; the VM test gates
publishing; the upgrade guard of `runtime-base` is gone; `--pull` on every build; GitHub Release with generated notes and no Slack step.
