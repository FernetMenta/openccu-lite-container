#!/bin/sh
# Container entrypoint, runs as the container uid before s6-overlay's /init.
# The container runs on the engine's normal writable layer. That layer keeps /run, /var and /tmp across a
# restart of the same container (restart policy, the restart after a restore, podman restart), so the runtime
# state of the previous run is removed here and every start behaves like a fresh one. Left behind, it breaks
# s6-overlay (its preinit and s6-rc-init fail when /run/s6, /run/s6-rc, /run/service or /run/s6-linux-init-container-results
# exist) and the services (stale PTY link, sockets, PID and lock files, API tokens, the generated configuration in /var/etc).
# Everything the services need is created again by init-prepare. /data and /log are never touched. The dpkg database
# under /var/lib/dpkg belongs to the image and stays; the engine's marker files /run/.containerenv and /.dockerenv stay too.
# Then s6-overlay's preinit insists that /var/run is a link to /run and cannot always create it, so do that here, then
# hand over to /init.
set -eu
# The first line of the log: the image tag and the component versions (banner.sh).
. /usr/libexec/openccu-container/banner.sh
image_banner
if [ "$(id -u)" = 0 ]; then
    echo "openccu: refusing to run as root (uid 0). Start the container with --user 1000:1000 (or runAsUser)." >&2
    exit 1
fi
if ! [ -w /run ] || ! [ -w /var ]; then
    echo "openccu: /run and /var must be writable by uid $(id -u), but are not. Check the volumes mounted over them and the container's" >&2
    echo "openccu: security settings (the normal writable layer is expected, no read-only root filesystem)." >&2
    exit 1
fi
# Directories without write permission would stop rm: make the tree of the previous run removable first.
chmod -R u+rwX /run /var /tmp 2>/dev/null || true
find /run -mindepth 1 -maxdepth 1 ! -name .containerenv -exec rm -rf {} + 2>/dev/null || true
find /tmp -mindepth 1 -maxdepth 1 -exec rm -rf {} + 2>/dev/null || true
find /var -mindepth 1 -maxdepth 1 ! -name lib -exec rm -rf {} + 2>/dev/null || true
find /var/lib -mindepth 1 -maxdepth 1 ! -name dpkg -exec rm -rf {} + 2>/dev/null || true
if ! ln -sfn /run /var/run 2>/dev/null; then
    echo "openccu: /var/run could not be created: /var is not writable by uid $(id -u). /run and /var must be writable." >&2
    exit 1
fi
# Cap the glibc malloc arenas of every process of the container (s6 hands this environment to the services). Default 2;
# an empty OPENCCU_MALLOC_ARENA_MAX leaves glibc's default. init-prepare checks the value and stops the container if it is bad.
if [ -n "${OPENCCU_MALLOC_ARENA_MAX-2}" ]; then
    MALLOC_ARENA_MAX=${OPENCCU_MALLOC_ARENA_MAX-2}
    export MALLOC_ARENA_MAX
fi
exec /init "$@"
