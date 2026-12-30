#!/command/with-contenv sh
# shellcheck shell=sh
# occulited in container mode: no privilege helper, no firewall, services through s6. Runs as the
# container uid; logs to stderr (the log service of s6 takes it into /log/occulited). occulited has no
# log level setting, so OPENCCU_LOG_LEVEL does not change it.
umask 077
here=/usr/libexec/openccu-container
# shellcheck source=lib.sh
. "$here/lib.sh"
OCCULITED_HMIP_HEAP_MB=$(hmip_heap_mb "${OPENCCU_HMIP_HEAP_MB:-}")
# The environment spelling as well: the children occulited starts itself (occulited -backup create
# and deliver for "back up now") do not get the daemon flags.
OCCULITED_CONTAINER_MODE=1
OCCULITED_RADIO_CARRIER=$(radio_carrier "${OPENCCU_RADIO:-none}")
export OCCULITED_HMIP_HEAP_MB OCCULITED_CONTAINER_MODE OCCULITED_RADIO_CARRIER
# the shared mode adds the s6 services multimacd and rfd to the ones occulited may stop and start
if [ "${OPENCCU_RADIO_MODE:-hmip}" = shared ]; then
    OCCULITED_RADIO_SHARED=1
    export OCCULITED_RADIO_SHARED
fi
set -- --container-mode --config /usr/local/etc/occulite/occulited.json \
    --session-dir /run/occulite/sessions --log text
if [ -n "${OPENCCU_LOCAL_NETWORKS:-}" ]; then
    set -- "$@" --local-networks "$OPENCCU_LOCAL_NETWORKS"
fi
# OPENCCU_AUTH decides at every start, in both directions (unset is on): off runs without a login and
# leaves occulited.json as it is, on makes an auth.mode off in that file local (the login is on).
if [ "${OPENCCU_AUTH:-on}" = off ]; then
    set -- "$@" --auth-off
else
    set -- "$@" --auth-on
fi
exec nice -n 5 /usr/bin/occulited "$@"
