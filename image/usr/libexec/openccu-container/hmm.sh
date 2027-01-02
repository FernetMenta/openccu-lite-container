#!/command/with-contenv sh
# shellcheck shell=sh
# Homematic Manager (/opt/hmm, the official add-on package) as the container uid. Its state is
# /usr/local/hmm (= /data/hmm). The web port reaches it through the lighttpd rule that prepare.sh
# writes (/addons/hmm/ to 127.0.0.1:8090) behind the system's own login; the Manager takes the
# session that the gate hands over (--auth-mode occulite). Its way to the interfaces is lite-rpc on
# the web port with an API token that the Manager reads from /run/occulite/addon-tokens/hmm.api, the
# file an add-on manager would write. There is no add-on manager here, so this script mints the
# token with `occulited token` at every start (docs/adr/0005-homematic-manager.md).
umask 077
here=/usr/libexec/openccu-container
# shellcheck source=lib.sh
. "$here/lib.sh"
port=${OPENCCU_HTTP_PORT:-8080}
state=/usr/local/hmm
tokdir=/run/occulite/addon-tokens
mkdir -p "$state" "$state/cache" /run/hmm "$tokdir"
chmod 0700 "$tokdir"
# --- the token. `occulited token` refuses until the first administrator exists (setup on the
# first visit of the web page), so wait for it; the token of an earlier start is replaced. With
# the login off (OPENCCU_AUTH=off) and no account, nobody is asked to set one up: every caller is
# the administrator then (a token or none), and the system's local token is enough for the Manager.
# With the login off and an account, the real token above is made. The login is switched by a
# container start, which runs this script again.
rm -f "$tokdir/hmm.api"
told=
while :; do
    /usr/bin/occulited token delete hmm >/dev/null 2>&1 || true
    if secret=$(/usr/bin/occulited token hmm --scope rpc:admin --scope meta:read --ip 127.0.0.1 2>/run/hmm/token.err) && [ -n "$secret" ]; then
        break
    fi
    if curl -fs -m 5 "http://127.0.0.1:8183/api/auth/v1/state" | jq -e '.auth_off == true' >/dev/null 2>&1 &&
        secret=$(sed -n 1p /usr/local/etc/occulite/local-token 2>/dev/null) && [ -n "$secret" ]; then
        log "hmm: the login is off and no account exists: the Manager uses the local token (it gets a real token at the next start, after the first administrator exists)"
        break
    fi
    if [ -z "$told" ]; then
        log "hmm: waiting for the first administrator (open the web page and set one up); the Manager starts then"
        told=1
    fi
    sleep 5
done
printf '%s\n' "$secret" >"$tokdir/hmm.api.new"
mv -f "$tokdir/hmm.api.new" "$tokdir/hmm.api"
unset secret
# --- lite-rpc is on the web port (the loopback port 80 of a CCU is not available to this uid):
# the profile names the box's URL
cfg=$state/config.json
url=http://127.0.0.1:$port
if [ -f "$cfg" ]; then
    if jq --arg u "$url" '.connection.metaUrl = $u' "$cfg" >"$cfg.new" 2>/dev/null; then
        mv -f "$cfg.new" "$cfg"
    else
        rm -f "$cfg.new"
        log "hmm: $cfg is not valid JSON, left as it is (the Manager will not find lite-rpc)"
    fi
else
    # a fresh profile: no ReGa in the container (names, rooms and functions come from occulited)
    printf '{"connection":{"metaUrl":"%s","rega":false}}\n' "$url" >"$cfg"
fi
# --- the Manager
# versions: NODE_ICU_DATA and the like, as the package's own rc.d script reads it
[ -f /opt/hmm/versions ] && . /opt/hmm/versions
[ -n "${NODE_ICU_DATA:-}" ] && export ICU_DATA="$NODE_ICU_DATA"
HOME=$state
XDG_CACHE_HOME=$state/cache
XDG_CONFIG_HOME=$state
TMPDIR=/run/hmm
HMM_PORT=8090
# the Manager has error, warn, info and debug: trace becomes debug
HMM_LOG_LEVEL=$(log_level_for hmm)
[ "$HMM_LOG_LEVEL" != trace ] || HMM_LOG_LEVEL=debug
# the token of the Manager's own API socket: random per start, in the environment only (a token the
# Manager generates itself is printed to the log). Browsers get in through the gate's session.
HMM_TOKEN=$(openssl rand -hex 32)
# jemalloc for the Manager only (OPENCCU_USE_JEMALLOC=false opts out; init-prepare checked the value and logged the setting)
if [ "${OPENCCU_USE_JEMALLOC:-true}" = true ] && jemalloc=$(jemalloc_lib); then
    LD_PRELOAD=$jemalloc
    export LD_PRELOAD
fi
export HOME XDG_CACHE_HOME XDG_CONFIG_HOME TMPDIR HMM_PORT HMM_LOG_LEVEL HMM_TOKEN
# the package's memory flags (none switches WebAssembly off, which node's fetch needs)
exec nice -n 10 /opt/hmm/bin/node --max-semi-space-size=1 --optimize-for-size /opt/hmm/app/dist/cli.js \
    --local --ccu "127.0.0.1:$port" --base /addons/hmm --host 127.0.0.1 --no-issue-cookie \
    --auth-mode occulite --occulite-url "$url" --data-dir "$state"
