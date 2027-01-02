#!/command/with-contenv sh
# shellcheck shell=sh
# HmIP server as the unit hmipserver.service runs it (HMIPServer.jar with a radio module, or
# HMServer.jar with virtual devices only when HmIP is "none" in the UI/API). The radio plan is
# made by occulited (`radio run`, `radio prep hmipserver`), in container mode with the PTY of
# the radio bridge as the module. Without a module and without "HmIP: none" the prep step fails on
# purpose, and this script retries every 10 seconds.
umask 077
here=/usr/libexec/openccu-container
# shellcheck source=lib.sh
. "$here/lib.sh"
OCCULITED_CONTAINER_MODE=1
OCCULITED_HMIP_HEAP_MB=$(hmip_heap_mb "${OPENCCU_HMIP_HEAP_MB:-}")
export OCCULITED_CONTAINER_MODE OCCULITED_HMIP_HEAP_MB
radio_env
flag=/run/openccu-hmip-waiting
link=/run/openccu/raw-uart
shared=0
if [ "${OPENCCU_RADIO_MODE:-hmip}" = shared ]; then
    shared=1
    # shared mode: multimacd.sh makes the radio plan and holds the PTY; wait until it says ready
    n=0
    while :; do
        case $(cat /run/openccu/multimacd.state 2>/dev/null) in ready | unused) break ;; esac
        if [ "$n" -ge 120 ]; then
            log "hmipserver: multimacd is not ready after 120 s, retrying"
            exit 1
        fi
        sleep 1
        n=$((n + 1))
    done
# The radio detection runs once per start of this service: with a radio, wait for the PTY of the radio bridge.
elif [ "${OPENCCU_RADIO:-none}" != none ]; then
    n=0
    while [ ! -e "$link" ] && [ "$n" -lt 30 ]; do
        sleep 1
        n=$((n + 1))
    done
    [ -e "$link" ] || log "hmipserver: $link is not there after 30 s, continuing without it"
fi
[ "$shared" = 1 ] || /usr/bin/occulited radio run >/dev/null 2>&1 || exit 1
if ! /usr/bin/occulited radio prep hmipserver >/dev/null 2>&1; then
    if [ ! -e "$flag" ]; then
        : >"$flag"
        log "hmipserver waiting for 'HmIP: none' (or a radio module); retrying every 10 s"
    fi
    sleep 10
    exit 1
fi
rm -f "$flag"
# hmipserver checks the session of a group command with http://<regaIp>/api/homematic.cgi, port 80 by default; here the web port is
# OPENCCU_HTTP_PORT (the uid cannot bind 80). `radio prep` writes the file again at every start.
grep -q '^regaIp=' /var/etc/HMServer.conf || echo "regaIp=127.0.0.1:${OPENCCU_HTTP_PORT:-8080}" >>/var/etc/HMServer.conf
JAVA_HOME=/opt/java/
LD_PRELOAD=/usr/lib/openccu-lite/libbindlo.so
BINDLO_PORTS=39292
export JAVA_HOME LD_PRELOAD BINDLO_PORTS
# The env file ($HMIP_JAVA_OPTS with the -Xmx, the rxtx port option, the module's node) is not
# shell syntax (unquoted spaces), so read it line by line.
# shellcheck disable=SC2034  # v is read through eval
while IFS='=' read -r k v; do
    case $k in
        HMIP_JAVA_OPTS | HMIP_CLASSPATH | HMIP_CLASS | HMIP_ARGS) eval "$k=\$v" ;;
    esac
done </run/occulite/radio/hmipserver.env
# The helper must not outlive the service: s6-overlay's last stage waits for every process, and a `radio ready` that blocks
# (seen when the container stops for a restore while HMIPServer starts) kept the container from exiting. So each call has a
# time limit and the loop ends when the java process ($$ after the exec) is gone.
(
    sleep 3
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        kill -0 $$ 2>/dev/null || exit 0
        timeout 10 /usr/bin/occulited radio ready hmipserver >/dev/null 2>&1 && break
        sleep 2
    done
) &
# nrjavaserial unpacks its native library into java.io.tmpdir and loads it from there. Docker
# mounts a tmpfs /tmp noexec ("failed to map segment from shared object", the serial
# port then does not exist); /run is mounted exec for s6 anyway.
tmpdir=/run/openccu/java-tmp
mkdir -p "$tmpdir"
# shellcheck disable=SC2086
exec nice -n 3 /opt/java/bin/java $HMIP_JAVA_OPTS -Djava.io.tmpdir="$tmpdir" -Dlog4j.configurationFile=file:///var/etc/log4j2.xml \
    -Dfile.encoding=ISO-8859-1 -cp "$HMIP_CLASSPATH" "$HMIP_CLASS" $HMIP_ARGS
