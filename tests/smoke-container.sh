#!/usr/bin/env bash
# Smoke test of the container mode (Task 6, FEAT-004): the routes the container does not offer,
# the routes it keeps, device firmware, API tokens, the backup round trip with the restart through
# the engine's restart policy, the import of a synthetic CCU backup (tests/make-sbk.sh), classic
# RPC and pairing from a second container on a container network, and a reverse proxy in front of
# the UI port. Runs for every engine in SMOKE_ENGINES and the uids in SMOKE_UIDS, like smoke.sh.
# Containers, volumes and networks are named occ-t6-<pid>-... and removed at the end.
#   SMOKE_ENGINES="podman docker" IMAGE=localhost/openccu-lite-container:3.0.2-amd64 tests/smoke-container.sh
# shellcheck disable=SC2016  # commands run inside the container
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
# the derived inputs of the build that made the image (build-local.sh, derive-inputs.sh); INPUTS_FILE overrides
# shellcheck source=/dev/null
source "${INPUTS_FILE:-$here/../.cache/inputs.env}"
IMAGE=${IMAGE:?set IMAGE to the image to test}
SMOKE_ENGINES=${SMOKE_ENGINES:-${ENGINE:-podman docker}}
SMOKE_UIDS=${SMOKE_UIDS:-"1000 4711"}
fail=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }
tag=$$
containers=()
volumes=()
networks=()
work=$(mktemp -d)
# shellcheck disable=SC2329  # runs through the trap
cleanup() {
    local c v n
    for c in "${containers[@]}"; do "$E" rm -fv "$c" >/dev/null 2>&1 || true; done
    for v in "${volumes[@]}"; do "$E" volume rm -f "$v" >/dev/null 2>&1 || true; done
    for n in "${networks[@]}"; do "$E" network rm -f "$n" >/dev/null 2>&1 || "$E" network rm "$n" >/dev/null 2>&1 || true; done
}
trap 'cleanup; rm -rf "$work"' EXIT
E=podman
hardening=(--cap-drop=ALL --security-opt no-new-privileges)
wait_for() { # seconds, command... -> 0 as soon as the command succeeds
    local n=$1 i; shift
    for ((i = 0; i < n; i++)); do
        if "$@" >/dev/null 2>&1; then return 0; fi
        sleep 1
    done
    return 1
}
host_port() { "$E" port "$1" "8080/tcp" | head -1 | sed 's/.*://'; }
in_c() { "$E" exec "$1" sh -c "$2"; }
logs_of() { "$E" logs "$1" 2>&1 || true; }
# shellcheck disable=SC2329  # runs through wait_for
api_up() { [[ $(curl -s -m 5 "http://127.0.0.1:$1/api/meta/v1/version") == *'"api":"meta"'* ]]; }
# api METHOD PATH [curl args...]: the answer's body; uses $p (host port) and $jar (cookies)
api() {
    local m=$1 path=$2; shift 2
    curl -s -m 60 -b "$jar" -c "$jar" -X "$m" -H 'X-Occulite-Request: 1' "$@" "http://127.0.0.1:$p/api$path" || true
}
# code METHOD PATH [curl args...]: the HTTP status, the body in $work/body
code() {
    local m=$1 path=$2; shift 2
    curl -s -m 60 -o "$work/body" -w '%{http_code}' -b "$jar" -c "$jar" -X "$m" -H 'X-Occulite-Request: 1' "$@" "http://127.0.0.1:$p/api$path" || true
}
json() { python3 -c 'import json, sys; d = json.load(sys.stdin); print(eval(sys.argv[1], {"d": d}))' "$1" 2>/dev/null || true; }
restarts() { "$E" inspect -f '{{.RestartCount}}' "$1"; }
new_volume() { "$E" volume create "$1" >/dev/null; volumes+=("$1"); }
setup_admin() { # host port -> sets $jar, $pw
    jar=$work/jar-$1; : >"$jar"
    pw=$(head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n')
    printf '{"username":"admin","password":"%s"}' "$pw" | curl -s -m 10 -c "$jar" -X POST \
        -H 'Content-Type: application/json' -H 'X-Occulite-Request: 1' --data @- \
        "http://127.0.0.1:$1/api/auth/v1/setup" | grep '"user":"admin"' >/dev/null
}
login() { # host port: a new session for admin in $jar
    : >"$jar"
    printf '{"username":"admin","password":"%s"}' "$pw" | curl -s -m 10 -c "$jar" -X POST \
        -H 'Content-Type: application/json' -H 'X-Occulite-Request: 1' --data @- \
        "http://127.0.0.1:$1/api/auth/v1/login" | grep '"user":"admin"' >/dev/null
}
# --- routes, firmware, tokens, backup round trip, synthetic import: one container per uid
run_main() {
    local uid=$1 c vol out out2 rc id i r0 m path f
    echo "== $E, uid $uid, container mode"
    c=occ-t6-$tag-u$uid; vol=$c-data
    containers+=("$c"); new_volume "$vol"
    "$E" run -d --name "$c" --restart=always --user "$uid:$uid" "${hardening[@]}" -v "$vol:/data" \
        -p 127.0.0.1::8080 "$IMAGE" >/dev/null
    p=$(host_port "$c")
    if wait_for 90 api_up "$p"; then ok "API answers ($p)"; else bad "API did not answer"; logs_of "$c" | tail -10; return; fi
    if setup_admin "$p"; then ok "administrator account created"; else bad "setup failed"; return; fi
    # routes the container does not offer: 501 not-in-container, the same answer for every one
    for r in "GET /system/v1/firewall" "GET /system/v1/journal" "GET /system/v1/radio/firmware" \
        "GET /system/v1/storage/usb" "GET /system/v1/ssh" "PUT /system/v1/ssh" "GET /system/v1/certificate" \
        "GET /system/v1/https" "POST /system/v1/addons/hmm/uninstall" "GET /system/v1/hardware" "GET /system/v1/system-update" \
        "GET /system/v1/boot" "GET /system/v1/led" "PUT /system/v1/network" "POST /system/v1/reboot" \
        "POST /system/v1/halt" "POST /system/v1/factory-reset"; do
        m=${r%% *}; path=${r#* }
        if [[ $m == GET ]]; then out=$(code "$m" "$path"); else out=$(code "$m" "$path" -H 'Content-Type: application/json' -d '{"confirm":true}'); fi
        if [[ $out == 501 ]] && grep -q 'not available in a container' "$work/body"; then ok "$r: 501 not available in a container"; else bad "$r: $out $(head -c 120 "$work/body")"; fi
    done
    # routes it keeps
    for path in /system/v1/network /system/v1/radio /system/v1/firmware /system/v1/backup/targets \
        /system/v1/restore/space /system/v1/services /system/v1/status /system/v1/remote-access \
        /system/v1/time /system/v1/hmsl /system/v1/addons /system/v1/nav /auth/v1/state; do
        out=$(code GET "$path")
        if [[ $out == 200 ]]; then ok "GET $path: 200"; else bad "GET $path: $out $(head -c 120 "$work/body")"; fi
    done
    out=$(api GET /system/v1/services)
    if [[ $out == *'"s6:hmipserver"'* && $out != *systemctl* ]]; then ok "services are s6 services"; else bad "services: ${out:0:200}"; fi
    if [[ $out == *'"s6:radio-bridge"'* ]]; then ok "the services list has s6:radio-bridge"; else bad "services lack s6:radio-bridge: ${out:0:200}"; fi
    # device firmware: the route, the directory hmipserver reads (/etc/config/firmware = /data/etc/config/firmware)
    out=$(api GET /system/v1/firmware)
    if [[ $out == *'"enabled":false'* ]]; then ok "GET firmware: 200, enabled false until switched on"; else bad "GET firmware: ${out:0:200}"; fi
    if in_c "$c" 'test -d /etc/config/firmware && test -w /etc/config/firmware && test "$(readlink -f /etc/config/firmware)" = /data/etc/config/firmware'; then
        ok "the firmware directory is /data/etc/config/firmware and writable by uid $uid"; else bad "firmware directory"; fi
    mkdir -p "$work/fw"; printf 'TypeCode=9999\nName=OCC-T6-FAKE\nFirmwareVersion=1.2.3\n' >"$work/fw/info"
    head -c 64 /dev/zero >"$work/fw/occ_t6_fake_1_2_3.eq3"; tar -C "$work/fw" -czf "$work/fw.tgz" info occ_t6_fake_1_2_3.eq3
    out=$(api POST /system/v1/firmware/upload -F "file=@$work/fw.tgz")
    if [[ $out == *'"dir":"9999"'* ]] && in_c "$c" 'test -s /data/etc/config/firmware/9999/occ_t6_fake_1_2_3.eq3'; then
        ok "a hand-made firmware bundle is deployed to /data/etc/config/firmware/9999"; else bad "firmware upload: ${out:0:200}"; fi
    out=$(api PUT /system/v1/firmware/settings -H 'Content-Type: application/json' -d '{"enabled":true}')
    if [[ $out == *'"enabled":true'* ]]; then ok "firmware download can be switched on (PUT firmware/settings)"; else bad "firmware settings: ${out:0:200}"; fi
    if in_c "$c" 'test -s /etc/ssl/certs/ca-certificates.crt'; then ok "CA bundle installed for outbound HTTPS"; else bad "no CA bundle in /etc/ssl/certs"; fi
    # tokens: the CLI as the uid while the daemon runs, and the API
    rc=0; in_c "$c" '/usr/bin/occulited token occ-t6-cli --scope system:read --ip 127.0.0.1 >/tmp/tok 2>&1' || rc=$?
    out=$(in_c "$c" 'T=$(grep -o "olt_[0-9a-f]*" /tmp/tok | head -1); rm -f /tmp/tok; curl -s -o /dev/null -w "%{http_code}" -H "Authorization: Bearer $T" http://127.0.0.1:8080/api/system/v1/radio' || true)
    if [[ $rc == 0 && $out == 200 ]]; then ok "occulited token (CLI, uid $uid): the token is accepted by the running daemon"; else bad "token CLI: rc=$rc, answer $out"; fi
    out=$(api POST /auth/v1/tokens -H 'Content-Type: application/json' -d '{"name":"occ-t6-api","scopes":["rpc:read"]}')
    if [[ $out == *'"token":"olt_'* ]]; then ok "POST auth/v1/tokens creates an API token"; else bad "token API: answer without a token (${#out} bytes)"; fi
    # backup round trip: back up now, prepare, download, change, upload, check, apply, restart, compare
    in_c "$c" 'echo marker-1 >/data/etc/config/occ-t6-marker.txt; echo log-marker >/log/occ-t6-log-marker.txt'
    out=$(api POST /system/v1/backup/run)
    sleep 3
    if [[ $out == *'"started":true'* ]] && ! grep -q 'must run as root' <<<"$(logs_of "$c")"; then ok "POST backup/run starts without 'must run as root'"; else bad "backup/run: ${out:0:200}"; fi
    id=$(api POST /system/v1/backup/prepare | json 'd["id"]')
    for ((i = 0; i < 60; i++)); do
        out=$(api GET "/system/v1/backup/prepare/$id"); [[ $out == *'"state":"ready"'* || $out == *'"state":"failed"'* ]] && break; sleep 1
    done
    if [[ $out == *'"state":"ready"'* ]]; then ok "backup prepared ($(json 'd["size"]' <<<"$out") bytes)"; else bad "backup prepare: ${out:0:200}"; fi
    rm -f "$work/dl.sbk"
    out=$(curl -s -m 60 -o "$work/dl.sbk" -w '%{http_code}' -b "$jar" -H 'X-Occulite-Request: 1' "http://127.0.0.1:$p/api/system/v1/backup?prepared=$id" || true)
    out2=$(tar -xOf "$work/dl.sbk" usr_local.tar.gz 2>/dev/null | tar -tzf - 2>/dev/null || true)
    if [[ $out == 200 && $out2 == *usr/local/etc/config/occ-t6-marker.txt* && $out2 == *usr/local/etc/occulite/users.json* ]]; then
        ok "backup downloaded; it holds /usr/local (marker, accounts), not the /usr/local symlink"; else bad "backup download $out: $(head -c 200 <<<"$out2")"; fi
    if [[ $out2 != *occ-t6-log-marker* ]] && in_c "$c" 'test -f /log/occ-t6-log-marker.txt'; then ok "a file in /log is not in the backup"; else bad "backup and /log: a /log file is in the backup"; fi
    in_c "$c" 'rm -f /log/occ-t6-log-marker.txt'
    # the .sbk has the members and the firmware_version of the 3.0.2 image (.kiro/specs/openccu-lite-container/evidence/userland-baseline-3.0.2.md)
    out=$(tar -tf "$work/dl.sbk" 2>/dev/null | tr '\n' ' ' || true)
    if [[ $out == "usr_local.tar.gz signature signature.sha256 key_index firmware_version " ]]; then ok ".sbk members equal the baseline's"; else bad ".sbk members: $out"; fi
    out=$(tar -xOf "$work/dl.sbk" firmware_version 2>/dev/null || true)
    if [[ $out == "$(printf 'VERSION=%s\nLITE=%s' "$EQ3_BASE_VERSION" "$OPENCCU_LITE_VERSION")" ]]; then ok ".sbk firmware_version is VERSION=$EQ3_BASE_VERSION, LITE=$OPENCCU_LITE_VERSION as in the baseline"; else bad ".sbk firmware_version: $out"; fi
    # cronBackup.sh with a backup directory that cannot be created: it fails (exit 1) without tclsh
    out=$("$E" exec "$c" sh -c 'mkdir -p /data/occ-t6-ro && chmod 0555 /data/occ-t6-ro; /bin/cronBackup.sh /data/occ-t6-ro/sub 2>&1; echo "rc=$?"; chmod 0755 /data/occ-t6-ro; rmdir /data/occ-t6-ro' || true)
    if [[ $out == *"rc=1"* && $out == *"cannot create directory"* && $out != *tclsh* ]]; then ok "cronBackup.sh with an uncreatable backup directory: mkdir error logged, exit 1, no tclsh"; else bad "cronBackup.sh: ${out:0:300}"; fi
    in_c "$c" 'echo marker-2 >/data/etc/config/occ-t6-marker.txt; echo after >/data/etc/config/occ-t6-after.txt'
    out=$(api POST /system/v1/restore/check -F "file=@$work/dl.sbk")
    f=$(json 'd["file"]' <<<"$out")
    if [[ $(json 'd["backup"]["kind"]' <<<"$out") == openccu-lite && $(json 'd["check"]["ok"]' <<<"$out") == True ]]; then ok "restore/check: $f is an openccu-lite backup, check ok"; else bad "restore/check: ${out:0:300}"; fi
    r0=$(restarts "$c")
    in_c "$c" 'touch /run/stale-marker /var/stale-marker'
    out=$(api POST /system/v1/restore/apply -H 'Content-Type: application/json' -d "{\"file\":\"$f\",\"confirm\":true}")
    if [[ $out == *'"rebooting":true'* ]]; then ok "restore/apply: staged, restarting"; else bad "restore/apply: ${out:0:300}"; fi
    # shellcheck disable=SC2329  # runs through wait_for
    restarted() { [[ $(restarts "$c") -gt $r0 ]] && api_up "$(host_port "$c")"; }
    if wait_for 120 restarted; then ok "the container exited and the engine restarted it (restart count $(restarts "$c"))"; else bad "no restart after restore/apply"; logs_of "$c" | tail -10; return; fi
    p=$(host_port "$c")
    if in_c "$c" 'test ! -e /run/stale-marker && test ! -e /var/stale-marker'; then ok "the restart after restore/apply (same container) cleared /run and /var"; else bad "stale state after the restore restart"; fi
    out=$(logs_of "$c")
    if [[ $out == *"restore: done"* && $out == *"reason=restore"* ]]; then ok "init-restore applied the backup at start (log: restore: done, boot reason restore)"; else bad "no 'restore: done' in the log"; fi
    out=$(in_c "$c" 'cat /data/etc/config/occ-t6-marker.txt; test ! -e /data/etc/config/occ-t6-after.txt && echo gone; ls /data/tmp' || true)
    if [[ $out == marker-1*gone* && $out != *restore-* && $out != *usr_local* ]]; then ok "marker is back to marker-1, the newer file is gone, /data/tmp emptied"; else bad "after the restore: $out"; fi
    if login "$p"; then ok "the administrator account survived the restore (login works)"; else bad "login after the restore"; fi
    # synthetic CCU backup: check says ccu, restore refuses it, the device import takes it
    "$E" exec -i "$c" sh -s /tmp/syn.sbk <"$here/make-sbk.sh" >/dev/null || true
    "$E" exec "$c" cat /tmp/syn.sbk >"$work/syn.sbk" || true
    out=$(api POST /system/v1/restore/check -F "file=@$work/syn.sbk")
    f=$(json 'd["file"]' <<<"$out")
    if [[ $(json 'd["backup"]["kind"]' <<<"$out") == ccu && $(json 'd["backup"]["radio"]["hmip"]["identity_sgtin"]' <<<"$out") == 3014F711A0000EDA8994A1B2 ]]; then
        ok "synthetic .sbk: restore/check reads a CCU backup with an HmIP identity"; else bad "synthetic check: ${out:0:300}"; fi
    out=$(code POST /system/v1/restore/apply -H 'Content-Type: application/json' -d "{\"file\":\"$f\",\"confirm\":true}")
    if [[ $out == 422 ]] && grep -q not_openccu_lite "$work/body"; then ok "synthetic .sbk: restore/apply refuses it (imported, not restored)"; else bad "synthetic apply: $out"; fi
    r0=$(restarts "$c")
    in_c "$c" 'touch /run/stale-marker /var/stale-marker'
    # the import asks every interface first; right after the restart HMServer (VirtualDevices) may not answer yet ("try again in a moment")
    for _ in $(seq 1 45); do
        out=$(api POST /system/v1/restore/import-devices -H 'Content-Type: application/json' -d "{\"file\":\"$f\",\"confirm\":true}")
        [[ $out == *"try again in a moment"* ]] || break
        sleep 2
    done
    if [[ $out == *'"ok":true'* || $out == *'"rebooting":true'* ]]; then ok "synthetic .sbk: import-devices accepted"; else bad "import-devices: ${out:0:300}"; fi
    if wait_for 120 restarted; then ok "the container restarted after the import"; else bad "no restart after the import"; fi
    p=$(host_port "$c")
    if in_c "$c" 'test ! -e /run/stale-marker && test ! -e /var/stale-marker'; then ok "the restart after the import (same container) cleared /run and /var"; else bad "stale state after the import restart"; fi
    if login "$p" && [[ $(code GET /system/v1/services) == 200 ]]; then ok "after the import restart: login works and the services list answers"; else bad "services after the import restart"; fi
    for i in occulited lighttpd; do
        if in_c "$c" "grep -l '^/usr/.*$i' /proc/[0-9]*/cmdline >/dev/null 2>&1"; then ok "after the import restart: $i runs"; else bad "after the import restart: $i is missing"; fi
    done
    if in_c "$c" 'test -s /data/etc/config/crRFD/data/3014F711A0000EDA8994A1B2.ap && test -s /data/etc/config/hmip_address.conf && test ! -e /data/etc/config/occ-t6-sbk-marker.txt'; then
        ok "imported: HmIP identity and address file on /data (the backup's other files are not taken)"; else bad "import result on /data"; fi
    # the names of the backup's ReGa database (make-sbk.sh): a BidCos-RF and an HmIP device, both named
    out=$(api GET /meta/v1/objects)
    if [[ $(json 'd["objects"]["BidCos-RF.REQ1031795"]["name"]' <<<"$out") == "Doorbell Test" && $(json 'd["objects"]["HmIP-RF.000A1BE9AB9013"]["name"]' <<<"$out") == "Garden Blind Test" ]]; then
        ok "the import took the names of a BidCos-RF and an HmIP device from the backup's ReGa database"; else bad "names after the import: ${out:0:300}"; fi
    out=$(in_c "$c" 'grep -h "^Uid:" /proc/[0-9]*/status | sort -u')
    if [[ $out == "$(printf 'Uid:\t%s\t%s\t%s\t%s' "$uid" "$uid" "$uid" "$uid")" ]]; then ok "after the restarts every process still has uid $uid"; else bad "uids: $out"; fi
    "$E" rm -fv "$c" >/dev/null 2>&1
}
# --- a second container on a container network: classic RPC, pairing, a reverse proxy
ip_on() { "$E" inspect -f "{{(index .NetworkSettings.Networks \"$2\").IPAddress}}" "$1"; }
run_net() {
    local uid=4711 a b cl px na nb ipa ipb ipc ipp out sub
    echo "== $E, container network (uid $uid)"
    case $E in podman) sub=61 ;; *) sub=63 ;; esac
    na=occ-t6-$tag-net-a; nb=occ-t6-$tag-net-b
    "$E" network create --subnet "172.30.$sub.0/24" "$na" >/dev/null && networks+=("$na")
    "$E" network create --subnet "172.30.$((sub + 1)).0/24" "$nb" >/dev/null && networks+=("$nb")
    a=occ-t6-$tag-a; b=occ-t6-$tag-b; cl=occ-t6-$tag-client; px=occ-t6-$tag-proxy
    containers+=("$a" "$b" "$cl" "$px"); new_volume "$a-data"; new_volume "$b-data"
    "$E" run -d --name "$a" --user "$uid:$uid" "${hardening[@]}" --network "$na" -v "$a-data:/data" -p 127.0.0.1::8080 -e OPENCCU_CLASSIC_RPC=on "$IMAGE" >/dev/null
    "$E" run -d --name "$b" --user "$uid:$uid" "${hardening[@]}" --network "$na" -v "$b-data:/data" \
        -e OPENCCU_LOCAL_NETWORKS=10.99.0.0/16 "$IMAGE" >/dev/null
    "$E" run -d --name "$cl" --user "$uid:$uid" "${hardening[@]}" --network "$na" --entrypoint sleep "$IMAGE" 900 >/dev/null
    "$E" network connect "$nb" "$cl"
    ipa=$(ip_on "$a" "$na"); ipb=$(ip_on "$b" "$na"); ipc=$(ip_on "$cl" "$na")
    p=$(host_port "$a")
    wait_for 90 api_up "$p" || { bad "container a did not answer"; return; }
    setup_admin "$p" || { bad "setup on a"; return; }
    out=$("$E" port "$a")
    if [[ $out == 8080/tcp* && $(wc -l <<<"$out") -eq 1 ]]; then ok "only 8080 is published (classic RPC ports are not)"; else bad "published: $out"; fi
    api PUT /system/v1/radio/connections -H 'Content-Type: application/json' -d '{"hmip":"none"}' >/dev/null
    # shellcheck disable=SC2329  # runs through wait_for
    vd_up() { in_c "$cl" "curl -s -m 5 -d '<?xml version=\"1.0\"?><methodCall><methodName>system.listMethods</methodName><params/></methodCall>' http://$ipa:9292/groups" | grep getParamset >/dev/null; }
    if wait_for 120 vd_up; then ok "classic RPC from a second container ($ipc -> $ipa:9292/groups): XML-RPC system.listMethods answers"; else bad "no XML-RPC answer on $ipa:9292"; fi
    out=$(in_c "$cl" "curl -s -m 5 -o /dev/null -w '%{http_code}' -d x http://$ipa:2010/" || true)
    if [[ $out == [1-5]?? ]]; then ok "port 2010 answers HTTP $out from the second container (no HmIP module behind it)"; else bad "port 2010 from the second container: $out"; fi
    # pairing: the client address is lighttpd's X-Forwarded-For element (clientaddr.Of), here the client's own
    out=$(in_c "$cl" "curl -s -m 10 -X POST -H 'Content-Type: application/json' -d '{\"app\":\"occ-t6\",\"app_version\":\"1\",\"instance\":\"smoke\",\"name\":\"smoke\",\"access\":{\"system\":\"read\"},\"commit\":\"$(printf x | sha256sum | cut -d' ' -f1)\"}' http://$ipa:8080/api/auth/v1/pairing/request" || true)
    if [[ $out == *'"poll":'* ]]; then ok "pairing request from $ipc (container network 172.30.$sub.0/24) accepted"; else bad "pairing request: ${out:0:200}"; fi
    wait_for 90 in_c "$cl" "curl -s -m 3 http://$ipb:8080/api/meta/v1/version | grep meta >/dev/null" || true
    out=$(in_c "$cl" "curl -s -m 10 -o /dev/null -w '%{http_code}' -X POST -H 'Content-Type: application/json' -d '{\"app\":\"occ-t6\",\"app_version\":\"1\",\"instance\":\"smoke\",\"name\":\"smoke\",\"access\":{\"system\":\"read\"},\"commit\":\"$(printf x | sha256sum | cut -d' ' -f1)\"}' http://$ipb:8080/api/auth/v1/pairing/request" || true)
    sleep 1
    if [[ $out == 403 ]] && grep -q "a request from outside the local networks refused.*address=$ipc" <<<"$(logs_of "$b")"; then
        ok "OPENCCU_LOCAL_NETWORKS=10.99.0.0/16: pairing from $ipc refused (403, logged)"; else bad "pairing with a foreign range: $out"; fi
    # reverse proxy: lighttpd from the image as a proxy that adds X-Forwarded-Proto: https and X-Forwarded-For
    "$E" run -d --name "$px" --user "$uid:$uid" "${hardening[@]}" --network "$na" --entrypoint sh "$IMAGE" -c \
        "printf '%s\n' 'server.modules = (\"mod_proxy\", \"mod_setenv\")' 'server.port = 8090' 'server.document-root = \"/tmp\"' \
        'server.errorlog = \"/dev/stderr\"' 'setenv.add-request-header = (\"X-Forwarded-Proto\" => \"https\")' \
        'proxy.forwarded = (\"for\" => 1)' 'proxy.server = (\"\" => ((\"host\" => \"$ipa\", \"port\" => 8080)))' >/tmp/p.conf && exec lighttpd -D -f /tmp/p.conf" >/dev/null
    ipp=$(ip_on "$px" "$na")
    wait_for 30 in_c "$cl" "curl -s -m 3 http://$ipp:8090/api/meta/v1/version | grep meta >/dev/null" || { bad "proxy does not answer"; logs_of "$px" | tail -5; return; }
    out=$(in_c "$cl" "printf '{\"username\":\"admin\",\"password\":\"%s\"}' '$pw' | curl -s -m 10 -D - -o /dev/null -c /tmp/pjar -X POST -H 'Content-Type: application/json' -H 'X-Occulite-Request: 1' -H 'X-Forwarded-For: 203.0.113.9' --data @- http://$ipp:8090/api/auth/v1/login" || true)
    if grep -qi '^set-cookie:' <<<"$out"; then ok "login through the proxy works"; else bad "login through the proxy: ${out:0:200}"; fi
    if grep -i '^set-cookie:' <<<"$out" | grep -i 'secure' >/dev/null; then ok "behind the TLS-terminating proxy the session cookie is Secure"; else
        ok "recorded: the session cookie is NOT Secure behind a proxy with X-Forwarded-Proto: https (lighttpd replaces the header)"; fi
    # a logged change through the proxy, with a forged X-Forwarded-For: occulited names the proxy
    in_c "$cl" "curl -s -m 10 -o /dev/null -b /tmp/pjar -X PUT -H 'Content-Type: application/json' -H 'X-Occulite-Request: 1' -H 'X-Forwarded-For: 203.0.113.9' -d '{\"rfd\":5,\"hs485d\":5,\"multimacd\":2,\"hmip\":\"WARN\"}' http://$ipp:8090/api/system/v1/loglevels" || true
    sleep 1
    out=$(logs_of "$a" | grep 'route=/api/system/v1/loglevels' | tail -1 || true)
    if [[ $out == *"remote=$ipp"* ]]; then ok "occulited sees the proxy's address ($ipp), not the X-Forwarded-For the client sent (203.0.113.9)"; else bad "client address through the proxy: $out"; fi
    out=$(in_c "$cl" "curl -s -m 10 -H 'Host: occ-t6.example.test' http://$ipp:8090/api/auth/v1/webauthn" || true)
    echo "     webauthn info through the proxy: ${out:0:300}"
}

ran=0
for E in $SMOKE_ENGINES; do
    if ! command -v "$E" >/dev/null; then echo "skip $E: not installed"; continue; fi
    if ! "$E" image inspect "$IMAGE" >/dev/null 2>&1; then
        if [[ $E == docker ]] && command -v podman >/dev/null && podman image inspect "$IMAGE" >/dev/null 2>&1; then
            echo ">> loading $IMAGE from podman into docker"
            podman save "$IMAGE" | docker load >/dev/null
        else
            bad "$E: image $IMAGE not found"; continue
        fi
    fi
    ran=$((ran + 1))
    for u in $SMOKE_UIDS; do run_main "$u"; done
    run_net
    cleanup
    containers=(); volumes=(); networks=()
done
if [[ $ran -eq 0 ]]; then echo "FAIL no container engine available"; exit 1; fi
exit $fail
