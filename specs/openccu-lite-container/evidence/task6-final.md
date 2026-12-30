# Task 6: final clean-state check
Run on 2026-12-27, 19:45 to 19:50 CET, amd64 only (arm64 skipped by user decision, built and checked once before Task 7).
Smoke on podman with uid 1000 only (user decision for the rest of Task 6).

Command, in the background with `ulimit -u 2000`, log `/tmp/occ-t6-final.log`:
`make clean && make fetch ARCH=amd64 && make build ARCH=amd64 && make test && SMOKE_UIDS=1000 make smoke ARCH=amd64 SMOKE_ENGINES=podman`

| Check | Result |
| --- | --- |
| Chain exit code | 0 |
| `ok` lines in the log (make test, image assembly tests, smoke) | 327 |
| `FAIL` lines | 0 |
| `make occulited` build stage (patches applied with `git apply`, `gofmt -l`, `go vet`, `go test` on `test-packages`, two upstream tests skipped as before) | passed |
| occulited binary (amd64, static) sha256 | `0b80ece4f3156932c3e88d28faa5f9ef930a2c5687eaf9daab7cf1781d74e3e7` |
| Image | `localhost/openccu-lite-container:3.0.2-amd64`, id `fb18ca663de9` |
| Stop time (smoke) | 3.6 s, exit code 0 (limit 5 s); SIGTERM case 0.7 s |
| `PATH=/tmp/lintenv/bin:$PATH make lint` | exit 0 (shellcheck, yamllint); hadolint is not installed and was skipped |
| `gofmt -l`, `go vet` on the Go packages | done in the build stage of `make occulited` (the work tree in /tmp is gone) |
| Leftovers named `occ-` (podman and docker: containers, volumes, networks) | none |
| `rg`/`grep` for 8443 and HTTPS_PORT in README, docs, Containerfile, image, tests | only history text (ADR 0002, scope text, the "ignored" log line and its test) |

Not run in this step: `make test-image` (ran in FEAT-004 and is part of the images' static checks; the smoke run used the
rebuilt image), docker, uid 4711 (Task 9 and CI).

## Iteration 2 addendum
`make occulited ARCH=amd64 && make build ARCH=amd64 && make test-image ARCH=amd64` after the source offer and patch licence changes (Containerfile.occulited SOURCE.txt, NOTICE, patches/occulited/README.md, tests/image-static.sh): all `ok`, no `bad`, log /tmp/occ-t6-iter2.log. hadolint is not installed (skipped by `make lint`). No smoke rerun (only licence text changed).
