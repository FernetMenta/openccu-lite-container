// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Dirk Tostmann <tostmann@gmail.com> and contributors (bmcond)
// Copyright (C) 2025 Alexander Reinert (piVCCU)

// Package pty is the pseudo terminal shim (spec section 4). The master is non-blocking and read
// through the runtime poller, so an idle bridge sleeps in the kernel. The bridge keeps one slave
// descriptor open from creation until exit (P-04), so the master never reports hang-up and never
// spins when clients close the slave.
package pty

import (
	"errors"
	"fmt"
	"os"
	"strconv"
	"syscall"
	"unsafe"
)

// ErrNotLink is returned when the link path exists and is not a symbolic link (P-06).
var ErrNotLink = errors.New("path exists and is not a symlink")

// PTY is a master with its raw slave and the link to the slave.
type PTY struct {
	master *os.File
	slave  *os.File
	name   string // /dev/pts/N
	link   string
}

// Linux ioctl numbers, the same on amd64 and arm64.
const (
	tiocGPTN   = 0x80045430
	tiocSPTLCK = 0x40045431
	tcflsh     = 0x540B
)

func ioctl(fd uintptr, req uintptr, arg unsafe.Pointer) error {
	if _, _, e := syscall.Syscall(syscall.SYS_IOCTL, fd, req, uintptr(arg)); e != 0 {
		return e
	}
	return nil
}

// Open creates the PTY, sets the slave raw (P-03), opens the slave as holder (P-04) and creates
// the link at path (P-06), in this order. An existing symlink is replaced; any other file is
// refused with ErrNotLink.
func Open(link string) (*PTY, error) {
	fd, err := syscall.Open("/dev/ptmx", syscall.O_RDWR|syscall.O_NOCTTY|syscall.O_NONBLOCK|syscall.O_CLOEXEC, 0)
	if err != nil {
		return nil, fmt.Errorf("open /dev/ptmx: %w", err)
	}
	master := os.NewFile(uintptr(fd), "/dev/ptmx") // non-blocking: the file joins the poller
	fail := func(err error) (*PTY, error) {
		master.Close()
		return nil, err
	}
	var unlock int32
	if err := ioctl(master.Fd(), tiocSPTLCK, unsafe.Pointer(&unlock)); err != nil {
		return fail(fmt.Errorf("unlock pty (TIOCSPTLCK): %w", err))
	}
	var n uint32
	if err := ioctl(master.Fd(), tiocGPTN, unsafe.Pointer(&n)); err != nil {
		return fail(fmt.Errorf("pty number (TIOCGPTN): %w", err))
	}
	name := "/dev/pts/" + strconv.FormatUint(uint64(n), 10)
	sfd, err := syscall.Open(name, syscall.O_RDWR|syscall.O_NOCTTY|syscall.O_CLOEXEC, 0)
	if err != nil {
		return fail(fmt.Errorf("open %s: %w", name, err))
	}
	slave := os.NewFile(uintptr(sfd), name)
	if err := setRaw(slave.Fd()); err != nil {
		slave.Close()
		return fail(fmt.Errorf("raw mode of %s: %w", name, err))
	}
	if err := makeLink(link, name); err != nil {
		slave.Close()
		return fail(err)
	}
	return &PTY{master: master, slave: slave, name: name, link: link}, nil
}

// setRaw switches the slave to raw: no input or output processing, 8 bits, no echo, no signals,
// no canonical mode (P-03). It needs the Termios struct of the syscall package.
func setRaw(fd uintptr) error {
	var t syscall.Termios
	if err := ioctl(fd, syscall.TCGETS, unsafe.Pointer(&t)); err != nil {
		return err
	}
	t.Iflag &^= syscall.IGNBRK | syscall.BRKINT | syscall.PARMRK | syscall.ISTRIP | syscall.INLCR |
		syscall.IGNCR | syscall.ICRNL | syscall.IXON | syscall.IXOFF | syscall.IXANY
	t.Oflag &^= syscall.OPOST
	t.Lflag &^= syscall.ECHO | syscall.ECHONL | syscall.ICANON | syscall.ISIG | syscall.IEXTEN
	t.Cflag &^= syscall.CSIZE | syscall.PARENB
	t.Cflag |= syscall.CS8 | syscall.CREAD | syscall.CLOCAL
	t.Cc[syscall.VMIN] = 1
	t.Cc[syscall.VTIME] = 0
	return ioctl(fd, syscall.TCSETS, unsafe.Pointer(&t))
}

func makeLink(link, target string) error {
	fi, err := os.Lstat(link)
	switch {
	case err == nil:
		if fi.Mode()&os.ModeSymlink == 0 {
			return fmt.Errorf("%s: %w", link, ErrNotLink)
		}
		if err := os.Remove(link); err != nil {
			return fmt.Errorf("remove old link: %w", err)
		}
	case !errors.Is(err, os.ErrNotExist):
		return fmt.Errorf("stat %s: %w", link, err)
	}
	if err := os.Symlink(target, link); err != nil {
		return fmt.Errorf("create link: %w", err)
	}
	return nil
}

// SlaveName is the path of the slave, /dev/pts/N.
func (p *PTY) SlaveName() string { return p.name }

// Read reads bytes that a client wrote to the slave. It sleeps in the poller while there are none.
// After Close it returns an error for which errors.Is(err, os.ErrClosed) holds.
func (p *PTY) Read(b []byte) (int, error) { return p.master.Read(b) }

// Write sends b to the slave side. It never waits: when the PTY buffer is full (about 20 KiB with
// no reader, P-07) the rest is dropped and reported in dropped. err is set for other failures.
func (p *PTY) Write(b []byte) (written, dropped int, err error) {
	rc, err := p.master.SyscallConn()
	if err != nil {
		return 0, len(b), err
	}
	var werr error
	cerr := rc.Write(func(fd uintptr) bool {
		for len(b) > 0 {
			n, e := syscall.Write(int(fd), b)
			if n > 0 {
				written += n
				b = b[n:]
				continue
			}
			if e == syscall.EINTR {
				continue
			}
			if e == syscall.EAGAIN {
				dropped = len(b)
			} else {
				werr = e
				dropped = len(b)
			}
			break
		}
		return true // done: never wait for the descriptor to become writable
	})
	if werr == nil {
		werr = cerr
		if cerr != nil {
			dropped = len(b)
		}
	}
	return written, dropped, werr
}

// FlushToSlave discards the bytes that were written to the slave side and not yet read by a client
// (TCIFLUSH on the slave). The loop endpoint does it when a slave is opened (eq3_char_loop resets
// its master-to-slave buffer at the same moment). The pty driver also drops the bytes that are on
// their way to the master at that instant (not yet handed to the line discipline, a few
// microseconds after the write), so a client that writes in the same instant as it opens can lose
// its first bytes.
func (p *PTY) FlushToSlave() error {
	return ioctl(p.slave.Fd(), tcflsh, nil) // the argument is the queue selector 0 (TCIFLUSH), by value
}

// Close removes the link (when it still points at our slave), closes the master and the holder.
func (p *PTY) Close() error {
	if t, err := os.Readlink(p.link); err == nil && t == p.name {
		os.Remove(p.link)
	}
	err := p.master.Close()
	if e := p.slave.Close(); err == nil {
		err = e
	}
	return err
}
