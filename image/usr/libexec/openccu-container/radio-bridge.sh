#!/command/with-contenv sh
# shellcheck shell=sh
# The radio bridge (rfbridge: HB-RF-USB-2 or HB-RF-ETH to the PTY /run/openccu/raw-uart). occulited's service list (patch 0003)
# names this service radio-bridge. OPENCCU_RADIO=none (the default) keeps the service down. For a USB module rfbridge detaches
# a kernel driver that holds the interface (--usb-detach, for example piVCCU's hb_rf_usb_2 on the host) and logs it.
here=/usr/libexec/openccu-container
# shellcheck source=lib.sh
. "$here/lib.sh"
spec=${OPENCCU_RADIO:-none}
if [ "$spec" = none ]; then
    log "no radio configured (OPENCCU_RADIO=none), radio bridge not started"
    exec s6-svc -Od .
fi
valid_radio "$spec" || { log "$(radio_error "$spec")"; exit 1; }
set -- --raw-uart=/run/openccu/raw-uart --log-level "$(log_level_for bridge)" \
    --stats-interval "${OPENCCU_RADIO_STATS_INTERVAL:-60}"
[ -z "${OPENCCU_RADIO_LEDS:-}" ] || set -- "$@" --leds "$OPENCCU_RADIO_LEDS"
[ -z "${OPENCCU_RADIO_RTPRIO:-}" ] || set -- "$@" --rt-prio "$OPENCCU_RADIO_RTPRIO"
[ -z "${OPENCCU_RADIO_NICE:-}" ] || set -- "$@" --nice "$OPENCCU_RADIO_NICE"
# shared mode: multimacd's loop master socket and the links of its two slaves (prepare.sh checked the settings)
[ "${OPENCCU_RADIO_MODE:-hmip}" != shared ] || set -- "$@" --loop-socket=/run/openccu/mmd.sock --loop-links=/run/openccu
case $spec in usb:*) set -- "$@" --usb-detach ;; esac
# shellcheck disable=SC2046  # radio_args prints "-U vid:pid" or "-E host:port"
exec "$here/rfbridge" $(radio_args "$spec") "$@"
