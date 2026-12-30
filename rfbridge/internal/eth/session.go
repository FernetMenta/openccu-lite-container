// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Dirk Tostmann <tostmann@gmail.com> and contributors (bmcond)
// Copyright (C) 2025 Alexander Reinert (piVCCU)

package eth

import (
	"context"
	"errors"
	"fmt"
	"net"
	"runtime"
	"strconv"
	"sync"
	"syscall"
	"time"

	"rfbridge/internal/clock"
	"rfbridge/internal/logx"
	"rfbridge/internal/stats"
)

// Timing and size constants (E-14, E-17, E-21 to E-25).
const (
	ProtocolVersion = 2
	MaxChunk        = 1468 // largest host to box payload (piVCCU TX_CHUNK_SIZE)
	recvBuf         = 2048
	HandshakeWait   = 500 * time.Millisecond // E-21
	RetryDelay      = 500 * time.Millisecond // E-25, fixed
	KeepAliveEvery  = time.Second            // E-23
	LossAfter       = 5 * time.Second        // E-24
	ResetWait       = 100 * time.Millisecond // E-14
	failLogEvery    = 30 * time.Second
)

var (
	// ErrDown is returned by Write while the session is not up (M-03).
	ErrDown = errors.New("eth: link is down")
	// ErrLost is returned by Run when the box has been silent for LossAfter.
	ErrLost = errors.New("eth: link lost")
)

// Conn is a connected UDP socket.
type Conn interface {
	Read(b []byte) (int, error)
	Write(b []byte) (int, error)
	Close() error
}

// Dialer resolves the name and opens a new socket. It is called once per attempt (E-20).
type Dialer interface {
	Dial(ctx context.Context, host string, port int) (Conn, error)
}

type netDialer struct{}

// Dial resolves host to IPv4 and connects a fresh UDP socket.
func (netDialer) Dial(ctx context.Context, host string, port int) (Conn, error) {
	var d net.Dialer
	c, err := d.DialContext(ctx, "udp4", net.JoinHostPort(host, strconv.Itoa(port)))
	if err != nil {
		return nil, err
	}
	return c, nil
}

// Config of a Transport.
type Config struct {
	Host   string
	Port   int
	Dialer Dialer          // default: UDP over IPv4
	Clock  clock.Clock     // default: the system clock
	Log    *logx.Logger    // required
	Stats  *stats.Counters // required
	Pin    func()          // optional: called first in every I/O goroutine (priority, thread lock)
	LEDs   string          // "on" or "off": send command 3 after every handshake; "" sends nothing (E-13)
}

// Transport is one HB-RF-ETH session. Methods Open, Run and Close are called from one goroutine
// (the supervisor) one after another; Write may be called from another goroutine.
type Transport struct {
	cfg Config
	clk clock.Clock

	mu   sync.Mutex // protects conn, up, seq
	conn Conn
	up   bool
	seq  byte

	// Owned by the supervisor goroutine.
	rx        chan []byte
	readerEnd chan struct{}
	lastRx    time.Time
	boxEID    byte
	everUp    bool
	resetSent bool
	attempt   int

	failLog *logx.Every
	errLog  *logx.Every
}

func New(cfg Config) *Transport {
	if cfg.Dialer == nil {
		cfg.Dialer = netDialer{}
	}
	if cfg.Clock == nil {
		cfg.Clock = clock.Real{}
	}
	return &Transport{cfg: cfg, clk: cfg.Clock, failLog: logx.NewEvery(failLogEvery), errLog: logx.NewEvery(time.Second)}
}

func (t *Transport) Name() string { return fmt.Sprintf("eth %s:%d", t.cfg.Host, t.cfg.Port) }

// RetryDelay is the pause after a failed attempt (E-25).
func (t *Transport) RetryDelay() time.Duration { return RetryDelay }

func (t *Transport) log() *logx.Logger { return t.cfg.Log }

func (t *Transport) pin() {
	if t.cfg.Pin != nil {
		t.cfg.Pin()
	}
}

// nextSeq returns the next sequence byte of the one counter (E-05): the first is 1, 255 wraps to 0.
// The caller holds t.mu.
func (t *Transport) nextSeq() byte {
	t.seq++
	return t.seq
}

// sendLocked sends one datagram on c. ECONNREFUSED is not special (E-24): it is counted and
// logged at most once per second and the 5 s rule decides.
func (t *Transport) sendLocked(c Conn, cmd byte, payload []byte) error {
	d := Encode(cmd, t.nextSeq(), payload)
	if _, err := c.Write(d); err != nil {
		if errors.Is(err, syscall.ECONNREFUSED) {
			t.refused("write", err)
			return nil
		}
		t.cfg.Stats.Errors.Add(1)
		return err
	}
	return nil
}

