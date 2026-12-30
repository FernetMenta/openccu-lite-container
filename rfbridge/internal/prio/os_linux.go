// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Dirk Tostmann <tostmann@gmail.com> and contributors (bmcond)
// Copyright (C) 2025 Alexander Reinert (piVCCU)

package prio

import (
	"syscall"
	"unsafe"
)

// OS is the real system interface.
type OS struct{}

func (OS) Rlimit(resource int) (uint64, error) {
	var r syscall.Rlimit
	if err := syscall.Getrlimit(resource, &r); err != nil {
		return 0, err
	}
	return r.Cur, nil
}

type schedParam struct{ priority int32 }

func (OS) SetScheduler(policy, priority int) error {
	p := schedParam{priority: int32(priority)}
	// pid 0 is the calling thread.
	_, _, e := syscall.RawSyscall(syscall.SYS_SCHED_SETSCHEDULER, 0, uintptr(policy), uintptr(unsafe.Pointer(&p)))
	if e != 0 {
		return e
	}
	return nil
}

func (OS) SetNice(nice int) error {
	// who 0 is the calling thread on Linux.
	return syscall.Setpriority(syscall.PRIO_PROCESS, 0, nice)
}
