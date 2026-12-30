# Evidence: PTY behaviour on Linux (for .kiro/specs/openccu-lite-container/designs/radio-protocol.md, section 4)
Run 2026-12-28 on the development host (Linux 7.0.0-48-generic, Python 3.14.4, uid 1000, no root,
no container). Scripts: `radio-pty-experiment-1.py` (steps 1 to 5 and 7; its step 6 is wrong and
hung, ignore it) and `radio-pty-experiment-2.py` (step 6 redone; it loads the helper functions
from experiment 1). They use only `/dev/ptmx`, `TIOCGPTN` and `TIOCSPTLCK` (ioctl_tty(2)), no
bmcond code and no GPL source.
| Step | Setup | Observed |
| --- | --- | --- |
| 1 | master open, slave never opened | `poll` reports nothing, `read` gives `EAGAIN` (master non-blocking) |
| 2 | bridge-side process holds the slave open, no client | `poll(POLLIN)` on the master stays quiet for 300 ms |
| 3 | holder open, nothing reads the slave, 512-byte writes to the master | `EAGAIN` after 20 480 bytes |
| 4 | a client opens the slave afterwards (non-canonical read) | its first read returns 4 095 of the bytes written before it opened |
| 5 | every slave fd closed after having been open | `poll` returns `POLLHUP` (16) at once, `read` returns `EIO` (a loop on this is a busy loop) |
| 6 | 256 byte values, slave termios default (cooked) | master to slave: 0 bytes arrive (line discipline waits for a newline); slave to master: 491 bytes, not identical (output processing) |
| 6 | same after the slave is set raw | both directions identical, 256 of 256 bytes |
| 7 | slave node after `TIOCSPTLCK` unlock, no `grantpt` call | owner uid 1000 (the caller), mode 0600 |
Consequences used in the spec: a bridge-held slave descriptor avoids step 5 (no hang-up state, so no
spin), the slave must be set raw by the bridge, data for a PTY with no reader is lost after about
20 KiB, and data written before the first client opens is delivered to that client.
