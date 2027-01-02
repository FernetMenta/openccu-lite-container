#!/usr/bin/env bash
# Unit test for build/scripts/check-base-refresh.sh: the helpers and the decision, with a stub `docker` on PATH (no network, no
# engine). Run: tests/test_check_base_refresh.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
script=$here/../build/scripts/check-base-refresh.sh
fail=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }
check() { # name, expected, actual
    if [[ $2 == "$3" ]]; then ok "$1"; else bad "$1: want '$2' got '$3'"; fi
}
command -v jq >/dev/null || { echo "jq is needed for this test" >&2; exit 1; }
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT

# --- helpers --------------------------------------------------------------------------------------------------------------------
# shellcheck source=../build/scripts/check-base-refresh.sh
CHECK_BASE_REFRESH_LIB=1 source "$script"
set +e +o pipefail   # the sourced script sets -e
check "highest_revision" "10 3.0.2-r10" "$(highest_revision 3.0.2 3.0.2-r2 3.0.2-r10 3.0.2-dev-r99 3.0.20-r50 3.0.3-r1)"
check "highest_revision without a release tag" "" "$(highest_revision 3.0.2 3.0.2-dev-r1 3.0.2)"
check "normalize_base_ref bare" docker.io/library/debian:trixie-slim "$(normalize_base_ref debian:trixie-slim)"
check "normalize_base_ref with a namespace" docker.io/foo/bar:1 "$(normalize_base_ref foo/bar:1)"
check "normalize_base_ref with a registry" ghcr.io/foo/bar:1 "$(normalize_base_ref ghcr.io/foo/bar:1)"
check "normalize_base_ref docker.io" docker.io/library/debian:trixie-slim "$(normalize_base_ref docker.io/library/debian:trixie-slim)"
check "normalize_base_ref with a port" localhost:5000/x:1 "$(normalize_base_ref localhost:5000/x:1)"
single='{"created":"2026-12-20T10:00:00Z","config":{"Labels":{"org.opencontainers.image.base.name":"docker.io/library/debian:trixie-slim"}}}'
multi='{"linux/amd64":{"created":"2026-12-20T10:00:00Z","config":{"Labels":{"org.opencontainers.image.base.name":"docker.io/library/debian:trixie-slim"}}},"linux/arm64":{"created":"2026-12-21T10:00:00Z","config":{"Labels":{}}}}'
check "created epoch (single image)" "$(date -u -d 2026-12-20T10:00:00Z +%s)" "$(image_created_epoch_from_json <<<"$single")"
check "created epoch is the newest of a multi-arch image" "$(date -u -d 2026-12-21T10:00:00Z +%s)" "$(image_created_epoch_from_json <<<"$multi")"
check "created epoch of junk" "" "$(image_created_epoch_from_json <<<'not json')"
check "base label (single image)" docker.io/library/debian:trixie-slim "$(image_base_label_from_json <<<"$single")"
check "base label (multi-arch image)" docker.io/library/debian:trixie-slim "$(image_base_label_from_json <<<"$multi")"
full='{"created":"2026-12-20T10:00:00Z","config":{"Labels":{"openccu-container.homematic-manager.version":"1.2.0","openccu-container.s6-overlay.version":"3.2.1.0","openccu-container.go.image":"docker.io/library/golang:1.24-trixie"}}}'
check "label helper" 1.2.0 "$(image_label_from_json openccu-container.homematic-manager.version <<<"$full")"
check "label helper (multi-arch)" 9 "$(image_label_from_json x <<<'{"a":{"config":{"Labels":{}}},"b":{"config":{"Labels":{"x":"9"}}}}')"
check "label helper (missing)" "" "$(image_label_from_json nope <<<"$single")"
printf 'HMM_VERSION=1.3.0\nS6_OVERLAY_VERSION=3.2.1.0\nOCCULITED_GO_IMAGE=docker.io/library/golang:1.25-trixie\n' >"$tmp/h.env"
check "input_changes lists the differing inputs" "Homematic-Manager 1.2.0 -> 1.3.0
Go-image docker.io/library/golang:1.24-trixie -> docker.io/library/golang:1.25-trixie" "$(input_changes "$tmp/h.env" <<<"$full")"
check "input_changes skips labels the image lacks" "" "$(input_changes "$tmp/h.env" <<<"$single")"
check "base label missing" "" "$(image_base_label_from_json <<<'{"created":"2026-12-20T10:00:00Z","config":{"Labels":{}}}')"

