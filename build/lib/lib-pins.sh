#!/usr/bin/env bash
# Pin agreement check, sourced by the Dockerfile stage lite-src and build/lib/eq3-split.sh. No network, no side
# effects, so it can be tested (tests/test_lite_glue.sh, tests/test_eq3_paths.sh). Needs the derived inputs (OPENCCU_LITE_VERSION, EQ3_BASE_VERSION) in the environment.
# check_pins LITE_VERSION_FILE OPENCCU_BASE_MK_FILE
#   LITE_VERSION_FILE is LITE-VERSION of the pinned openccu-lite commit (VERSION=, BASE=), OPENCCU_BASE_MK_FILE is
#   buildroot-external/package/openccu-base/openccu-base.mk (OPENCCU_BASE_COMPAT_VERSION =). Succeeds when
#   VERSION equals the track of OPENCCU_LITE_VERSION (lite_track) and BASE and OPENCCU_BASE_COMPAT_VERSION both equal EQ3_BASE_VERSION.
# lite_track VERSION: the VERSION= value that LITE-VERSION carries for the openccu-lite tag v<VERSION>. A release is the same
# string. A prerelease tag v3.1.0-rc.0 belongs to the track 3.1.0-rc (the numeric suffix after the last dot is the build
# number of the track, openccu-lite's LITE-VERSION comment, D-44).
lite_track() {
    if [[ $1 =~ ^([0-9]+\.[0-9]+\.[0-9]+-.+)\.[0-9]+$ ]]; then printf '%s\n' "${BASH_REMATCH[1]}"; else printf '%s\n' "$1"; fi
}
check_pins() {
    local vfile=$1 mkfile=$2 ver base compat rc=0
    ver=$(sed -n 's/^VERSION=//p' "$vfile")
    base=$(sed -n 's/^BASE=//p' "$vfile")
    compat=$(sed -n 's/^OPENCCU_BASE_COMPAT_VERSION[[:space:]]*[:?]*=[[:space:]]*//p' "$mkfile")
    if [[ -z $ver || -z $base || -z $compat ]]; then
        echo "error: could not read VERSION, BASE or OPENCCU_BASE_COMPAT_VERSION from the openccu-lite files" >&2
        return 1
    fi
    if [[ $ver != "$(lite_track "${OPENCCU_LITE_VERSION:-}")" ]]; then
        echo "error: openccu-lite commit is version $ver, the derived inputs say OPENCCU_LITE_VERSION ${OPENCCU_LITE_VERSION:-unset}" >&2
        rc=1
    fi
    if [[ $base != "${EQ3_BASE_VERSION:-}" ]]; then
        echo "error: openccu-lite $ver uses OpenCCU-Base $base, the derived inputs say ${EQ3_BASE_VERSION:-unset}" >&2
        rc=1
    fi
    if [[ $compat != "${EQ3_BASE_VERSION:-}" ]]; then
        echo "error: openccu-base.mk of openccu-lite $ver uses OpenCCU-Base $compat, the derived inputs say ${EQ3_BASE_VERSION:-unset}" >&2
        rc=1
    fi
    return "$rc"
}
