// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Dirk Tostmann <tostmann@gmail.com> and contributors (bmcond)
// Copyright (C) 2025 Alexander Reinert (piVCCU)

// Package stats holds the counters of the bridge. "rx" is radio to PTY, "tx" is PTY to radio.
package stats

import (
	"fmt"
	"sort"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

// Latency keeps minimum, sum and maximum of observed durations.
type Latency struct {
	mu            sync.Mutex
	n             uint64
	min, max, sum time.Duration
}

func (l *Latency) Observe(d time.Duration) {
	l.mu.Lock()
	if l.n == 0 || d < l.min {
		l.min = d
	}
	if d > l.max {
		l.max = d
	}
	l.n++
	l.sum += d
	l.mu.Unlock()
}

// Snapshot returns the number of observations and min, average and max.
func (l *Latency) Snapshot() (n uint64, min, avg, max time.Duration) {
	l.mu.Lock()
	defer l.mu.Unlock()
	if l.n == 0 {
		return 0, 0, 0, 0
	}
	return l.n, l.min, l.sum / time.Duration(l.n), l.max
}

func (l *Latency) format() string {
	n, min, avg, max := l.Snapshot()
	if n == 0 {
		return "-"
	}
	return fmt.Sprintf("%d/%d/%d", min.Microseconds(), avg.Microseconds(), max.Microseconds())
}

// Counters are updated with atomic operations from any goroutine.
type Counters struct {
	FramesRx   atomic.Uint64 // transfers radio to PTY (datagrams or URBs)
	BytesRx    atomic.Uint64
	FramesTx   atomic.Uint64 // transfers PTY to radio
	BytesTx    atomic.Uint64
	Resets     atomic.Uint64 // module resets sent
	Reconnects atomic.Uint64 // transport reopened after a loss
	Errors     atomic.Uint64
	Drops      atomic.Uint64 // writes that lost data (PTY full, transport down)
	DropBytes  atomic.Uint64
	Bad        atomic.Uint64 // datagrams dropped: too short, bad CRC

	Handshake Latency // ETH handshake round trip
	URB       Latency // USB URB round trip
	Loop      *Loop   // set when the loop endpoint is on; nil otherwise
}

// LoopChan counts one loop channel (one slave device, for example mmd_hmip). "to_mmd" is slave
// to multimacd, "to_slave" is multimacd to slave. The counters live on after the channel ends.
type LoopChan struct {
	ToMMDFrames   atomic.Uint64
	ToMMDBytes    atomic.Uint64
	ToSlaveFrames atomic.Uint64
	ToSlaveBytes  atomic.Uint64
	Opens         atomic.Uint64 // slave 0 to 1 transitions
	Closes        atomic.Uint64 // slave 1 to 0 transitions
	Drops         atomic.Uint64 // writes to the slave that lost data (PTY full)
	DropBytes     atomic.Uint64
	Errors        atomic.Uint64 // protocol and I/O errors that ended a connection
}

// Loop is the set of loop channels by name.
type Loop struct {
	mu sync.Mutex
	ch map[string]*LoopChan
}

func NewLoop() *Loop { return &Loop{ch: map[string]*LoopChan{}} }

// Channel returns the counters of the named channel, created on first use.
func (l *Loop) Channel(name string) *LoopChan {
	l.mu.Lock()
	defer l.mu.Unlock()
	c := l.ch[name]
	if c == nil {
		c = &LoopChan{}
		l.ch[name] = c
	}
	return c
}

// String is one "loop[name] ..." group per channel, sorted by name, separated by a space.
func (l *Loop) String() string {
	l.mu.Lock()
	names := make([]string, 0, len(l.ch))
	for n := range l.ch {
		names = append(names, n)
	}
	l.mu.Unlock()
	sort.Strings(names)
	parts := make([]string, 0, len(names))
	for _, n := range names {
		c := l.Channel(n)
		parts = append(parts, fmt.Sprintf("loop[%s] to_mmd_frames=%d to_mmd_bytes=%d to_slave_frames=%d to_slave_bytes=%d opens=%d closes=%d drops=%d drop_bytes=%d errors=%d",
			n, c.ToMMDFrames.Load(), c.ToMMDBytes.Load(), c.ToSlaveFrames.Load(), c.ToSlaveBytes.Load(),
			c.Opens.Load(), c.Closes.Load(), c.Drops.Load(), c.DropBytes.Load(), c.Errors.Load()))
	}
	return strings.Join(parts, " ")
}

func New() *Counters { return &Counters{} }

// String is the "stats ..." line. The two latencies are min/avg/max in microseconds, "-" without data.
func (c *Counters) String() string {
	var b strings.Builder
	fmt.Fprintf(&b, "stats frames_rx=%d bytes_rx=%d frames_tx=%d bytes_tx=%d resets=%d reconnects=%d errors=%d drops=%d drop_bytes=%d bad=%d",
		c.FramesRx.Load(), c.BytesRx.Load(), c.FramesTx.Load(), c.BytesTx.Load(), c.Resets.Load(),
		c.Reconnects.Load(), c.Errors.Load(), c.Drops.Load(), c.DropBytes.Load(), c.Bad.Load())
	fmt.Fprintf(&b, " handshake_us=%s urb_us=%s", c.Handshake.format(), c.URB.format())
	if c.Loop != nil {
		if l := c.Loop.String(); l != "" {
			b.WriteString(" " + l)
		}
	}
	return b.String()
}
