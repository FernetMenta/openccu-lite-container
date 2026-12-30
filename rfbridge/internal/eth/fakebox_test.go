// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Dirk Tostmann <tostmann@gmail.com> and contributors (bmcond)
// Copyright (C) 2025 Alexander Reinert (piVCCU)

package eth

import (
	"bytes"
	"context"
	"errors"
	"io"
	"sync"
	"testing"
	"time"

	"rfbridge/internal/clock"
	"rfbridge/internal/logx"
	"rfbridge/internal/stats"
)

// box is an in-process HB-RF-ETH box that behaves like the corrected tests/fake-radio.py: strict
// handshake reply [2, S, B], data only after command 5, command 6 stops the tunnel.
type box struct {
	mu       sync.Mutex
	alive    bool
	reply    func(req []byte) []byte // optional override of the handshake reply
	started  bool
	dials    int
	hosts    []string
	conns    []*fakeConn
	dialErr  error
	got      []rec
	hsE      []byte // endpoint ids the host sent in handshakes
	data     []byte // cmd 7 payload accepted
	failNext error  // error returned by the next Write of the host
}

type rec struct {
	cmd, seq byte
	payload  []byte
}

func newBox() *box { return &box{alive: true} }

func (b *box) Dial(ctx context.Context, host string, port int) (Conn, error) {
	b.mu.Lock()
	defer b.mu.Unlock()
	b.dials++
	b.hosts = append(b.hosts, host)
	if b.dialErr != nil {
		return nil, b.dialErr
	}
	c := &fakeConn{b: b, in: make(chan []byte, 4096), errs: make(chan error, 16), closed: make(chan struct{})}
	b.conns = append(b.conns, c)
	return c, nil
}

func (b *box) cur() *fakeConn {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.conns[len(b.conns)-1]
}

func (b *box) cmds() []byte {
	b.mu.Lock()
	defer b.mu.Unlock()
	var out []byte
	for _, r := range b.got {
		out = append(out, r.cmd)
	}
	return out
}

func (b *box) count(cmd byte) int { return bytes.Count(b.cmds(), []byte{cmd}) }

func (b *box) records() []rec {
	b.mu.Lock()
	defer b.mu.Unlock()
	return append([]rec(nil), b.got...)
}

// send delivers a datagram from the box to the host.
func (b *box) send(cmd, seq byte, payload []byte) { b.cur().in <- Encode(cmd, seq, payload) }

func (b *box) handle(c *fakeConn, d []byte) {
	cmd, seq, p, err := Decode(d)
	if err != nil {
		return
	}
	b.mu.Lock()
	defer b.mu.Unlock()
	b.got = append(b.got, rec{cmd, seq, append([]byte(nil), p...)})
	switch cmd {
	case CmdHandshake:
		b.hsE = append(b.hsE, p[1])
		b.started = false
		if !b.alive {
			return
		}
		eid := p[1]
		if eid == 0 {
			eid = 7
		}
		if b.reply != nil {
			c.in <- b.reply(d)
			return
		}
		c.in <- Encode(CmdHandshake, 0, []byte{ProtocolVersion, seq, eid})
	case CmdStart:
		b.started = true
	case CmdStop:
		b.started = false
	case CmdData:
		if b.started {
			b.data = append(b.data, p...)
		}
	}
}

type fakeConn struct {
	b      *box
	in     chan []byte
	errs   chan error
	closed chan struct{}
	once   sync.Once
}

func (c *fakeConn) Read(p []byte) (int, error) {
	select {
	case d := <-c.in:
		return copy(p, d), nil
	case err := <-c.errs:
		return 0, err
	case <-c.closed:
		return 0, io.EOF
	}
}

func (c *fakeConn) Write(d []byte) (int, error) {
	select {
	case <-c.closed:
		return 0, errors.New("closed")
	default:
	}
	c.b.mu.Lock()
	err := c.b.failNext
	c.b.failNext = nil
	c.b.mu.Unlock()
	if err != nil {
		return 0, err
	}
	c.b.handle(c, d)
	return len(d), nil
}

func (c *fakeConn) Close() error {
	c.once.Do(func() { close(c.closed) })
	return nil
}

func (c *fakeConn) isClosed() bool {
	select {
	case <-c.closed:
		return true
	default:
		return false
	}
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

func (l *lockedBuf) String() string {
	l.mu.Lock()
	defer l.mu.Unlock()
	return l.b.String()
}

type env struct {
	t   *testing.T
	clk *clock.Fake
	box *box
	log *lockedBuf
	st  *stats.Counters
	tr  *Transport
}

func newEnv(t *testing.T) *env {
	t.Helper()
	e := &env{t: t, clk: clock.NewFake(), box: newBox(), log: &lockedBuf{}, st: stats.New()}
	e.tr = New(Config{Host: "radio.example", Port: 3008, Dialer: e.box, Clock: e.clk, Log: logx.New(e.log, logx.Trace), Stats: e.st})
	return e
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

func settle() { time.Sleep(3 * time.Millisecond) }

// step advances the fake clock in steps and lets the goroutines run after each step.
func (e *env) step(total, step time.Duration) {
	for done := time.Duration(0); done < total; done += step {
		e.clk.Advance(step)
		settle()
	}
}

// open runs Open and, when needsReset, plays the 100 ms wait. It returns the error of Open.
func (e *env) open(ctx context.Context, needsReset bool) error {
	e.t.Helper()
	errc := make(chan error, 1)
	go func() { errc <- e.tr.Open(ctx) }()
	if needsReset {
		waitFor(e.t, "reset wait timer", func() bool { return e.clk.Pending() >= 2 })
		e.clk.Advance(ResetWait)
	}
	select {
	case err := <-errc:
		return err
	case <-time.After(3 * time.Second):
		e.t.Fatal("Open did not return")
		return nil
	}
}

// openFail runs Open against a box that does not answer correctly and lets the 500 ms pass.
func (e *env) openFail() error {
	e.t.Helper()
	errc := make(chan error, 1)
	go func() { errc <- e.tr.Open(context.Background()) }()
	waitFor(e.t, "handshake timer", func() bool { return e.clk.Pending() >= 1 })
	settle()
	e.clk.Advance(HandshakeWait)
	select {
	case err := <-errc:
		return err
	case <-time.After(3 * time.Second):
		e.t.Fatal("Open did not return")
		return nil
	}
}

type runner struct {
	cancel context.CancelFunc
	errc   chan error
	mu     sync.Mutex
	data   [][]byte
}

func (e *env) run() *runner {
	ctx, cancel := context.WithCancel(context.Background())
	r := &runner{cancel: cancel, errc: make(chan error, 1)}
	go func() {
		r.errc <- e.tr.Run(ctx, func(b []byte) {
			r.mu.Lock()
			r.data = append(r.data, append([]byte(nil), b...))
			r.mu.Unlock()
		})
	}()
	waitFor(e.t, "keep-alive ticker", func() bool { return e.clk.Pending() >= 1 })
	e.t.Cleanup(cancel)
	return r
}

func (r *runner) received() []byte {
	r.mu.Lock()
	defer r.mu.Unlock()
	return bytes.Join(r.data, nil)
}

func (r *runner) done() (error, bool) {
	select {
	case err := <-r.errc:
		return err, true
	default:
		return nil, false
	}
}
