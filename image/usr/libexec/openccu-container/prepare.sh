#!/command/with-contenv sh
# shellcheck shell=sh
# First s6 stage (oneshot), runs as the container uid. Checks /data, validates the
# variables, creates the directory layout under /data and the runtime directories under /run and /var and makes the lighttpd
# fragments. The container serves HTTP only.
set -eu
here=/usr/libexec/openccu-container
# shellcheck source=lib.sh
. "$here/lib.sh"

uid=$(id -u)
if [ "$uid" = 0 ]; then
    log "refusing to run as root (uid 0). Start the container with --user 1000:1000 (or runAsUser)."
    exit 1
fi

# --- /data must be writable by this uid
rc=0
data_check /data "$uid" || rc=$?
case $rc in
    0) ;;
    1)
        log "/data is not a directory. Mount a volume there: -v openccu-data:/data"
        exit 1
        ;;
    2)
        log "/data is not writable by uid $uid."
        log "Mount a volume that this uid may write to, or run with --user <owner uid of the volume>."
        log "Example: podman run --user $uid:$uid -v openccu-data:/data ... (named volumes are writable by any uid)"
        log "For a bind mount: chown $uid /host/dir (rootless Podman: podman unshare chown $uid /host/dir)."
        exit 1
        ;;
    3)
        log "/data/etc belongs to uid $(stat -c %u /data/etc), but this container runs as uid $uid."
        log "Run with --user $(stat -c %u /data/etc) to keep using this data, or chown the volume to uid $uid."
        exit 1
        ;;
esac

# --- ports
http_port=${OPENCCU_HTTP_PORT:-8080}
valid_port "$http_port" || { log "OPENCCU_HTTP_PORT='$http_port' is not a port number (1-65535)."; exit 1; }
if [ -n "${OPENCCU_HTTPS_PORT:-}" ]; then
    log "OPENCCU_HTTPS_PORT is set but ignored: the container serves HTTP only (terminate TLS on your reverse proxy)."
fi
# --- radio module
radio=${OPENCCU_RADIO:-none}
valid_radio "$radio" || { log "$(radio_error "$radio")"; exit 1; }
# OPENCCU_RADIO_MODE: hmip (the default) or shared (BidCos-RF and HmIP on the one module through multimacd and rfd)
radio_mode=${OPENCCU_RADIO_MODE:-hmip}
valid_radio_mode "$radio_mode" || { log "OPENCCU_RADIO_MODE='$radio_mode' is not valid. Use hmip or shared."; exit 1; }
if [ "$radio_mode" = shared ]; then
    if [ "$radio" = none ]; then
        log "OPENCCU_RADIO_MODE=shared needs a radio module: set OPENCCU_RADIO (usb:... or eth:...)."
        exit 1
    fi
    # shellcheck disable=SC2119 # rtprio_soft without an argument reads the current limit
    rtprio=$(rtprio_soft)
    if [ "$rtprio" -lt 10 ]; then
        log "OPENCCU_RADIO_MODE=shared: RLIMIT_RTPRIO is $rtprio, needs 10 or more. Start with --ulimit rtprio=10:10 or LimitRTPRIO=10, see docs/priority.md."
        exit 1
    fi
fi
[ -z "${OPENCCU_RADIO_LEDS:-}" ] || valid_leds "$OPENCCU_RADIO_LEDS" || {
    log "OPENCCU_RADIO_LEDS='$OPENCCU_RADIO_LEDS' is not valid. Use on or off."
    exit 1
}
[ -z "${OPENCCU_RADIO_STATS_INTERVAL:-}" ] || valid_int "$OPENCCU_RADIO_STATS_INTERVAL" 0 86400 || {
    log "OPENCCU_RADIO_STATS_INTERVAL='$OPENCCU_RADIO_STATS_INTERVAL' is not valid. Use seconds from 0 (off) to 86400."
    exit 1
}
[ -z "${OPENCCU_RADIO_RTPRIO:-}" ] || valid_int "$OPENCCU_RADIO_RTPRIO" 0 99 || {
    log "OPENCCU_RADIO_RTPRIO='$OPENCCU_RADIO_RTPRIO' is not valid. Use 0 (never) to 99."
    exit 1
}
[ -z "${OPENCCU_RADIO_NICE:-}" ] || valid_int "$OPENCCU_RADIO_NICE" -20 19 || {
    log "OPENCCU_RADIO_NICE='$OPENCCU_RADIO_NICE' is not valid. Use -20 to 19."
    exit 1
}
# --- logging: one level for all services, overrides for those that have a level (hmm, bridge)
for v in OPENCCU_LOG_LEVEL OPENCCU_LOG_LEVEL_HMM OPENCCU_LOG_LEVEL_BRIDGE; do
    eval "lv=\${$v:-}"
    [ -z "$lv" ] || valid_log_level "$lv" || {
        log "$v='$lv' is not valid. Use error, warn, info, debug or trace."
        exit 1
    }
done
if [ -w /log ]; then
    log "logging to /log (level $(log_level_for none))"