func (t *Transport) send(c Conn, cmd byte, payload []byte) error {
	t.mu.Lock()
	defer t.mu.Unlock()
	return t.sendLocked(c, cmd, payload)
}

func (t *Transport) refused(what string, err error) {
	t.cfg.Stats.Errors.Add(1)
	if ok, n := t.errLog.Allow(t.clk.Now()); ok {
		t.log().Debugf("eth: %s: %v (%d more in the last second)", what, err, n)
	}
}

// startReader reads datagrams from c until it is closed. Data goes to the returned channel.
func (t *Transport) startReader(c Conn) (chan []byte, chan struct{}) {
	rx := make(chan []byte, 256)
	end := make(chan struct{})
	go func() {
		runtime.LockOSThread() // ends with the goroutine, the priority change goes with the thread
		t.pin()
		defer close(end)
		buf := make([]byte, recvBuf)
		for {
			n, err := c.Read(buf)
			if n > 0 {
				d := append([]byte(nil), buf[:n]...)
				select {
				case rx <- d:
				default:
					t.cfg.Stats.Drops.Add(1)
				}
			}
			if err != nil {
				if errors.Is(err, syscall.ECONNREFUSED) {
					t.refused("read", err)
					continue
				}
				return
			}
		}
	}()
	return rx, end
}

func (t *Transport) closeConn(c Conn, end chan struct{}) {
	c.Close()
	<-end
}

func validReply(d []byte, seq byte) (boxEID byte, ok bool) {
	if len(d) != 7 {
		return 0, false
	}
	cmd, _, p, err := Decode(d)
	if err != nil || cmd != CmdHandshake || p[0] != ProtocolVersion || p[1] != seq {
		return 0, false
	}
	return p[2], true
}

func (t *Transport) failed(err error) error {
	t.cfg.Stats.Errors.Add(1)
	if ok, n := t.failLog.Allow(t.clk.Now()); ok {
		word := "connect attempt"
		if t.everUp {
			word = "reconnect attempt"
		}
		t.log().Warnf("%s %d to %s:%d failed: %v (%d more failures not logged)", word, t.attempt, t.cfg.Host, t.cfg.Port, err, n)
	} else {
		t.log().Debugf("attempt %d failed: %v", t.attempt, err)
	}
	return err
}

// Open makes one attempt: new socket, handshake (E-10, E-21), command 5 (E-15), and command 4 with
// a 100 ms wait once per process (E-14, E-22). It returns when the session is up, when the
// attempt failed, or when ctx ended.
func (t *Transport) Open(ctx context.Context) error {
	t.attempt++
	if t.attempt == 1 && !t.everUp {
		t.log().Infof("connect attempt to %s:%d", t.cfg.Host, t.cfg.Port)
	}
	c, err := t.cfg.Dialer.Dial(ctx, t.cfg.Host, t.cfg.Port)
	if err != nil {
		if ctx.Err() != nil {
			return ctx.Err()
		}
		return t.failed(fmt.Errorf("resolve or connect: %w", err))
	}
	rx, end := t.startReader(c)

	t.mu.Lock()
	seq := t.seq + 1
	err = t.sendLocked(c, CmdHandshake, []byte{ProtocolVersion, t.boxEID})
	t.mu.Unlock()
	if err != nil {
		t.closeConn(c, end)
		return t.failed(fmt.Errorf("send handshake: %w", err))
	}
	sent := t.clk.Now()
	timer := t.clk.NewTimer(HandshakeWait)
	defer timer.Stop()
	var box byte
	sawOther := false
wait:
	for {
		select {
		case d := <-rx:
			if b, ok := validReply(d, seq); ok {
				box = b
				break wait
			}
			if _, _, _, err := Decode(d); err != nil {
				t.cfg.Stats.Bad.Add(1)
			}
			sawOther = true
		case <-timer.C():
			t.closeConn(c, end)
			if sawOther {
				return t.failed(errors.New("no valid handshake reply (answers with another layout arrived)"))
			}
			return t.failed(errors.New("no handshake reply"))
		case <-ctx.Done():
			t.closeConn(c, end)
			return ctx.Err()
		}
	}
	t.cfg.Stats.Handshake.Observe(t.clk.Now().Sub(sent))
	t.boxEID = box
	t.log().Debugf("eth: handshake reply, box endpoint id %d", box)

	// Command 5 after every handshake (E-15), command 4 and 100 ms once per process (E-22).
	if err := t.send(c, CmdStart, nil); err != nil {
		t.closeConn(c, end)
		return t.failed(fmt.Errorf("send start: %w", err))
	}
	if !t.resetSent {
		if err := t.send(c, CmdReset, nil); err != nil {
			t.closeConn(c, end)
			return t.failed(fmt.Errorf("send reset: %w", err))
		}
		t.resetSent = true
		t.cfg.Stats.Resets.Add(1)
		rt := t.clk.NewTimer(ResetWait)
		select {
		case <-rt.C():
		case <-ctx.Done():
			rt.Stop()
			_ = t.send(c, CmdDisconnect, nil)
			t.closeConn(c, end)
			return ctx.Err()
		}
	}

	// LEDs last, after command 5 and after the reset wait (E-13): the box gates data on command 5
	// only, and a module reset must not undo the setting.
	if v, ok := LEDPayload(t.cfg.LEDs); ok {
		if err := t.send(c, CmdLED, []byte{v}); err != nil {
			t.closeConn(c, end)
			return t.failed(fmt.Errorf("send LED setting: %w", err))
		}
		t.log().Debugf("eth: LEDs %s (command 3, payload %#02x)", t.cfg.LEDs, v)
	}
	t.rx, t.readerEnd = rx, end
	t.lastRx = t.clk.Now()
	t.mu.Lock()
	t.conn, t.up = c, true
	t.mu.Unlock()
	if t.everUp {
		t.log().Infof("reconnect OK (%s:%d, box endpoint id %d)", t.cfg.Host, t.cfg.Port, box)
	} else {
		t.log().Infof("handshake OK (%s:%d, box endpoint id %d)", t.cfg.Host, t.cfg.Port, box)
	}
	t.everUp = true
	t.attempt = 0
	return nil
}

