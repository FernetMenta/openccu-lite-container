#!/command/with-contenv sh
# shellcheck shell=sh
# multimacd for the shared mode (OPENCCU_RADIO_MODE=shared): BidCos-RF and HmIP on the one radio module. It takes the
# PTY of the radio bridge as its coprocessor and the bridge's loop socket as its master, and offers the two slave
# links /run/openccu/mmd_bidcos (rfd) and /run/openccu/mmd_hmip (HMIPServer). In HmIP-only mode the service stays down.
# The radio plan is made here (`occulited radio run`) before multimacd starts, because the probe needs the raw PTY
# and nothing else may hold it. /run/openccu/multimacd.state tells rfd and hmipserver: starting or ready.
umask 077
here=/usr/libexec/openccu-container
# shellcheck source=lib.sh
. "$here/lib.sh"
[ "${OPENCCU_RADIO_MODE:-hmip}" = shared ] || exec s6-svc -Od .
OCCULITED_CONTAINER_MODE=1
export OCCULITED_CONTAINER_MODE
radio_env
state=/run/openccu/multimacd.state
rm -f "$state"
echo starting >"$state"
n=0
while [ ! -e /run/openccu/raw-uart ] || [ ! -S /run/openccu/mmd.sock ]; do
    if [ "$n" -ge 60 ]; then
        log "multimacd: the radio bridge's PTY and loop socket are not there after 60 s, retrying"
        exit 1
    fi
    sleep 1
    n=$((n + 1))
done
if ! /usr/bin/occulited radio run >/dev/null 2>&1; then
    log "multimacd: occulited radio run failed, retrying in 10 s"
    sleep 10
    exit 1
fi
if [ "$(lite_series)" = 3.0.x ]; then
    # occulited 3.0.x makes the plan and multimacd's config itself
    if [ ! -e /run/occulite/radio/multimacd.enabled ]; then
        if jq -e '.hmip != null or .hmrf != null' /run/occulite/radio/plan.json >/dev/null 2>&1; then
            log "multimacd not needed: $(jq -r '.multimacd.reason // "see the radio plan"' /run/occulite/radio/plan.json 2>/dev/null)"
            echo unused >"$state"
            exec s6-svc -Od .
        fi
        log "multimacd: no radio module found yet, retrying in 10 s"
        sleep 10
        exit 1
    fi
    if ! /usr/bin/occulited radio prep multimacd >/dev/null 2>&1; then
        log "multimacd: occulited radio prep multimacd failed, retrying in 10 s"
        sleep 10
        exit 1
    fi
else
    # the coprocessor is the raw PTY of the radio bridge, the loop master its socket; the slave links keep the template's names
    sed -e 's|^Coprocessor Device Path = .*|Coprocessor Device Path = /run/openccu/raw-uart|' \
        -e 's|^Loop Master Device = .*|Loop Master Device = unix:/run/openccu/mmd.sock|' \
        /etc/config_templates/multimacd.conf >/var/etc/multimacd.conf || {
        log "multimacd: /var/etc/multimacd.conf could not be written, retrying in 10 s"
        sleep 10
        exit 1
    }
fi
# the level `occulited radio run` wrote (the Log page changes it); 1 without the file
MULTIMACD_LOGLEVEL=1
while IFS='=' read -r k v; do
    [ "$k" != MULTIMACD_LOGLEVEL ] || MULTIMACD_LOGLEVEL=$v
done 2>/dev/null </run/occulite/radio/multimacd.env
# ready: multimacd wrote its pid to the status file and both slave links exist (the helper ends with this process)
(
    for _ in $(seq 1 120); do
        kill -0 $$ 2>/dev/null || exit 0
        if [ "$(cat /var/status/multimacd.status 2>/dev/null)" = "$$" ] && [ -e /run/openccu/mmd_bidcos ] && [ -e /run/openccu/mmd_hmip ]; then
            echo ready >"$state"
            exit 0
        fi
        sleep 1
    done
) &
exec nice -n 1 /usr/bin/multimacd -f /var/etc/multimacd.conf -c -l "$MULTIMACD_LOGLEVEL"
