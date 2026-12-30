// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Dirk Tostmann <tostmann@gmail.com> and contributors (bmcond)
// Copyright (C) 2025 Alexander Reinert (piVCCU)

package clock

import (
	"sync"
	"time"
)

// Fake is a clock that only moves when Advance is called. It is meant for tests.
type Fake struct {
	mu     sync.Mutex
	now    time.Time
	timers map[*fakeTimer]struct{}
}

type fakeTimer struct {
	f      *Fake
	when   time.Time
	period time.Duration
	c      chan time.Time
}

func (t *fakeTimer) C() <-chan time.Time { return t.c }

func (t *fakeTimer) Stop() {
	t.f.mu.Lock()
	delete(t.f.timers, t)
	t.f.mu.Unlock()
}

// NewFake returns a fake clock that starts at a fixed instant.
func NewFake() *Fake {
	return &Fake{now: time.Unix(1_000_000, 0), timers: map[*fakeTimer]struct{}{}}
}

func (f *Fake) Now() time.Time {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.now
}

func (f *Fake) add(d, period time.Duration) Timer {
	f.mu.Lock()
	defer f.mu.Unlock()
	t := &fakeTimer{f: f, when: f.now.Add(d), period: period, c: make(chan time.Time, 1)}
	f.timers[t] = struct{}{}
	return t
}

func (f *Fake) NewTimer(d time.Duration) Timer  { return f.add(d, 0) }
func (f *Fake) NewTicker(d time.Duration) Timer { return f.add(d, d) }

// Pending returns the number of active timers and tickers.
func (f *Fake) Pending() int {
	f.mu.Lock()
	defer f.mu.Unlock()
	return len(f.timers)
}

// Advance moves the clock forward and fires every timer that expires on the way, in order. A
// ticker fires once per period; a channel holds one tick, so advance in steps of one period.
func (f *Fake) Advance(d time.Duration) {
	f.mu.Lock()
	defer f.mu.Unlock()
	target := f.now.Add(d)
	for {
		var next *fakeTimer
		for t := range f.timers {
			if !t.when.After(target) && (next == nil || t.when.Before(next.when)) {
				next = t
			}
		}
		if next == nil {
			break
		}
		f.now = next.when
		select {
		case next.c <- f.now:
		default:
		}
		if next.period > 0 {
			next.when = next.when.Add(next.period)
		} else {
			delete(f.timers, next)
		}
	}
	f.now = target
}
