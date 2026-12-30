#!/usr/bin/env bash
# Unit test for build/lib/build-args.sh with a synthetic Dockerfile and versions.env (no network, no engine).
# Run: tests/test_build_args.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
script=$here/../build/lib/build-args.sh
fail=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
cat >"$tmp/Dockerfile" <<'DF'
# syntax=docker/dockerfile:1
ARG BASE_IMAGE
FROM --platform=$BUILDPLATFORM ${BASE_IMAGE} AS build
ARG TARGETARCH
ARG PIN_A
ARG PIN_B
ARG WITH_DEFAULT="x y"
ARG PIN_A
DF
cat >"$tmp/versions.env" <<'VE'
# comment
BASE_IMAGE=docker.io/library/debian@sha256:0000
PIN_A=1.2.3
PIN_B="two words"
WITH_DEFAULT=ignored
VM16K_KERNEL16K_DEB=pool/k.deb
VE
out=$("$script" "$tmp/Dockerfile" "$tmp/versions.env" 2>"$tmp/err"); rc=$?
if [[ $rc -eq 0 ]]; then ok "exit 0 with every key defined"; else bad "exit $rc: $(cat "$tmp/err")"; fi
want='--build-arg BASE_IMAGE=docker.io/library/debian@sha256:0000
--build-arg PIN_A=1.2.3
--build-arg PIN_B=two words'
if [[ $out == "$want" ]]; then ok "one flag per ARG without default, sorted, once each, value with spaces kept"; else bad "output: $out"; fi
if grep -q VM16K <<<"$out"; then bad "VM16K_* is passed"; else ok "VM16K_* (not declared in the Dockerfile) is not passed"; fi
if grep -q -- 'WITH_DEFAULT\|TARGETARCH' <<<"$out"; then bad "ARG with default or a BuildKit platform ARG is passed"; else ok "ARG with a default and TARGETARCH are not passed"; fi
grep -v '^PIN_B=' "$tmp/versions.env" >"$tmp/missing.env"
out=$("$script" "$tmp/Dockerfile" "$tmp/missing.env" 2>"$tmp/err"); rc=$?
if [[ $rc -eq 1 && -z $out ]] && grep -q "declares 'ARG PIN_B' but .* does not define PIN_B" "$tmp/err"; then
    ok "missing key fails (exit 1, names the key, prints no flags)"
else
    bad "missing key: exit $rc, out '$out', err $(cat "$tmp/err")"
fi
out=$("$script" "$tmp/none" "$tmp/versions.env" 2>"$tmp/err"); rc=$?
if [[ $rc -eq 1 ]] && grep -q 'missing file' "$tmp/err"; then ok "missing Dockerfile fails"; else bad "missing Dockerfile: exit $rc"; fi
exit $fail
