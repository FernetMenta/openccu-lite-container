#!/usr/bin/env bash
# Smoke test: the built image runs as an unprivileged uid with no capabilities on the engine's normal
# writable layer, serves the UI through lighttpd on the one HTTP port (no TLS, no redirect),
# keeps /data across a restart, stops fast, and fails with a clear message on bad input. Runs for every engine in
# SMOKE_ENGINES (default: podman docker; engines that are not installed are skipped, at least one
# must run) and for the uids 1000 and 4711.
#   SMOKE_ENGINES="podman docker" IMAGE=localhost/openccu-lite-container:3.0.2-amd64 tests/smoke.sh
set -euo pipefail
IMAGE=${IMAGE:?set IMAGE to the image to test}
SMOKE_ENGINES=${SMOKE_ENGINES:-${ENGINE:-podman docker}}
SMOKE_UIDS=${SMOKE_UIDS:-"1000 4711"}
fail=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }
check() { # description, command...
    local d=$1; shift
    if "$@" >/dev/null 2>&1; then ok "$d"; else bad "$d"; fi
}
tag=$$
containers=()
volumes=()
tmpdirs=()
# shellcheck disable=SC2329  # runs through the trap
cleanup() {
    local c v d
    for c in "${containers[@]}"; do "$E" rm -fv "$c" >/dev/null 2>&1 || true; done
    for v in "${volumes[@]}"; do "$E" volume rm -f "$v" >/dev/null 2>&1 || true; done
    for d in "${tmpdirs[@]}"; do chmod -R u+rwx "$d" 2>/dev/null || true; rm -rf "$d"; done
}
trap cleanup EXIT
E=podman
# The flags every container gets: no capabilities (the root file system is the normal writable layer).
hardening=(--cap-drop=ALL)
nnp=(--security-opt no-new-privileges)

host_port() { # container, container port -> host port
    "$E" port "$1" "$2/tcp" | head -1 | sed 's/.*://'
}
wait_for() { # seconds, command... -> 0 as soon as the command succeeds
    local n=$1 i; shift
    for ((i = 0; i < n; i++)); do
        if "$@" >/dev/null 2>&1; then return 0; fi
        sleep 1
    done
    return 1
}
body_has() { # curl args..., last argument is the text that must appear in the answer
    local needle=${*: -1} body
    body=$(curl -s -m 5 "${@:1:$#-1}") || return 1
    [[ $body == *"$needle"* ]]
}
# shellcheck disable=SC2329  # runs through wait_for
api_up() { body_has "http://127.0.0.1:$1/api/meta/v1/version" '"api":"meta"'; }
start_case() { # name, uid, extra run args... -> starts the container, sets $c, $vol
    local name=$1 uid=$2; shift 2
    c=occ-smoke-$tag-$name
    vol=$c-data
    containers+=("$c"); volumes+=("$vol")
    "$E" volume create "$vol" >/dev/null
    "$E" run -d --name "$c" --user "$uid:$uid" "${hardening[@]}" "${nnp[@]}" -v "$vol:/data" \
        -p 127.0.0.1::8080 "$@" "$IMAGE" >/dev/null
}
# listeners CONTAINER -> sorted ports that listen on another address than the loopback
listeners() { # ports listening beyond loopback (127.0.0.1, ::1 and the IPv4-mapped ::ffff:127.0.0.1 of java's sockets)
    local hex
    for hex in $("$E" exec "$1" sh -c 'awk '"'"'$4=="0A" && $2 !~ /^0100007F:/ && $2 !~ /^0*1000000:/ && $2 !~ /^0000000000000000FFFF00000100007F:/ { print substr($2, index($2, ":") + 1) }'"'"' /proc/net/tcp /proc/net/tcp6'); do
        printf '%d\n' "0x$hex"
    done | sort -nu | tr '\n' ' ' | sed 's/ $//'
}
in_container() { "$E" exec "$1" sh -c "$2"; }

