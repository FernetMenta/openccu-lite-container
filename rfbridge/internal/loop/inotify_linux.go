// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Dirk Tostmann <tostmann@gmail.com> and contributors (bmcond)
// Copyright (C) 2025 Alexander Reinert (piVCCU)

package loop

import (
	"fmt"
	"os"
	"syscall"
	"unsafe"
)

// watcher reports opens and closes of the slave node through inotify. devpts supports it for
// unprivileged users and inside a container; the kernel generates one IN_OPEN per open and one
// IN_CLOSE_* per released descriptor, also when a client is killed.
type watcher struct {
	f  *os.File
	rc syscall.RawConn
}

const inMask = syscall.IN_OPEN | syscall.IN_CLOSE_WRITE | syscall.IN_CLOSE_NOWRITE

func newWatcher(path string) (*watcher, error) {
	fd, err := syscall.InotifyInit1(syscall.IN_CLOEXEC | syscall.IN_NONBLOCK)
	if err != nil {
		return nil, fmt.Errorf("inotify_init: %w", err)
	}
	if _, err := syscall.InotifyAddWatch(fd, path, inMask); err != nil {
		syscall.Close(fd)
		return nil, fmt.Errorf("inotify_add_watch %s: %w", path, err)
	}
	f := os.NewFile(uintptr(fd), "inotify")
	rc, err := f.SyscallConn()
	if err != nil {
		f.Close()
		return nil, err
	}
	return &watcher{f: f, rc: rc}, nil
}

func (w *watcher) Close() { w.f.Close() }

// event is the part of an inotify event the channel needs.
type event struct {
	open, closed, overflow bool
}

// readEvents reads everything queued on fd (non-blocking) and returns the events.
func readEvents(fd int, buf []byte) []event {
	var out []event
	for {
		n, err := syscall.Read(fd, buf)
		if err == syscall.EINTR {
			continue
		}
		if err != nil || n <= 0 {
			return out
		}
		for off := 0; off+syscall.SizeofInotifyEvent <= n; {
			ev := (*syscall.InotifyEvent)(unsafe.Pointer(&buf[off]))
			off += syscall.SizeofInotifyEvent + int(ev.Len)
			switch {
			case ev.Mask&syscall.IN_Q_OVERFLOW != 0:
				out = append(out, event{overflow: true})
			case ev.Mask&syscall.IN_OPEN != 0:
				out = append(out, event{open: true})
			case ev.Mask&(syscall.IN_CLOSE_WRITE|syscall.IN_CLOSE_NOWRITE) != 0:
				out = append(out, event{closed: true})
			}
		}
	}
}
