#!/usr/bin/env bash
# Unit tests for image/usr/libexec/openccu-container/lib.sh. Run: tests/test_entrypoint_lib.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=../image/usr/libexec/openccu-container/lib.sh
source "$here/../image/usr/libexec/openccu-container/lib.sh"
fail=0
check_rc() { # name, expected rc, actual rc
    if [[ $2 -eq $3 ]]; then echo "ok   $1"; else echo "FAIL $1: want rc $2 got $3"; fail=1; fi
}
check() { # name, expected, actual
    if [[ $2 == "$3" ]]; then echo "ok   $1"; else echo "FAIL $1: want '$2' got '$3'"; fail=1; fi
}
for p in 1 80 8080 8081 65535; do valid_port "$p"; check_rc "valid_port $p" 0 $?; done
for p in "" 0 65536 abc 80a -1 " 80" 123456 1.5; do valid_port "$p"; check_rc "invalid_port '$p'" 1 $?; done
for r in none usb:10c4:8c07 usb:10C4:8C07 usb:10c4:8d81 usb:10c4:8d91 usb:10c4:8e4a eth:192.168.1.50 eth:radio.lan:3008 eth:h:65535; do
    valid_radio "$r"; check_rc "valid_radio $r" 0 $?
done
for r in "" None usb: usb:1b1f:c020 usb:10c4 usb:10c4:8c07:1 eth: eth:host: eth:host:0 eth:host:70000 eth:host:x 'eth:::1' 'eth:a b' 'eth:host;rm' eth:host:80:90 serial:/dev/x /dev/ttyUSB0; do
    valid_radio "$r"; check_rc "invalid_radio '$r'" 1 $?
done
check "radio_args none" "" "$(radio_args none)"
check "radio_args usb" "-U 10c4:8c07" "$(radio_args usb:10C4:8C07)"
check "radio_args eth default port" "-E 192.168.1.50:3008" "$(radio_args eth:192.168.1.50)"
check "radio_args eth port" "-E radio.lan:4000" "$(radio_args eth:radio.lan:4000)"
case $(radio_error bad) in *OPENCCU_RADIO=\'bad\'*eth:HOST*) check_rc "radio_error names the variable" 0 0 ;; *) check_rc "radio_error names the variable" 0 1 ;; esac
tmp=$(mktemp -d); trap 'chmod -R u+w "$tmp"; rm -rf "$tmp"' EXIT
me=$(id -u)
data_check "$tmp" "$me"; check_rc "data_check ok" 0 $?
data_check "$tmp/missing" "$me"; check_rc "data_check missing" 1 $?
mkdir "$tmp/etc"
data_check "$tmp" "$me"; check_rc "data_check own etc" 0 $?
data_check "$tmp" "$((me + 1))"; check_rc "data_check foreign etc" 3 $?
chmod 0555 "$tmp"
if [[ $me -ne 0 ]]; then data_check "$tmp" "$me"; check_rc "data_check read-only" 2 $?; fi
check "render_ports_conf" 'var.http_socket = ":8080"
var.http_port = 8080' "$(render_ports_conf 8080)"
for v in on off; do valid_onoff "$v"; check_rc "valid_onoff $v" 0 $?; done
for v in "" On OFF yes 1 "on " true; do valid_onoff "$v"; check_rc "invalid_onoff '$v'" 1 $?; done
for v in 172.30.0.0/24 10.0.0.0/8 0.0.0.0/0 192.168.1.1/32 fd00::/8 fe80::1/128 ::1/128 "172.30.0.0/24,fd00::/8" "10.0.0.0/8,192.168.0.0/16,172.16.0.0/12"; do
    valid_cidr_list "$v"; check_rc "valid_cidr_list $v" 0 $?
done
for v in "" 172.30.0.0 172.30.0.0/ 172.30.0.0/33 172.30.0/24 256.0.0.0/8 1.2.3.4.5/8 a.b.c.d/8 "10.0.0.0/8," ",10.0.0.0/8" "10.0.0.0/8,,10.0.0.0/8" "10.0.0.0/8 192.168.0.0/16" fd00::/129 fd00::/x "10.0.0.0/8;rm" 1.2.3.4/-1 ::ffff:1.2.3.4/96 0001.2.3.4/8; do
    valid_cidr_list "$v"; check_rc "invalid_cidr_list '$v'" 1 $?
