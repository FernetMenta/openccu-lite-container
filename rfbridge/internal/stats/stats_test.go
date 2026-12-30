// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Dirk Tostmann <tostmann@gmail.com> and contributors (bmcond)
// Copyright (C) 2025 Alexander Reinert (piVCCU)

package stats

import (
	"strings"
	"testing"
	"time"
)

func TestLatency(t *testing.T) {
	var l Latency
	if n, _, _, _ := l.Snapshot(); n != 0 {
		t.Fatal("not empty")
	}
	for _, d := range []time.Duration{3 * time.Millisecond, time.Millisecond, 2 * time.Millisecond} {
		l.Observe(d)
	}
	n, min, avg, max := l.Snapshot()
	if n != 3 || min != time.Millisecond || avg != 2*time.Millisecond || max != 3*time.Millisecond {
		t.Fatalf("%d %v %v %v", n, min, avg, max)
	}
}

func TestLine(t *testing.T) {
	c := New()
	c.FramesRx.Add(2)
	c.BytesRx.Add(20)
	c.Handshake.Observe(1500 * time.Microsecond)
	got := c.String()
	for _, want := range []string{"stats frames_rx=2 bytes_rx=20 ", "resets=0", "handshake_us=1500/1500/1500", "urb_us=-"} {
		if !strings.Contains(got, want) {
			t.Errorf("%q lacks %q", got, want)
		}
	}
	if strings.Contains(got, "\n") {
		t.Error("more than one line")
	}
}
func TestLineWithLoop(t *testing.T) {
	c := New()
	if strings.Contains(c.String(), "loop[") {
		t.Fatal("loop counters without loop mode")
	}
	c.Loop = NewLoop()
	c.Loop.Channel("mmd_hmip").Opens.Add(2)
	c.Loop.Channel("mmd_bidcos").ToMMDBytes.Add(7)
	got := c.String()
	i, j := strings.Index(got, "loop[mmd_bidcos]"), strings.Index(got, "loop[mmd_hmip]")
	if i < 0 || j < i || !strings.Contains(got, "to_mmd_bytes=7") || !strings.Contains(got, "opens=2") || strings.Contains(got, "\n") {
		t.Errorf("%q", got)
	}
}
