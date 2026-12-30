// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Dirk Tostmann <tostmann@gmail.com> and contributors (bmcond)
// Copyright (C) 2025 Alexander Reinert (piVCCU)

// Package prio raises the scheduling priority of the I/O threads as far as the container engine
// allows, without capabilities (spec section 15, D-27). The order is: SCHED_FIFO when
// RLIMIT_RTPRIO allows it, then a lower nice value when RLIMIT_NICE allows it, then nothing.
// It never fails: a refusal is logged once and the bridge runs on at nice 0.
package prio

import (
	"fmt"
	"runtime"

	"rfbridge/internal/logx"
)

// Linux resource numbers (the syscall package does not define them).
const (
	RLimitNice   = 13
	RLimitRTPrio = 14
)

// SchedFIFO is the Linux policy number of SCHED_FIFO.
const SchedFIFO = 1

const rlimInfinity = ^uint64(0)

// Config says what the user asks for. RTPrio 0 switches the real-time attempt off. Nice is the
// wanted nice value (-20 asks for as low as the limit allows); a value of 0 or more asks for none.
type Config struct {
	RTPrio int
	Nice   int
}

// Sys is the system interface. The set calls act on the calling OS thread (Linux pid 0 means the
// calling thread), so the caller must hold the thread with runtime.LockOSThread.
type Sys interface {
	Rlimit(resource int) (soft uint64, err error)
	SetScheduler(policy, priority int) error
	SetNice(nice int) error
}

// Mode is what was granted.
type Mode int

const (
	None Mode = iota
	FIFO
	Nice
)

// Plan is the outcome of Apply. Thread applies it to further threads.
type Plan struct {
	Mode   Mode
	RTPrio int
	Nice   int
}

func (p Plan) String() string {
	switch p.Mode {
	case FIFO:
		return fmt.Sprintf("SCHED_FIFO %d", p.RTPrio)
	case Nice:
		return fmt.Sprintf("nice %d", p.Nice)
	}
	return "nice 0"
}

// Apply probes what the process is allowed and logs the result. The probe runs on its own OS
// thread, which ends with it, so no other goroutine inherits the changed priority.
func Apply(cfg Config, sys Sys, log *logx.Logger) Plan {
	out := make(chan Plan, 1)
	go func() {
		runtime.LockOSThread() // never unlocked: the thread ends with this goroutine
		out <- apply(cfg, sys, log)
	}()
	return <-out
}

func apply(cfg Config, sys Sys, log *logx.Logger) Plan {
	rtLimit, rtErr := sys.Rlimit(RLimitRTPrio)
	niceLimit, niceErr := sys.Rlimit(RLimitNice)
	if rtErr != nil {
		log.Debugf("priority: getrlimit RTPRIO: %v", rtErr)
		rtLimit = 0
	}
	if niceErr != nil {
		log.Debugf("priority: getrlimit NICE: %v", niceErr)
		niceLimit = 0
	}
	if rtLimit == rlimInfinity || rtLimit > 99 {
		rtLimit = 99
	}
	if niceLimit == rlimInfinity || niceLimit > 40 {
		niceLimit = 40
	}

	if cfg.RTPrio > 0 && rtLimit > 0 {
		p := cfg.RTPrio
		if uint64(p) > rtLimit {
			p = int(rtLimit)
		}
		if err := sys.SetScheduler(SchedFIFO, p); err == nil {
			plan := Plan{Mode: FIFO, RTPrio: p}
			log.Infof("priority: %s", plan)
			return plan
		} else {
			log.Debugf("priority: sched_setscheduler FIFO %d: %v", p, err)
		}
	}

	// RLIMIT_NICE: a soft limit L allows nice values down to 20-L.
	if niceLimit > 0 && cfg.Nice < 0 {
		lowest := 20 - int(niceLimit)
		n := cfg.Nice
		if n < lowest {
			n = lowest
		}
		if n < 0 {
			if err := sys.SetNice(n); err == nil {
				plan := Plan{Mode: Nice, Nice: n}
				log.Infof("priority: %s", plan)
				return plan
			} else {
				log.Debugf("priority: setpriority %d: %v", n, err)
			}
		}
	}

	log.Infof("priority: not granted (RLIMIT_RTPRIO=%d, RLIMIT_NICE=%d), running at nice 0", rtLimit, niceLimit)
	return Plan{Mode: None}
}

// Thread applies the plan to the calling OS thread. Failure is not an error for the bridge.
func (p Plan) Thread(sys Sys) error {
	switch p.Mode {
	case FIFO:
		return sys.SetScheduler(SchedFIFO, p.RTPrio)
	case Nice:
		return sys.SetNice(p.Nice)
	}
	return nil
}

// Pin locks the calling goroutine to its OS thread and applies the plan to it. The goroutine must
// not unlock: when it returns, the thread ends and the changed priority goes with it. Threads that
// Go creates by itself keep the default priority.
func Pin(p Plan, sys Sys) {
	if p.Mode == None {
		return
	}
	runtime.LockOSThread()
	_ = p.Thread(sys)
}