// Run serves the open session: data from the box goes to sink (which must not keep the slice),
// keep-alives go out every second, and silence of LossAfter ends it with ErrLost. It returns nil
// when ctx ended. Garbage and unknown commands are dropped without effect (E-18, E-26).
func (t *Transport) Run(ctx context.Context, sink func([]byte)) error {
	t.pin()
	tick := t.clk.NewTicker(KeepAliveEvery)
	defer tick.Stop()
	for {
		select {
		case d := <-t.rx:
			cmd, _, p, err := Decode(d)
			if err != nil {
				t.cfg.Stats.Bad.Add(1)
				t.log().Tracef("eth: dropped datagram of %d bytes: %v", len(d), err)
				continue
			}
			switch cmd {
			case CmdData:
				t.lastRx = t.clk.Now()
				if len(p) > 0 {
					sink(p)
				}
			case CmdKeepAlive:
				t.lastRx = t.clk.Now()
			default:
				t.log().Tracef("eth: ignored command %d", cmd)
			}
		case <-tick.C():
			now := t.clk.Now()
			if now.Sub(t.lastRx) >= LossAfter {
				t.mu.Lock()
				t.up = false
				t.mu.Unlock()
				t.attempt = 0
				t.log().Infof("reconnect attempt: no data from %s:%d for %s", t.cfg.Host, t.cfg.Port, LossAfter)
				return ErrLost
			}
			if err := t.send(t.conn, CmdKeepAlive, nil); err != nil {
				t.log().Warnf("eth: keep-alive: %v", err)
			}
		case <-ctx.Done():
			return nil
		}
	}
}

// Write sends PTY bytes to the box as command 7 datagrams of at most MaxChunk bytes (E-17, E-27).
// While the session is not up it returns ErrDown and sends nothing (M-03). It returns the number
// of bytes sent.
func (t *Transport) Write(p []byte) (int, error) {
	t.mu.Lock()
	defer t.mu.Unlock()
	if !t.up {
		return 0, ErrDown
	}
	sent := 0
	for len(p) > 0 {
		n := len(p)
		if n > MaxChunk {
			n = MaxChunk
		}
		if err := t.sendLocked(t.conn, CmdData, p[:n]); err != nil {
			return sent, err
		}
		sent += n
		p = p[n:]
	}
	return sent, nil
}

// Close ends the session: command 1 once when it was up (E-29, best effort), then the socket
// and the reader goroutine go. It is safe to call more than once and after a loss.
func (t *Transport) Close() {
	t.mu.Lock()
	c, up := t.conn, t.up
	t.conn, t.up = nil, false
	if c != nil && up {
		_ = t.sendLocked(c, CmdDisconnect, nil)
	}
	t.mu.Unlock()
	if c != nil {
		t.closeConn(c, t.readerEnd)
		t.rx, t.readerEnd = nil, nil
	}
}
