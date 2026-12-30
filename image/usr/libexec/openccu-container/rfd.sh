#!/command/with-contenv sh
# shellcheck shell=sh
# rfd (BidCos-RF) for the shared mode (OPENCCU_RADIO_MODE=shared), on the slave link multimacd offers. In HmIP-only mode
# the service stays down. The radio plan is made by multimacd.sh; this script only prepares rfd's own files.
umask 077
here=/usr/libexec/openccu-container
# shellcheck source=lib.sh
. "$here/lib.sh"
[ "${OPENCCU_RADIO_MODE:-hmip}" = shared ] || exec s6-svc -Od .
OCCULITED_CONTAINER_MODE=1
OCCULITED_RADIO_SHARED=1
OCCULITED_RADIO_CARRIER=$(radio_carrier "${OPENCCU_RADIO:-none}")
export OCCULITED_CONTAINER_MODE OCCULITED_RADIO_SHARED OCCULITED_RADIO_CARRIER
n=0
while :; do
    case $(cat /run/openccu/multimacd.state 2>/dev/null) in ready | unused) break ;; esac
    if [ "$n" -ge 120 ]; then
        log "rfd: multimacd is not ready after 120 s, retrying"
        exit 1
    fi
    sleep 1
    n=$((n + 1))
done
if ! /usr/bin/occulited radio prep rfd >/dev/null 2>&1; then
    log "rfd: occulited radio prep rfd failed, retrying in 10 s"
    sleep 10
    exit 1
fi
if [ ! -e /run/occulite/radio/rfd.enabled ]; then
    log "rfd not needed: BidCos-RF is not on the radio module"
    exec s6-svc -Od .
fi
LOGLEVEL_RFD=1
while IFS='=' read -r k v; do
    [ "$k" != LOGLEVEL_RFD ] || LOGLEVEL_RFD=$v
done </run/occulite/radio/rfd.env
# -c: log to the console (stderr, which s6-log collects) whatever "Log Destination" in rfd.conf says (the appliance's templates say Syslog).
# The level is LOGLEVEL_RFD of /etc/config/syslog: 5 (the default of the templates) logs errors only.
log "rfd: starting, log level $LOGLEVEL_RFD (1 debug, 2 info, 4 warning, 5 error)"
exec nice -n 2 /usr/bin/rfd -f /var/etc/rfd.conf -c -l "$LOGLEVEL_RFD"
