#!/usr/bin/env bash
# Checks on the OpenCCU-Base data stage, sourced by build/lib/eq3-split.sh and tests/test_eq3_paths.sh. No network.
# Needs the derived inputs (EQ3_JAR_SHA256_*) and lib.sh (verify_pinned_sha256).

# patch_crrfd STAGE PATCH -> applies the crRFD.conf patch (patch -p1, a reject fails) and runs the guard of
# openccu-lite's board/lite/hmip-clients-guard.sh: no active Legacy.RemoveUnreachableClients line may be left.
patch_crrfd() {
    local stage=$1 patch_file=$2 conf=$1/etc/config_templates/crRFD.conf
    [[ -f $conf ]] || { echo "error: $conf is missing" >&2; return 1; }
    patch -p1 --no-backup-if-mismatch -s -d "$stage" <"$patch_file" ||
        { echo "error: $(basename "$patch_file") does not apply to the crRFD.conf template" >&2; return 1; }
    guard_crrfd "$stage"
}

# guard_crrfd STAGE -> fails when the template sets Legacy.RemoveUnreachableClients
guard_crrfd() {
    local conf=$1/etc/config_templates/crRFD.conf hits
    hits=$(grep -nE '^[[:space:]]*Legacy\.RemoveUnreachableClients[[:space:]]*=' "$conf" || true)
    if [[ -n $hits ]]; then
        echo "error: $conf sets Legacy.RemoveUnreachableClients (line $hits)" >&2
        return 1
    fi
}

# check_jars STAGE -> the four jars of the stage against the derived sha256
check_jars() {
    local stage=$1 rc=0 pair
    for pair in \
        "opt/HMServer/HMIPServer.jar:${EQ3_JAR_SHA256_HMIPSERVER:-}" \
        "opt/HMServer/HMServer.jar:${EQ3_JAR_SHA256_HMSERVER:-}" \
        "opt/HMServer/coupling/ESHBridge.jar:${EQ3_JAR_SHA256_ESHBRIDGE:-}" \
        "opt/HmIP/hmip-copro-update.jar:${EQ3_JAR_SHA256_HMIP_COPRO_UPDATE:-}"; do
        if [[ ! -f $stage/${pair%%:*} ]]; then
            echo "error: ${pair%%:*} is not in the stage" >&2
            rc=1
        elif [[ -z ${pair#*:} ]]; then
            echo "error: no sha256 derived for ${pair%%:*}" >&2
            rc=1
        else
            verify_pinned_sha256 "$stage/${pair%%:*}" "${pair#*:}" || rc=1
        fi
    done
    return "$rc"
}
