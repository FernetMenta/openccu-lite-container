#!/bin/sh
# Pure helper functions for the container's start-up scripts (sourced by prepare.sh,
# unit-tested by tests/test_entrypoint_lib.sh). POSIX sh: the image has no bash.

# log MESSAGE -> one line on stdout, prefixed, and the same line with a timestamp appended to
# /log/init/current (OPENCCU_LOG_DIR replaces /log; the oneshots init-restore and init-prepare
# cannot have an s6 logger; the timestamp has the form of s6-log's T: UTC, to the nanosecond). When /log is not writable the stdout line is all there is. The file
# is rotated once (current -> previous) at 1000000 bytes, so it stays below about 2 MB.
log() {
    echo "openccu: $*"
    _ld=${OPENCCU_LOG_DIR:-/log}/init
    { mkdir -p "$_ld" && [ -w "$_ld" ]; } 2>/dev/null || return 0
    if [ -f "$_ld/current" ] && [ "$(stat -c %s "$_ld/current" 2>/dev/null || echo 0)" -ge 1000000 ]; then
        mv -f "$_ld/current" "$_ld/previous" 2>/dev/null || :
    fi
    printf '%s  openccu: %s\n' "$(date -u '+%Y-%m-%d %H:%M:%S.%N')" "$*" >>"$_ld/current" 2>/dev/null || :
}
# valid_log_level VALUE -> 0 if VALUE is error, warn, info, debug or trace.
valid_log_level() {
    case $1 in
        error | warn | info | debug | trace) return 0 ;;
    esac
    return 1
}
# valid_leds VALUE -> 0 if VALUE is on or off (the LED setting of the radio module).
valid_leds() {
    case $1 in
        on | off) return 0 ;;
    esac
    return 1
}
# valid_truefalse VALUE -> 0 if VALUE is true or false.
valid_truefalse() {
    case $1 in
        true | false) return 0 ;;
    esac
    return 1
}
# jemalloc_lib -> the path of Debian's libjemalloc.so.2 (a multiarch directory, so it is looked up); rc 1 if there is none.
jemalloc_lib() {
    for _f in /usr/lib/*/libjemalloc.so.2 /usr/lib/libjemalloc.so.2; do
        [ -e "$_f" ] || continue
        printf '%s\n' "$_f"
        return 0
    done
    return 1
}
# valid_int VALUE MIN MAX -> 0 if VALUE is a decimal integer (optional minus sign, at most 6 characters) from MIN to MAX.
valid_int() {
    case $1 in
        '' | - | *[!0-9-]* | ?*-*) return 1 ;;
    esac
    [ ${#1} -le 6 ] || return 1
    [ "$1" -ge "$2" ] && [ "$1" -le "$3" ]
}
# log_level_for SERVICE -> the level for SERVICE (a name of letters, such as bridge or hmm): the
# variable OPENCCU_LOG_LEVEL_<SERVICE in capitals> if set and not empty, else OPENCCU_LOG_LEVEL,
# else info.
log_level_for() {
    _up=$(printf '%s' "$1" | tr '[:lower:]' '[:upper:]')
    case $_up in '' | *[!A-Z]*) printf 'info\n'; return 0 ;; esac
    eval "_lv=\${OPENCCU_LOG_LEVEL_$_up:-}"
    [ -n "$_lv" ] || _lv=${OPENCCU_LOG_LEVEL:-}
    printf '%s\n' "${_lv:-info}"
}
# log_rotation SERVICE -> the s6-log rotation directives for SERVICE: the number of files and the
# size of each. 10 files of 1000000 bytes; the radio bridge (bridge) 10 files of 5000000 bytes,
# because it writes more at debug and trace. OPENCCU_LOG_SIZE (4096 to 16000000) and
# OPENCCU_LOG_FILES (2 to 100) replace the numbers; they exist for the tests.
log_rotation() {
    _size=1000000
    [ "$1" != bridge ] || _size=5000000
    _files=10
    case ${OPENCCU_LOG_SIZE:-} in
        '' | *[!0-9]* | ?????????*) ;;
        *) [ "$OPENCCU_LOG_SIZE" -lt 4096 ] || [ "$OPENCCU_LOG_SIZE" -gt 16000000 ] || _size=$OPENCCU_LOG_SIZE ;;
    esac
    case ${OPENCCU_LOG_FILES:-} in
        '' | *[!0-9]* | ????*) ;;
        *) [ "$OPENCCU_LOG_FILES" -lt 2 ] || [ "$OPENCCU_LOG_FILES" -gt 100 ] || _files=$OPENCCU_LOG_FILES ;;
    esac
    printf 'n%s s%s\n' "$_files" "$_size"
}

# valid_port VALUE -> 0 if VALUE is a decimal integer from 1 to 65535.
valid_port() {
    case $1 in
        '' | *[!0-9]*) return 1 ;;
    esac
    [ ${#1} -le 5 ] || return 1
    [ "$1" -ge 1 ] && [ "$1" -le 65535 ]
}

# data_check DIR UID -> 0 usable; 1 DIR is not a directory; 2 not writable by this
# process; 3 DIR/etc belongs to another uid (data from an earlier run as someone else).
data_check() {
    _dir=$1
    _uid=$2
    [ -d "$_dir" ] || return 1
    _probe="$_dir/.openccu-probe.$$"
    if ! ( : >"$_probe" ) 2>/dev/null; then
        return 2
    fi
    rm -f "$_probe"
    if [ -d "$_dir/etc" ]; then
        _owner=$(stat -c %u "$_dir/etc")
        [ "$_owner" = "$_uid" ] || return 3
    fi
    return 0
}

# render_ports_conf HTTP_PORT -> the lighttpd fragment with the one HTTP socket.
render_ports_conf() {
    printf 'var.http_socket = ":%s"\n' "$1"
    printf 'var.http_port = %s\n' "$1"
}
# valid_onoff VALUE -> 0 if VALUE is on or off.
valid_onoff() {
    case $1 in
        on | off) return 0 ;;
    esac
    return 1
}
# valid_cidr_list LIST -> 0 if LIST is comma-separated IPv4 (a.b.c.d/0-32) or IPv6 (hex and
# colons, /0-128) networks, at least one, no blanks.
valid_cidr_list() {
    [ -n "$1" ] || return 1
    _rest=$1
    while :; do
        _item=${_rest%%,*}
        valid_cidr "$_item" || return 1
        case $_rest in
            *,*) _rest=${_rest#*,} ;;
            *) return 0 ;;
        esac
    done
}
# valid_cidr NET -> 0 if NET is one network with a prefix length.
valid_cidr() {
    case $1 in */*) ;; *) return 1 ;; esac
    _addr=${1%/*}
    _len=${1#*/}
    case $_len in '' | *[!0-9]* | ?????*) return 1 ;; esac
    case $_addr in
        '' | *[!0-9a-fA-F:.]*) return 1 ;;
        *:*)
            [ "$_len" -le 128 ] || return 1
            case $_addr in *.*) return 1 ;; esac
            return 0
            ;;
        *.*.*.*) ;;
        *) return 1 ;;
    esac
    [ "$_len" -le 32 ] || return 1
    case $_addr in *[!0-9.]*) return 1 ;; esac
    _oldifs=$IFS
    IFS=.
    # shellcheck disable=SC2086  # split on dots
    set -- $_addr
    IFS=$_oldifs
    [ $# -eq 4 ] || return 1
    for _o in "$@"; do
        case $_o in '' | ????*) return 1 ;; esac
        [ "$_o" -le 255 ] || return 1
    done
    return 0
}
# valid_heap_mb VALUE -> 0 if VALUE is a whole number of MB from 128 to 65536 (what occulited takes).
valid_heap_mb() {
    case $1 in '' | *[!0-9]* | ??????*) return 1 ;; esac
    [ "$1" -ge 128 ] && [ "$1" -le 65536 ]
}
# hmip_heap_mb [EXPLICIT [CGROUP_V2_FILE [CGROUP_V1_FILE]]] -> the JVM heap in MB for hmipserver.
# EXPLICIT (OPENCCU_HMIP_HEAP_MB) wins. Else 60 % of the container's memory limit, at most 3840
# and at least 256. No limit (max, or a cgroup v1 value of 2^60 or more) gives 3840.
hmip_heap_mb() {
    if [ -n "${1:-}" ]; then
        printf '%s\n' "$1"
        return 0
    fi
    _v2=${2:-/sys/fs/cgroup/memory.max}
    _v1=${3:-/sys/fs/cgroup/memory/memory.limit_in_bytes}
    _bytes=
    if [ -r "$_v2" ]; then
        _bytes=$(cat "$_v2" 2>/dev/null) || _bytes=
    elif [ -r "$_v1" ]; then
        _bytes=$(cat "$_v1" 2>/dev/null) || _bytes=
    fi
    case $_bytes in
        '' | *[!0-9]*) _bytes= ;;
    esac
    # 16 or more digits is 10^15 bytes (about 900 TiB) and up: the v1 "no limit" value
    if [ -z "$_bytes" ] || [ ${#_bytes} -ge 16 ]; then
        printf '3840\n'
        return 0
    fi
    _mb=$((_bytes * 60 / 100 / 1048576))
    [ "$_mb" -le 3840 ] || _mb=3840
    [ "$_mb" -ge 256 ] || _mb=256
    printf '%s\n' "$_mb"
}
# valid_radio SPEC -> 0 if SPEC is none, usb:VID:PID (only the HB-RF-USB-2 ids) or
# eth:HOST[:PORT] (HOST is an IPv4 address or a name, no IPv6 literal; PORT 1-65535).
valid_radio() {
    case $1 in
        none) return 0 ;;
        usb:*)
            case $(printf '%s' "${1#usb:}" | tr 'A-F' 'a-f') in
                10c4:8c07 | 10c4:8d81 | 10c4:8d91 | 10c4:8e4a) return 0 ;;
            esac
            return 1
            ;;
        eth:*)
            _host=${1#eth:}
            _port=3008
            case $_host in
                *:*)
                    _port=${_host#*:}
                    _host=${_host%%:*}
                    ;;
            esac
            case $_host in
                '' | *[!A-Za-z0-9._-]*) return 1 ;;
            esac
            valid_port "$_port"
            return
            ;;
    esac
    return 1
}
# radio_args SPEC -> the rfbridge arguments for a valid SPEC ("" for none).
radio_args() {
    case $1 in
        usb:*) printf '%s\n' "-U $(printf '%s' "${1#usb:}" | tr 'A-F' 'a-f')" ;;
        eth:*:*) printf '%s\n' "-E ${1#eth:}" ;;
        eth:*) printf '%s\n' "-E ${1#eth:}:3008" ;;
    esac
}
# radio_error SPEC -> the message for an invalid OPENCCU_RADIO value.
radio_error() {
    printf "OPENCCU_RADIO='%s' is not valid. Use none, usb:10c4:8c07 (HB-RF-USB-2; also 10c4:8d81, 10c4:8d91, 10c4:8e4a) or eth:HOST[:PORT] (HB-RF-ETH, IPv4 address or name, default port 3008).\n" "$1"
}
# valid_radio_mode VALUE -> 0 if VALUE is hmip (HmIP only, the default) or shared (BidCos-RF and HmIP on the one module).
valid_radio_mode() {
    case $1 in
        hmip | shared) return 0 ;;
    esac
    return 1
}
# rtprio_soft [FILE] -> the soft limit RLIMIT_RTPRIO of this process (the "Max realtime priority" line of
# FILE, default /proc/self/limits); unlimited prints 99, an unreadable file or line 0.
rtprio_soft() {
    _v=$(sed -n 's/^Max realtime priority[[:space:]]*\([0-9a-z]*\).*$/\1/p' "${1:-/proc/self/limits}" 2>/dev/null) || _v=
    case $_v in
        unlimited) printf '99\n' ;;
        '' | *[!0-9]*) printf '0\n' ;;
        *) printf '%s\n' "$_v" ;;
    esac
}
# radio_carrier SPEC -> the device type that names the radio module's carrier in the Via text
# (HB-RF-USB-2@rfbridge, HB-RF-ETH@rfbridge; empty for none).
radio_carrier() {
    case $1 in
        usb:*) printf 'HB-RF-USB-2@rfbridge\n' ;;
        eth:*) printf 'HB-RF-ETH@rfbridge\n' ;;
    esac
}
# lite_series -> 3.0.x or 3.1.x: the openccu-lite series inside the image (line "openccu-lite <version> <commit>" of inputs.txt,
# like build/lib/select-patches.sh maps it); empty when unknown
lite_series() {
    sed -n 's/^openccu-lite \([0-9]*\.[0-9]*\)\.[0-9].*/\1.x/p' /usr/share/openccu-container/inputs.txt 2>/dev/null
}
# radio_env -> exports the radio variables occulited reads (its external backend), derived from OPENCCU_RADIO and
# OPENCCU_RADIO_MODE. none: no HmIP and no BidCos-RF interface. hmip (the default): HMIPServer opens the raw PTY of the
# radio bridge. shared: multimacd owns the raw PTY and offers mmd_hmip and mmd_bidcos. The probe reads the module's
# identity from the raw PTY; the image runs it (occulited radio run) before HMIPServer or multimacd opens the PTY.
radio_env() {
    case $(lite_series) in
        3.0.x) # occulited 3.0.x (patches/occulited/3.0.x/0015) knows no RADIO_BACKEND: shared mode and the module's type by variable
            OCCULITED_RADIO_CARRIER=$(radio_carrier "${OPENCCU_RADIO:-none}")
            export OCCULITED_RADIO_CARRIER
            if [ "${OPENCCU_RADIO_MODE:-hmip}" = shared ]; then
                OCCULITED_RADIO_SHARED=1
                export OCCULITED_RADIO_SHARED
            fi
            return 0
            ;;
        3.1.x) ;;
        *)
            log "openccu-lite series of the image is not known (inputs.txt: $(lite_series || true)); the radio setup has no branch for it"
            exit 1
            ;;
    esac
    RADIO_BACKEND=external
    case ${OPENCCU_RADIO:-none} in
        none)
            RADIO_HMIP_PATH=none
            RADIO_BIDCOS_PATH=none
            unset RADIO_EXTERNAL_PROBE_PATH RADIO_EXTERNAL_LABEL
            ;;
        *)
            RADIO_EXTERNAL_PROBE_PATH=/run/openccu/raw-uart
            RADIO_EXTERNAL_LABEL=$(radio_carrier "$OPENCCU_RADIO")
            if [ "${OPENCCU_RADIO_MODE:-hmip}" = shared ]; then
                RADIO_HMIP_PATH=/run/openccu/mmd_hmip
                RADIO_BIDCOS_PATH=/run/openccu/mmd_bidcos
            else
                RADIO_HMIP_PATH=/run/openccu/raw-uart
                RADIO_BIDCOS_PATH=none
            fi
            export RADIO_EXTERNAL_PROBE_PATH RADIO_EXTERNAL_LABEL
            ;;
    esac
    export RADIO_BACKEND RADIO_HMIP_PATH RADIO_BIDCOS_PATH
}
