// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Dirk Tostmann <tostmann@gmail.com> and contributors (bmcond)
// Copyright (C) 2025 Alexander Reinert (piVCCU)

package bridge

import (
	"bytes"
	"context"
	"errors"
	"io"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"

	"rfbridge/internal/clock"
	"rfbridge/internal/logx"
	"rfbridge/internal/pty"
	"rfbridge/internal/stats"
)

type fakeTransport struct {
	mu     sync.Mutex
	up     bool
	got    []byte
	opens  int
	closes int
	openFn func(ctx context.Context) error // nil: succeed at once
	sink   chan func([]byte)
	lose   chan struct{}
}

func newFake() *fakeTransport {
	return &fakeTransport{sink: make(chan func([]byte), 8), lose: make(chan struct{}, 1)}
}

func (f *fakeTransport) Name() string              { return "fake" }
func (f *fakeTransport) RetryDelay() time.Duration { return 500 * time.Millisecond }

func (f *fakeTransport) Open(ctx context.Context) error {
	f.mu.Lock()
	f.opens++
	fn := f.openFn
	f.mu.Unlock()
	if fn != nil {
		if err := fn(ctx); err != nil {
			return err
		}
	}
	f.mu.Lock()
	f.up = true
	f.mu.Unlock()
	return nil
}

func (f *fakeTransport) Run(ctx context.Context, sink func([]byte)) error {
	f.sink <- sink
	select {
	case <-f.lose:
		return errors.New("lost")
	case <-ctx.Done():
		return nil
	}
}

func (f *fakeTransport) Write(p []byte) (int, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if !f.up {
		return 0, errors.New("down")
	}
	f.got = append(f.got, p...)
	return len(p), nil
}

func (f *fakeTransport) Close() {
	f.mu.Lock()
	f.up = false
	f.closes++
	f.mu.Unlock()
}

func (f *fakeTransport) received() []byte {
	f.mu.Lock()
	defer f.mu.Unlock()
	return append([]byte(nil), f.got...)
}

func (f *fakeTransport) openCount() int {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.opens
}

type lockedBuf struct {
	mu sync.Mutex
	b  bytes.Buffer
}

func (l *lockedBuf) Write(p []byte) (int, error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	return l.b.Write(p)
}
func (l *lockedBuf) String() string { l.mu.Lock(); defer l.mu.Unlock(); return l.b.String() }

type harness struct {
	t      *testing.T
	f      *fakeTransport
	clk    *clock.Fake
	st     *stats.Counters
	log    *lockedBuf
	link   string
	cancel context.CancelFunc
	errc   chan error
}

func start(t *testing.T, f *fakeTransport, interval time.Duration) *harness {
	t.Helper()
	if _, err := os.Stat("/dev/ptmx"); err != nil {
		t.Skip("no /dev/ptmx")
	}
	h := &harness{t: t, f: f, clk: clock.NewFake(), st: stats.New(), log: &lockedBuf{}, link: filepath.Join(t.TempDir(), "raw-uart"), errc: make(chan error, 1)}
	ctx, cancel := context.WithCancel(context.Background())
	h.cancel = cancel
	t.Cleanup(cancel)
	go func() {
		h.errc <- Run(ctx, Config{Link: h.link, Transport: f, Clock: h.clk, Log: logx.New(h.log, logx.Trace), Stats: h.st, StatsInterval: interval})
	}()
	return h
}

func waitFor(t *testing.T, what string, cond func() bool) {
	t.Helper()
	deadline := time.Now().Add(3 * time.Second)
	for !cond() {
		if time.Now().After(deadline) {
			t.Fatalf("timeout waiting for %s", what)
		}
		time.Sleep(200 * time.Microsecond)
	}
}

func (h *harness) slave() *os.File {
	h.t.Helper()
	waitFor(h.t, "link", func() bool { _, err := os.Lstat(h.link); return err == nil })
	s, err := os.OpenFile(h.link, os.O_RDWR|syscall.O_NOCTTY, 0)
	if err != nil {
		h.t.Fatal(err)
	}
	h.t.Cleanup(func() { s.Close() })
	return s
}

