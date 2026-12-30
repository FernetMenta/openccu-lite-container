// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Dirk Tostmann <tostmann@gmail.com> and contributors (bmcond)
// Copyright (C) 2025 Alexander Reinert (piVCCU)

// Package clock puts time behind an interface so the session and supervisor logic can be tested
// with a fake clock.
package clock

import "time"

// Timer is a one-shot timer or a ticker.
type Timer interface {
	C() <-chan time.Time
	Stop()
}

// Clock is the time source of the bridge.
type Clock interface {
	Now() time.Time
	NewTimer(d time.Duration) Timer
	NewTicker(d time.Duration) Timer
}

// Real is the system clock (monotonic through time.Now).
type Real struct{}

type realTimer struct{ t *time.Timer }

func (r realTimer) C() <-chan time.Time { return r.t.C }
func (r realTimer) Stop()               { r.t.Stop() }

type realTicker struct{ t *time.Ticker }

func (r realTicker) C() <-chan time.Time { return r.t.C }
func (r realTicker) Stop()               { r.t.Stop() }

func (Real) Now() time.Time                  { return time.Now() }
func (Real) NewTimer(d time.Duration) Timer  { return realTimer{time.NewTimer(d)} }
func (Real) NewTicker(d time.Duration) Timer { return realTicker{time.NewTicker(d)} }