run_case() { # uid
    local uid=$1 c vol p pw jar out start t0 t1 rc
    echo "== $E, uid $uid"
    start_case "u$uid" "$uid" -e OPENCCU_CLASSIC_RPC=on
    p=$(host_port "$c" 8080)
    if wait_for 90 api_up "$p"; then ok "HTTP API answers on the published port ($p)"; else
        bad "HTTP API did not answer within 90 s"; "$E" logs "$c" 2>&1 | tail -20; return
    fi
    out=$(curl -s -m 5 "http://127.0.0.1:$p/" || true)
    if [[ $out == *"<title>openccu-lite"* ]]; then ok "UI page served through lighttpd"; else bad "UI page missing"; fi
    # one HTTP listener, no redirect to HTTPS
    out=$(curl -s -m 5 -D - -o /dev/null "http://127.0.0.1:$p/" || true)
    if [[ $out == HTTP/*" 200"* ]] && ! grep -qi '^location:' <<<"$out"; then ok "GET / answers 200 without a Location header"; else bad "GET / answer: $out"; fi
    out=$(curl -s -m 5 -D - -o /dev/null -H 'X-Forwarded-Proto: http' "http://127.0.0.1:$p/api/meta/v1/version" || true)
    if ! grep -qi '^\(location\|strict-transport-security\):' <<<"$out"; then ok "no Location and no HSTS header on the API"; else bad "redirect or HSTS header: $out"; fi
    out=$(listeners "$c")
    if [[ $out == "2001 2010 8080 9292" ]]; then ok "listening beyond loopback: only 8080 and the classic RPC ports ($out)"; else bad "listening ports: $out"; fi
    out=$(in_container "$c" "curl -s -m 5 -o /dev/null -w '%{http_code}' -d x http://127.0.0.1:2010/" || true)
    if [[ $out == [1-5]?? ]]; then ok "classic RPC (OPENCCU_CLASSIC_RPC=on): port 2010 answers HTTP $out (no HmIP module behind it yet)"; else bad "port 2010 answer: $out"; fi
    if in_container "$c" 'test -e /data/etc/config/classicRpcPlain && ! test -e /data/etc/config/classicRpcTLS'; then ok "classicRpcPlain exists, classicRpcTLS does not"; else bad "classic RPC markers wrong"; fi
    # no process as uid 0, no capabilities
    out=$(in_container "$c" 'grep -h "^Uid:" /proc/[0-9]*/status | sort -u')
    if [[ $out == "$(printf 'Uid:\t%s\t%s\t%s\t%s' "$uid" "$uid" "$uid" "$uid")" ]]; then
        ok "every process has real, effective, saved and fs uid $uid"
    else bad "uids in the container: $out"; fi
    out=$(in_container "$c" 'grep -h "^Cap\(Eff\|Prm\)" /proc/[0-9]*/status | sort -u')
    if [[ $out == *CapEff:*0000000000000000 && $(wc -l <<<"$out") -eq 2 ]]; then ok "no capabilities in any process"; else bad "capabilities: $out"; fi
    out=$(in_container "$c" 'ls /proc | grep -c "^[0-9]"')
    if [[ $out -ge 8 ]]; then ok "supervisor and services are running ($out processes)"; else bad "only $out processes"; fi
    # the normal writable layer: /run and /var are writable by the uid, no setuid or setgid file; /data is writable
    check "/run and /var are writable" in_container "$c" 'touch /run/x /var/x && rm /run/x /var/x'
    check "/data is writable" in_container "$c" 'touch /data/x && rm /data/x'
    # shellcheck disable=SC2016  # the command runs inside the container
    check "/usr/local is /data" in_container "$c" 'test "$(readlink /usr/local)" = /data && test -d /usr/local/etc/occulite'
    # persistence across a restart: admin account
    pw=$(head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n')
    jar=$(mktemp); tmpdirs+=("$jar")
    out=$(printf '{"username":"admin","password":"%s"}' "$pw" | curl -s -m 10 -c "$jar" -X POST \
        -H 'Content-Type: application/json' -H 'X-Occulite-Request: 1' --data @- \
        "http://127.0.0.1:$p/api/auth/v1/setup" || true)
    if [[ $out == *'"user":"admin"'* ]]; then ok "administrator account created"; else bad "setup failed"; fi
    # the writable layer keeps /run, /var and /tmp across the restart: the entrypoint must clear them
    in_container "$c" 'touch /run/stale-marker /var/stale-marker /tmp/stale-marker'
    "$E" restart "$c" >/dev/null
    p=$(host_port "$c" 8080)
    if wait_for 90 api_up "$p"; then ok "API answers again after a restart (same container, writable layer)"; else bad "API down after restart"; fi
    if in_container "$c" 'test ! -e /run/stale-marker && test ! -e /var/stale-marker && test ! -e /tmp/stale-marker'; then ok "the restart cleared the runtime state of /run, /var and /tmp"; else bad "stale state survived the restart"; fi
    out=$(in_container "$c" 'ls /proc | grep -c "^[0-9]"')
    if [[ $out -ge 8 ]]; then ok "supervisor and services are running again after the restart ($out processes)"; else bad "only $out processes after the restart"; fi
    if body_has "http://127.0.0.1:$p/api/auth/v1/state" '"setup_required":false'; then ok "account survived the restart"; else bad "account lost after the restart"; fi
    if in_container "$c" 'test ! -e /data/etc/config/server.''pem'; then ok "no TLS certificate is created on the data volume"; else bad "a TLS certificate file exists"; fi
    # HMServer.jar (virtual devices): choose "HmIP none", the supervisor starts java unprivileged
    curl -s -m 10 -b "$jar" -c "$jar" -X PUT -H 'Content-Type: application/json' -H 'X-Occulite-Request: 1' \
        -d '{"hmip":"none"}' "http://127.0.0.1:$p/api/system/v1/radio/connections" >/dev/null || true
    # shellcheck disable=SC2329  # runs through wait_for
    hmip_up() { body_has -b "$jar" "http://127.0.0.1:$p/api/system/v1/radio" '"occulited_VirtualDevices"'; }
    if wait_for 90 hmip_up; then ok "hmipserver (HMServer.jar) runs, VirtualDevices has a subscriber"; else bad "hmipserver did not come up"; fi
    # heating groups: occulited asks hmipserver, which checks the session on the web port (regaIp in /var/etc/HMServer.conf)
    # shellcheck disable=SC2329  # runs through wait_for
    groups_ok() { [[ $(curl -s -m 10 -o /dev/null -w '%{http_code}' -b "$jar" "http://127.0.0.1:$p/api/system/v1/groups") == 200 ]]; }
    if wait_for 60 groups_ok; then ok "GET groups answers 200 (hmipserver accepts occulited's session on the web port)"; else bad "GET groups: $(curl -s -m 10 -b "$jar" "http://127.0.0.1:$p/api/system/v1/groups" | head -c 200)"; fi
    # logging: /log is writable by this uid, one directory per service with a timestamped current file, the same lines on the container output
    for s in occulited lighttpd hmipserver radio-bridge hmm; do
        if wait_for 30 in_container "$c" "test -s /log/$s/current"; then
            out=$(in_container "$c" "head -n 1 /log/$s/current")
            if [[ $out =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}\ [0-9:.]+\ \  ]]; then ok "/log/$s/current has timestamped lines"; else bad "/log/$s/current first line: ${out:0:100}"; fi
        else bad "/log/$s/current is missing or empty"; fi
    done
    out=$(in_container "$c" 'cat /log/radio-bridge/current')
    if [[ $("$E" logs "$c" 2>&1) == *"${out##*  }"* ]]; then ok "the container output has the lines of /log/radio-bridge/current"; else bad "the container output lacks the radio-bridge lines"; fi
    if in_container "$c" 'test -s /log/init/current'; then ok "/log/init/current has the start-up lines"; else bad "/log/init/current is missing"; fi
    out=$(in_container "$c" 'ls /log | sort | tr "\n" " "')
    if [[ $out == "hmipserver hmm init lighttpd occulited radio-bridge " ]]; then ok "/log holds one directory per service and init"; else bad "/log holds: $out"; fi
    out=$(in_container "$c" "curl -s -m 5 -d '<?xml version=\"1.0\"?><methodCall><methodName>system.listMethods</methodName><params/></methodCall>' http://127.0.0.1:9292/groups" || true)
    if [[ $out == *"<methodResponse>"* && $out == *getParamset* ]]; then ok "classic RPC port 9292 answers XML-RPC system.listMethods (VirtualDevices)"; else bad "port 9292 answer: ${out:0:200}"; fi
    rm -f "$jar"
    # lighttpd 1.4.79 (Debian, with the POST patch) accepts the container's configuration as this uid
    out=$(in_container "$c" 'lighttpd -tt -f /etc/lighttpd-container/main.conf >/tmp/lt.out 2>&1; echo "rc=$?"; cat /tmp/lt.out; rm -f /tmp/lt.out' || true)
    if [[ $out == rc=0* ]]; then ok "lighttpd -tt -f /etc/lighttpd-container/main.conf succeeds as uid $uid"; else bad "lighttpd -tt: ${out:0:300}"; fi
    # a POST with neither Content-Length nor a body is not answered with 411 (the patch)
    out=$(curl -s -m 5 -o /dev/null -w '%{http_code}' -X POST "http://127.0.0.1:$p/api/auth/v1/login" || true)
    if [[ $out =~ ^[1-5][0-9][0-9]$ && $out != 411 ]]; then ok "a bodiless POST is answered $out, not 411"; else bad "bodiless POST: $out"; fi
    # no path under /var is missing for lighttpd (the tree is made by prepare.sh)
    out=$("$E" logs "$c" 2>&1 | grep -E 'No such file or directory' | grep -E "[ '\"]/var/" | head -3 || true)
    if [[ -z $out ]]; then ok "no 'No such file or directory' for a /var path in the log"; else bad "missing /var path in the log: $out"; fi
    # nothing about firewall, iptables, dmesg or systemd once the container ran for 60 s
    t0=$(date +%s); start=$("$E" inspect -f '{{.State.StartedAt}}' "$c"); start=$(date -d "$start" +%s 2>/dev/null || echo "$t0")
    [[ $((t0 - start)) -ge 60 ]] || sleep $((60 - (t0 - start)))
    out=$("$E" logs "$c" 2>&1 | grep -ciE 'iptables|firewall|dmesg|no init control|systemctl' || true)
    if [[ $out -eq 0 ]]; then ok "no iptables, firewall, dmesg, systemctl or 'no init control' line in the log"; else bad "$out forbidden log lines"; "$E" logs "$c" 2>&1 | grep -iE 'iptables|firewall|dmesg|no init control|systemctl' | head -5; fi
    # graceful stop
    t0=$(date +%s.%N)
    "$E" stop "$c" >/dev/null
    t1=$(date +%s.%N)
    rc=$("$E" inspect -f '{{.State.ExitCode}}' "$c")
    start=$(awk -v a="$t0" -v b="$t1" 'BEGIN { printf "%.1f", b - a }')
    if awk -v s="$start" 'BEGIN { exit !(s <= 5) }' && [[ $rc == 0 ]]; then
        ok "stop took ${start}s, exit code $rc"
    else bad "stop took ${start}s, exit code $rc"; fi
}

run_negative() {
    local c rc out d
    echo "== $E, failure paths"
    # without no-new-privileges, as uid 1000: the image holds no setuid file, so nothing becomes root
    c=occ-smoke-$tag-nonnp; containers+=("$c"); volumes+=("$c-data")
    "$E" volume create "$c-data" >/dev/null
    "$E" run -d --name "$c" --user 1000:1000 "${hardening[@]}" -v "$c-data:/data" -p 127.0.0.1::8080 "$IMAGE" >/dev/null
    if wait_for 90 api_up "$(host_port "$c" 8080)"; then ok "starts without no-new-privileges (no setuid file in the image)"; else
        bad "does not start without no-new-privileges"; "$E" logs "$c" 2>&1 | tail -5; fi
    # without a radio the plan is HmIP none (HMServer.jar, virtual devices), so no crRFD.conf is rendered; one that is there does not
    # switch the removal of unreachable clients on
    if wait_for 60 in_container "$c" 'test -s /run/occulite/radio/plan.json'; then
        if in_container "$c" '! test -e /var/etc/crRFD.conf || ! grep -qE "^[[:space:]]*Legacy\.RemoveUnreachableClients" /var/etc/crRFD.conf'; then
            ok "/var/etc/crRFD.conf has no Legacy.RemoveUnreachableClients setting"; else bad "/var/etc/crRFD.conf sets Legacy.RemoveUnreachableClients"; fi
    else bad "no radio plan was rendered"; fi
    "$E" rm -fv "$c" >/dev/null 2>&1
    # /data not writable
    d=$(mktemp -d); tmpdirs+=("$d"); chmod 0555 "$d"
    c=occ-smoke-$tag-ro; containers+=("$c")
    rc=0; out=$("$E" run --name "$c" --user 4711:4711 "${hardening[@]}" "${nnp[@]}" -v "$d:/data" "$IMAGE" 2>&1) || rc=$?
    if [[ $rc -ne 0 && $out == *"/data is not writable by uid 4711"* ]]; then ok "unwritable /data: exit $rc and a clear message"; else bad "unwritable /data: rc=$rc"; echo "$out" | tail -5; fi
    # bad port variable
    c=occ-smoke-$tag-port; containers+=("$c"); volumes+=("$c-data")
    "$E" volume create "$c-data" >/dev/null
    rc=0; out=$("$E" run --name "$c" --user 1000:1000 "${hardening[@]}" "${nnp[@]}" -v "$c-data:/data" -e OPENCCU_HTTP_PORT=abc "$IMAGE" 2>&1) || rc=$?
    if [[ $rc -ne 0 && $out == *OPENCCU_HTTP_PORT* ]]; then ok "bad OPENCCU_HTTP_PORT: exit $rc and a message naming the variable"; else bad "bad port: rc=$rc"; echo "$out" | tail -5; fi
    # /var not writable (a read-only volume over it)
    c=occ-smoke-$tag-novar; containers+=("$c"); volumes+=("$c-data" "$c-var")
    "$E" volume create "$c-data" >/dev/null; "$E" volume create "$c-var" >/dev/null
    rc=0; out=$("$E" run --name "$c" --user 1000:1000 --cap-drop=ALL "${nnp[@]}" -v "$c-data:/data" -v "$c-var:/var:ro" "$IMAGE" 2>&1) || rc=$?
    if [[ $rc -ne 0 && $out == *"/run and /var must be writable"* ]]; then ok "unwritable /var: exit $rc and a clear message"; else bad "unwritable /var: rc=$rc"; echo "$out" | tail -5; fi
}

run_options() { # classic RPC default off, bad option values
    local c rc out
    echo "== $E, options"
    start_case classic-default 1000
    if wait_for 90 api_up "$(host_port "$c" 8080)"; then ok "starts without OPENCCU_CLASSIC_RPC"; else bad "no start without OPENCCU_CLASSIC_RPC"; "$E" logs "$c" 2>&1 | tail -5; fi
    out=$(listeners "$c")
    if [[ $out == 8080 ]]; then ok "default: only port 8080 listens beyond loopback"; else bad "default listening ports: $out"; fi
    out=$(in_container "$c" "curl -s -m 3 -o /dev/null -w '%{http_code}' http://127.0.0.1:2010/" || true)
    if [[ $out == 000 ]]; then ok "default: port 2010 does not answer"; else bad "default: port 2010 answers ($out)"; fi
    if [[ $("$E" logs "$c" 2>&1) == *"classic RPC off,"* ]]; then ok "default: the start line says classic RPC off"; else bad "default: start line lacks 'classic RPC off'"; fi
    "$E" rm -fv "$c" >/dev/null 2>&1
    start_case classic-off 1000 -e OPENCCU_CLASSIC_RPC=off
    if wait_for 90 api_up "$(host_port "$c" 8080)"; then ok "starts with OPENCCU_CLASSIC_RPC=off"; else bad "no start with OPENCCU_CLASSIC_RPC=off"; "$E" logs "$c" 2>&1 | tail -5; fi
    out=$(listeners "$c")
    if [[ $out == 8080 ]]; then ok "OPENCCU_CLASSIC_RPC=off: only port 8080 listens beyond loopback"; else bad "listening ports: $out"; fi
    out=$(in_container "$c" "curl -s -m 3 -o /dev/null -w '%{http_code}' http://127.0.0.1:2010/" || true)
    if [[ $out == 000 ]]; then ok "port 2010 does not answer with OPENCCU_CLASSIC_RPC=off"; else bad "port 2010 answers with OPENCCU_CLASSIC_RPC=off ($out)"; fi
    if in_container "$c" 'test ! -e /data/etc/config/classicRpcPlain'; then ok "classicRpcPlain removed"; else bad "classicRpcPlain exists"; fi
    "$E" rm -fv "$c" >/dev/null 2>&1
    # login: on by default (no credentials: not authenticated, API 401), OPENCCU_AUTH=off switches it off
    start_case auth-on 1000
    p=$(host_port "$c" 8080)
    if wait_for 90 api_up "$p"; then
        out=$(curl -s -m 5 "http://127.0.0.1:$p/api/auth/v1/state")
        if [[ $out == *'"authenticated":false'* ]]; then ok "default: the UI state without credentials is not authenticated"; else bad "default state: ${out:0:200}"; fi
        out=$(curl -s -m 5 -o /dev/null -w '%{http_code}' "http://127.0.0.1:$p/api/system/v1/status")
        if [[ $out == 401 ]]; then ok "default: an API call without credentials answers 401"; else bad "default API call: $out"; fi
    else bad "no start with the login on"; fi
    "$E" rm -fv "$c" >/dev/null 2>&1
    start_case auth-off 1000 -e OPENCCU_AUTH=off
    p=$(host_port "$c" 8080)
    if wait_for 90 api_up "$p"; then
        out=$(curl -s -m 5 "http://127.0.0.1:$p/api/auth/v1/state")
        if [[ $out == *'"authenticated":true'* && $out == *'"role":"admin"'* ]]; then ok "OPENCCU_AUTH=off: the UI state without credentials is the administrator"; else bad "auth off state: ${out:0:200}"; fi
        out=$(curl -s -m 5 -o /dev/null -w '%{http_code}' "http://127.0.0.1:$p/api/system/v1/status")
        if [[ $out == 200 ]]; then ok "OPENCCU_AUTH=off: an API call without credentials answers 200"; else bad "auth off API call: $out"; fi
        out=$("$E" logs "$c" 2>&1 || true)
        if [[ $out == *'OPENCCU_AUTH=off: no login'* && $out == *'auth.mode is off'* ]]; then ok "OPENCCU_AUTH=off: both start log lines are there"; else bad "no start log line for the switched-off login"; fi
    else bad "no start with OPENCCU_AUTH=off"; "$E" logs "$c" 2>&1 | tail -5; fi
    "$E" rm -fv "$c" >/dev/null 2>&1
    for v in OPENCCU_CLASSIC_RPC=maybe OPENCCU_AUTH=maybe OPENCCU_LOCAL_NETWORKS=10.0.0.0/33 OPENCCU_HMIP_HEAP_MB=64 OPENCCU_MALLOC_ARENA_MAX=0 OPENCCU_USE_JEMALLOC=maybe OPENCCU_LOG_LEVEL=loud OPENCCU_LOG_LEVEL_HMM=loud; do
        c=occ-smoke-$tag-bad; containers+=("$c"); volumes+=("$c-data")
        "$E" volume create "$c-data" >/dev/null
        rc=0; out=$("$E" run --name "$c" --user 1000:1000 "${hardening[@]}" "${nnp[@]}" -v "$c-data:/data" -e "$v" "$IMAGE" 2>&1) || rc=$?
        if [[ $rc -ne 0 && $out == *"${v%%=*}"* ]]; then ok "bad $v: exit $rc and a message naming the variable"; else bad "bad $v: rc=$rc"; echo "$out" | tail -3; fi
        "$E" rm -fv "$c" >/dev/null 2>&1; "$E" volume rm -f "$c-data" >/dev/null 2>&1
    done
    c=occ-smoke-$tag-https; containers+=("$c"); volumes+=("$c-data")
    "$E" volume create "$c-data" >/dev/null
    "$E" run -d --name "$c" --user 1000:1000 "${hardening[@]}" "${nnp[@]}" -v "$c-data:/data" -e OPENCCU_HTTPS_PORT=9443 -p 127.0.0.1::8080 "$IMAGE" >/dev/null
    wait_for 90 api_up "$(host_port "$c" 8080)" || true
    out=$("$E" logs "$c" 2>&1 || true)
    if [[ $out == *"OPENCCU_HTTPS_PORT is set but ignored"* ]] && api_up "$(host_port "$c" 8080)"; then ok "OPENCCU_HTTPS_PORT is ignored with one log line"; else bad "OPENCCU_HTTPS_PORT not ignored cleanly"; fi
    "$E" rm -fv "$c" >/dev/null 2>&1
}
run_auth_switch() { # OPENCCU_AUTH decides at every start, in both directions (the Manager side is in smoke-hmm.sh)
    local c vol p out pw jar n lite_body
    echo "== $E, OPENCCU_AUTH at every start (off, unset, on, off)"
    c=occ-smoke-$tag-sw; vol=$c-data
    containers+=("$c"); volumes+=("$vol")
    "$E" volume create "$vol" >/dev/null
    jar=$(mktemp); tmpdirs+=("$jar")
    pw=$(head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n')
    lite_body='{"jsonrpc":"2.0","id":1,"method":"listDevices","params":[]}'
    sw_start() { # description, extra run args... -> a new container on the same volume, sets p
        local d=$1; shift
        "$E" rm -fv "$c" >/dev/null 2>&1 || true
        "$E" run -d --name "$c" --user 1000:1000 "${hardening[@]}" "${nnp[@]}" -v "$vol:/data" -p 127.0.0.1::8080 "$@" "$IMAGE" >/dev/null
        p=$(host_port "$c" 8080)
        wait_for 90 api_up "$p" || { bad "$d: no start"; "$E" logs "$c" 2>&1 | tail -5; return 1; }
        # the web port answers before hmipserver has registered the VirtualDevices interface; with the login off the local token
        # is available, so the lite-rpc calls below can wait for the interface
        if [[ " $* " == *" OPENCCU_AUTH=off "* ]]; then
            wait_for 90 sw_iface_up || { bad "$d: the VirtualDevices interface did not come up"; "$E" logs "$c" 2>&1 | tail -5; return 1; }
        fi
    }
    sw_iface_up() { # the VirtualDevices interface is registered (anything but 404 unknown-interface)
        local t; t=$(in_container "$c" 'sed -n 1p /usr/local/etc/occulite/local-token' 2>/dev/null) || return 1
        [[ -n $t && $(curl -s -m 5 -o /dev/null -w '%{http_code}' -X POST -H 'Content-Type: application/json' -H "Authorization: Bearer $t" \
            -d "$lite_body" "http://127.0.0.1:$p/api/rpc/v1/json/VirtualDevices") != 404 ]]
    }
    sw_mode() { in_container "$c" 'jq -r "if (.auth.mode // \"\") == \"\" then \"empty\" else .auth.mode end" /data/etc/occulite/occulited.json 2>/dev/null || echo none'; }
    sw_state() { curl -s -m 5 "http://127.0.0.1:$p/api/auth/v1/state"; }
    sw_lite() { # curl args... -> HTTP status of one lite-rpc method call (body in $jar.lite)
        curl -s -m 20 -o "$jar.lite" -w '%{http_code}' -X POST -H 'Content-Type: application/json' -d "$lite_body" "$@" "http://127.0.0.1:$p/api/rpc/v1/json/VirtualDevices" || true
    }
    # a: off on a fresh volume
    sw_start "off" -e OPENCCU_AUTH=off || return
    out=$(sw_state)
    if [[ $out == *'"role":"admin"'* && $out == *'"setup_required":false'* ]]; then ok "off: the UI state without credentials is the administrator, no setup is asked for"; else bad "off: state ${out:0:200}"; fi
    out=$(sw_lite -H 'X-Occulite-Request: 1' -H 'Sec-Fetch-Site: same-origin')
    if [[ $out == 200 && $(<"$jar.lite") != *forbidden* ]]; then ok "off: a browser-like call (no token, the page's origin) may call lite-rpc methods"; else bad "off: browser-like lite-rpc call: $out $(head -c 200 "$jar.lite")"; fi
    out=$(sw_lite -H "Authorization: Bearer $(in_container "$c" 'sed -n 1p /usr/local/etc/occulite/local-token')")
    if [[ $out == 200 && $(<"$jar.lite") != *forbidden* ]]; then ok "off: a lite-rpc call with the local token passes"; else bad "off: local token lite-rpc call: $out $(head -c 200 "$jar.lite")"; fi
    out=$(sw_lite)
    if [[ $out == 403 ]]; then ok "off: a call without token, origin and request header is refused (cross-site protection stays)"; else bad "off: bare lite-rpc call: $out"; fi
    if [[ $(sw_mode) != off ]]; then ok "off: occulited.json does not keep auth.mode off ($(sw_mode))"; else bad "off: occulited.json holds auth.mode off"; fi
    # a toggle that saves the in-memory configuration must not write the override either
    curl -s -m 10 -X PUT -H 'Content-Type: application/json' -H 'X-Occulite-Request: 1' -d '{"diagrams":true}' "http://127.0.0.1:$p/api/system/v1/hmipserver/settings" >/dev/null || true
    if [[ $(sw_mode) != off ]]; then ok "off: still not after a settings change that saves the configuration ($(sw_mode))"; else bad "off: a settings change wrote auth.mode off"; fi
    # b: the variable unset
    sw_start "unset" || return
    out=$(sw_state)
    if [[ $out == *'"authenticated":false'* && $out == *'"setup_required":true'* ]]; then ok "unset: the login is on, the first administrator is asked for"; else bad "unset: state ${out:0:200}"; fi
    out=$(sw_lite -H 'X-Occulite-Request: 1' -H 'Sec-Fetch-Site: same-origin')
    if [[ $out == 401 ]]; then ok "unset: a lite-rpc call without credentials answers 401"; else bad "unset: lite-rpc call: $out"; fi
    out=$(printf '{"username":"admin","password":"%s"}' "$pw" | curl -s -m 10 -c "$jar" -X POST -H 'Content-Type: application/json' -H 'X-Occulite-Request: 1' --data @- "http://127.0.0.1:$p/api/auth/v1/setup" || true)
    if [[ $out == *'"user":"admin"'* ]]; then ok "unset: the first administrator can be set up"; else bad "unset: setup ${out:0:200}"; fi
    in_container "$c" '/usr/bin/occulited token t1 --scope meta:read >/dev/null' || true
    # c: on
    sw_start "on" -e OPENCCU_AUTH=on || return
    out=$(sw_state)
    if [[ $out == *'"authenticated":false'* && $out == *'"setup_required":false'* ]]; then ok "on: the login is on, the account of the earlier start asks for its login"; else bad "on: state ${out:0:200}"; fi
    out=$(curl -s -m 5 -o /dev/null -w '%{http_code}' "http://127.0.0.1:$p/api/system/v1/status")
    if [[ $out == 401 ]]; then ok "on: an API call without credentials answers 401"; else bad "on: API call: $out"; fi
    out=$(printf '{"username":"admin","password":"%s"}' "$pw" | curl -s -m 10 -X POST -H 'Content-Type: application/json' -H 'X-Occulite-Request: 1' --data @- "http://127.0.0.1:$p/api/auth/v1/login" || true)
    if [[ $out == *'"user":"admin"'* ]]; then ok "on: the account logs in with its password"; else bad "on: login ${out:0:200}"; fi
    # an auth.mode off that an earlier image left in the file
    in_container "$c" 'jq ".auth.mode = \"off\"" /data/etc/occulite/occulited.json >/data/etc/occulite/x && mv /data/etc/occulite/x /data/etc/occulite/occulited.json'
    sw_start "on, file off" -e OPENCCU_AUTH=on || return
    out=$(sw_state); n=$("$E" logs "$c" 2>&1 | grep -c 'auth.mode off in the configuration file replaced by local' || true)
    if [[ $out == *'"authenticated":false'* && $(sw_mode) == local && $n -eq 1 ]]; then ok "on: an auth.mode off in the file is replaced by local (one log line), the login is on"; else bad "on, file off: state ${out:0:120}, file $(sw_mode), log lines $n"; fi
    # d: off again
    sw_start "off again" -e OPENCCU_AUTH=off || return
    out=$(sw_state)
    if [[ $out == *'"role":"admin"'* && $out == *'"auth_off":true'* ]]; then ok "off again: the UI state without credentials is the administrator"; else bad "off again: state ${out:0:200}"; fi
    out=$(sw_lite -H 'X-Occulite-Request: 1' -H 'Sec-Fetch-Site: same-origin')
    if [[ $out == 200 && $(<"$jar.lite") != *forbidden* ]]; then ok "off again: a browser-like call may call lite-rpc methods"; else bad "off again: lite-rpc call: $out"; fi
    if in_container "$c" '/usr/bin/occulited token list' | grep -q '^t1	'; then ok "off again: the token made while the login was on is still there"; else bad "off again: token t1 lost"; fi
    "$E" rm -fv "$c" >/dev/null 2>&1
}
run_logging() { # rotation is bounded, the level variables, /log that this uid cannot write
    local c out n d rc pid
    echo "== $E, logging"
    # a small size and 3 files (test-only variables): push far more than 3 x 4096 bytes through the pipe of occulited
    start_case logrot 1000 -e OPENCCU_LOG_SIZE=4096 -e OPENCCU_LOG_FILES=3
    if wait_for 90 api_up "$(host_port "$c" 8080)"; then
        pid=$(in_container "$c" 'for d in /proc/[0-9]*; do case $(tr "\0" " " <"$d/cmdline") in "/usr/bin/occulited "*) echo "${d#/proc/}"; break ;; esac; done')
        in_container "$c" "i=0; while [ \$i -lt 600 ]; do echo \"rotation test line \$i with some padding to fill the file\"; i=\$((i + 1)); done >/proc/$pid/fd/2" || true
        sleep 2
        n=$(in_container "$c" 'ls /log/occulited | grep -c "^@"' || true)
        out=$(in_container "$c" 'cat /log/occulited/@* /log/occulited/current | wc -c' || true)
        if [[ $n -ge 1 && $n -le 3 ]]; then ok "log rotation keeps at most 3 old files of occulited ($n)"; else bad "old log files of occulited: $n"; fi
        # s6-log cuts a file after the read that passes the size, so a burst makes files a few times the limit
        if [[ $out -le 65536 ]]; then ok "/log/occulited stays small ($out bytes with a limit of 4096 per file)"; else bad "/log/occulited holds $out bytes"; fi
    else bad "no start with a small log size"; "$E" logs "$c" 2>&1 | tail -5; fi
    "$E" rm -fv "$c" >/dev/null 2>&1
    # OPENCCU_LOG_LEVEL_HMM reaches the Manager, trace becomes debug
    start_case loglevel 1000 -e OPENCCU_LOG_LEVEL=warn -e OPENCCU_LOG_LEVEL_HMM=trace
    if wait_for 90 api_up "$(host_port "$c" 8080)"; then
        out=$(in_container "$c" 'cat /log/init/current')
        if [[ $out == *"logging to /log (level warn)"* ]]; then ok "OPENCCU_LOG_LEVEL=warn is reported at start"; else bad "level line: ${out:0:300}"; fi
    else bad "no start with OPENCCU_LOG_LEVEL=warn"; fi
    "$E" rm -fv "$c" >/dev/null 2>&1
    # a /log that this uid cannot write: the container starts, the services log to the container output, and it says so
    d=$(mktemp -d); tmpdirs+=("$d"); chmod 0555 "$d"
    c=occ-smoke-$tag-logro; containers+=("$c"); volumes+=("$c-data")
    "$E" volume create "$c-data" >/dev/null
    "$E" run -d --name "$c" --user 4711:4711 "${hardening[@]}" "${nnp[@]}" -v "$c-data:/data" -v "$d:/log" -p 127.0.0.1::8080 "$IMAGE" >/dev/null
    if wait_for 90 api_up "$(host_port "$c" 8080)"; then
        out=$("$E" logs "$c" 2>&1 || true)
        if [[ $out == *"/log is not writable by uid 4711"* ]]; then ok "unwritable /log: the services log to the container output and the message says why"; else bad "unwritable /log: no message"; fi
        if [[ $out == *"level=INFO"* ]]; then ok "unwritable /log: occulited lines are on the container output"; else bad "unwritable /log: no occulited lines"; fi
    else bad "no start with an unwritable /log"; "$E" logs "$c" 2>&1 | tail -5; fi
    "$E" rm -fv "$c" >/dev/null 2>&1
    # the image declares both volumes
    out=$("$E" image inspect --format '{{range $k, $v := .Config.Volumes}}{{$k}} {{end}}' "$IMAGE" | tr ' ' '\n' | sort | grep . | tr '\n' ' ')
    if [[ $out == "/data /log " ]]; then ok "the image has the volumes /data and /log"; else bad "image volumes: $out"; fi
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
    for u in $SMOKE_UIDS; do run_case "$u"; done
    run_negative
    run_options
    run_auth_switch
    run_logging
    cleanup
    containers=(); volumes=(); tmpdirs=()
done
if [[ $ran -eq 0 ]]; then echo "FAIL no container engine available"; exit 1; fi
exit $fail