done
for v in true false; do valid_truefalse "$v"; check_rc "valid_truefalse $v" 0 $?; done
for v in "" True FALSE yes 1 0 "true "; do valid_truefalse "$v"; check_rc "invalid_truefalse '$v'" 1 $?; done
# OPENCCU_MALLOC_ARENA_MAX is checked with valid_int 1 1024
for v in 1 2 8 1024; do valid_int "$v" 1 1024; check_rc "valid arena max $v" 0 $?; done
for v in 0 1025 -1 abc 2.5 "2 " 99999999; do valid_int "$v" 1 1024; check_rc "invalid arena max '$v'" 1 $?; done
for v in 128 256 1024 3840 65536; do valid_heap_mb "$v"; check_rc "valid_heap_mb $v" 0 $?; done
for v in "" 0 127 65537 abc 1.5 -1 999999 " 256"; do valid_heap_mb "$v"; check_rc "invalid_heap_mb '$v'" 1 $?; done
# hmip_heap_mb: explicit value, cgroup v2, cgroup v1, no limit, cap and floor
chmod 0755 "$tmp"
mkdir -p "$tmp/cg"
none=$tmp/cg/none
printf 'max\n' >"$tmp/cg/v2max"
printf '%s\n' $((8 * 1024 * 1024 * 1024)) >"$tmp/cg/v2_8g"
printf '%s\n' $((2 * 1024 * 1024 * 1024)) >"$tmp/cg/v2_2g"
printf '%s\n' $((64 * 1024 * 1024)) >"$tmp/cg/v2_64m"
printf '%s\n' $((1024 * 1024 * 1024)) >"$tmp/cg/v1_1g"
printf '9223372036854771712\n' >"$tmp/cg/v1_nolimit"
check "hmip_heap_mb explicit wins" 512 "$(hmip_heap_mb 512 "$tmp/cg/v2_8g" "$none")"
check "hmip_heap_mb v2 2 GiB = 60 %" 1228 "$(hmip_heap_mb '' "$tmp/cg/v2_2g" "$none")"
check "hmip_heap_mb v2 8 GiB is capped" 3840 "$(hmip_heap_mb '' "$tmp/cg/v2_8g" "$none")"
check "hmip_heap_mb v2 64 MiB gets the floor" 256 "$(hmip_heap_mb '' "$tmp/cg/v2_64m" "$none")"
check "hmip_heap_mb v2 max = no limit" 3840 "$(hmip_heap_mb '' "$tmp/cg/v2max" "$none")"
check "hmip_heap_mb v1 1 GiB = 60 %" 614 "$(hmip_heap_mb '' "$none" "$tmp/cg/v1_1g")"
check "hmip_heap_mb v1 no limit" 3840 "$(hmip_heap_mb '' "$none" "$tmp/cg/v1_nolimit")"
check "hmip_heap_mb no cgroup files" 3840 "$(hmip_heap_mb '' "$none" "$none")"
printf 'junk\n' >"$tmp/cg/junk"
check "hmip_heap_mb junk" 3840 "$(hmip_heap_mb '' "$tmp/cg/junk" "$none")"
for v in error warn info debug trace; do valid_log_level "$v"; check_rc "valid_log_level $v" 0 $?; done
for v in "" Info INFO loud warning 0 "info " "info;x"; do valid_log_level "$v"; check_rc "invalid_log_level '$v'" 1 $?; done
for v in on off; do valid_leds "$v"; check_rc "valid_leds $v" 0 $?; done
for v in "" On 1 true "on " dim; do valid_leds "$v"; check_rc "invalid_leds '$v'" 1 $?; done
for v in "0 0 99" "60 0 86400" "-20 -20 19" "19 -20 19" "-1 -20 19" "0 -20 19" "10 0 99"; do
    # shellcheck disable=SC2086
    set -- $v; valid_int "$1" "$2" "$3"; check_rc "valid_int $v" 0 $?
done
for v in "100 0 99" "-1 0 99" "20 -20 19" "-21 -20 19" "x 0 99" "1.5 0 99" "5-1 0 99" "-- -20 19" "- -20 19" "1234567 0 9999999"; do
    # shellcheck disable=SC2086
    set -- $v; valid_int "$1" "$2" "$3"; check_rc "invalid_int $v" 1 $?
done
valid_int "" 0 99; check_rc "invalid_int empty" 1 $?
check "log_level_for default" info "$(unset OPENCCU_LOG_LEVEL OPENCCU_LOG_LEVEL_BRIDGE; log_level_for bridge)"
check "log_level_for global" debug "$(unset OPENCCU_LOG_LEVEL_BRIDGE; OPENCCU_LOG_LEVEL=debug log_level_for bridge)"
check "log_level_for override" trace "$(OPENCCU_LOG_LEVEL=warn OPENCCU_LOG_LEVEL_BRIDGE=trace log_level_for bridge)"
check "log_level_for empty override" warn "$(OPENCCU_LOG_LEVEL=warn OPENCCU_LOG_LEVEL_BRIDGE='' log_level_for bridge)"
check "log_level_for other service" warn "$(OPENCCU_LOG_LEVEL=warn OPENCCU_LOG_LEVEL_BRIDGE=trace log_level_for hmm)"
check "log_level_for bad name" info "$(OPENCCU_LOG_LEVEL=warn log_level_for 'a;b')"
check "log_rotation default" "n10 s1000000" "$(unset OPENCCU_LOG_SIZE OPENCCU_LOG_FILES; log_rotation hmm)"
check "log_rotation bridge" "n10 s5000000" "$(unset OPENCCU_LOG_SIZE OPENCCU_LOG_FILES; log_rotation bridge)"
check "log_rotation test override" "n3 s4096" "$(OPENCCU_LOG_SIZE=4096 OPENCCU_LOG_FILES=3 log_rotation bridge)"
check "log_rotation ignores bad override" "n10 s1000000" "$(OPENCCU_LOG_SIZE=10 OPENCCU_LOG_FILES=x log_rotation hmm)"
mkdir "$tmp/log"
chmod u+w "$tmp"
(OPENCCU_LOG_DIR=$tmp/log; log "first line" >/dev/null; log "second line" >/dev/null)
check "log appends to init/current" 2 "$(wc -l <"$tmp/log/init/current")"
case $(sed -n 1p "$tmp/log/init/current") in
    [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]\ [0-9][0-9]:[0-9][0-9]:[0-9][0-9].[0-9]*\ \ openccu:\ first\ line) check_rc "log line has a timestamp" 0 0 ;;
    *) check_rc "log line has a timestamp" 0 1 ;;
