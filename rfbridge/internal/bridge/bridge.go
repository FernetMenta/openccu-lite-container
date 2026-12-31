// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Dirk Tostmann <tostmann@gmail.com> and contributors (bmcond)
// Copyright (C) 2025 Alexander Reinert (piVCCU)

// Package bridge is the supervisor (spec section 3): it owns the PTY and one transport, pumps bytes
// both ways, and reopens the transport after a loss (M-04).
package bridge

import (
	"context"
	"encoding/hex"
	"errors"
	"fmt"
	"os"
	"sync"
	"syscall"
	"time"

	"rfbridge/internal/clock"
	"rfbridge/internal/logx"
	"rfbridge/internal/pty"
	"rfbridge/internal/stats"
)

// Transport is one radio link (ETH or USB). Open, Run and Close are called from the supervisor
// goroutine in turn; Write is called from the PTY reader goroutine.
type Transport interface {
	Name() string
	// Open makes one attempt to bring the link up. An error means the attempt failed; the
	// supervisor retries after RetryDelay. It returns early with ctx's error when ctx ends.
	Open(ctx context.Context) error
	// Run serves the open link until ctx ends (nil) or the link is lost (an error). Bytes from the
	// radio go to sink, which does not keep the slice.
	Run(ctx context.Context, sink func([]byte)) error
	// Write sends PTY bytes to the radio and returns how many it took. While the link is down it
	// returns an error and takes nothing (M-03).
	Write(p []byte) (int, error)
	// Close ends the link (best effort goodbye, socket closed). Safe to call repeatedly.
	Close()
	RetryDelay() time.Duration
}

// Config of the supervisor.
type Config struct {
	Link          string // PTY link path
	Transport     Transport
	Clock         clock.Clock // default: system clock
	Log           *logx.Logger
	Stats         *stats.Counters
	StatsInterval time.Duration // 0 switches the periodic stats line off
	Pin           func()        // optional: called first in every I/O goroutine (priority)
	// OnReconnect, when set, is called after the transport came back from a loss, before it is
	// used. The module was reset by then, so whatever talks to it through the PTY is out of
	// step. The callback decides what follows (rfbridge's loop mode ends the process with a
	// defined status); when it ends ctx the supervisor stops without running the transport.
	OnReconnect func()
	// OnOpenFailed, when set, is called after every failed attempt. When it ends ctx the
	// supervisor stops (rfbridge ends the process when a USB module came back as another device).
	OnOpenFailed func()
}

const pumpBuf = 4096

// Run creates the PTY and its link, then serves until ctx ends. It returns nil after an orderly
// stop and an error when the PTY cannot be set up or fails. On return the link is removed.
func Run(ctx context.Context, cfg Config) error {
	if cfg.Clock == nil {
		cfg.Clock = clock.Real{}
	}
	if cfg.Pin != nil {
		cfg.Pin()
	}
	log, st, t := cfg.Log, cfg.Stats, cfg.Transport

	p, err := pty.Open(cfg.Link)
	if err != nil {
		return err
	}
	log.Infof("pty %s linked at %s, transport %s", p.SlaveName(), cfg.Link, t.Name())

	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	var wg sync.WaitGroup
	var failMu sync.Mutex
	var fail error
	setFail := func(err error) {
		failMu.Lock()
		if fail == nil {
			fail = err
		}
		failMu.Unlock()
		cancel()
	}

	dropLog := logx.NewEvery(time.Second)
	wg.Add(1)
	go func() {
		defer wg.Done()
		pump(cfg, p, dropLog, setFail)
	}()
	if cfg.StatsInterval > 0 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			tick := cfg.Clock.NewTicker(cfg.StatsInterval)
			defer tick.Stop()
			for {
				select {
				case <-tick.C():
					log.Infof("%s", st)
				case <-ctx.Done():
					return
				}
			}
		}()
	}

	sink := func(b []byte) {
		if log.Enabled(logx.Trace) {
			log.Tracef("rx %d bytes: %s", len(b), hexDump(b))
		}
		w, dropped, err := p.Write(b)
		if w > 0 {
			st.FramesRx.Add(1)
			st.BytesRx.Add(uint64(w))
		}
		if dropped > 0 { // P-07: nobody reads the slave
			st.Drops.Add(1)
			st.DropBytes.Add(uint64(dropped))
			if ok, n := dropLog.Allow(cfg.Clock.Now()); ok {
				log.Warnf("pty: no reader, dropped %d bytes (%d more drops in the last second)", dropped, n)
			}
		}
		if err != nil {
			st.Errors.Add(1)
			log.Errorf("pty write: %v", err)
		}
	}

	superviseLoop(ctx, cfg, sink)

	t.Close()
	p.Close() // removes the link and unblocks the pump
	wg.Wait()
	log.Infof("%s", st)
	failMu.Lock()
	defer failMu.Unlock()
	return fail
}

// superviseLoop opens the transport, runs it, and reopens it after a loss, until ctx ends.
func superviseLoop(ctx context.Context, cfg Config, sink func([]byte)) {
	t, log, st := cfg.Transport, cfg.Log, cfg.Stats
	lost := false
	for ctx.Err() == nil {
		if err := t.Open(ctx); err != nil {
			if ctx.Err() != nil {
				return
			}
			if cfg.OnOpenFailed != nil {
				cfg.OnOpenFailed()
			}
			wait := cfg.Clock.NewTimer(t.RetryDelay())
			select {
			case <-wait.C():
			case <-ctx.Done():
				wait.Stop()
				return
			}
			continue
		}
		if lost {
			st.Reconnects.Add(1)
			if cfg.OnReconnect != nil {
				cfg.OnReconnect()
				if ctx.Err() != nil {
					return
				}
			}
		}
		err := t.Run(ctx, sink)
		t.Close() // sends the goodbye on an orderly stop, only closes after a loss (M-04)
		if ctx.Err() != nil {
			return
		}
		lost = true
		log.Debugf("transport %s: run ended: %v", t.Name(), err)
	}
}

// pump copies what clients write to the PTY into the transport. While the transport is down the
// bytes are read and discarded, so a stale command never reaches the module later (M-03).
func pump(cfg Config, p *pty.PTY, dropLog *logx.Every, fail func(error)) {
	if cfg.Pin != nil {
		cfg.Pin()
	}
	log, st, t := cfg.Log, cfg.Stats, cfg.Transport
	buf := make([]byte, pumpBuf)
	for {
		n, err := p.Read(buf)
		if n > 0 {
			if log.Enabled(logx.Trace) {
				log.Tracef("tx %d bytes: %s", n, hexDump(buf[:n]))
			}
			w, werr := t.Write(buf[:n])
			if w > 0 {
				st.FramesTx.Add(1)
				st.BytesTx.Add(uint64(w))
			}
			if w < n {
				st.Drops.Add(1)
				st.DropBytes.Add(uint64(n - w))
				if ok, c := dropLog.Allow(cfg.Clock.Now()); ok {
					log.Infof("discarded %d bytes for the radio: %v (%d more drops in the last second)", n-w, werr, c)
				}
			}
		}
		if err != nil {
			if errors.Is(err, os.ErrClosed) {
				return
			}
			if errors.Is(err, syscall.EIO) {
				log.Errorf("pty master: %v", err)
			}
			fail(fmt.Errorf("pty read: %w", err))
			return
		}
	}
}

// hexDump formats at most 64 bytes of b for the trace level.
func hexDump(b []byte) string {
	more := ""
	if len(b) > 64 {
		b, more = b[:64], " ..."
	}
	return hex.EncodeToString(b) + more
}