else
    log "warning: /log is not writable by uid $uid: the service logs go to the container output only (mount a volume at /log that this uid may write to)"
fi
# --- classic RPC (ports 2001, 2010, 9292 inside the container; never publish them)
classic=${OPENCCU_CLASSIC_RPC:-off}
valid_onoff "$classic" || { log "OPENCCU_CLASSIC_RPC='$classic' is not valid. Use on or off."; exit 1; }
# --- login (decided at every start: on = the login, off = no login at all; an earlier start's value in
# occulited.json does not matter, see occulited.sh)
auth=${OPENCCU_AUTH:-on}
valid_onoff "$auth" || { log "OPENCCU_AUTH='$auth' is not valid. Use on or off."; exit 1; }
if [ "$auth" = off ]; then
    log "WARNING: OPENCCU_AUTH=off: no login. Everyone who reaches the web port is the administrator and every API client has full access."
fi
# --- networks that count as local for pairing, JVM heap
if [ -n "${OPENCCU_LOCAL_NETWORKS:-}" ]; then
    valid_cidr_list "$OPENCCU_LOCAL_NETWORKS" || {
        log "OPENCCU_LOCAL_NETWORKS='$OPENCCU_LOCAL_NETWORKS' is not valid. Use comma-separated networks such as 172.30.0.0/24,fd00::/8 (no blanks)."
        exit 1
    }
fi
if [ -n "${OPENCCU_HMIP_HEAP_MB:-}" ]; then
    valid_heap_mb "$OPENCCU_HMIP_HEAP_MB" || {
        log "OPENCCU_HMIP_HEAP_MB='$OPENCCU_HMIP_HEAP_MB' is not valid. Use a whole number of MB from 128 to 65536."
        exit 1
    }
fi
# --- allocators: the arena cap reaches every process through the entrypoint; jemalloc is preloaded by hmm.sh
if [ -n "${OPENCCU_MALLOC_ARENA_MAX-2}" ]; then
    valid_int "${OPENCCU_MALLOC_ARENA_MAX-2}" 1 1024 || {
        log "OPENCCU_MALLOC_ARENA_MAX='${OPENCCU_MALLOC_ARENA_MAX-2}' is not valid. Use a whole number from 1 to 1024, or empty for glibc's default."
        exit 1
    }
fi
use_jemalloc=${OPENCCU_USE_JEMALLOC:-true}
valid_truefalse "$use_jemalloc" || { log "OPENCCU_USE_JEMALLOC='$use_jemalloc' is not valid. Use true or false."; exit 1; }
if [ "$use_jemalloc" = true ]; then
    jemalloc_note="jemalloc in the Homematic Manager"
    jemalloc_lib >/dev/null || jemalloc_note="jemalloc not found, the Homematic Manager uses glibc malloc"
else
    jemalloc_note="glibc malloc in the Homematic Manager"
