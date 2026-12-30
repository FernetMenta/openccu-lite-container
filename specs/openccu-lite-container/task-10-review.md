# Task 10 review

Verdict: APPROVED.

Checked against the diff and task-10-notes.md:
- Nothing staged, committed or tagged (git status shows only working-tree changes; `git diff --cached` and `git tag` show nothing new).
- versions.env holds only the VM test pins; the header is corrected. Inputs are derived by `derive-inputs.sh` from the openccu-lite version. `build-local.sh` requires the version and has no default.
- The Dockerfile has no snapshot.debian.org for the image. It uses the moving `debian:trixie-slim` and the normal archive with trixie-security. The lighttpd patch step fails the build when it does not apply.
- The release tag scheme is implemented as scripts with unit tests (`parse-release-tag`, `plan-release-tags`, `decide-latest`, `check-base-refresh`). The three workflows `build-publish`, `release-promote` and `base-refresh` are present and use `github.repository`.
- The image tag is baked in through IMAGE_TAG (file, label, first log line). The notes record a run with the first line `openccu-lite-container local (openccu-lite 3.0.2, OpenCCU-Base 3.89.16)`.
- The derivation for 3.0.2 matches the old pins: 30 keys identical. The one deliberate difference is the Go image.
- Evidence recorded: make test 518 ok, `make test-image` 336 ok, hadolint, yamllint, actionlint and shellcheck clean for the touched files. I re-ran `make test` (9 s) and it passed.
- Open points are answered in the notes: repository name, native arm64 runner, CI test scope, error codes, caching. What cannot be verified without GitHub is listed.
- Lines this diff adds to docs/ contain no task numbers or history. Existing task references in ADR 0004 were not touched by this change.

No blockers. Unverified without GitHub, as recorded: the workflows end to end, RELEASE_PAT triggering, the ghcr push, the arm64 runner, the VM test duration.