esac
check "log still prints on stdout" "openccu: x" "$(OPENCCU_LOG_DIR=$tmp/log log x)"
head -c 1000000 /dev/zero | tr '\0' 'x' >"$tmp/log/init/current"
(OPENCCU_LOG_DIR=$tmp/log; log "after rotation" >/dev/null)
check "log rotates at 1000000 bytes" "1000000 1" "$(stat -c %s "$tmp/log/init/previous") $(wc -l <"$tmp/log/init/current")"
check "log without a writable /log" "openccu: y" "$(OPENCCU_LOG_DIR=/proc/none log y)"
for m in hmip shared; do valid_radio_mode "$m"; check_rc "valid_radio_mode $m" 0 $?; done
for m in "" Shared both none " shared" shared1; do valid_radio_mode "$m"; check_rc "invalid_radio_mode '$m'" 1 $?; done
mkdir -p "$tmp/lim"
for v in 0 9 10 unlimited; do
    printf 'Limit                     Soft Limit           Hard Limit           Units     \nMax nice priority         0                    0                    \nMax realtime priority     %s                    %s                    \nMax realtime timeout      unlimited            unlimited            us        \n' "$v" "$v" >"$tmp/lim/$v"
done
check "rtprio_soft 0" 0 "$(rtprio_soft "$tmp/lim/0")"
check "rtprio_soft 9" 9 "$(rtprio_soft "$tmp/lim/9")"
check "rtprio_soft 10" 10 "$(rtprio_soft "$tmp/lim/10")"
check "rtprio_soft unlimited" 99 "$(rtprio_soft "$tmp/lim/unlimited")"
check "rtprio_soft missing file" 0 "$(rtprio_soft "$tmp/lim/none")"
check "rtprio_soft default file" 1 "$(case $(rtprio_soft) in '' | *[!0-9]*) echo 0 ;; *) echo 1 ;; esac)"
check "radio_carrier usb" "HB-RF-USB-2@rfbridge" "$(radio_carrier usb:10c4:8c07)"
check "radio_carrier eth" "HB-RF-ETH@rfbridge" "$(radio_carrier eth:host:3008)"
check "radio_carrier none" "" "$(radio_carrier none)"
lite_series() { echo "${SERIES_T:-3.1.x}"; } # the image reads inputs.txt, the test sets the series
radio_vars() { (unset RADIO_EXTERNAL_PROBE_PATH RADIO_EXTERNAL_LABEL; OPENCCU_RADIO=$1 OPENCCU_RADIO_MODE=${2:-}; radio_env; printf '%s %s %s %s %s' "$RADIO_BACKEND" "$RADIO_HMIP_PATH" "$RADIO_BIDCOS_PATH" "${RADIO_EXTERNAL_PROBE_PATH-unset}" "${RADIO_EXTERNAL_LABEL-unset}"); }
check "radio_env none" "external none none unset unset" "$(radio_vars none)"
check "radio_env none ignores the mode" "external none none unset unset" "$(radio_vars none shared)"
check "radio_env hmip" "external /run/openccu/raw-uart none /run/openccu/raw-uart HB-RF-USB-2@rfbridge" "$(radio_vars usb:10c4:8c07 hmip)"
check "radio_env default mode" "external /run/openccu/raw-uart none /run/openccu/raw-uart HB-RF-ETH@rfbridge" "$(radio_vars eth:host)"
check "radio_env shared" "external /run/openccu/mmd_hmip /run/openccu/mmd_bidcos /run/openccu/raw-uart HB-RF-ETH@rfbridge" "$(radio_vars eth:host:3008 shared)"
old_vars() { (SERIES_T=3.0.x OPENCCU_RADIO=$1 OPENCCU_RADIO_MODE=${2:-}; radio_env; printf '%s %s %s' "${RADIO_BACKEND-unset}" "${OCCULITED_RADIO_CARRIER-unset}" "${OCCULITED_RADIO_SHARED-unset}"); }
check "radio_env 3.0.x hmip" "unset HB-RF-USB-2@rfbridge unset" "$(old_vars usb:10c4:8c07 hmip)"
check "radio_env 3.0.x shared" "unset HB-RF-ETH@rfbridge 1" "$(old_vars eth:host shared)"
check "radio_env unknown series" "1" "$( (SERIES_T=9.9.x; radio_env) >/dev/null 2>&1; echo $?)"
exit $fail