fi
arenas=${OPENCCU_MALLOC_ARENA_MAX-2}
[ -z "$arenas" ] && arenas="glibc default malloc arenas" || arenas="MALLOC_ARENA_MAX=$arenas"
log "memory: $arenas, $jemalloc_note"
# --- /data layout (/usr/local is a symlink to /data, so /etc/config is /data/etc/config)
umask 022
# /usr/local/tmp is emptied at every start, as the appliance's S06InitSystem does (after the
# restore step): uploaded and staged backups do not pile up. Dotfiles stay (occulited carries its
# boot marker and backup identity there across a restore).
rm -rf /data/tmp/*
mkdir -p /data/etc/config /data/etc/config/firmware /data/tmp/lighttpd
mkdir -p /data/etc/occulite
chmod 0711 /data/etc/occulite
[ -e /data/tmp/.nobackup ] || : >/data/tmp/.nobackup

# --- /var is cleared by the entrypoint at every start; create the tree the appliance's init and tmpfiles make
mkdir -p /run/lock
for d in log tmp rega spool cache lib lib/misc empty etc status hmipserver; do
    mkdir -p "/var/$d"
done
chmod 0700 /var/empty
ln -sfn /run /var/run
ln -sfn /run/lock /var/lock

# --- runtime directories of occulited and lighttpd (RuntimeDirectoryMode=0711 on the appliance)
mkdir -p /run/occulite /run/lighttpd /run/lighttpd-buffer
chmod 0711 /run/occulite
for d in sessions legacy-sessions gate-tokens wpa public-views state radio; do
    mkdir -p "/run/occulite/$d"
    chmod 0711 "/run/occulite/$d"
done

# --- CA bundle: /etc/ssl/certs is a symlink to /var/etc/ssl/certs (the appliance's
# ca-certificates.service fills it at boot). Outbound HTTPS (device firmware download, OIDC, sftp
# targets' hosts) needs it; the container itself serves no TLS.
/usr/libexec/occu/lite-ca-certificates >/dev/null 2>&1 || log "warning: the CA bundle could not be installed (outbound HTTPS will fail)"
# --- the PTY link of the radio bridge (/dev is not writable for this uid)
mkdir -p /run/openccu
# --- classic RPC marker: the environment is the setting, applied at every start. TLS is never on.
rm -f /data/etc/config/classicRpcTLS
if [ "$classic" = on ]; then
    : >/data/etc/config/classicRpcPlain
else
    rm -f /data/etc/config/classicRpcPlain
fi
# lighttpd include file with the classic RPC sockets (nothing when off)
/usr/libexec/occu/lite-classic-rpc-conf /var/etc/lighttpd_webui_remoteapi.conf
# The container has no TLS and no IPv6 socket (the engine's network may lack IPv6, and lighttpd
# stops when a socket cannot be bound): drop the [::] blocks and the ssl.engine lines from it.
# shellcheck disable=SC2016  # sed patterns, not shell expansion
sed -i -e '/^else \$SERVER\["socket"\] == "\[::\]:/,/^}/d' -e '/ssl\.engine/d' /var/etc/lighttpd_webui_remoteapi.conf
# The classic RPC sockets answer 503 until /var/status/startupFinished exists (the appliance writes
# it at the end of its boot). The container has no boot phase after this script.
: >/var/status/startupFinished
# lighttpd include file that the appliance's S50lighttpd writes (empty = feature off)
: >/var/etc/lighttpd_auth.conf
render_ports_conf "$http_port" >/run/lighttpd/ports.conf
/usr/libexec/occu/lite-starting-page >/dev/null 2>&1 || log "warning: lite-starting-page failed (the starting page stays empty)"
# Homematic Manager: lighttpd rule for /addons/hmm/ (the add-on manager would install it). It is a
# drop-in of the system's own directory, which lighttpd includes, written at every start. The
# Manager listens on 127.0.0.1:8090 only; the gate in front of /addons/ still checks the session.
mkdir -p /data/etc/config/lighttpd
cat >/data/etc/config/lighttpd/hmm.conf <<'RULE'
# written by the container at every start (openccu-container, Homematic Manager)
$HTTP["url"] == "/addons/hmm" {
    url.redirect = ("^/addons/hmm$" => "/addons/hmm/")
}
$HTTP["url"] =~ "^/addons/hmm/" {
    proxy.server = ("" => (("host" => "127.0.0.1", "port" => 8090)))
    proxy.header = ("upgrade" => "enable")
}
RULE
# Homematic Manager as an installed add-on, as the appliance's installer (update_script) leaves it, so
# the web UI lists it with its tab, name, icon and session hand-over: the rc.d entry whose `info`
# names it, the add-on's directory, the manifest and the icon that occulited keeps beside the add-on's
# policy, and the entry of hm_addons.cfg. Regenerated at every start, from /opt/hmm/addon/ (the
# package's own manifest and icon). Read-only: the container has no add-on manager, the s6 service
# `hmm` runs the Manager, and the routes that would install, update, remove, switch off or restart it
# answer 501 (docs/adr/0005-homematic-manager.md). Not written: the settings page (the package's
# settings.cgi is not part of the image), so the manifest's ui.settings_url is left out.
mkdir -p /data/etc/config/rc.d /data/etc/config/addon-policy /data/addons/hmm
ln -sfn /usr/libexec/openccu-container/hmm-rcd /data/etc/config/rc.d/hmm
hmm_version=$(sed -n 's/^VERSION_ADDON="\(.*\)"$/\1/p' /opt/hmm/versions 2>/dev/null)
printf '%s\n' "$hmm_version" >/data/addons/hmm/VERSION
if jq 'del(.ui.settings_url)' /opt/hmm/addon/openccu-lite.json >/data/etc/config/addon-policy/hmm.manifest.json.new 2>/dev/null &&
    cp /opt/hmm/addon/icon.png /data/etc/config/addon-policy/hmm.image-icon.new; then
    mv -f /data/etc/config/addon-policy/hmm.manifest.json.new /data/etc/config/addon-policy/hmm.manifest.json
    mv -f /data/etc/config/addon-policy/hmm.image-icon.new /data/etc/config/addon-policy/hmm.image-icon
else
    rm -f /data/etc/config/addon-policy/hmm.manifest.json.new /data/etc/config/addon-policy/hmm.image-icon.new
    log "warning: the Homematic Manager's add-on entry could not be written (it will not be in the Addons menu)"
fi
# the package's hmm.cfg (the openccu-lite variant), without the CONFIG_URL: it names settings.cgi
cat >/data/etc/config/hm_addons.cfg <<'CFG'
hmm {CONFIG_DESCRIPTION {de {<li>Ger&auml;te, Direktverkn&uuml;pfungen und Parameter konfigurieren</li>} en {<li>Configure devices, direct links and parameters</li>}} ID hmm CONFIG_NAME {Homematic Manager}}
CFG
/usr/bin/occulited -lighttpd-dropins >/dev/null 2>&1 || true

mode_note=
[ "$radio_mode" != shared ] || mode_note=", radio mode shared"
log "ready: uid $uid, HTTP port $http_port, classic RPC $classic, login $auth, radio $radio$mode_note, data in /data"
