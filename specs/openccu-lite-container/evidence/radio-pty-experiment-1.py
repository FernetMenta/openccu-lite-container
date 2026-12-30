import os, select, termios, fcntl, time, errno, sys
def newpty():
    m = os.open("/dev/ptmx", os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
    fcntl.ioctl(m, 0x40045431, b"\0\0\0\0")
    import struct
    n = struct.unpack("I", fcntl.ioctl(m, 0x80045430, b"\0\0\0\0"))[0]
    return m, "/dev/pts/%d" % n
def raw(fd):
    a = termios.tcgetattr(fd); 
    a[0] &= ~(termios.IGNBRK|termios.BRKINT|termios.PARMRK|termios.ISTRIP|termios.INLCR|termios.IGNCR|termios.ICRNL|termios.IXON)
    a[1] &= ~termios.OPOST
    a[2] &= ~(termios.CSIZE|termios.PARENB); a[2] |= termios.CS8
    a[3] &= ~(termios.ECHO|termios.ECHONL|termios.ICANON|termios.ISIG|termios.IEXTEN)
    termios.tcsetattr(fd, termios.TCSANOW, a)
print("python", sys.version.split()[0], os.uname().release)
# 1. no slave ever opened
m, s = newpty()
print("1 poll(master, POLLIN) with slave never opened:", select.select([m], [], [], 0.2)[0] != [])
p = select.poll(); p.register(m, select.POLLIN); print("1 poll events:", p.poll(200))
try: print("1 read:", os.read(m, 10))
except OSError as e: print("1 read error:", errno.errorcode[e.errno])
# 2. own slave fd held, no client
hold = os.open(s, os.O_RDWR | os.O_NOCTTY); raw(hold)
p = select.poll(); p.register(m, select.POLLIN); print("2 holder open, idle poll events:", p.poll(300))
# 3. write to master with holder open and nobody reading the slave
tot = 0
try:
    while True:
        tot += os.write(m, b"x" * 512)
        if tot > 1 << 20: break
except OSError as e: print("3 write error after", tot, "bytes:", errno.errorcode[e.errno])
# 4. client opens later: stale data visible?
c = os.open(s, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
try: print("4 client first read gets", len(os.read(c, 65536)), "stale bytes")
except OSError as e: print("4 client read:", errno.errorcode[e.errno])
# 5. holder closed, client closes -> master hangup
os.close(hold); os.close(c)
p = select.poll(); p.register(m, select.POLLIN); print("5 all slaves closed, poll events:", p.poll(200), "(POLLHUP=%d)" % select.POLLHUP)
try: print("5 read:", os.read(m, 10))
except OSError as e: print("5 read error:", errno.errorcode[e.errno])
# 6. slave raw: all 256 values pass master->slave and back
m2, s2 = newpty(); h2 = os.open(s2, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK); 
data = bytes(range(256))
os.write(m2, data); time.sleep(0.1)
try: out = os.read(h2, 4096)
except OSError as e: out = b""
print("6 default termios, master->slave 256 bytes identical:", out == data, len(out))
raw(h2); os.write(m2, data); time.sleep(0.1); out = os.read(h2, 4096); print("6 after raw: identical:", out == data)
os.write(h2, data); time.sleep(0.1); out = os.read(m2, 4096); print("6 after raw: slave->master identical:", out == data)
# 7. slave owner
print("7 slave owner uid:", os.stat(s2).st_uid, "me:", os.getuid(), "mode %o" % (os.stat(s2).st_mode & 0o777))