// stop cancels and checks the shutdown rules: exit within 1 s, no error, link removed.
func (h *harness) stop() {
	h.t.Helper()
	begin := time.Now()
	h.cancel()
	select {
	case err := <-h.errc:
		if err != nil {
			h.t.Fatalf("Run returned %v", err)
		}
	case <-time.After(time.Second):
		h.t.Fatal("Run did not stop within 1 s")
	}
	if d := time.Since(begin); d > time.Second {
		h.t.Fatalf("stop took %v", d)
	}
	if _, err := os.Lstat(h.link); !errors.Is(err, os.ErrNotExist) {
		h.t.Fatalf("link not removed: %v", err)
	}
}

func goroutines() int { return runtime.NumGoroutine() }

func noLeak(t *testing.T, before int) {
	t.Helper()
	deadline := time.Now().Add(2 * time.Second)
	for goroutines() > before {
		if time.Now().After(deadline) {
			buf := make([]byte, 1<<16)
			t.Fatalf("goroutine leak: %d before, %d after\n%s", before, goroutines(), buf[:runtime.Stack(buf, true)])
		}
		time.Sleep(5 * time.Millisecond)
	}
}

func TestPumpBothWaysAndReconnect(t *testing.T) {
	before := goroutines()
	f := newFake()
	h := start(t, f, 0)
	sink := <-f.sink
	s := h.slave()

	// PTY to transport
	s.Write([]byte{0xFD, 0x00, 0xFC, 0xFF})
	waitFor(t, "bytes at the transport", func() bool { return len(f.received()) == 4 })

	// transport to PTY
	sink([]byte("answer"))
	s.SetReadDeadline(time.Now().Add(2 * time.Second))
	got := make([]byte, 6)
	if _, err := io.ReadFull(s, got); err != nil || string(got) != "answer" {
		t.Fatalf("got %q %v", got, err)
	}

	// loss: the transport is closed, bytes written while it is down are discarded and counted
	f.mu.Lock()
	f.openFn = func(ctx context.Context) error {
		<-ctx.Done() // keeps the link down until the test ends
		return ctx.Err()
	}
	f.mu.Unlock()
	f.lose <- struct{}{}
	waitFor(t, "second open", func() bool { return f.openCount() == 2 })
	s.Write([]byte("stale"))
	waitFor(t, "drop counted", func() bool { return h.st.DropBytes.Load() == 5 })
	if len(f.received()) != 4 {
		t.Fatalf("stale bytes reached the transport: %q", f.received())
	}
	h.stop()
	s.Close()
	if h.st.FramesTx.Load() != 1 || h.st.BytesTx.Load() != 4 || h.st.FramesRx.Load() != 1 || h.st.BytesRx.Load() != 6 {
		t.Errorf("counters: %s", h.st)
	}
	noLeak(t, before)
	if !strings.Contains(h.log.String(), "stats frames_rx=1") {
		t.Errorf("no final stats line:\n%s", h.log.String())
	}
}

func TestReconnectCounted(t *testing.T) {
	f := newFake()
	h := start(t, f, 0)
	<-f.sink
	f.lose <- struct{}{}
	<-f.sink
	waitFor(t, "reconnect counted", func() bool { return h.st.Reconnects.Load() == 1 })
	if f.openCount() != 2 {
		t.Errorf("opens %d", f.openCount())
	}
	h.stop()
}

func TestShutdownDuringOpen(t *testing.T) {
	before := goroutines()
	f := newFake()
	entered := make(chan struct{})
	f.openFn = func(ctx context.Context) error {
		close(entered)
		<-ctx.Done()
		return ctx.Err()
	}
	h := start(t, f, 0)
	<-entered
	h.stop()
	noLeak(t, before)
}

func TestShutdownDuringRun(t *testing.T) {
	before := goroutines()
	f := newFake()
	h := start(t, f, time.Minute)
	<-f.sink
	h.stop()
	if f.closes == 0 {
		t.Error("transport not closed")
	}
	noLeak(t, before)
}

