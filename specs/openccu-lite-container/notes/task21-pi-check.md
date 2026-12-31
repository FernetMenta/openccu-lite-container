# Task 21: jemalloc check on the Pi 5 (next window)
From the Task 21 report (2026-12-31). Image with Task 21: `3.1.0-rc.0-dev-r4`.
1. Start the arm64 image on the Pi 5 (16 KiB kernel: `getconf PAGESIZE` on the host = 16384) with a radio and the Manager running, defaults.
2. Start log has `openccu: memory: MALLOC_ARENA_MAX=2, jemalloc in the Homematic Manager`; no `Unsupported system page size` in `podman logs`.
3. `podman exec <c> sh -c 'for p in /proc/[0-9]*; do tr "\0" " " <$p/cmdline | grep -q "^/opt/hmm/bin/node" && grep -c libjemalloc $p/maps && tr "\0" "\n" <$p/environ | grep ^MALLOC_ARENA_MAX; done'` gives a number above 0 and `MALLOC_ARENA_MAX=2`.
4. The Manager page `/addons/hmm/` opens and works for a few minutes (device list, a parameter read); it must not crash-loop (`s6` restarts would show in `/log/hmm`).
5. HMIPServer (java): `MALLOC_ARENA_MAX=2` in its environment, no jemalloc in its maps.
6. Later, as the task text says: compare HMIPServer's RSS over a few days with and without jemalloc before it gets jemalloc.
