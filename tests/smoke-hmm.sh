#!/usr/bin/env bash
# Smoke test of the bundled Homematic Manager (Task 5b, and its entry in the add-on list and menu, Task 24): it waits for the first administrator, then
# runs as the container uid, is served at /addons/hmm/ through the one web port over plain HTTP
# (no redirect, behind the system's login), reaches the interfaces through lite-rpc with the token
# minted at start (never logged), answers interfaces.list and devices.list over its WebSocket through
# the web port, keeps its profile on /data across a restart (with a new token), and also starts with
# OPENCCU_AUTH=off. Runs for every engine in SMOKE_ENGINES and the uids in SMOKE_UIDS, like smoke.sh.
# Containers and volumes are named occ-hmm-<pid>-... and removed at the end.
#   SMOKE_ENGINES=podman IMAGE=localhost/openccu-lite-container:3.0.2-amd64 tests/smoke-hmm.sh
# shellcheck disable=SC2016  # commands run inside the container
set -euo pipefail
IMAGE=${IMAGE:?set IMAGE to the image to test}
SMOKE_ENGINES=${SMOKE_ENGINES:-${ENGINE:-podman docker}}
SMOKE_UIDS=${SMOKE_UIDS:-"1000 4711"}
fail=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }
tag=$$
containers=()
volumes=()
work=$(mktemp -d)
# shellcheck disable=SC2329  # runs through the trap
cleanup() {
    local c v
    for c in "${containers[@]}"; do "$E" rm -fv "$c" >/dev/null 2>&1 || true; done
    for v in "${volumes[@]}"; do "$E" volume rm -f "$v" >/dev/null 2>&1 || true; done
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
# shellcheck disable=SC2329  # runs through wait_for
hmm_up() { in_c "$1" 'curl -fs -m 3 -o /dev/null http://127.0.0.1:8090/addons/hmm/'; }
cookies() { awk '!/^# / && NF >= 7 { printf "%s=%s; ", $6, $7 }' "$1"; }
# ws CONTAINER COOKIES [CALLS-JSON] -> the answers of interfaces.list and devices.list (VirtualDevices) as JSON,
# asked over the Manager's WebSocket through the web port (lighttpd, the gate), with the
# container's own node and the package's ws module
ws() {
    "$E" exec -i "$1" sh -c 'cat >/run/hmm/smoke-ws.mjs' <<'JS'
import { createRequire } from 'node:module';
const WebSocket = createRequire('/opt/hmm/app/package.json')('ws');
const ws = new WebSocket('ws://127.0.0.1:' + (process.env.OPENCCU_HTTP_PORT || '8080') + '/addons/hmm/api', { headers: { Cookie: process.argv[2] } });
const calls = process.argv[3] ? JSON.parse(process.argv[3]) : [['interfaces.list', []], ['devices.list', ['VirtualDevices', { refresh: true }]]];
const out = {};
const done = (o, code) => { console.log(JSON.stringify(o)); process.exit(code); };
setTimeout(() => done({ error: 'timeout', out }, 1), 30000);
ws.on('open', () => calls.forEach(([m, p], i) => ws.send(JSON.stringify({ t: 'req', id: i + 1, m, p }))));
ws.on('unexpected-response', (_q, res) => done({ error: 'http ' + res.statusCode }, 1));
ws.on('error', (e) => done({ error: String(e) }, 1));
ws.on('message', (data) => {
    const f = JSON.parse(String(data));
    if (f.t !== 'res' && f.t !== 'err') return;
    out[calls[f.id - 1][0]] = f.t === 'res' ? f.r : { error: f.e };
    if (Object.keys(out).length === calls.length) done(out, 0);
});
JS
    "$E" exec "$1" /opt/hmm/bin/node /run/hmm/smoke-ws.mjs "$2" ${3:+"$3"} || true
}
json() { python3 -c 'import json, sys; d = json.load(sys.stdin); print(eval(sys.argv[1], {"d": d}))' "$1" 2>/dev/null || true; }
# The Manager as an installed add-on, as on the appliance (Task 24): the add-on list and the nav list
# name it with id, name, version, frontend and icon, read-only; the routes that would change it answer
# 501 not-in-container; the frontend opens with the session (the login on or off); the pin is kept with
# the account (login on) or in the browser (login off).
# check_addon CONTAINER PORT COOKIE-JAR LABEL EXPECT-PIN-STORE (account|browser)
check_addon() {
    local c=$1 p=$2 jar=$3 label=$4 store=$5 out ver code u
    ver=$(in_c "$c" 'sed -n "s/^VERSION_ADDON=\"\(.*\)\"$/\1/p" /opt/hmm/versions')
    out=$(curl -s -m 10 -b "$jar" "http://127.0.0.1:$p/api/system/v1/addons" || true)
    if [[ $(json '[a["id"] for a in d["addons"]]' <<<"$out") == "['hmm']" ]]; then ok "$label: GET /api/system/v1/addons lists the Manager and nothing else"; else bad "$label: add-on list: ${out:0:300}"; fi
    if [[ $(json '(lambda a: [a["name"], a["version"], a["enabled"], a["running"], a["operations"], a.get("config_url"), a.get("update"), a["directory"], a["settings"]["name"]])(d["addons"][0])' <<<"$out") == "['Homematic Manager', '$ver', True, True, [], None, None, True, 'Homematic Manager']" ]]; then
        ok "$label: the add-on is Homematic Manager $ver, enabled and running (s6), no operations, no settings page, no update check"
    else bad "$label: add-on fields: $(json 'd["addons"][0]' <<<"$out" | head -c 500)"; fi
    if [[ $(json 'sorted(d["addons"][0]["images"])' <<<"$out") == "['icon']" && $(json 'd["addons"][0]["images"]["icon"]' <<<"$out") == "/api/system/v1/addons/hmm/images/icon?v=$ver" ]]; then ok "$label: the add-on names its icon image"; else bad "$label: images: $(json 'd["addons"][0].get("images")' <<<"$out")"; fi
    out=$(curl -s -m 10 -b "$jar" -D "$work/ih" -o "$work/icon" -w '%{http_code}' "http://127.0.0.1:$p/api/system/v1/addons/hmm/images/icon?v=$ver" || true)
    if [[ $out == 200 ]] && grep -qi '^content-type: image/png' "$work/ih" && [[ $(head -c 4 "$work/icon" | od -An -tx1 | tr -d ' ') == 89504e47 ]]; then ok "$label: the icon is a PNG"; else bad "$label: icon: $out"; fi
    if in_c "$c" 'cmp -s /opt/hmm/addon/icon.png /data/etc/config/addon-policy/hmm.image-icon' && cmp -s "$work/icon" <(in_c "$c" 'cat /opt/hmm/addon/icon.png'); then ok "$label: the icon is the package's www/icon.png"; else bad "$label: the icon differs from the package's"; fi
    out=$(curl -s -m 10 -b "$jar" "http://127.0.0.1:$p/api/system/v1/nav" || true)
    if [[ $(json '[(e["id"], e["addon"], e["href"], e["target"], e["source"], e["label"]["en"], e.get("session_header"), e.get("legacy_session"), e["order"]) for e in d["entries"]]' <<<"$out") == "[('hmm', 'hmm', '/addons/hmm/', 'iframe', 'addon', 'Homematic Manager', True, None, 500)]" ]]; then
        ok "$label: GET /api/system/v1/nav: the Manager is the one add-on frontend (/addons/hmm/, iframe, session header, no ?sid=)"
    else bad "$label: nav: ${out:0:400}"; fi
    # the write routes and the add-on manager's other reads are refused; the answer is the container's one
    for u in "POST /addons/hmm/uninstall" "POST /addons/hmm/disable" "POST /addons/hmm/enable" "POST /addons/install" "POST /addons/install/local" \
        "POST /addons/updates/check" "GET /addons/hmm/update" "GET /addons/hmm/policy" "PUT /addons/hmm/policy" "POST /addonctl" "POST /addons/hmm/remove-rc-entry" \
        "GET /catalog" "POST /catalog/refresh" "GET /early-start" "PUT /early-start"; do
        if [[ ${u%% *} == GET ]]; then
            code=$(curl -s -m 10 -b "$jar" -o "$work/r" -w '%{http_code}' "http://127.0.0.1:$p/api/system/v1${u#* }" || true)
        else
            code=$(curl -s -m 10 -b "$jar" -X "${u%% *}" -H 'X-Occulite-Request: 1' -H 'Content-Type: application/json' -d '{}' -o "$work/r" -w '%{http_code}' "http://127.0.0.1:$p/api/system/v1${u#* }" || true)
        fi
        if [[ $code == 501 && $(<"$work/r") == *'"not-in-container"'* && $(<"$work/r") == *"not available in a container"* ]]; then :; else bad "$label: ${u} -> $code $(head -c 120 "$work/r")"; fi
    done
    ok "$label: install, update, uninstall, enable, disable, policy, add-on control, catalogue and early start answer 501 not-in-container (checked)"
    out=$(curl -s -m 10 -b "$jar" -o /dev/null -w '%{http_code}' -F 'file=@/etc/hostname' -H 'X-Occulite-Request: 1' "http://127.0.0.1:$p/api/system/v1/addons/install" || true)
    if [[ $out == 501 ]]; then ok "$label: an upload to the add-on install route is refused (501)"; else bad "$label: upload: $out"; fi
    in_c "$c" 'test -x /data/etc/config/rc.d/hmm && test "$(/data/etc/config/rc.d/hmm info | sed -n "s/^Name: //p")" = "Homematic Manager"' && ok "$label: rc.d/hmm is the add-on's entry; its info names it" || bad "$label: rc.d/hmm"
    # the add-on's frontend, as the tab opens it (the href of the nav entry), and the system's session hand-over
    out=$(curl -s -m 10 -D "$work/h" -o "$work/b" -w '%{http_code}' -b "$jar" -c "$jar" "http://127.0.0.1:$p/addons/hmm/" || true)
    if [[ $out == 200 ]] && grep -q '<title>Homematic Manager</title>' "$work/b" && ! grep -qi '^location:' "$work/h"; then ok "$label: the frontend /addons/hmm/ opens with the session, no ?sid= (200, the Manager's page)"; else bad "$label: frontend: $out"; fi
    # the shell: the Addons tab stays, the add-on manager's links are hidden, its pages go back to the start page
    out=$(curl -s -m 10 "http://127.0.0.1:$p/container-mode.css" || true)
    if [[ $out != *".ol-addonsbtn"* && $out == *'a.ol-menuitem-dotted[href="/addons"]'* && $out == *'a.ol-newtab[href^="/addons?addon="]'* ]]; then ok "$label: the shell keeps the Addons tab and hides the add-on manager's links"; else bad "$label: container-mode.css: ${out:0:300}"; fi
    for u in /addons /catalog; do
        out=$(curl -s -m 10 -o /dev/null -w '%{http_code} %{redirect_url}' "http://127.0.0.1:$p$u" || true)
        [[ $out == "302 http://127.0.0.1:$p/" ]] || bad "$label: GET $u: $out"
    done
    # pinning: kept with the account (login on) or answered as 'no account' and kept by the browser (login off)
    code=$(curl -s -m 10 -b "$jar" -X PUT -H 'X-Occulite-Request: 1' -H 'Content-Type: application/json' -d '{"addons":[{"id":"hmm","pinned":true}]}' -o "$work/r" -w '%{http_code}' "http://127.0.0.1:$p/api/auth/v1/me/preferences" || true)
    if [[ $store == account ]]; then
        if [[ $code == 200 && $(curl -s -m 10 -b "$jar" "http://127.0.0.1:$p/api/auth/v1/me/preferences" | json '[(a["id"], a.get("pinned")) for a in d["addons"]]') == "[('hmm', True)]" ]]; then ok "$label: the pin of the Manager's tab is kept with the account"; else bad "$label: pin: $code $(head -c 200 "$work/r")"; fi
    else
        if [[ $code == 409 && $(<"$work/r") == *no-account* ]]; then ok "$label: with the login off the box keeps no pin (409 no-account); the shell keeps it in the browser"; else bad "$label: pin with the login off: $code $(head -c 200 "$work/r")"; fi
    fi
}
run_login() { # uid
    local uid=$1 c vol p jar pw out tok1 tok2
    echo "== $E, uid $uid, Homematic Manager"
    c=occ-hmm-$tag-u$uid; vol=$c-data
    containers+=("$c"); volumes+=("$vol")
    "$E" volume create "$vol" >/dev/null
    "$E" run -d --name "$c" --restart=always --user "$uid:$uid" "${hardening[@]}" -v "$vol:/data" \
        -p 127.0.0.1::8080 "$IMAGE" >/dev/null
    p=$(host_port "$c")
    if wait_for 90 api_up "$p"; then ok "API answers ($p)"; else bad "API did not answer"; logs_of "$c" | tail -10; return; fi
    sleep 3
    out=$(logs_of "$c")
    if [[ $out == *"hmm: waiting for the first administrator"* ]] && ! hmm_up "$c"; then
        ok "before the first administrator the Manager waits (logged) and does not listen"; else bad "Manager before setup"; fi
    jar=$work/jar-$uid; : >"$jar"
    pw=$(head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n')
    out=$(printf '{"username":"admin","password":"%s"}' "$pw" | curl -s -m 10 -c "$jar" -X POST \
        -H 'Content-Type: application/json' -H 'X-Occulite-Request: 1' --data @- "http://127.0.0.1:$p/api/auth/v1/setup" || true)
    if [[ $out == *'"user":"admin"'* ]]; then ok "administrator account created"; else bad "setup failed"; return; fi
    curl -s -m 10 -b "$jar" -X PUT -H 'Content-Type: application/json' -H 'X-Occulite-Request: 1' \
        -d '{"hmip":"none"}' "http://127.0.0.1:$p/api/system/v1/radio/connections" >/dev/null || true
    if wait_for 60 hmm_up "$c"; then ok "the Manager listens on 127.0.0.1:8090 after the setup"; else bad "Manager did not start"; logs_of "$c" | tail -10; return; fi
    # the web port: behind the login, plain HTTP, no redirect
    out=$(curl -s -m 10 -o /dev/null -w '%{http_code}' "http://127.0.0.1:$p/addons/hmm/" || true)
    if [[ $out == 401 || $out == 302 ]]; then ok "GET /addons/hmm/ without a session: $out (the gate)"; else bad "GET /addons/hmm/ without a session: $out"; fi
    out=$(curl -s -m 10 -D "$work/h" -o "$work/b" -w '%{http_code}' -b "$jar" -c "$jar" "http://127.0.0.1:$p/addons/hmm/" || true)
    if [[ $out == 200 ]] && grep -q '<title>Homematic Manager</title>' "$work/b"; then ok "GET /addons/hmm/ with the session: 200, the Manager's page over plain HTTP"; else bad "GET /addons/hmm/: $out"; fi
    if ! grep -qi '^\(location\|strict-transport-security\):' "$work/h"; then ok "no Location and no HSTS header on /addons/hmm/"; else bad "redirect or HSTS: $(grep -i '^\(location\|strict\)' "$work/h")"; fi
    out=$(curl -s -m 10 -o /dev/null -w '%{http_code} %{redirect_url}' -b "$jar" "http://127.0.0.1:$p/addons/hmm" || true)
    if [[ $out == "301 http://127.0.0.1:$p/addons/hmm/" || $out == "302 http://127.0.0.1:$p/addons/hmm/" ]]; then ok "/addons/hmm goes to /addons/hmm/ on the same HTTP port ($out)"; else bad "/addons/hmm: $out"; fi
    # uid, listeners, state on /data
    out=$(in_c "$c" 'for d in /proc/[0-9]*; do tr "\0" " " <$d/cmdline 2>/dev/null | grep -q "^/opt/hmm/bin/node" && grep "^Uid:" $d/status; done' || true)
    if [[ $out == "$(printf 'Uid:\t%s\t%s\t%s\t%s' "$uid" "$uid" "$uid" "$uid")" ]]; then ok "the Manager (node) runs as uid $uid"; else bad "Manager uid: $out"; fi
    # allocators: the Manager has jemalloc mapped and the arena cap in its environment
    out=$(in_c "$c" 'for d in /proc/[0-9]*; do tr "\0" " " <$d/cmdline 2>/dev/null | grep -q "^/opt/hmm/bin/node" && echo "$(grep -c libjemalloc $d/maps) $(tr "\0" "\n" <$d/environ | grep "^MALLOC_ARENA_MAX=")"; done' || true)
    if [[ $out == [1-9]*" MALLOC_ARENA_MAX=2" ]]; then ok "the Manager runs with jemalloc mapped and MALLOC_ARENA_MAX=2"; else bad "Manager allocator: $out"; fi
    if [[ $(logs_of "$c") == *"openccu: memory: MALLOC_ARENA_MAX=2, jemalloc in the Homematic Manager"* ]]; then ok "the start log has the memory line"; else bad "no memory line in the log"; fi
    out=$(in_c "$c" 'awk '"'"'$4=="0A" { print $2 }'"'"' /proc/net/tcp /proc/net/tcp6 | grep -i ":1F9A$"' || true)
    if [[ $out == 0100007F:1F9A ]]; then ok "port 8090 listens on the loopback only"; else bad "port 8090 sockets: $out"; fi
    if in_c "$c" 'test -s /data/hmm/config.json && test "$(stat -c %u /data/hmm)" = "$(id -u)"'; then ok "the profile is /data/hmm/config.json, owned by uid $uid"; else bad "no profile on /data"; fi
    # device pictures: the Manager fetches them from its CCU address, which must be the web port (lighttpd serves /config/img there)
    curl -s -m 20 -b "$jar" -D "$work/ih" -o /dev/null "http://127.0.0.1:$p/addons/hmm/images/HM-RC-8" || true
    if grep -qi '^x-hmm-image-source: ccu' "$work/ih" && ! logs_of "$c" | grep -q 'fetch failed'; then ok "the Manager fetches a device picture from the system (source ccu, no fetch failed in the log)"; else bad "device picture: $(head -1 "$work/ih")"; fi
    # the token: minted at start, from 127.0.0.1, rpc:admin; the file is the uid's alone; never logged
    out=$(in_c "$c" '/usr/bin/occulited token list' || true)
    if grep -qE '^hmm	olt_[0-9a-f]+	meta:read rpc:admin	.*from 127\.0\.0\.1/32' <<<"$out"; then ok "token hmm (meta:read rpc:admin, from 127.0.0.1) exists"; else bad "token list: $out"; fi
    if [[ $(in_c "$c" 'stat -c %a /run/occulite/addon-tokens/hmm.api') == 600 ]]; then ok "the token file is mode 600"; else bad "token file mode"; fi
    tok1=$(in_c "$c" 'cat /run/occulite/addon-tokens/hmm.api')
    if [[ $(logs_of "$c") != *"$tok1"* && $(logs_of "$c") != *"INFO  token "* ]]; then ok "neither the lite-rpc token nor the Manager's socket token is in the log"; else bad "a token is in the log"; fi
    out=$(in_c "$c" 'curl -s -o /dev/null -w "%{http_code}" -H "Authorization: Bearer $(cat /run/occulite/addon-tokens/hmm.api)" http://127.0.0.1:8080/api/rpc/v1/interfaces' || true)
    if [[ $out == 200 ]]; then ok "the token is accepted by lite-rpc (GET /api/rpc/v1/interfaces: 200)"; else bad "lite-rpc with the token: $out"; fi
    if [[ $(logs_of "$c") == *"interfaces are reached through its lite-rpc with the addon's own token"* ]]; then ok "the Manager uses lite-rpc with its token (log)"; else bad "the Manager does not say it uses lite-rpc"; fi
    # the Manager's API over its WebSocket through the web port: interfaces and the device list
    # shellcheck disable=SC2329  # runs through wait_for
    vd_lite() { [[ $(ws "$c" "$(cookies "$jar")" | json '[i["connected"] and i["lite"] for i in d["interfaces.list"] if i["name"] == "VirtualDevices"][0]') == True ]]; }
    if wait_for 90 vd_lite; then ok "interfaces.list over the WebSocket through the web port: VirtualDevices connected through lite-rpc"; else bad "interfaces.list: $(ws "$c" "$(cookies "$jar")" | head -c 300)"; fi
    out=$(ws "$c" "$(cookies "$jar")" | json 'type(d["devices.list"]).__name__')
    if [[ $out == list ]]; then ok "devices.list (VirtualDevices) answers a list ($(ws "$c" "$(cookies "$jar")" | json 'len(d["devices.list"])') devices; no radio module)"; else bad "devices.list: $out"; fi
    out=$(ws "$c" "")
    if [[ $out == *'"error":"http 401"'* || $out == *'"error":"http 302"'* ]]; then ok "the WebSocket without a session is refused by the gate"; else bad "WebSocket without a session: ${out:0:200}"; fi
    # restart: the profile stays, the token is new, the Manager is back
    in_c "$c" 'jq -c ".connection.writePaceMs = 333" /data/hmm/config.json >/data/hmm/x && mv /data/hmm/x /data/hmm/config.json'
    "$E" restart "$c" >/dev/null
    p=$(host_port "$c")
    if wait_for 90 api_up "$p" && wait_for 60 hmm_up "$c"; then ok "API and Manager up again after a restart"; else bad "not up after the restart"; return; fi
    tok2=$(in_c "$c" 'cat /run/occulite/addon-tokens/hmm.api')
    if [[ -n $tok2 && $tok2 != "$tok1" && $(in_c "$c" '/usr/bin/occulited token list' | grep -c '^hmm	') == 1 ]]; then ok "a new token at the restart, the old one is gone"; else bad "token after the restart"; fi
    if [[ $(in_c "$c" 'jq .connection.writePaceMs /data/hmm/config.json') == 333 ]]; then ok "the profile on /data survived the restart"; else bad "profile lost"; fi
    out=$(curl -s -m 10 -o /dev/null -w '%{http_code}' -b "$jar" "http://127.0.0.1:$p/addons/hmm/" || true)
    if [[ $out == 200 ]]; then ok "GET /addons/hmm/ after the restart: 200"; else bad "after the restart: $out"; fi
    check_addon "$c" "$p" "$jar" "uid $uid, login on" account
    "$E" rm -fv "$c" >/dev/null 2>&1
}
run_auth_off() {
    local uid=1000 c vol p jar out
    echo "== $E, uid $uid, Homematic Manager with OPENCCU_AUTH=off"
    c=occ-hmm-$tag-off; vol=$c-data
    containers+=("$c"); volumes+=("$vol")
    "$E" volume create "$vol" >/dev/null
    "$E" run -d --name "$c" --user "$uid:$uid" "${hardening[@]}" -e OPENCCU_AUTH=off -v "$vol:/data" \
        -p 127.0.0.1::8080 "$IMAGE" >/dev/null
    p=$(host_port "$c")
    if wait_for 90 api_up "$p" && wait_for 60 hmm_up "$c"; then ok "login off: the Manager starts without an account"; else bad "login off: Manager did not start"; logs_of "$c" | tail -10; return; fi
    if [[ $(logs_of "$c") == *"hmm: the login is off and no account exists: the Manager uses the local token"* ]]; then ok "login off: the log says the local token is used"; else bad "login off: no log line"; fi
    jar=$work/jar-off; : >"$jar"
    curl -s -m 10 -c "$jar" -o /dev/null "http://127.0.0.1:$p/api/auth/v1/state" || true
    out=$(curl -s -m 10 -D "$work/h" -o "$work/b" -w '%{http_code}' -b "$jar" -c "$jar" "http://127.0.0.1:$p/addons/hmm/" || true)
    if [[ $out == 200 ]] && grep -q '<title>Homematic Manager</title>' "$work/b" && ! grep -qi '^location:' "$work/h"; then ok "login off: GET /addons/hmm/ 200 without a redirect"; else bad "login off: GET /addons/hmm/: $out"; fi
    check_addon "$c" "$p" "$jar" "login off" browser
    curl -s -m 10 -b "$jar" -X PUT -H 'Content-Type: application/json' -H 'X-Occulite-Request: 1' \
        -d '{"hmip":"none"}' "http://127.0.0.1:$p/api/system/v1/radio/connections" >/dev/null || true
    # shellcheck disable=SC2329  # runs through wait_for
    vd_lite() { [[ $(ws "$c" "$(cookies "$jar")" | json '[i["connected"] and i["lite"] for i in d["interfaces.list"] if i["name"] == "VirtualDevices"][0]') == True ]]; }
    if wait_for 90 vd_lite; then ok "login off: VirtualDevices connected through lite-rpc"; else bad "login off: interfaces.list: $(ws "$c" "$(cookies "$jar")" | head -c 300)"; fi
}
# The login is decided by OPENCCU_AUTH at every start: one volume goes off -> unset -> on -> off. Off: the
# Manager's lite-rpc calls (the interface list, listDevices, getLinks and listBidcosInterfaces of
# VirtualDevices, which runs without radio) succeed and a browser-like call (no token, the page's
# origin) passes. Unset and on: the login is on, the first administrator is asked for, the Manager
# waits and then gets a real token. The account and its tokens survive the switches.
# (The radio emulator is not used: HMIPServer does not finish its start against tests/fake-radio.py,
# which does not answer the module's "set radio address", so HmIP-RF stays down.)
CALLS='[["interfaces.list",[]],["devices.list",["VirtualDevices",{"refresh":true}]],["links.list",["VirtualDevices"]],["bidcos.interfaces",["VirtualDevices"]],["rpc.call",["VirtualDevices","listDevices",[]]]]'
run_auth_switch() {
    local uid=1000 vol p jar out pw tok step
    echo "== $E, uid $uid, OPENCCU_AUTH decides at every start (off, unset, on, off)"
    c=occ-hmm-$tag-sw; vol=$c-data
    containers+=("$c"); volumes+=("$vol")
    "$E" volume create "$vol" >/dev/null
    jar=$work/jar-sw; : >"$jar"
    pw=$(head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n')
    sw_start() { # step name, env args... -> a new container on the same volume, sets p
        step=$1; shift
        "$E" rm -fv "$c" >/dev/null 2>&1 || true
        "$E" run -d --name "$c" --user "$uid:$uid" "${hardening[@]}" "$@" -v "$vol:/data" -p 127.0.0.1::8080 "$IMAGE" >/dev/null
        p=$(host_port "$c")
        wait_for 90 api_up "$p" || { bad "$step: the API did not answer"; logs_of "$c" | tail -10; return 1; }
    }
    # shellcheck disable=SC2329  # runs through wait_for
    sw_ws_ok() { # every call of CALLS answered (the page is fetched first: that sets the gate's cookie), listDevices with a list
        local o
        curl -s -m 10 -o /dev/null -b "$jar" -c "$jar" "http://127.0.0.1:$p/addons/hmm/" || true
        o=$(ws "$c" "$(cookies "$jar")" "$CALLS")
        # listBidcosInterfaces: VirtualDevices (HMServer) cuts the connection, so an error from the interface itself is allowed there
        # (not one about the token, the session or a scope); every other call must give a result
        [[ $(json 'sorted(k for k, v in d.items() if isinstance(v, dict) and "error" in v and not (k == "bidcos.interfaces" and not any(w in str(v) for w in ("may not", "forbidden", "refused", "token", "session", "scope", "login"))))' <<<"$o") == "[]" &&
           $(json 'sorted(d)' <<<"$o") == "['bidcos.interfaces', 'devices.list', 'interfaces.list', 'links.list', 'rpc.call']" &&
           $(json 'type(d["rpc.call"]).__name__' <<<"$o") == list ]]
    }
    sw_file_mode() { in_c "$c" 'jq -r "if (.auth.mode // \"\") == \"\" then \"empty\" else .auth.mode end" /data/etc/occulite/occulited.json 2>/dev/null || echo none'; }
    sw_lite() { # extra curl args... -> the HTTP status of one lite-rpc method call
        curl -s -m 20 -o "$work/lite" -w '%{http_code}' -X POST -H 'Content-Type: application/json' \
            -d '{"jsonrpc":"2.0","id":1,"method":"listDevices","params":[]}' "$@" "http://127.0.0.1:$p/api/rpc/v1/json/VirtualDevices" || true
    }
    # --- a: fresh volume, login off
    sw_start "a (off)" -e OPENCCU_AUTH=off || return
    wait_for 60 hmm_up "$c" && ok "a: login off, fresh volume: the Manager starts without an account" || bad "a: the Manager did not start"
    curl -s -m 10 -X PUT -H 'Content-Type: application/json' -H 'X-Occulite-Request: 1' -d '{"hmip":"none"}' \
        "http://127.0.0.1:$p/api/system/v1/radio/connections" >/dev/null || true
    curl -s -m 10 -c "$jar" -o /dev/null "http://127.0.0.1:$p/api/auth/v1/state" || true
    if wait_for 60 sw_ws_ok; then ok "a: login off: the Manager's lite-rpc calls (interfaces, devices, links, bidcos interfaces, listDevices of VirtualDevices) succeed"
    else bad "a: the Manager's calls: $(ws "$c" "$(cookies "$jar")" "$CALLS" | head -c 600)"; fi
    out=$(curl -s -m 5 "http://127.0.0.1:$p/api/auth/v1/state")
    if [[ $out == *'"role":"admin"'* && $out == *'"setup_required":false'* ]]; then ok "a: the web UI state without credentials is the administrator"; else bad "a: state: ${out:0:200}"; fi
    out=$(sw_lite -H 'X-Occulite-Request: 1' -H 'Sec-Fetch-Site: same-origin')
    if [[ $out == 200 && $(<"$work/lite") != *forbidden* ]]; then ok "a: a browser-like call (no token, the page's origin) may call lite-rpc methods"; else bad "a: browser-like call: $out $(head -c 200 "$work/lite")"; fi
    out=$(sw_lite -H "Authorization: Bearer $(in_c "$c" 'sed -n 1p /usr/local/etc/occulite/local-token')")
    if [[ $out == 200 && $(<"$work/lite") != *forbidden* ]]; then ok "a: a call with the local token passes"; else bad "a: local token call: $out $(head -c 200 "$work/lite")"; fi
    out=$(sw_lite)
    if [[ $out == 403 ]]; then ok "a: a call from nowhere (no token, no origin, no request header) is still refused (cross-site protection)"; else bad "a: call without any marker: $out"; fi
    if [[ $(sw_file_mode) != off ]]; then ok "a: occulited.json does not hold auth.mode off ($(sw_file_mode))"; else bad "a: occulited.json holds auth.mode off"; fi
    # --- b: the same volume, variable unset: login on
    sw_start "b (unset)" || return
    out=$(curl -s -m 5 "http://127.0.0.1:$p/api/auth/v1/state")
    if [[ $out == *'"authenticated":false'* && $out == *'"setup_required":true'* ]]; then ok "b: unset: the login is on and the first administrator is asked for"; else bad "b: state: ${out:0:200}"; fi
    out=$(sw_lite -H 'X-Occulite-Request: 1' -H 'Sec-Fetch-Site: same-origin')
    if [[ $out == 401 ]]; then ok "b: unset: a lite-rpc call without credentials answers 401"; else bad "b: lite-rpc without credentials: $out"; fi
    sleep 3
    if [[ $(logs_of "$c") == *"hmm: waiting for the first administrator"* ]] && ! hmm_up "$c"; then ok "b: the Manager waits for the first administrator"; else bad "b: the Manager does not wait"; fi
    : >"$jar"
    out=$(printf '{"username":"admin","password":"%s"}' "$pw" | curl -s -m 10 -c "$jar" -X POST -H 'Content-Type: application/json' -H 'X-Occulite-Request: 1' --data @- "http://127.0.0.1:$p/api/auth/v1/setup" || true)
    if [[ $out == *'"user":"admin"'* ]]; then ok "b: the administrator is set up"; else bad "b: setup: ${out:0:200}"; return; fi
    if wait_for 60 hmm_up "$c"; then ok "b: the Manager starts after the setup"; else bad "b: the Manager did not start"; fi
    tok=$(in_c "$c" '/usr/bin/occulited token list' || true)
    if grep -qE '^hmm	olt_[0-9a-f]+	meta:read rpc:admin	' <<<"$tok" && [[ $(logs_of "$c") != *"the Manager uses the local token"* ]]; then ok "b: the Manager has the real token (meta:read rpc:admin), not the local one"; else bad "b: token list: $tok"; fi
    if wait_for 60 sw_ws_ok; then ok "b: the Manager's calls succeed with the login on"; else bad "b: the Manager's calls: $(ws "$c" "$(cookies "$jar")" "$CALLS" | head -c 600)"; fi
    in_c "$c" '/usr/bin/occulited token t1 --scope meta:read >/run/t1.tok' >/dev/null 2>&1 || true
    # --- c: the same volume, OPENCCU_AUTH=on
    sw_start "c (on)" -e OPENCCU_AUTH=on || return
    out=$(curl -s -m 5 "http://127.0.0.1:$p/api/auth/v1/state")
    if [[ $out == *'"authenticated":false'* && $out == *'"setup_required":false'* ]]; then ok "c: OPENCCU_AUTH=on: the login is on, the existing account asks for its login"; else bad "c: state: ${out:0:200}"; fi
    : >"$jar"
    out=$(printf '{"username":"admin","password":"%s"}' "$pw" | curl -s -m 10 -c "$jar" -X POST -H 'Content-Type: application/json' -H 'X-Occulite-Request: 1' --data @- "http://127.0.0.1:$p/api/auth/v1/login" || true)
    if [[ $out == *'"user":"admin"'* ]]; then ok "c: the account of the earlier start logs in"; else bad "c: login: ${out:0:200}"; fi
    if wait_for 60 hmm_up "$c" && wait_for 60 sw_ws_ok; then ok "c: the Manager (real token) answers its calls"; else bad "c: the Manager's calls: $(ws "$c" "$(cookies "$jar")" "$CALLS" | head -c 600)"; fi
    if [[ $(sw_file_mode) != off ]]; then ok "c: occulited.json does not hold auth.mode off ($(sw_file_mode))"; else bad "c: occulited.json holds auth.mode off"; fi
    # an auth.mode off left in the file by an earlier version is replaced at the next start with the login on
    in_c "$c" 'jq ".auth.mode = \"off\"" /data/etc/occulite/occulited.json >/data/etc/occulite/x && mv /data/etc/occulite/x /data/etc/occulite/occulited.json'
    sw_start "c2 (on, mode off in the file)" -e OPENCCU_AUTH=on || return
    out=$(curl -s -m 5 "http://127.0.0.1:$p/api/auth/v1/state")
    if [[ $out == *'"authenticated":false'* && $(sw_file_mode) == local && $(logs_of "$c") == *"auth.mode off in the configuration file replaced by local"* ]]; then ok "c: a stored auth.mode off is replaced by local (logged), the login is on"; else bad "c2: state ${out:0:120}, file $(sw_file_mode)"; fi
    # --- d: back to off
    sw_start "d (off)" -e OPENCCU_AUTH=off || return
    out=$(curl -s -m 5 "http://127.0.0.1:$p/api/auth/v1/state")
    if [[ $out == *'"role":"admin"'* && $out == *'"auth_off":true'* ]]; then ok "d: back to off: the UI state without credentials is the administrator"; else bad "d: state: ${out:0:200}"; fi
    wait_for 60 hmm_up "$c" || bad "d: the Manager did not start"
    : >"$jar"; curl -s -m 10 -c "$jar" -o /dev/null "http://127.0.0.1:$p/api/auth/v1/state" || true
    if wait_for 60 hmm_up "$c" && wait_for 90 sw_ws_ok; then ok "d: back to off: the Manager's calls succeed again"; else bad "d: the Manager's calls: $(ws "$c" "$(cookies "$jar")" "$CALLS" | head -c 600)"; fi
    tok=$(in_c "$c" '/usr/bin/occulited token list' || true)
    if grep -qE '^hmm	olt_' <<<"$tok" && grep -q '^t1	' <<<"$tok" && [[ $(logs_of "$c") != *"the Manager uses the local token"* ]]; then ok "d: the account's tokens are kept; with an account the Manager gets a real token even with the login off"; else bad "d: token list: $tok"; fi
    out=$(sw_lite -H 'X-Occulite-Request: 1' -H 'Sec-Fetch-Site: same-origin')
    if [[ $out == 200 && $(<"$work/lite") != *forbidden* ]]; then ok "d: a browser-like call may call lite-rpc methods"; else bad "d: browser-like call: $out $(head -c 200 "$work/lite")"; fi
    "$E" rm -fv "$c" >/dev/null 2>&1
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
    for u in $SMOKE_UIDS; do run_login "$u"; done
    run_auth_off
    run_auth_switch
    cleanup
    containers=(); volumes=()
done
if [[ $ran -eq 0 ]]; then echo "FAIL no container engine available"; exit 1; fi
exit $fail