func TestShutdownDuringRetryWait(t *testing.T) {
	before := goroutines()
	f := newFake()
	f.openFn = func(ctx context.Context) error { return errors.New("no answer") }
	h := start(t, f, 0)
	waitFor(t, "retry timer", func() bool { return f.openCount() == 1 && h.clk.Pending() >= 1 })
	h.stop() // the fake clock never advances: only the cancel can end the wait
	noLeak(t, before)
}

func TestRetryDelayBetweenAttempts(t *testing.T) {
	f := newFake()
	f.openFn = func(ctx context.Context) error { return errors.New("no answer") }
	h := start(t, f, 0)
	waitFor(t, "first attempt", func() bool { return f.openCount() == 1 && h.clk.Pending() >= 1 })
	time.Sleep(10 * time.Millisecond)
	if f.openCount() != 1 {
		t.Fatal("retried before the delay")
	}
	h.clk.Advance(500 * time.Millisecond)
	waitFor(t, "second attempt", func() bool { return f.openCount() == 2 })
	h.stop()
}

func TestStatsLine(t *testing.T) {
	f := newFake()
	h := start(t, f, time.Minute)
	<-f.sink
	waitFor(t, "stats ticker", func() bool { return h.clk.Pending() >= 1 })
	time.Sleep(5 * time.Millisecond)
	h.clk.Advance(time.Minute)
	waitFor(t, "stats line", func() bool { return strings.Contains(h.log.String(), "info stats frames_rx=0") })
	h.stop()
}

func TestLinkRefusedWhenNotASymlink(t *testing.T) {
	path := filepath.Join(t.TempDir(), "raw-uart")
	os.WriteFile(path, nil, 0o600)
	err := Run(context.Background(), Config{Link: path, Transport: newFake(), Log: logx.New(io.Discard, logx.Error), Stats: stats.New()})
	if !errors.Is(err, pty.ErrNotLink) {
		t.Fatalf("err %v", err)
	}
}

func TestOnReconnectStopsBeforeRun(t *testing.T) {
	if _, err := os.Stat("/dev/ptmx"); err != nil {
		t.Skip("no /dev/ptmx")
	}
	f := newFake()
	st := stats.New()
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	calls := 0
	errc := make(chan error, 1)
	go func() {
		errc <- Run(ctx, Config{Link: filepath.Join(t.TempDir(), "raw-uart"), Transport: f, Clock: clock.NewFake(),
			Log: logx.New(&lockedBuf{}, logx.Debug), Stats: st,
			OnReconnect: func() { calls++; cancel() }})
	}()
	<-f.sink
	if calls != 0 {
		t.Fatal("OnReconnect called for the first open")
	}
	f.lose <- struct{}{}
	select {
	case err := <-errc:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(3 * time.Second):
		t.Fatal("Run did not stop")
	}
	if calls != 1 || f.openCount() != 2 || st.Reconnects.Load() != 1 {
		t.Errorf("calls %d, opens %d, reconnects %d", calls, f.openCount(), st.Reconnects.Load())
	}
	select {
	case <-f.sink:
		t.Error("the transport was run again after the callback ended the context")
	default:
	}
}

// A failed attempt calls OnOpenFailed; when it ends the context the supervisor stops without waiting.
func TestOnOpenFailedStops(t *testing.T) {
	f := newFake()
	f.openFn = func(context.Context) error { return errors.New("not found") }
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	calls := 0
	errc := make(chan error, 1)
	go func() {
		errc <- Run(ctx, Config{Link: filepath.Join(t.TempDir(), "raw-uart"), Transport: f, Clock: clock.NewFake(),
			Log: logx.New(&lockedBuf{}, logx.Debug), Stats: stats.New(),
			OnOpenFailed: func() { calls++; cancel() }})
	}()
	select {
	case err := <-errc:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(3 * time.Second):
		t.Fatal("Run did not stop")
	}
	if calls != 1 || f.openCount() != 1 {
		t.Errorf("calls %d, opens %d", calls, f.openCount())
	}
}