# --- the decision with a stub docker --------------------------------------------------------------------------------------------
# The stub answers `docker buildx imagetools inspect REF --format ...` with $STUB/<REF with / and : replaced by _>.json, or fails.
mkdir -p "$tmp/bin" "$tmp/stub"
cat >"$tmp/bin/docker" <<'STUB'
#!/usr/bin/env bash
[[ $1 == buildx && $2 == imagetools && $3 == inspect ]] || exit 2
f=$STUB/$(printf '%s' "$4" | tr '/:' '__').json
[[ -f $f ]] || exit 1
cat "$f"
STUB
chmod +x "$tmp/bin/docker"
img=ghcr.io/example/openccu-lite-container
base=docker.io/library/debian:trixie-slim
put() { # REF JSON
    printf '%s' "$2" >"$tmp/stub/$(printf '%s' "$1" | tr '/:' '__').json"
}
image_json() { # CREATED
    printf '{"created":"%s","config":{"Labels":{"org.opencontainers.image.base.name":"debian:trixie-slim","openccu-container.homematic-manager.version":"1.2.0","openccu-container.s6-overlay.version":"3.2.1.0","openccu-container.go.image":"docker.io/library/golang:1.24-trixie"}}}' "$1"
}
base_json() { printf '{"created":"%s","config":{"Labels":{}}}' "$1"; }
# Fake derive-inputs.sh: copies $tmp/derived.env to the output file, or fails when it is missing.
cat >"$tmp/derive" <<'STUB'
#!/usr/bin/env bash
[[ -f $DERIVED ]] || { echo "derive failed" >&2; exit 3; }
cp "$DERIVED" "$2"
STUB
chmod +x "$tmp/derive"
derived() { printf 'HMM_VERSION=%s\nS6_OVERLAY_VERSION=%s\nOCCULITED_GO_IMAGE=%s\n' "$1" "$2" "$3" >"$tmp/derived.env"; }
derived 1.2.0 3.2.1.0 docker.io/library/golang:1.24-trixie
decide() { # tags... -> stdout of the script, exit code in $rc
    out=$(PATH=$tmp/bin:$PATH STUB=$tmp/stub DERIVE_INPUTS=$tmp/derive DERIVED=$tmp/derived.env REASON_FILE=$tmp/reasons "$script" "$img" 3.0.2 "$@" 2>"$tmp/err"); rc=$?
}
put "$img:3.0.2-r2" "$(image_json 2026-12-20T10:00:00Z)"
put "$base" "$(base_json 2026-12-22T10:00:00Z)"
decide 3.0.2-r1 3.0.2-r2 3.0.2-dev-r5 3.0.3-r1
check "a newer base prints the next tag" 3.0.2-r3 "$out"; check "newer base: exit 0" 0 $rc
put "$base" "$(base_json 2026-12-20T10:00:00Z)"
decide 3.0.2-r2
check "an equal base prints nothing" "" "$out"; check "equal base: exit 0" 0 $rc
put "$base" "$(base_json 2026-12-01T10:00:00Z)"
decide 3.0.2-r2
check "an older base prints nothing" "" "$out"; check "older base: exit 0" 0 $rc
put "$base" "$(base_json 2026-12-22T10:00:00Z)"
decide 3.0.2-dev-r1 3.0.3-r1 3.0.2
check "no release tag of the version prints nothing" "" "$out"; check "no release tag: exit 0" 0 $rc
decide 3.0.2-r9
check "an unresolvable published image prints nothing" "" "$out"; check "unresolvable image: exit 0" 0 $rc
if grep -q 'could not resolve the published image' "$tmp/err"; then ok "unresolvable image is reported"; else bad "unresolvable image message"; fi
rm -f "$tmp/stub/$(printf '%s' "$base" | tr '/:' '__').json"
decide 3.0.2-r2
check "an unresolvable base prints nothing" "" "$out"; check "unresolvable base: exit 0" 0 $rc
put "$img:3.0.2-r2" '{"created":"2026-12-20T10:00:00Z","config":{"Labels":{}}}'
put "$base" "$(base_json 2026-12-22T10:00:00Z)"
decide 3.0.2-r2
check "a published image without the base label prints nothing" "" "$out"; check "no base label: exit 0" 0 $rc
put "$img:3.0.2-r2" '{"config":{"Labels":{"org.opencontainers.image.base.name":"debian:trixie-slim"}}}'
decide 3.0.2-r2
check "a published image without a created time prints nothing" "" "$out"; check "no created time: exit 0" 0 $rc
put "$img:3.0.2-r2" "$(image_json 2026-12-20T10:00:00Z)"
put "$base" '{"config":{"Labels":{}}}'
decide 3.0.2-r2
check "a base without a created time prints nothing" "" "$out"; check "base without created: exit 0" 0 $rc
# --- the inputs: base not newer, inputs changed ----------------------------------------------------------------------------------
put "$img:3.0.2-r2" "$(image_json 2026-12-20T10:00:00Z)"
put "$base" "$(base_json 2026-12-01T10:00:00Z)"
derived 1.3.0 3.2.1.0 docker.io/library/golang:1.24-trixie
decide 3.0.2-r2
check "a new Manager release prints the next tag" 3.0.2-r3 "$out"; check "new Manager: exit 0" 0 $rc
check "the reason names the Manager change" "input changed: Homematic-Manager 1.2.0 -> 1.3.0" "$(cat "$tmp/reasons")"
grep -q 'Homematic-Manager 1.2.0 -> 1.3.0' "$tmp/err" && ok "the reason is logged" || bad "the reason is logged"
derived 1.2.0 3.3.0.0 docker.io/library/golang:1.24-trixie
decide 3.0.2-r2
check "a new s6-overlay release prints the next tag" 3.0.2-r3 "$out"
derived 1.2.0 3.2.1.0 docker.io/library/golang:1.25-trixie
decide 3.0.2-r2
check "a new Go image line prints the next tag" 3.0.2-r3 "$out"
derived 1.3.0 3.3.0.0 docker.io/library/golang:1.24-trixie
decide 3.0.2-r2
check "two changed inputs give two reasons" 2 "$(wc -l <"$tmp/reasons")"
put "$base" "$(base_json 2026-12-22T10:00:00Z)"
decide 3.0.2-r2
check "a newer base and changed inputs give three reasons" 3 "$(wc -l <"$tmp/reasons")"
check "the first reason is the base" "base image docker.io/library/debian:trixie-slim is newer than the published 3.0.2-r2" "$(head -n 1 "$tmp/reasons")"
put "$base" "$(base_json 2026-12-01T10:00:00Z)"
derived 1.2.0 3.2.1.0 docker.io/library/golang:1.24-trixie
decide 3.0.2-r2
check "unchanged inputs and an older base print nothing" "" "$out"
put "$img:3.0.2-r2" '{"created":"2026-12-20T10:00:00Z","config":{"Labels":{"org.opencontainers.image.base.name":"debian:trixie-slim"}}}'
derived 9.9.9 9.9.9 x
decide 3.0.2-r2
check "an image without the input labels (older image) is not compared" "" "$out"
put "$img:3.0.2-r2" "$(image_json 2026-12-20T10:00:00Z)"
derived 1.3.0 3.2.1.0 docker.io/library/golang:1.24-trixie
rm -f "$tmp/stub/$(printf '%s' "$base" | tr '/:' '__').json"
decide 3.0.2-r2
check "changed inputs rebuild even when the base cannot be resolved" 3.0.2-r3 "$out"
rm -f "$tmp/derived.env"
decide 3.0.2-r2
check "a failing derive-inputs prints nothing" "" "$out"; check "failing derive: exit 0" 0 $rc
grep -q 'inputs not compared' "$tmp/err" && ok "the failed derive is reported" || bad "the failed derive is reported"
"$script" "$img" >/dev/null 2>&1; check "too few arguments (exit 1)" 1 $?
exit $fail
