#!/usr/bin/env bash
# Smoke test of the radio bridge (rfbridge) against emulators. No radio hardware and no USB device is
# involved: a fake HB-RF-ETH box (tests/fake-radio.py, UDP on 127.0.0.1) stands in for the radio,
# and the eQ-3 tool detect_radio_module from the image is the PTY client. No test container gets
# --device or a bind of /dev, /sys or /dev/bus/usb. Runs for every engine in SMOKE_ENGINES and
# for the uids in SMOKE_UIDS, like tests/smoke.sh.
#   SMOKE_ENGINES="podman docker" IMAGE=localhost/openccu-lite-container:3.0.2-amd64 tests/smoke-radio.sh
# shellcheck disable=SC2016,SC2329  # commands run inside the container; functions run through wait_for
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
IMAGE=${IMAGE:?set IMAGE to the image to test}
# shellcheck source=series.sh
source "$here/series.sh"
SMOKE_ENGINES=${SMOKE_ENGINES:-${ENGINE:-podman docker}}
SMOKE_UIDS=${SMOKE_UIDS:-"1000 4711"}
# SMOKE_CASES: space separated groups to run, "shared" for the shared mode cases only; unset runs everything
cases=" ${SMOKE_CASES:-all} "
fail=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }
tag=$$
containers=()
volumes=()
radio_pids=()
work=$(mktemp -d)
# shellcheck disable=SC2329  # runs through the trap
cleanup() {
    local c v p
    for p in "${radio_pids[@]}"; do kill "$p" 2>/dev/null || true; done
    for c in "${containers[@]}"; do "$E" rm -fv "$c" >/dev/null 2>&1 || true; done
    for v in "${volumes[@]}"; do "$E" volume rm -f "$v" >/dev/null 2>&1 || true; done
    rm -rf "$work"
}
trap cleanup EXIT
E=podman
hardening=(--cap-drop=ALL --security-opt no-new-privileges)
BRIDGE_BIN=${BRIDGE_BIN:-/usr/libexec/openccu-container/rfbridge}
bin=$BRIDGE_BIN
stamp_re='^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9:.]+ +(info|warn|debug|error) '
link=/run/openccu/raw-uart
wait_for() { # seconds, command... -> 0 as soon as the command succeeds
    local n=$1 i; shift
    for ((i = 0; i < n * 5; i++)); do
        if "$@" >/dev/null 2>&1; then return 0; fi
        sleep 0.2
    done
    return 1
}
in_c() { "$E" exec "$c" sh -c "$1"; }
logs_have() { "$E" logs "$c" 2>&1 | grep -- "$1" >/dev/null; }
running() { [[ $("$E" inspect -f '{{.State.Running}}' "$c") == true ]]; }
# --- the fake radio: one directory per instance with rx, log and the command FIFO
radio_start() { # name [port [extra args of fake-radio.py...]] -> sets radio_dir, radio_port, radio_pid
    radio_dir=$work/$1
    mkdir -p "$radio_dir"
    : >"$radio_dir/rx"
    python3 "$here/fake-radio.py" --port "${2:-0}" --rx "$radio_dir/rx" --log "$radio_dir/log" \
        --cmd "$radio_dir/fifo" "${@:3}" >"$radio_dir/out" 2>&1 &
    radio_pid=$!
    radio_pids+=("$radio_pid")
    wait_for 10 grep -q '^PORT=' "$radio_dir/out" || { bad "fake radio $1 did not start"; return 1; }
    radio_port=$(sed -n 's/^PORT=//p' "$radio_dir/out")
}
radio_cmd() { timeout 5 sh -c 'printf "%s\n" "$1" >"$2"' _ "$1" "$radio_dir/fifo"; }
radio_stop() { kill "$radio_pid" 2>/dev/null || true; wait "$radio_pid" 2>/dev/null || true; }
rx_has() { [[ $(stat -c %s "$radio_dir/rx") -ge $1 ]]; }
radio_send_file() { # file: sends it to the host in 512 byte datagrams
    local line
    while read -r line; do radio_cmd "send $line"; sleep 0.05; done < <(od -An -v -tx1 -w512 "$1" | tr -d ' ')
}
# --- containers
bridge_start() { # name uid port [bridge options...] -> sets c; the bridge with the fake box, as the service would run it
    c=occ-rfbridge-$tag-$1
    containers+=("$c")
    "$E" run -d --name "$c" --user "$2:$2" "${hardening[@]}" --network host --entrypoint sh "$IMAGE" \
        -c "mkdir -p /run/openccu && exec $bin -E 127.0.0.1:$3 --raw-uart=$link ${*:4}" >/dev/null
    wait_for 20 logs_have 'handshake OK' || { bad "$1: no handshake with the fake radio"; "$E" logs "$c" 2>&1 | tail -5; return 1; }
    wait_for 5 in_c "test -L $link"
}
no_usb_bus() { # a test container must not see a USB bus
    if in_c 'test -e /dev/bus/usb'; then bad "$c sees /dev/bus/usb"; return 1; fi
}
# Both directions through the PTY: bytes written to the PTY arrive in the radio's rx file, bytes
# sent by the radio arrive on the PTY, identical. The client holds the PTY open (fd 3) like hmipserver.
make_pattern() { # file: all 256 byte values, then 3000 random bytes
    python3 -c 'import os, sys; sys.stdout.buffer.write(bytes(range(256)) + os.urandom(3000))' >"$1"
}
roundtrip() { # label -> compares both directions
    local label=$1 size
    make_pattern "$work/tx.bin"; make_pattern "$work/rxp.bin"
    size=$(stat -c %s "$work/tx.bin")
    "$E" exec -i "$c" sh -c 'cat >/tmp/tx.bin' <"$work/tx.bin"
    in_c "rm -f /tmp/ready /tmp/done /tmp/got.bin"
    : >"$radio_dir/rx"
    "$E" exec -d "$c" sh -c "exec 3<>$link; stty raw -echo <&3; : >/tmp/ready; cat /tmp/tx.bin >&3; head -c $size <&3 >/tmp/got.bin; : >/tmp/done" >/dev/null
    wait_for 10 in_c 'test -e /tmp/ready' || { bad "$label: client could not open the PTY"; return; }
    radio_send_file "$work/rxp.bin"
    wait_for 15 in_c 'test -e /tmp/done' || bad "$label: PTY did not receive all $size bytes"
    wait_for 5 rx_has "$size" || true
    if cmp -s "$work/tx.bin" "$radio_dir/rx"; then ok "$label: $size bytes PTY -> radio identical"; else bad "$label: PTY -> radio differs ($(stat -c %s "$radio_dir/rx") of $size bytes)"; fi
    "$E" exec "$c" cat /tmp/got.bin >"$work/got.bin" 2>/dev/null || true
    if cmp -s "$work/rxp.bin" "$work/got.bin"; then ok "$label: $size bytes radio -> PTY identical"; else bad "$label: radio -> PTY differs ($(stat -c %s "$work/got.bin") of $size bytes)"; fi
}
cpu_ticks() { in_c "awk '{print \$14+\$15}' /proc/1/stat"; }
run_bridge() { # uid
    local uid=$1 a b t0 t1 rc out start0 start1 size
    echo "== $E, uid $uid, bridge to a fake HB-RF-ETH"
    radio_start "u$uid" || return
    bridge_start "u$uid" "$uid" "$radio_port" || return
    no_usb_bus || return
    # A. who runs, with what rights
    out=$(in_c 'grep -h "^Uid:" /proc/[0-9]*/status | sort -u')
    if [[ $out == "$(printf 'Uid:\t%s\t%s\t%s\t%s' "$uid" "$uid" "$uid" "$uid")" ]]; then ok "A: every process has uid $uid"; else bad "A: uids: $out"; fi
    out=$(in_c 'grep -h "^Cap\(Eff\|Prm\)" /proc/[0-9]*/status | sort -u')
    if [[ $out == *CapEff:*0000000000000000 && $(wc -l <<<"$out") -eq 2 ]]; then ok "A: no capabilities"; else bad "A: capabilities: $out"; fi
    out=$(in_c "readlink $link")
    if [[ $out == /dev/pts/* ]]; then ok "A: $link -> $out"; else bad "A: link points to '$out'"; fi
    out=$(in_c "stat -c %u \$(readlink -f $link)")
    if [[ $out == "$uid" ]]; then ok "A: the PTY slave is owned by uid $uid"; else bad "A: PTY owner '$out'"; fi
    # B. bytes both ways, then the eQ-3 client
    roundtrip "B"
    size=$(stat -c %s "$radio_dir/rx")
    out=$(in_c "timeout 5 /usr/bin/detect_radio_module --debug $link 2>&1 || true")
    if [[ $out != *[Ee]rror* && $out != *"annot open"* && $out != *"ailed"* ]]; then ok "B: detect_radio_module opens the PTY without an error"; else bad "B: detect_radio_module: $out"; fi
    if [[ $(tail -c +$((size + 1)) "$radio_dir/rx" | head -c 1 | od -An -tx1 | tr -d ' ') == fd ]]; then ok "B: its first frame (fd ...) reached the radio"; else bad "B: no frame from detect_radio_module at the radio"; fi
    # C. idle CPU while no process has the PTY open
    a=$(cpu_ticks); sleep 3; b=$(cpu_ticks)
    if [[ $((b - a)) -lt 30 ]]; then ok "C: idle CPU $((b - a)) ticks in 3 s (limit 30)"; else bad "C: idle CPU $((b - a)) ticks in 3 s"; fi
    if no_listener; then ok "F: the running bridge holds no listening socket"; else bad "F: the bridge listens"; fi
    # D. the radio disappears and returns; the bridge keeps running
    start0=$(in_c 'awk "{print \$22}" /proc/1/stat')
    radio_cmd quit; radio_stop
    if wait_for 20 logs_have 'reconnect attempt'; then ok "D: the bridge notices that the radio is gone"; else bad "D: no reconnect attempt logged"; fi
    radio_start "u$uid-again" "$radio_port" || return
    if wait_for 30 logs_have 'reconnect OK'; then ok "D: reconnect to the returning radio"; else bad "D: no reconnect OK"; fi
    start1=$(in_c 'awk "{print \$22}" /proc/1/stat')
    if running && [[ -n $start0 && $start0 == "$start1" ]]; then ok "D: same bridge process (start time $start0)"; else bad "D: the bridge was restarted"; fi
    # K. the new box (it rebooted: nothing known about the host) gets the resume id of the old one (7) in the handshake and
    # command 5 after it; it drops UART data until then, so the transfer below proves the order
    if grep -q 'hello e=7$' "$radio_dir/log"; then ok "K: the handshake after the reboot carries the old endpoint id 7"; else bad "K: no 'hello e=7' at the returning box: $(grep hello "$radio_dir/log" | head -3 | tr '\n' ' ')"; fi
    if awk '/hello e=7$/ { h = 1 } h && / cmd=5 / { f = 1 } END { exit !f }' "$radio_dir/log"; then ok "K: command 5 (start tunnel) follows the handshake after the reboot"; else bad "K: no command 5 after the handshake"; fi
    roundtrip "D after reconnect"
    if grep -q ' drop ' "$radio_dir/log"; then bad "K: the box dropped UART data before command 5: $(grep -m1 ' drop ' "$radio_dir/log")"; else ok "K: no UART data before command 5"; fi
    radio_cmd "garbage 200"; sleep 1
    if running; then ok "D: the bridge survives 200 garbage datagrams"; else bad "D: the bridge died on garbage"; fi
    roundtrip "D after garbage"
    # E. stop
    t0=$(date +%s.%N)
    "$E" stop "$c" >/dev/null
    t1=$(date +%s.%N)
    rc=$("$E" inspect -f '{{.State.ExitCode}}' "$c")
    start0=$(awk -v a="$t0" -v b="$t1" 'BEGIN { printf "%.1f", b - a }')
    if awk -v s="$start0" 'BEGIN { exit !(s < 5) }' && [[ $rc == 0 ]]; then ok "E: SIGTERM, stop took ${start0}s, exit code $rc"; else bad "E: stop took ${start0}s, exit code $rc"; fi
    "$E" start "$c" >/dev/null
    if wait_for 20 in_c "test -L $link"; then ok "E: starts again, link is back"; else bad "E: no link after restart"; fi
    "$E" rm -fv "$c" >/dev/null 2>&1
    radio_cmd quit; radio_stop
}
# F. no API: the bridge holds no listening socket (checked on the real bridge) and port 9126 is refused
no_listener() { # container with the bridge as pid 1 on the host network: its socket inodes against the LISTEN table
    in_c 'for l in /proc/1/fd/*; do readlink "$l"; done | sed -n "s/^socket:\[\(.*\)\]/\1/p" >/tmp/inodes
        awk "\$4==\"0A\" {print \$10}" /proc/net/tcp /proc/net/tcp6 2>/dev/null >/tmp/listen
        test -s /tmp/inodes && ! grep -F -x -f /tmp/inodes /tmp/listen'
}
run_nolisten() { # default network, nothing to talk to
    local out ip
    echo "== $E, no listener"
    c=occ-rfbridge-$tag-f; containers+=("$c")
    "$E" run -d --name "$c" --user 1000:1000 "${hardening[@]}" --entrypoint sh "$IMAGE" \
        -c "mkdir -p /run/openccu && exec $bin -E 127.0.0.1:9 --raw-uart=$link" >/dev/null
    sleep 3
    if running; then ok "F: the bridge runs on the bridge network"; else bad "F: container stopped"; return; fi
    out=$(in_c 'cat /proc/net/tcp /proc/net/tcp6 2>/dev/null | awk "\$4==\"0A\""')
    if [[ -z $out ]]; then ok "F: no listening TCP socket in the container"; else bad "F: listening sockets: $out"; fi
    if in_c 'command -v curl' >/dev/null && ! in_c 'curl -s -m 2 -o /dev/null http://127.0.0.1:9126/'; then ok "F: port 9126 refuses connections inside the container"; else bad "F: port 9126 answers or curl is missing"; fi
    ip=$("$E" inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$c")
    if [[ -z $ip ]] || ! curl -s -m 2 "http://$ip:9126/api/health" >/dev/null; then ok "F: no answer from ${ip:-the container} on port 9126"; else bad "F: port 9126 answered"; fi
    if in_c "grep -c 'api/firmware' $bin" >/dev/null 2>&1; then bad "F: the binary contains the firmware API"; else ok "F: the binary has no firmware API"; fi
    "$E" rm -fv "$c" >/dev/null 2>&1
}
run_usb() { # G. the USB transport starts in the hardened container without any device
    echo "== $E, USB transport without hardware"
    c=occ-rfbridge-$tag-g; containers+=("$c")
    "$E" run -d --name "$c" --user 4711:4711 "${hardening[@]}" --entrypoint sh "$IMAGE" \
        -c "mkdir -p /run/openccu && exec $bin -U ffff:0001 --raw-uart=$link" >/dev/null
    if wait_for 15 logs_have 'not found / no permission'; then ok "G: the USB transport starts and looks for ffff:0001 (not found)"; else bad "G: no 'not found' message"; "$E" logs "$c" 2>&1 | tail -5; fi
    sleep 4
    if running && ! in_c 'test -e /dev/bus/usb'; then ok "G: keeps retrying, no /dev/bus/usb in the container"; else bad "G: stopped or sees a USB bus"; fi
    if "$E" logs "$c" 2>&1 | grep -i 'panic\|goroutine' >/dev/null; then bad "G: the bridge panicked"; else ok "G: no panic"; fi
    "$E" rm -fv "$c" >/dev/null 2>&1
}
free_port() { # prints a TCP port nothing listens on
    local p
    for p in $(shuf -i 21000-29000 -n 20); do
        if ! ss -ltn | awk '{print $4}' | grep ":$p\$" >/dev/null; then echo "$p"; return; fi
    done
    return 1
}
run_service() { # H. s6 integration with the full image, uid 1000, host network
    local uid=1000 vol hp rc out pid
    echo "== $E, s6 service"
    for p in 8183 8184 39292; do
        if ss -ltn | awk '{print $4}' | grep ":$p\$" >/dev/null; then bad "H: port $p is in use on this host (needed by the image on the host network)"; return; fi
    done
    radio_start service || return
    hp=$(free_port)
    vol=occ-rfbridge-$tag-h-data; volumes+=("$vol"); "$E" volume create "$vol" >/dev/null
    c=occ-rfbridge-$tag-h; containers+=("$c")
    "$E" run -d --name "$c" --user "$uid:$uid" "${hardening[@]}" --network host -v "$vol:/data" \
        -e "OPENCCU_HTTP_PORT=$hp" -e "OPENCCU_RADIO=eth:127.0.0.1:$radio_port" \
        -e OPENCCU_RADIO_LEDS=off -e OPENCCU_RADIO_STATS_INTERVAL=2 "$IMAGE" >/dev/null
    if wait_for 90 in_c "test -L $link"; then ok "H: OPENCCU_RADIO=eth:...: the link $link exists"; else bad "H: no link"; "$E" logs "$c" 2>&1 | tail -10; fi
    pid=$(in_c "grep -l '^$bin' /proc/[0-9]*/cmdline 2>/dev/null | head -1 | cut -d/ -f3")
    if [[ -n $pid ]]; then ok "H: the rfbridge bridge runs as a service (pid $pid)"; else bad "H: no rfbridge process"; fi
    if [[ -n $pid ]]; then
        out=$(in_c "tr '\\0' ' ' </proc/$pid/cmdline")
        if [[ $out == "$bin -E 127.0.0.1:$radio_port --raw-uart=$link --log-level info --stats-interval 2 --leds off " ]]; then
            ok "H: rfbridge command line is $out"
        else bad "H: command line: $out"; fi
        out=$(nice_of "$pid")
        if [[ $out == 0 ]]; then ok "H: the bridge runs at nice 0"; else bad "H: bridge nice '$out'"; fi
    fi
    # M. OPENCCU_RADIO_LEDS=off reaches the box as command 3 with 00; stats lines (OPENCCU_RADIO_STATS_INTERVAL=2) appear
    if wait_for 20 grep -q 'led=00' "$radio_dir/log"; then ok "M: OPENCCU_RADIO_LEDS=off: the box got command 3 (led=00)"; else bad "M: no command 3 at the box: $(grep -m3 'cmd=[0-9]' "$radio_dir/log" | tr '\n' ' ')"; fi
    if wait_for 20 logs_have 'stats frames_rx='; then ok "J: stats lines every OPENCCU_RADIO_STATS_INTERVAL seconds"; else bad "J: no stats line"; fi
    # O. the service log is in /log/radio-bridge with a time stamp, and rotates there (service name radio-bridge)
    if wait_for 20 in_c 'grep -q "handshake OK" /log/radio-bridge/current'; then ok "O: the bridge log is in /log/radio-bridge/current"; else bad "O: no handshake line in /log/radio-bridge/current"; fi
    out=$(in_c 'sed -n 1p /log/radio-bridge/current' || true)
    if [[ $out =~ $stamp_re ]]; then ok "O: lines carry a UTC time stamp ($out)"; else bad "O: first line '$out'"; fi
    out=$(in_c 'grep -h "^Uid:" /proc/[0-9]*/status | sort -u')
    if [[ $out == "$(printf 'Uid:\t%s\t%s\t%s\t%s' "$uid" "$uid" "$uid" "$uid")" ]]; then ok "H: every process has uid $uid"; else bad "H: uids: $out"; fi
    "$E" rm -fv "$c" >/dev/null 2>&1
    radio_cmd quit; radio_stop
    # none (the default): the service stays down
    c=occ-rfbridge-$tag-hn; containers+=("$c")
    "$E" run -d --name "$c" --user "$uid:$uid" "${hardening[@]}" --network host -v "$vol:/data" \
        -e "OPENCCU_HTTP_PORT=$hp" "$IMAGE" >/dev/null
    if wait_for 90 logs_have 'radio bridge not started'; then ok "H: OPENCCU_RADIO unset: the radio bridge is not started"; else bad "H: no 'not started' message"; fi
    sleep 2
    if in_c "grep -l '^$bin' /proc/[0-9]*/cmdline 2>/dev/null" | grep . >/dev/null; then bad "H: a bridge process exists with OPENCCU_RADIO=none"; else ok "H: no bridge process"; fi
    out=$(in_c 's6-svstat /run/service/radio-bridge' 2>&1 || true)
    if [[ $out == down* ]]; then ok "H: s6-svstat: $out"; else bad "H: s6-svstat: $out"; fi
    # shellcheck disable=SC2329  # runs through wait_for
    vd_up() { in_c 'grep -l "HMServer" /proc/[0-9]*/cmdline 2>/dev/null | grep . >/dev/null'; }
    if wait_for 150 vd_up; then ok "H: OPENCCU_RADIO unset: HMServer.jar (virtual devices) runs"; else bad "H: HMServer.jar did not start"; fi
    if is_series 3.1.x; then # 3.0.x has no radio_backend in its plan
        out=$(in_c 'jq -c "[.radio_backend, .hmip, .hmrf]" /run/occulite/radio/plan.json' || true)
        if [[ $out == '["external",null,null]' ]] && [[ -z $(proc_of /usr/bin/multimacd) && -z $(proc_of /usr/bin/rfd) ]]; then ok "H: none: plan without a module, no multimacd and no rfd"; else bad "H: none: plan $out"; fi
    fi
    "$E" rm -fv "$c" >/dev/null 2>&1
    # an invalid value stops the container with a message
    c=occ-rfbridge-$tag-hb; containers+=("$c")
    rc=0; out=$("$E" run --name "$c" --user "$uid:$uid" "${hardening[@]}" -v "$vol:/data" -e OPENCCU_RADIO=usb:1b1f:c020 "$IMAGE" 2>&1) || rc=$?
    if [[ $rc -eq 1 && $out == *OPENCCU_RADIO* ]]; then ok "H: bad OPENCCU_RADIO: exit $rc and a message naming the variable"; else bad "H: bad OPENCCU_RADIO: rc=$rc"; echo "$out" | tail -5; fi
    "$E" rm -fv "$c" >/dev/null 2>&1
    local bv
    for bv in OPENCCU_RADIO_LEDS=dim OPENCCU_RADIO_STATS_INTERVAL=x OPENCCU_RADIO_RTPRIO=100 OPENCCU_RADIO_NICE=20; do
        c=occ-rfbridge-$tag-hb2; containers+=("$c")
        rc=0; out=$("$E" run --name "$c" --user "$uid:$uid" "${hardening[@]}" -v "$vol:/data" -e "$bv" "$IMAGE" 2>&1) || rc=$?
        if [[ $rc -eq 1 && $out == *"${bv%%=*}"* ]]; then ok "H: bad $bv: exit $rc and a message naming the variable"; else bad "H: bad $bv: rc=$rc"; echo "$out" | tail -3; fi
        "$E" rm -fv "$c" >/dev/null 2>&1
    done
}
# I. the HmIP server on the PTY: a fake radio that also plays an RPI-RF-MOD (fake-radio.py --module)
# answers the module probe, the radio plan takes the PTY link as the module, s6 starts
# HMIPServer.jar on it after the radio bridge, and the radio plan and restart go through s6. The heap follows
# the memory limit (--memory 1g) or OPENCCU_HMIP_HEAP_MB.
java_pid() { # the java process of HMIPServer.jar (not a shell forked before the exec)
    in_c "for p in /proc/[0-9]*; do case \$(readlink \$p/exe) in */java) grep -q de.eq3.ccu.server.ip.HMIPServer \$p/cmdline 2>/dev/null && echo \${p#/proc/} ;; esac; done | tail -1" 2>/dev/null || true
}
# shellcheck disable=SC2329  # runs through wait_for
java_up() { [[ -n $(java_pid) ]]; }
proc_of() { # the pid of the process whose command line starts with the path (the first one)
    in_c "grep -l '^$1' /proc/[0-9]*/cmdline 2>/dev/null | cut -d/ -f3 | sort -n | head -1" 2>/dev/null || true
}
nice_of() { # the nice value of a pid in the container (field 19 of /proc/PID/stat)
    in_c "sed 's/^.*) //' /proc/$1/stat | awk '{print \$17}'" 2>/dev/null || true
}
start_time() { in_c "awk '{print \$22}' /proc/$1/stat"; }
json_running() { python3 -c 'import json, sys; print([x.get("running") for x in json.load(sys.stdin)["services"] if x["id"] == sys.argv[1]][0])' "$1" 2>/dev/null || true; }
run_hmip() {
    local uid=1000 vol hp out jp bp jar pw jp2 t0 fds
    echo "== $E, HmIP server on the PTY"
    for p in 8183 8184 39292 2001 2010 9292 32010; do
        if ss -ltn | awk '{print $4}' | grep ":$p\$" >/dev/null; then bad "I: port $p is in use on this host (needed by the image on the host network)"; return; fi
    done
    radio_start hmip 0 --module || return
    hp=$(free_port)
    vol=occ-rfbridge-$tag-i-data; volumes+=("$vol"); "$E" volume create "$vol" >/dev/null
    c=occ-rfbridge-$tag-i; containers+=("$c")
    "$E" run -d --name "$c" --user "$uid:$uid" "${hardening[@]}" --network host --memory 1g -v "$vol:/data" \
        -e "OPENCCU_HTTP_PORT=$hp" -e "OPENCCU_RADIO=eth:127.0.0.1:$radio_port" "$IMAGE" >/dev/null
    if wait_for 150 java_up; then ok "I: s6 started HMIPServer.jar with the fake module behind the PTY"; else bad "I: HMIPServer.jar did not start"; "$E" logs "$c" 2>&1 | tail -10; return; fi
    # HMIPServer talks to the module through the PTY: it logs the adapter state the fake module answered
    if wait_for 60 logs_have 'TRX adapter state'; then ok "I: HMIPServer.jar reads the module through the PTY ($("$E" logs "$c" 2>&1 | grep -o 'TRX adapter state.*' | head -1))"; else bad "I: no TRX adapter state from HMIPServer"; fi
    jp=$(java_pid)
    out=$("$E" logs "$c" 2>&1 || true)
    if [[ $out != *UnsatisfiedLinkError* ]]; then ok "I: the serial driver's native library loads (java.io.tmpdir on /run, /tmp may be noexec)"; else bad "I: $(grep -m1 -o 'UnsatisfiedLinkError.*' <<<"$out")"; fi
    out=$(in_c "readlink -f $link")
    fds=$(in_c "for f in /proc/$jp/fd/*; do readlink \$f; done" || true)
    if grep -qx "$out" <<<"$fds"; then ok "I: HMIPServer.jar holds the PTY open ($link -> $out)"; else bad "I: java does not hold $out"; fi
    # the probe (detect_radio_module) ends with the BidCos address request (dst=03 cmd=08); a frame
    # after its last one comes from HMIPServer.jar
    # shellcheck disable=SC2329  # runs through wait_for
    java_frame() { awk '/ frame dst=03 cnt=.. cmd=08/ { n = NR } / frame / && n && NR > n { sub(/^[^ ]+ frame /, ""); print; exit }' "$radio_dir/log"; }
    # shellcheck disable=SC2329  # runs through wait_for
    has_java_frame() { [[ -n $(java_frame) ]]; }
    if wait_for 30 has_java_frame; then ok "I: the fake radio received HMIPServer's first frame ($(java_frame))"; else bad "I: no frame from HMIPServer at the radio"; fi
    bp=$(in_c "grep -l '^$bin' /proc/[0-9]*/cmdline 2>/dev/null | head -1 | cut -d/ -f3")
    if [[ -n $bp && $(start_time "$bp") -le $(start_time "$jp") ]]; then ok "I: the radio bridge started before hmipserver"; else bad "I: start order bridge $bp, java $jp"; fi
    # nice values: java 3, occulited 5, lighttpd 5, the bridge 0 (the sleep loops of the run scripts are not counted)
    for out in "java $jp 3" "occulited $(proc_of /usr/bin/occulited) 5" "lighttpd $(proc_of /usr/sbin/lighttpd) 5" "bridge $bp 0"; do
        # shellcheck disable=SC2086
        set -- $out
        if [[ -n ${2:-} && $(nice_of "$2") == "$3" ]]; then ok "I: $1 (pid $2) runs at nice $3"; else bad "I: $1 nice '$(nice_of "${2:-0}")' (want $3), pid '${2:-}'"; fi
    done
    out=$(proc_of /opt/hmm/bin/node)
    if [[ -z $out ]]; then echo "     the Manager (node) is not running in this container, its nice 10 is not checked"; elif [[ $(nice_of "$out") == 10 ]]; then ok "I: the Manager (pid $out) runs at nice 10"; else bad "I: Manager nice '$(nice_of "$out")'"; fi
    out=$(in_c "tr '\\0' ' ' </proc/$jp/cmdline")
    if [[ $out == *" -Xmx614m "* && $out == *"-Dgnu.io.rxtx.SerialPorts=$link"* ]]; then ok "I: --memory 1g: -Xmx614m (60 %), rxtx port option set"; else bad "I: java options: $(grep -o -- '-Xmx[0-9]*m' <<<"$out")"; fi
    out=$("$E" logs "$c" 2>&1 | grep -c 'FileNotFoundException: /boot/VERSION' || true)
    echo "     /boot/VERSION trace lines from HMServer: $out"
    # the radio plan through the API, and a restart through s6
    jar=$work/jar-i; pw=$(head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n')
    printf '{"username":"admin","password":"%s"}' "$pw" | curl -s -m 10 -c "$jar" -X POST -H 'Content-Type: application/json' \
        -H 'X-Occulite-Request: 1' --data @- "http://127.0.0.1:$hp/api/auth/v1/setup" >/dev/null || true
    out=$(curl -s -m 10 -b "$jar" "http://127.0.0.1:$hp/api/system/v1/radio" || true)
    if [[ $out == *"$link"* ]]; then ok "I: GET radio names the PTY link as the HmIP module"; else bad "I: GET radio: ${out:0:300}"; fi
    if [[ $out == *RPI-RF-MOD* ]]; then ok "I: GET radio shows the module the probe read (RPI-RF-MOD)"; else bad "I: GET radio has no module identity: ${out:0:300}"; fi
    if is_series 3.1.x; then
        out=$(in_c 'jq -c "[.radio_backend, .hmipserver_advanced]" /run/occulite/radio/plan.json' || true)
        if [[ $out == '["external",true]' ]]; then ok "I: plan.json: radio_backend external, hmipserver_advanced true"; else bad "I: plan.json fields: $out"; fi
    fi
    if in_c 'test ! -e /run/openccu/mmd_hmip' && [[ -z $(proc_of /usr/bin/multimacd) && -z $(proc_of /usr/bin/rfd) ]]; then ok "I: no multimacd, no rfd, no mmd_hmip in HmIP-only mode"; else bad "I: multimacd or rfd or mmd_hmip in HmIP-only mode"; fi
    out=$(curl -s -m 10 -b "$jar" "http://127.0.0.1:$hp/api/system/v1/services" || true)
    if [[ $(json_running hmipserver <<<"$out") == True ]]; then ok "I: GET services: hmipserver is an s6 service and running"; else bad "I: services: ${out:0:300}"; fi
    t0=$(start_time "$jp")
    out=$(curl -s -m 60 -b "$jar" -X POST -H 'X-Occulite-Request: 1' "http://127.0.0.1:$hp/api/system/v1/radio/restart" || true)
    # shellcheck disable=SC2329  # runs through wait_for
    restarted() { jp2=$(java_pid); [[ -n $jp2 && $jp2 != "$jp" ]]; }
    if wait_for 150 restarted; then ok "I: POST radio/restart restarted hmipserver through s6 (pid $jp -> $jp2)"; else bad "I: radio/restart: ${out:0:200}"; fi
    "$E" rm -fv "$c" >/dev/null 2>&1
    # OPENCCU_HMIP_HEAP_MB wins over the limit
    c=occ-rfbridge-$tag-i2; containers+=("$c")
    "$E" run -d --name "$c" --user "$uid:$uid" "${hardening[@]}" --network host --memory 1g -v "$vol:/data" \
        -e "OPENCCU_HTTP_PORT=$hp" -e "OPENCCU_RADIO=eth:127.0.0.1:$radio_port" -e OPENCCU_HMIP_HEAP_MB=512 "$IMAGE" >/dev/null
    if wait_for 150 java_up; then
        out=$(in_c "tr '\\0' ' ' </proc/$(java_pid)/cmdline")
        if [[ $out == *" -Xmx512m "* ]]; then ok "I: OPENCCU_HMIP_HEAP_MB=512: -Xmx512m"; else bad "I: heap: $(grep -o -- '-Xmx[0-9]*m' <<<"$out")"; fi
        out=$(in_c "echo \$(grep -c libjemalloc /proc/$(java_pid)/maps) \$(tr '\\0' '\\n' </proc/$(java_pid)/environ | grep '^MALLOC_ARENA_MAX=')")
        if [[ $out == "0 MALLOC_ARENA_MAX=2" ]]; then ok "I: HMIPServer has MALLOC_ARENA_MAX=2 and no jemalloc"; else bad "I: HMIPServer allocator: $out"; fi
    else bad "I: HMIPServer.jar did not start with OPENCCU_HMIP_HEAP_MB=512"; fi
    "$E" rm -fv "$c" >/dev/null 2>&1
    radio_cmd quit; radio_stop
}
# J. SIGUSR1 and SIGUSR2 change the level of the running rfbridge without a restart; stats lines appear
run_signals() { # uid
    local uid=$1 start0 start1
    echo "== $E, uid $uid, log level by signal"
    radio_start "j$uid" || return
    bridge_start "j$uid" "$uid" "$radio_port" --stats-interval 1 --log-level info || return
    if wait_for 10 logs_have 'stats frames_rx='; then ok "J: stats lines with --stats-interval 1"; else bad "J: no stats line"; fi
    start0=$(in_c 'awk "{print \$22}" /proc/1/stat')
    in_c 'kill -USR1 1'
    if wait_for 10 logs_have 'log level now debug'; then ok "J: SIGUSR1: level info -> debug"; else bad "J: no 'log level now debug'"; fi
    in_c 'kill -USR2 1; sleep 0.5; kill -USR2 1'
    if wait_for 10 logs_have 'log level now warn'; then ok "J: SIGUSR2 twice (half a second apart): level warn"; else bad "J: no 'log level now warn'"; fi
    sleep 3
    if [[ $("$E" logs --since 2s "$c" 2>&1 | grep -c 'stats frames_rx=') -eq 0 ]]; then ok "J: at warn the info stats lines stop"; else bad "J: stats lines still printed at warn"; fi
    start1=$(in_c 'awk "{print \$22}" /proc/1/stat')
    if running && [[ $start0 == "$start1" ]]; then ok "J: same process after the level changes"; else bad "J: the bridge restarted"; fi
    "$E" rm -fv "$c" >/dev/null 2>&1
    radio_cmd quit; radio_stop
}
# L. priority: no ulimits -> one clean line, nice 0; with --ulimit rtprio only when the host user's hard limit allows it
run_priority() {
    local out hard
    echo "== $E, priority"
    radio_start prio || return
    bridge_start prio 1000 "$radio_port" || return
    out=$("$E" logs "$c" 2>&1 | grep -m1 'priority:' || true)
    if [[ $out == *"not granted"* && $out == *"nice 0"* ]]; then ok "L: no ulimits: '$out'"
    elif [[ $out == *"priority: "* ]]; then ok "L: the host granted a priority: '$out'"
    else bad "L: no priority line"; fi
    if [[ $(nice_of 1) == 0 ]] || [[ $out != *"not granted"* ]]; then ok "L: the bridge started either way (nice $(nice_of 1))"; else bad "L: nice $(nice_of 1)"; fi
    "$E" rm -fv "$c" >/dev/null 2>&1
    hard=$(ulimit -Hr)
    if [[ $hard == unlimited || $hard -ge 10 ]]; then
        c=occ-rfbridge-$tag-prio2; containers+=("$c")
        "$E" run -d --name "$c" --user 1000:1000 "${hardening[@]}" --network host --ulimit rtprio=10:10 --entrypoint sh "$IMAGE" \
            -c "mkdir -p /run/openccu && exec $bin -E 127.0.0.1:$radio_port --raw-uart=$link" >/dev/null
        if wait_for 20 logs_have 'priority: SCHED_FIFO 10'; then ok "L: --ulimit rtprio=10:10: SCHED_FIFO 10 granted"; else bad "L: not granted: $("$E" logs "$c" 2>&1 | grep -m1 'priority:')"; fi
        "$E" rm -fv "$c" >/dev/null 2>&1
    else
        echo "     skip: the host user's hard RLIMIT_RTPRIO is $hard (needs 10 or more), the granted case is not run"
    fi
    radio_cmd quit; radio_stop
}
# N. rfmeasure against the fake box with the module emulator: 50 requests, percentiles
run_measure() { # uid
    local uid=$1 out
    echo "== $E, uid $uid, rfmeasure"
    radio_start "n$uid" 0 --module || return
    bridge_start "n$uid" "$uid" "$radio_port" || return
    out=$(in_c "/usr/libexec/openccu-container/rfmeasure --count 50 --interval 1ms $link" 2>&1 || true)
    printf '     %s\n' "${out//$'\n'/$'\n'     }"
    if [[ $out == *"requests=50 answered=50 "* && $out == *p50=* && $out == *p99=* ]]; then ok "N: rfmeasure: 50 of 50 answered, percentiles printed"; else bad "N: rfmeasure: $out"; fi
    "$E" rm -fv "$c" >/dev/null 2>&1
    radio_cmd quit; radio_stop
}
# R. restarts of the same container on the writable layer: /run and /var keep the state of the previous run, the entrypoint clears it.
# One full container (HMIPServer, bridge, fake module) is restarted by the engine's restart policy after a backup restore and by
# "podman restart"; each time the bridge, the PTY link, HMIPServer and the radio plan must be back and working.
run_restart() {
    local uid=1000 vol hp out jar pw jp bp f r0 n0 n1
    echo "== $E, restarts of the same container with the radio bridge"
    for p in 8183 8184 39292 2001 2010 9292 32010; do
        if ss -ltn | awk '{print $4}' | grep ":$p\$" >/dev/null; then bad "R: port $p is in use on this host (needed by the image on the host network)"; return; fi
    done
    radio_start restart 0 --module || return
    hp=$(free_port)
    vol=occ-rfbridge-$tag-r-data; volumes+=("$vol"); "$E" volume create "$vol" >/dev/null
    c=occ-rfbridge-$tag-r; containers+=("$c")
    "$E" run -d --name "$c" --restart=always --user "$uid:$uid" "${hardening[@]}" --network host --memory 1g -v "$vol:/data" \
        -e "OPENCCU_HTTP_PORT=$hp" -e "OPENCCU_RADIO=eth:127.0.0.1:$radio_port" "$IMAGE" >/dev/null
    if wait_for 150 java_up; then ok "R: first start: HMIPServer.jar runs with the fake module"; else bad "R: no first start"; "$E" logs "$c" 2>&1 | tail -10; return; fi
    jar=$work/jar-r; pw=$(head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n')
    printf '{"username":"admin","password":"%s"}' "$pw" | curl -s -m 10 -c "$jar" -X POST -H 'Content-Type: application/json' \
        -H 'X-Occulite-Request: 1' --data @- "http://127.0.0.1:$hp/api/auth/v1/setup" >/dev/null || true
    # restart_ok LABEL: bridge, link, HMIPServer (a new process that holds the PTY), the services list and the radio plan
    restart_ok() {
        local label=$1 jp2 bp2 o fds
        wait_for 150 java_up || { bad "R: $label: HMIPServer.jar did not come back"; "$E" logs "$c" 2>&1 | tail -10; return 1; }
        jp2=$(java_pid)
        if [[ -n $jp2 && $jp2 != "$jp" ]]; then ok "R: $label: HMIPServer.jar is a new process (pid $jp -> $jp2)"; else bad "R: $label: pid $jp2"; fi
        in_c 'test ! -e /run/stale-marker && test ! -e /var/stale-marker && test ! -e /tmp/stale-marker' && ok "R: $label: stale state of the previous run is gone" || bad "R: $label: stale state survived"
        o=$(in_c "readlink $link")
        if [[ $o == /dev/pts/* ]]; then ok "R: $label: $link -> $o"; else bad "R: $label: link points to '$o'"; fi
        # shellcheck disable=SC2329  # runs through wait_for
        new_trx() { n1=$("$E" logs "$c" 2>&1 | grep -c 'TRX adapter state' || true); [[ $n1 -gt $n0 ]]; }
        if wait_for 60 new_trx; then ok "R: $label: HMIPServer.jar read the module through the PTY again"; else bad "R: $label: no new TRX adapter state"; fi
        n0=$n1
        # the JVM opens the PTY a little after the TRX line, and HMIPServer may be restarted once more by s6 right after a restore:
        # look at the current java process and the current link target until both agree (or 30 s pass)
        # shellcheck disable=SC2329  # runs through wait_for
        holds_pty() { local p l f; p=$(java_pid); l=$(in_c "readlink $link"); [[ -n $p && $l == /dev/pts/* ]] || return 1
            f=$(in_c "for f in /proc/$p/fd/*; do readlink \$f; done"); grep -qx "$l" <<<"$f"; }
        if wait_for 30 holds_pty; then ok "R: $label: HMIPServer.jar holds the PTY open"; else
            bad "R: $label: java does not hold $o (pid $(java_pid), link $(in_c "readlink $link"), fds: $(in_c "for f in /proc/$(java_pid)/fd/*; do readlink \$f; done" | tr '\n' ' '))"; fi
        bp2=$(proc_of "$bin")
        if [[ -n $bp2 ]]; then ok "R: $label: the radio bridge runs (pid $bp2)"; else bad "R: $label: no radio bridge"; fi
        o=$(curl -s -m 10 -c "$jar" -X POST -H 'Content-Type: application/json' -H 'X-Occulite-Request: 1' \
            -d "{\"username\":\"admin\",\"password\":\"$pw\"}" "http://127.0.0.1:$hp/api/auth/v1/login" || true)
        [[ $o == *'"user":"admin"'* ]] || bad "R: $label: login failed"
        o=$(curl -s -m 10 -b "$jar" "http://127.0.0.1:$hp/api/system/v1/services" || true)
        if [[ $(json_running hmipserver <<<"$o") == True && $(json_running radio-bridge <<<"$o") == True && $(json_running lighttpd <<<"$o") == True && $(json_running occulited <<<"$o") == True ]]; then
            ok "R: $label: services list: occulited, lighttpd, radio-bridge and hmipserver run"; else bad "R: $label: services: ${o:0:300}"; fi
        jp=$jp2
    }
    jp=$(java_pid)
    n0=$("$E" logs "$c" 2>&1 | grep -c 'TRX adapter state' || true)
    # 1. restart after a backup restore (the engine's restart policy). The device import of a CCU backup (tests/smoke-container.sh) asks
    # the interfaces first and is refused while they do not answer, so this container restores an openccu-lite backup of its own.
    rapi() { curl -s -m 60 -b "$jar" -X "$1" -H 'X-Occulite-Request: 1' "${@:3}" "http://127.0.0.1:$hp/api$2" || true; }
    f=$(rapi POST /system/v1/backup/prepare | python3 -c 'import json, sys; print(json.load(sys.stdin)["id"])' 2>/dev/null || true)
    for _ in $(seq 1 60); do
        out=$(rapi GET "/system/v1/backup/prepare/$f"); [[ $out == *'"state":"ready"'* || $out == *'"state":"failed"'* ]] && break; sleep 1
    done
    [[ $out == *'"state":"ready"'* ]] || { bad "R: backup prepare: ${out:0:200}"; return; }
    curl -s -m 60 -o "$work/restart.sbk" -b "$jar" -H 'X-Occulite-Request: 1' "http://127.0.0.1:$hp/api/system/v1/backup?prepared=$f" || true
    out=$(rapi POST /system/v1/restore/check -F "file=@$work/restart.sbk")
    f=$(python3 -c 'import json, sys; print(json.load(sys.stdin)["file"])' <<<"$out" 2>/dev/null || true)
    r0=$("$E" inspect -f '{{.RestartCount}}' "$c")
    in_c 'touch /run/stale-marker /var/stale-marker /tmp/stale-marker'
    out=$(rapi POST /system/v1/restore/apply -H 'Content-Type: application/json' -d "{\"file\":\"$f\",\"confirm\":true}")
    if [[ -n $f && $out == *'"rebooting":true'* ]]; then ok "R: restore/apply accepted, the container restarts"; else bad "R: restore/apply: ${out:0:300}"; return; fi
    # shellcheck disable=SC2329  # runs through wait_for
    engine_restarted() { [[ $("$E" inspect -f '{{.RestartCount}}' "$c") -gt $r0 ]]; }
    if wait_for 120 engine_restarted; then ok "R: the engine restarted the same container after the restore"; else bad "R: no restart after the restore ($("$E" inspect -f "{{.State.Status}} {{.RestartCount}}" "$c"))"; "$E" logs "$c" 2>&1 | tail -15; return; fi
    restart_ok "after the restore"
    # 2. podman restart
    in_c 'touch /run/stale-marker /var/stale-marker /tmp/stale-marker'
    "$E" restart "$c" >/dev/null
    restart_ok "after podman restart"
    "$E" rm -fv "$c" >/dev/null 2>&1
    radio_cmd quit; radio_stop
}
# S. the shared mode (OPENCCU_RADIO_MODE=shared): BidCos-RF and HmIP on one module through multimacd. S-a needs no real-time rights.
# S-b to S-d need --ulimit rtprio=10:10: rootless Podman on a host whose hard RLIMIT_RTPRIO is 0 cannot grant it, so they are
# skipped there with a note; run them rootful: sudo env IMAGE=... SMOKE_ENGINES=podman SMOKE_CASES=shared tests/smoke-radio.sh
run_shared() {
    local uid=1000 vol hp out rc jar pw jp bp mp rp t ch o a b ids0 ids1 prios
    echo "== $E, shared mode"
    # S-a. the start check refuses what cannot work (no radio needed, the container stops in prepare)
    refused() { # label, words the message must contain, docker run options...
        local label=$1 words=$2; shift 2
        c=occ-rfbridge-$tag-sa; containers+=("$c")
        rc=0
        out=$(timeout 120 "$E" run --name "$c" --user "$uid:$uid" "${hardening[@]}" "$@" "$IMAGE" 2>&1) || rc=$?
        if [[ $rc -eq 1 ]] && grep -q -- "$words" <<<"$out"; then ok "S-a: $label: exit 1, message names '$words'"; else bad "S-a: $label: exit $rc: ${out:0:300}"; fi
        "$E" rm -fv "$c" >/dev/null 2>&1
    }
    refused "no real-time priority" 'OPENCCU_RADIO_MODE.*rtprio\|rtprio.*OPENCCU_RADIO_MODE' --ulimit rtprio=0:0 -e OPENCCU_RADIO_MODE=shared -e OPENCCU_RADIO=eth:127.0.0.1:1
    refused "OPENCCU_RADIO=none" 'OPENCCU_RADIO' -e OPENCCU_RADIO_MODE=shared -e OPENCCU_RADIO=none
    refused "OPENCCU_RADIO_MODE=x" 'OPENCCU_RADIO_MODE' -e OPENCCU_RADIO_MODE=x -e OPENCCU_RADIO=eth:127.0.0.1:1
    # S-e. HmIP-only mode does not start the two services (the existing cases cover the rest of the mode)
    radio_start shared-hmip 0 --module || return
    c=occ-rfbridge-$tag-se; containers+=("$c")
    "$E" run -d --name "$c" --user "$uid:$uid" "${hardening[@]}" --network host --memory 1g \
        -e "OPENCCU_HTTP_PORT=$(free_port)" -e "OPENCCU_RADIO=eth:127.0.0.1:$radio_port" "$IMAGE" >/dev/null
    if wait_for 150 java_up; then
        out=$(in_c 'for s in multimacd rfd multimacd-log rfd-log; do s6-svstat /run/service/$s; done' 2>&1 || true)
        if [[ $(grep -c '^down' <<<"$out") -eq 4 ]]; then ok "S-e: HmIP-only: multimacd and rfd and their loggers are down"; else bad "S-e: svstat: $out"; fi
        if in_c 'test ! -e /log/multimacd && test ! -e /log/rfd'; then ok "S-e: HmIP-only: no /log/multimacd and /log/rfd"; else bad "S-e: /log: $(in_c 'ls /log' | tr '\n' ' ')"; fi
        if [[ -z $(proc_of /usr/bin/multimacd) && -z $(proc_of /usr/bin/rfd) ]]; then ok "S-e: HmIP-only: no multimacd and no rfd process"; else bad "S-e: multimacd or rfd runs"; fi
    else bad "S-e: HMIPServer.jar did not start"; "$E" logs "$c" 2>&1 | tail -10; fi
    "$E" rm -fv "$c" >/dev/null 2>&1
    radio_cmd quit; radio_stop
    # the rest needs the real-time limit
    out=$("$E" run --rm --user "$uid:$uid" --ulimit rtprio=10:10 --entrypoint sh "$IMAGE" -c 'ulimit -r' 2>&1 | tail -1 || true)
    if [[ $out != 10 ]]; then
        echo "     skip S-b to S-d: this engine cannot grant --ulimit rtprio=10:10 (got '$out'); run them rootful: sudo env IMAGE=... SMOKE_ENGINES=podman SMOKE_CASES=shared tests/smoke-radio.sh"
        return
    fi
    for p in 8183 8184 39292 2001 2010 9292 32001 32010; do
        if ss -ltn | awk '{print $4}' | grep ":$p\$" >/dev/null; then bad "S-b: port $p is in use on this host (needed by the image on the host network)"; return; fi
    done
    radio_start shared 0 --dual || return
    hp=$(free_port)
    vol=occ-rfbridge-$tag-s-data; volumes+=("$vol"); "$E" volume create "$vol" >/dev/null
    c=occ-rfbridge-$tag-s; containers+=("$c")
    # the bridge logs at trace level for S-c
    "$E" run -d --name "$c" --user "$uid:$uid" "${hardening[@]}" --network host --memory 1g --ulimit rtprio=10:10 -v "$vol:/data" \
        -e "OPENCCU_HTTP_PORT=$hp" -e "OPENCCU_RADIO=eth:127.0.0.1:$radio_port" \
        -e OPENCCU_RADIO_MODE=shared -e OPENCCU_LOG_LEVEL_BRIDGE=trace "$IMAGE" >/dev/null
    # shellcheck disable=SC2329  # runs through wait_for
    rfd_connected() { in_c "curl -s -m 5 -d '<?xml version=\"1.0\"?><methodCall><methodName>listBidcosInterfaces</methodName></methodCall>' http://127.0.0.1:32001/" | tr -d '\n ' | grep -q 'CONNECTED</name><value><boolean>1<'; }
    if wait_for 150 java_up; then ok "S-b: s6 started HMIPServer.jar behind multimacd"; else bad "S-b: HMIPServer.jar did not start"; "$E" logs "$c" 2>&1 | tail -20; return; fi
    jp=$(java_pid); bp=$(proc_of "$bin"); mp=$(proc_of /usr/bin/multimacd); rp=$(proc_of /usr/bin/rfd)
    out=$(in_c "tr '\\0' ' ' </proc/$bp/cmdline")
    if [[ $out == *" --loop-socket=/run/openccu/mmd.sock --loop-links=/run/openccu "* ]]; then ok "S-b: the bridge runs with the loop options"; else bad "S-b: bridge command line: $out"; fi
    for t in mmd_bidcos mmd_hmip; do
        out=$(in_c "readlink /run/openccu/$t")
        if [[ $out == /dev/pts/* ]]; then ok "S-b: /run/openccu/$t -> $out"; else bad "S-b: /run/openccu/$t points to '$out'"; fi
    done
    if [[ -n $mp && -n $rp ]]; then ok "S-b: multimacd (pid $mp) and rfd (pid $rp) run"; else bad "S-b: multimacd '$mp' rfd '$rp'"; fi
    if wait_for 90 rfd_connected; then ok "S-b: listBidcosInterfaces on 127.0.0.1:32001 says CONNECTED 1"; else bad "S-b: no CONNECTED 1: $(in_c "curl -s -m 5 -d '<?xml version=\"1.0\"?><methodCall><methodName>listBidcosInterfaces</methodName></methodCall>' http://127.0.0.1:32001/" 2>&1 | head -c 400)"; fi
    out=$(in_c 'grep -h "^Uid:" /proc/[0-9]*/status | sort -u')
    if [[ $out == "$(printf 'Uid:\t%s\t%s\t%s\t%s' "$uid" "$uid" "$uid" "$uid")" ]]; then ok "S-b: every process has uid $uid"; else bad "S-b: uids: $out"; fi
    out=$(in_c 'grep -h "^Cap\(Eff\|Prm\)" /proc/[0-9]*/status | sort -u')
    if [[ $out == *CapEff:*0000000000000000 && $(wc -l <<<"$out") -eq 2 ]]; then ok "S-b: no capabilities"; else bad "S-b: capabilities: $out"; fi
    for out in "bridge $bp 0" "multimacd $mp 1" "rfd $rp 2" "java $jp 3"; do
        # shellcheck disable=SC2086
        set -- $out
        if [[ -n ${2:-} && $(nice_of "$2") == "$3" ]]; then ok "S-b: $1 (pid $2) runs at nice $3"; else bad "S-b: $1 nice '$(nice_of "${2:-0}")' (want $3)"; fi
    done
    # fields 40 (rt_priority) and 41 (policy) of /proc/PID/task/*/stat; the part up to ") " is cut off, so they are fields 38 and 39
    prios=$(in_c "for f in /proc/$mp/task/*/stat; do sed 's/^.*) //' \$f | awk '\$39 == 2 {print \$38}'; done | sort -n | uniq | tr '\\n' ' '" || true)
    if [[ $prios == "1 5 7 8 10 " ]]; then ok "S-b: the multimacd threads run SCHED_RR at 10, 8, 7, 5 and 1"; else bad "S-b: SCHED_RR priorities of multimacd: '$prios'"; fi
    out=$(in_c "readlink -f /run/openccu/mmd_hmip")
    # shellcheck disable=SC2329  # runs through wait_for
    java_fds() { in_c "for f in /proc/$jp/fd/*; do readlink \$f; done"; }
    # shellcheck disable=SC2329  # runs through wait_for
    java_has_hmip() { grep -qx "$out" <<<"$(java_fds)"; }
    if wait_for 60 java_has_hmip && ! grep -qx "$(in_c "readlink -f $link")" <<<"$(java_fds)"; then ok "S-b: HMIPServer.jar holds mmd_hmip ($out), not raw-uart"; else bad "S-b: java descriptors: $(java_fds | grep '^/dev/pts' | tr '\n' ' ')"; fi
    if wait_for 60 logs_have 'TRX adapter state'; then ok "S-b: HMIPServer.jar logs $("$E" logs "$c" 2>&1 | grep -o 'TRX adapter state.*' | head -1)"; else bad "S-b: no TRX adapter state from HMIPServer"; fi
    jar=$work/jar-s; pw=$(head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n')
    printf '{"username":"admin","password":"%s"}' "$pw" | curl -s -m 10 -c "$jar" -X POST -H 'Content-Type: application/json' \
        -H 'X-Occulite-Request: 1' --data @- "http://127.0.0.1:$hp/api/auth/v1/setup" >/dev/null || true
    out=$(curl -s -m 10 -b "$jar" "http://127.0.0.1:$hp/api/system/v1/radio" || true)
    if [[ $out == *'"protocol":"BidCos-RF"'* && $out == *'"protocol":"HmIP-RF"'* && $out == *'"device_type":"HB-RF-ETH@rfbridge"'* ]]; then ok "S-b: GET radio shows BidCos-RF and HmIP-RF on the module, Via ...@rfbridge"; else bad "S-b: GET radio: ${out:0:400}"; fi
    out=$(curl -s -m 10 -b "$jar" "http://127.0.0.1:$hp/api/system/v1/services" || true)
    if is_series 3.0.x; then # multimacd is an s6 service of occulited
        if [[ $(json_running multimacd <<<"$out") == True && $(json_running rfd <<<"$out") == True ]]; then ok "S-b: GET services: multimacd and rfd are s6 services and run"; else bad "S-b: services: ${out:0:300}"; fi
    else
        if [[ $(json_running rfd <<<"$out") == True ]]; then ok "S-b: GET services: rfd is an s6 service and runs (multimacd is not listed)"; else bad "S-b: services: ${out:0:300}"; fi
    fi
    # S-f. the logs: rfd writes to /log/rfd (its start line at least), multimacd saw no open and close it was not told of
    if wait_for 30 in_c 'grep -q "rfd: starting, log level" /log/rfd/current'; then ok "S-f: /log/rfd/current has rfd's start line"; else bad "S-f: /log/rfd/current: $(in_c 'cat /log/rfd/current' 2>&1 | head -3)"; fi
    out=$(in_c 'grep -c "Client mismatch" /log/multimacd/current' || true)
    if [[ $out == 0 ]]; then ok "S-f: no 'Client mismatch' in /log/multimacd/current"; else bad "S-f: Client mismatch lines in /log/multimacd/current: '$out'"; fi
    # S-c. stage 1 item (c): multimacd writes nothing to a slave before the bridge saw the slave opened
    out=$(in_c 'cat /log/radio-bridge/current' || true)
    for ch in mmd_bidcos mmd_hmip; do
        a=$(grep -n -m1 "loop: $ch: slave opened" <<<"$out" | cut -d: -f1 || true)
        b=$(grep -n -m1 "loop: $ch: mmd->slave" <<<"$out" | cut -d: -f1 || true)
        if [[ -z $a ]]; then bad "S-c: $ch: no 'slave opened' line in /log/radio-bridge/current"
        elif [[ -z $b ]]; then ok "S-c: $ch: opened at line $a, no mmd->slave line yet"
        elif [[ $b -gt $a ]]; then ok "S-c: $ch: first mmd->slave (line $b) after the first opened (line $a)"
        else bad "S-c: $ch: mmd->slave (line $b) before opened (line $a)"; fi
    done
    # S-d. the radio goes away and returns: the whole chain restarts
    ids0="$bp $mp $rp $jp"
    radio_cmd quit; radio_stop
    if wait_for 30 in_c 'grep -q "reconnect attempt" /log/radio-bridge/current'; then ok "S-d: the bridge notices that the radio is gone"; else bad "S-d: no reconnect attempt"; fi
    radio_start shared-again "$radio_port" --dual || return
    if wait_for 60 in_c 'grep -q "rfbridge stopped for a chain restart" /log/radio-bridge/current'; then ok "S-d: the bridge stopped for a chain restart"; else bad "S-d: no chain restart line"; fi
    # shellcheck disable=SC2329  # runs through wait_for
    chain_back() { # all four are new processes
        local nj nb nm nr
        nj=$(java_pid); nb=$(proc_of "$bin"); nm=$(proc_of /usr/bin/multimacd); nr=$(proc_of /usr/bin/rfd)
        [[ -n $nj && -n $nb && -n $nm && -n $nr && $nj != "$jp" && $nb != "$bp" && $nm != "$mp" && $nr != "$rp" ]] && ids1="$nb $nm $nr $nj"
    }
    ids1=
    if wait_for 240 chain_back; then ok "S-d: bridge, multimacd, rfd and java are new processes ($ids0 -> $ids1)"; else bad "S-d: processes after the restart: bridge '$(proc_of "$bin")' multimacd '$(proc_of /usr/bin/multimacd)' rfd '$(proc_of /usr/bin/rfd)' java '$(java_pid)' (before: $ids0)"; fi
    out=$(in_c "readlink /run/openccu/mmd_bidcos /run/openccu/mmd_hmip" | tr '\n' ' ')
    if [[ $out == "/dev/pts/"*" /dev/pts/"* ]]; then ok "S-d: the links are back ($out)"; else bad "S-d: links: '$out'"; fi
    if wait_for 120 rfd_connected; then ok "S-d: rfd answers again, CONNECTED 1"; else bad "S-d: rfd does not answer"; fi
    "$E" rm -fv "$c" >/dev/null 2>&1
    radio_cmd quit; radio_stop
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
    if [[ $cases == " all " ]]; then
        for u in $SMOKE_UIDS; do run_bridge "$u"; done
        run_nolisten
        run_usb
        run_service
        run_hmip
        run_restart
    fi
    if [[ $cases == " all " || $cases == *" shared "* ]]; then run_shared; fi
    if [[ $cases == " all " ]]; then
        for u in $SMOKE_UIDS; do run_signals "$u"; done
        run_priority
        for u in $SMOKE_UIDS; do run_measure "$u"; done
    fi
    for c in "${containers[@]}"; do "$E" rm -fv "$c" >/dev/null 2>&1 || true; done
    for v in "${volumes[@]}"; do "$E" volume rm -f "$v" >/dev/null 2>&1 || true; done
    containers=(); volumes=()
done
if [[ $ran -eq 0 ]]; then echo "FAIL no container engine available"; exit 1; fi
exit $fail
