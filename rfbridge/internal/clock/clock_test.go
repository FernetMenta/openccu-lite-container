// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Dirk Tostmann <tostmann@gmail.com> and contributors (bmcond)
// Copyright (C) 2025 Alexander Reinert (piVCCU)

package clock

import (
	"testing"
	"time"
)

func TestFakeFiresInOrder(t *testing.T) {
	f := NewFake()
	start := f.Now()
	a := f.NewTimer(2 * time.Second)
	b := f.NewTicker(time.Second)
	f.Advance(time.Second)
	select {
	case <-b.C():
	default:
		t.Fatal("ticker did not fire")
	}
	select {
	case <-a.C():
		t.Fatal("timer fired early")
	default:
	}
	f.Advance(time.Second)
	select {
	case <-a.C():
	default:
		t.Fatal("timer did not fire")
	}
	if f.Pending() != 1 {
		t.Fatalf("pending %d, want the ticker only", f.Pending())
	}
	b.Stop()
	if f.Pending() != 0 || f.Now().Sub(start) != 2*time.Second {
		t.Fatalf("pending %d now +%v", f.Pending(), f.Now().Sub(start))
	}
}
