# Patches for the eQ-3 sources (OpenCCU-Base)
The eQ-3 daemons (`rfd`, `hs485d`, `multimacd`, `crypttool`, `eq3configcmd`) and the libraries are built from the
tag `EQ3_BASE_VERSION` of OpenCCU-Base (`EQ3_BASE_REPO`, commit `EQ3_BASE_COMMIT`), both derived from the openccu-lite version at build time (`docs/building.md`, "How the inputs are derived"). The sources are
under the HomeMatic Software License 2.0 (HMSL 2.0). Clause 3.2 allows modified versions if the modifications are
published; this directory is the place for them. Rules:
* One patch per change, `git format-patch` style, applied in file name order with `patch -p1` by the build; the build fails on a reject.
* Each patch states the reason and the file it changes at the top of its message. The patches are shipped in the image
  next to the source offer.
* The one change to a configuration template (`Legacy.RemoveUnreachableClients`) is not a source patch and lives in
  `patches/eq3-config/` (added by the build step that uses it).

| Patch | File | What and why |
| --- | --- | --- |
| `0001-multimacd-loop-master-over-a-unix-socket.patch` | `src/multimacd/UpstreamCharConnection.cpp`, `.h` | `Loop Master Device = unix:<path>` connects to a user-space loop master over an AF_UNIX SOCK_SEQPACKET socket instead of opening `/dev/eq3loop`. A container cannot load the kernel module `eq3_char_loop`. The default and the device data path are unchanged. The wire format is in the message of the patch. |
| `0002-multimacd-real-time-priorities-within-RLIMIT_RTPRIO.patch` | `src/multimacd/Sysutils.cpp` | multimacd asks for the SCHED_RR priorities 99 downwards. Without `CAP_SYS_NICE` and with a lower `RLIMIT_RTPRIO` the call fails and multimacd runs without real-time priority. After `EPERM` the patch takes the limit as the top priority and keeps the distance of each thread (limit 10: 10, 8, 7, 5, 1). Nothing changes when the first attempt works. |

Both patches are meant for a pull request to OpenCCU/OpenCCU-Base after the hardware test.
