// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Dirk Tostmann <tostmann@gmail.com> and contributors (bmcond)
// Copyright (C) 2025 Alexander Reinert (piVCCU)

package loop

import (
	"bytes"
	"context"
	"encoding/binary"
	"errors"
	"io"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"

	"rfbridge/internal/clock"
	"rfbridge/internal/logx"
	"rfbridge/internal/stats"
)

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

type env struct {
	t      *testing.T
	srv    *Server
	dir    string
	sock   string
	clk    *clock.Fake
	st     *stats.Loop
	log    *lockedBuf
	cancel context.CancelFunc
}

func newEnv(t *testing.T, tweak ...func(*Config)) *env {
	t.Helper()
	if _, err := os.Stat("/dev/ptmx"); err != nil {
		t.Skip("no /dev/ptmx")
	}
	dir, err := os.MkdirTemp("", "lp")
	if err != nil {
		t.Fatal(err)
	}
	e := &env{t: t, dir: dir, sock: filepath.Join(dir, "s"), clk: clock.NewFake(), st: stats.NewLoop(), log: &lockedBuf{}}
	cfg := Config{Socket: e.sock, Links: dir, Clock: e.clk, Log: logx.New(e.log, logx.Debug), Stats: e.st}
	for _, f := range tweak {
		f(&cfg)
	}
	e.srv = New(cfg)
	ctx, cancel := context.WithCancel(context.Background())
	e.cancel = cancel
	if err := e.srv.Start(ctx); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		cancel()
		e.srv.Wait()
		os.RemoveAll(dir)
		if t.Failed() {
			t.Logf("log:\n%s", e.log.String())
		}
	})
	return e
}

func (e *env) dial() *net.UnixConn {
	e.t.Helper()
	c, err := net.DialUnix("unixpacket", nil, &net.UnixAddr{Name: e.sock, Net: "unixpacket"})
	if err != nil {
		e.t.Fatal(err)
	}
	e.t.Cleanup(func() { c.Close() })
	return c
}

type msg struct {
	typ  byte
	data []byte
}

func recv(c *net.UnixConn, timeout time.Duration) (msg, error) {
	c.SetReadDeadline(time.Now().Add(timeout))
	b := make([]byte, 4096)
	n, err := c.Read(b)
	if err != nil {
		return msg{}, err
	}
	return msg{b[0], append([]byte(nil), b[1:n]...)}, nil
}

// create sends 'C' and returns the errno of the 'R' answer.
func (e *env) createRaw(c *net.UnixConn, name string) syscall.Errno {
	e.t.Helper()
	if _, err := c.Write(append([]byte{'C'}, name...)); err != nil {
		e.t.Fatal(err)
	}
	m, err := recv(c, 3*time.Second)
	if err != nil {
		e.t.Fatalf("no answer to create %q: %v", name, err)
	}
	if m.typ != 'R' || len(m.data) != 4 {
		e.t.Fatalf("answer to create: %q", m)
	}
	return syscall.Errno(binary.NativeEndian.Uint32(m.data))
}

func (e *env) create(name string) *net.UnixConn {
	e.t.Helper()
	c := e.dial()
	if errno := e.createRaw(c, name); errno != 0 {
		e.t.Fatalf("create %s: %v", name, errno)
	}
	return c
}

func (e *env) link(name string) string { return filepath.Join(e.dir, name) }

func openSlave(t *testing.T, path string) *os.File {
	t.Helper()
	f, err := os.OpenFile(path, os.O_RDWR|syscall.O_NOCTTY|syscall.O_NONBLOCK, 0)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { f.Close() })
	return f
}

func waitFor(t *testing.T, what string, cond func() bool) {
	t.Helper()
	deadline := time.Now().Add(3 * time.Second)
	for !cond() {
		if time.Now().After(deadline) {
			t.Fatalf("timeout: %s", what)
		}
		time.Sleep(2 * time.Millisecond)
	}
}

// events reads messages until an 'E' whose state bit equals open, and returns the OR of the event
// bits seen on the way.
func events(t *testing.T, c *net.UnixConn, open bool) uint32 {
	t.Helper()
	var all uint32
	for {
		m, err := recv(c, 3*time.Second)
		if err != nil {
			t.Fatalf("waiting for state open=%v: %v", open, err)
		}
		if m.typ != 'E' || len(m.data) != 4 {
			t.Fatalf("unexpected message %q", m)
		}
		ev := binary.NativeEndian.Uint32(m.data)
		all |= ev
		if (ev&StOpen != 0) == open {
			return all
		}
	}
}

func expectSilence(t *testing.T, c *net.UnixConn) {
	t.Helper()
	if m, err := recv(c, 150*time.Millisecond); err == nil {
		t.Fatalf("unexpected message %q", m)
	} else if !errors.Is(err, os.ErrDeadlineExceeded) {
		t.Fatalf("connection ended: %v", err)
	}
}

func expectClosed(t *testing.T, c *net.UnixConn) {
	t.Helper()
	for {
		_, err := recv(c, 3*time.Second)
		if errors.Is(err, io.EOF) || errors.Is(err, syscall.ECONNRESET) {
			return
		}
		if err != nil {
			t.Fatalf("want the connection closed, got %v", err)
		}
	}
}

func readSlave(t *testing.T, f *os.File, n int) []byte {
	t.Helper()
	f.SetReadDeadline(time.Now().Add(3 * time.Second))
	b := make([]byte, 0, n)
	tmp := make([]byte, n)
	for len(b) < n {
		k, err := f.Read(tmp[:n-len(b)])
		if err != nil {
			t.Fatalf("slave read after %d of %d bytes: %v", len(b), n, err)
		}
		b = append(b, tmp[:k]...)
	}
	return b
}

func TestCreateLinksSlave(t *testing.T) {
	e := newEnv(t)
	e.create("mmd_hmip")
	fi, err := os.Lstat(e.link("mmd_hmip"))
	if err != nil || fi.Mode()&os.ModeSymlink == 0 {
		t.Fatalf("link: %v %v", fi, err)
	}
	if tgt, _ := os.Readlink(e.link("mmd_hmip")); !strings.HasPrefix(tgt, "/dev/pts/") {
		t.Fatalf("link target %q", tgt)
	}
	if fi, err := os.Stat(e.sock); err != nil || fi.Mode().Perm() != 0o600 {
		t.Fatalf("socket mode: %v %v", fi, err)
	}
}

func TestCreateErrors(t *testing.T) {
	e := newEnv(t)
	for _, name := range []string{"", "a/b", "..", ".hidden", "x y", "a\x00b", strings.Repeat("n", 64), "ä"} {
		c := e.dial()
		if got := e.createRaw(c, name); got != syscall.EINVAL {
			t.Errorf("name %q: %v, want EINVAL", name, got)
		}
		expectClosed(t, c)
	}
	if ValidName("") || !ValidName("mmd_hmip") || !ValidName(strings.Repeat("n", 63)) {
		t.Error("ValidName")
	}
	e.create("one")
	c := e.dial()
	if got := e.createRaw(c, "one"); got != syscall.EBUSY {
		t.Errorf("duplicate: %v, want EBUSY", got)
	}
	expectClosed(t, c)
	if _, err := os.Lstat(e.link("one")); err != nil {
		t.Errorf("the first channel lost its link: %v", err)
	}
}

func TestFirstMessageMustBeCreate(t *testing.T) {
	e := newEnv(t)
	for _, first := range [][]byte{{'D', 1, 2}, {'E', 0, 0, 0, 0}, {'x'}} {
		c := e.dial()
		c.Write(first)
		expectClosed(t, c)
	}
	if !strings.Contains(e.log.String(), "first message must be 'C'") {
		t.Errorf("no clear log line:\n%s", e.log.String())
	}
}

func TestExistingFileAtLinkIsRefused(t *testing.T) {
	e := newEnv(t)
	os.WriteFile(e.link("plain"), []byte("x"), 0o600)
	c := e.dial()
	if got := e.createRaw(c, "plain"); got != syscall.EEXIST {
		t.Fatalf("%v, want EEXIST", got)
	}
	if b, _ := os.ReadFile(e.link("plain")); string(b) != "x" {
		t.Fatal("the file was touched")
	}
	// the name is free again
	os.Remove(e.link("plain"))
	waitFor(t, "name free", func() bool {
		c := e.dial()
		return e.createRaw(c, "plain") == 0
	})
}

func TestChannelLimit(t *testing.T) {
	e := newEnv(t)
	conns := map[string]*net.UnixConn{}
	for _, n := range []string{"a", "b", "c", "d"} {
		conns[n] = e.create(n)
	}
	c := e.dial()
	if got := e.createRaw(c, "e"); got != syscall.EMFILE {
		t.Fatalf("fifth channel: %v, want EMFILE", got)
	}
	expectClosed(t, c)
	conns["b"].Close()
	waitFor(t, "slot free", func() bool {
		c := e.dial()
		return e.createRaw(c, "e") == 0
	})
}

func TestOpenCloseEventsAndData(t *testing.T) {
	e := newEnv(t)
	m := e.create("mmd_hmip")
	expectSilence(t, m) // nothing before a client opens

	s := openSlave(t, e.link("mmd_hmip"))
	if ev := events(t, m, true); ev&EvOpened == 0 {
		t.Fatalf("events 0x%x lack OPENED", ev)
	}
	// slave to multimacd
	s.Write([]byte{1, 2, 3})
	got, err := recv(m, 3*time.Second)
	if err != nil || got.typ != 'D' || !bytes.Equal(got.data, []byte{1, 2, 3}) {
		t.Fatalf("slave data: %q %v", got, err)
	}
	// multimacd to slave
	if _, err := m.Write([]byte{'D', 9, 8, 7, 6}); err != nil {
		t.Fatal(err)
	}
	if b := readSlave(t, s, 4); !bytes.Equal(b, []byte{9, 8, 7, 6}) {
		t.Fatalf("master data: %v", b)
	}
	// all 256 byte values pass unchanged both ways
	all := make([]byte, 256)
	for i := range all {
		all[i] = byte(i)
	}
	m.Write(append([]byte{'D'}, all...))
	if b := readSlave(t, s, 256); !bytes.Equal(b, all) {
		t.Fatal("256 values to the slave changed")
	}
	s.Write(all)
	var back []byte
	for len(back) < 256 {
		d, err := recv(m, 3*time.Second)
		if err != nil || d.typ != 'D' {
			t.Fatalf("%q %v", d, err)
		}
		back = append(back, d.data...)
	}
	if !bytes.Equal(back, all) {
		t.Fatal("256 values to multimacd changed")
	}
	s.Close()
	if ev := events(t, m, false); ev&EvClosed == 0 {
		t.Fatalf("events 0x%x lack CLOSED", ev)
	}
	c := e.st.Channel("mmd_hmip")
	// the counters follow the transfer, so they may lag a moment behind what the test saw
	waitFor(t, "counters", func() bool {
		return c.Opens.Load() == 1 && c.Closes.Load() == 1 && c.ToMMDBytes.Load() == 259 && c.ToSlaveBytes.Load() == 260
	})
}

func TestDataBeyondMaxIsAProtocolError(t *testing.T) {
	e := newEnv(t)
	m := e.create("a")
	m.Write(append([]byte{'D'}, make([]byte, MaxData)...)) // the largest legal message
	expectSilence(t, m)
	m.Write(append([]byte{'D'}, make([]byte, MaxData+1)...))
	expectClosed(t, m)
	waitFor(t, "link gone", func() bool { _, err := os.Lstat(e.link("a")); return err != nil })
	if e.st.Channel("a").Errors.Load() == 0 || !strings.Contains(e.log.String(), "invalid message from multimacd") {
		t.Errorf("no error recorded:\n%s", e.log.String())
	}
}

func TestInvalidMessagesEndTheConnection(t *testing.T) {
	for name, m := range map[string][]byte{"unknown type": {'X', 1}, "events from multimacd": {'E', 0, 0, 0, 0}, "second create": {'C', 'b'}} {
		t.Run(name, func(t *testing.T) {
			e := newEnv(t)
			c := e.create("a")
			c.Write(m)
			expectClosed(t, c)
			waitFor(t, "link gone", func() bool { _, err := os.Lstat(e.link("a")); return err != nil })
		})
	}
}

func TestFlushAtZeroToOne(t *testing.T) {
	e := newEnv(t)
	m := e.create("a")
	c := e.st.Channel("a")
	// multimacd writes while nobody has the slave open: eq3loop keeps it until the next open
	m.Write([]byte{'D', 's', 't', 'a', 'l', 'e'})
	waitFor(t, "stale bytes written", func() bool { return c.ToSlaveBytes.Load() == 5 })
	s := openSlave(t, e.link("a"))
	events(t, m, true)
	m.Write([]byte{'D', 'n', 'e', 'w'})
	if b := readSlave(t, s, 3); string(b) != "new" {
		t.Fatalf("slave read %q, want only the bytes written after the open", b)
	}
	// a second open (1 to 2) must not flush
	m.Write([]byte{'D', 'k', 'e', 'p', 't'})
	waitFor(t, "kept bytes written", func() bool { return c.ToSlaveBytes.Load() == 12 })
	s2 := openSlave(t, e.link("a"))
	expectSilence(t, m)
	if b := readSlave(t, s2, 4); string(b) != "kept" {
		t.Fatalf("second opener read %q", b)
	}
}

func TestSecondOpener(t *testing.T) {
	e := newEnv(t)
	m := e.create("a")
	s1 := openSlave(t, e.link("a"))
	events(t, m, true)
	s2 := openSlave(t, e.link("a"))
	expectSilence(t, m) // no second OPENED
	s1.Close()
	expectSilence(t, m) // still open
	s2.Write([]byte{5})
	if d, err := recv(m, 3*time.Second); err != nil || d.typ != 'D' {
		t.Fatalf("%q %v", d, err)
	}
	s2.Close()
	events(t, m, false)
	if !strings.Contains(e.log.String(), "second client opened the slave") {
		t.Error("no warning about the second opener")
	}
	c := e.st.Channel("a")
	if c.Opens.Load() != 1 || c.Closes.Load() != 1 {
		t.Errorf("%s", e.st)
	}
}

func TestClientKilledWithSlaveOpen(t *testing.T) {
	if _, err := exec.LookPath("sleep"); err != nil {
		t.Skip("no sleep")
	}
	e := newEnv(t)
	m := e.create("a")
	cmd := exec.Command("sh", "-c", `exec sleep 60 3<>"$1"`, "sh", e.link("a"))
	if err := cmd.Start(); err != nil {
		t.Skip(err)
	}
	defer cmd.Wait()
	events(t, m, true)
	cmd.Process.Kill()
	if ev := events(t, m, false); ev&EvClosed == 0 {
		t.Fatalf("events 0x%x", ev)
	}
}

func TestOpenCloseStorm(t *testing.T) {
	e := newEnv(t)
	m := e.create("a")
	const n = 1000
	for i := 0; i < n; i++ {
		f, err := os.OpenFile(e.link("a"), os.O_RDWR|syscall.O_NOCTTY, 0)
		if err != nil {
			t.Fatal(err)
		}
		f.Close()
	}
	c := e.st.Channel("a")
	waitFor(t, "all transitions counted", func() bool { return c.Opens.Load() == n && c.Closes.Load() == n })
	// the messages may be coalesced, but the last state is closed and the socket did not back up
	var last uint32
	count := 0
	for {
		d, err := recv(m, 300*time.Millisecond)
		if err != nil {
			break
		}
		if d.typ != 'E' {
			t.Fatalf("%q", d)
		}
		last = binary.NativeEndian.Uint32(d.data)
		count++
	}
	// (open and close pairs that multimacd never heard of are not reported: no message at all is possible)
	if count > 0 && (last&StOpen != 0 || last&EvClosed == 0) {
		t.Fatalf("%d messages, last 0x%x", count, last)
	}
	t.Logf("%d open/close pairs gave %d event messages", n, count)
	// still works afterwards
	s := openSlave(t, e.link("a"))
	events(t, m, true)
	s.Close()
	events(t, m, false)
}

// A slave that is opened and closed before multimacd was told of the open gives no message: multimacd
// would disconnect a client it never connected and log "refusing upstream disconnect. Client mismatch".
func TestOpenAndCloseBeforeReportIsSilent(t *testing.T) {
	e := newEnv(t)
	m := e.create("a")
	c := e.st.Channel("a")
	// hold the write lock so that the sender cannot report between the open and the close
	e.srv.mu.Lock()
	ch := e.srv.active["a"]
	e.srv.mu.Unlock()
	ch.wmu.Lock()
	f := openSlave(t, e.link("a"))
	waitFor(t, "open counted", func() bool { return c.Opens.Load() == 1 })
	f.Close()
	waitFor(t, "close counted", func() bool { return c.Closes.Load() == 1 })
	ch.wmu.Unlock()
	ch.kickSender()
	expectSilence(t, m)
	// the next real open and close are reported as usual
	s := openSlave(t, e.link("a"))
	events(t, m, true)
	s.Close()
	if ev := events(t, m, false); ev&EvClosed == 0 {
		t.Fatalf("no close event: 0x%x", ev)
	}
}
func TestOpenComesBeforeData(t *testing.T) {
	e := newEnv(t)
	m := e.create("a")
	for i := 0; i < 200; i++ {
		s, err := os.OpenFile(e.link("a"), os.O_RDWR|syscall.O_NOCTTY, 0)
		if err != nil {
			t.Fatal(err)
		}
		s.Write([]byte{'x'})
		s.Close()
		sawOpen, stateOpen := false, true
		for {
			d, err := recv(m, 3*time.Second)
			if err != nil {
				t.Fatalf("round %d: %v", i, err)
			}
			if d.typ == 'E' {
				ev := binary.NativeEndian.Uint32(d.data)
				sawOpen = sawOpen || ev&EvOpened != 0
				stateOpen = ev&StOpen != 0
				continue
			}
			if !sawOpen {
				t.Fatalf("round %d: data before the open event", i)
			}
			break
		}
		// wait for the close of this round before the next one starts (it may have come already)
		for stateOpen {
			d, err := recv(m, 3*time.Second)
			if err != nil {
				t.Fatalf("round %d: %v", i, err)
			}
			if d.typ == 'E' && binary.NativeEndian.Uint32(d.data)&StOpen == 0 {
				stateOpen = false
			}
		}
	}
}

func TestFullPTYDropsAndKeepsWorking(t *testing.T) {
	e := newEnv(t)
	m := e.create("a")
	c := e.st.Channel("a")
	chunk := append([]byte{'D'}, bytes.Repeat([]byte{0x55}, MaxData)...)
	for i := 0; i < 200 && c.Drops.Load() == 0; i++ {
		if _, err := m.Write(chunk); err != nil {
			t.Fatal(err)
		}
		time.Sleep(time.Millisecond)
	}
	waitFor(t, "drop counted", func() bool { return c.Drops.Load() > 0 && c.DropBytes.Load() > 0 })
	if !strings.Contains(e.log.String(), "slave buffer full") {
		t.Error("no log line about the full buffer")
	}
	// the channel is alive: open and close still reach multimacd
	s := openSlave(t, e.link("a"))
	events(t, m, true)
	// the stale bytes are gone after the open
	m.Write([]byte{'D', 'o', 'k'})
	if b := readSlave(t, s, 2); string(b) != "ok" {
		t.Fatalf("read %q", b)
	}
}

func TestMasterDisconnectHangsUpSlave(t *testing.T) {
	e := newEnv(t)
	m := e.create("a")
	s := openSlave(t, e.link("a"))
	events(t, m, true)
	m.Close()
	waitFor(t, "link removed", func() bool { _, err := os.Lstat(e.link("a")); return err != nil })
	s.SetReadDeadline(time.Now().Add(3 * time.Second))
	if _, err := s.Read(make([]byte, 1)); !hungUp(err) {
		t.Fatalf("slave read after the master left: %v, want a hang-up (EOF or EIO)", err)
	}
	// the name is free for the next multimacd
	waitFor(t, "name reusable", func() bool {
		c := e.dial()
		defer c.Close()
		return e.createRaw(c, "a") == 0
	})
}

func TestPartnerOfOtherChannelUnaffected(t *testing.T) {
	e := newEnv(t)
	a, b := e.create("a"), e.create("b")
	sb := openSlave(t, e.link("b"))
	events(t, b, true)
	a.Close()
	waitFor(t, "a gone", func() bool { _, err := os.Lstat(e.link("a")); return err != nil })
	sb.Write([]byte{1})
	if d, err := recv(b, 3*time.Second); err != nil || d.typ != 'D' {
		t.Fatalf("%q %v", d, err)
	}
}

func TestHandshakeTimeout(t *testing.T) {
	e := newEnv(t)
	c := e.dial()
	waitFor(t, "timer armed", func() bool { return e.clk.Pending() > 0 })
	e.clk.Advance(4 * time.Second)
	expectSilence(t, c)
	e.clk.Advance(2 * time.Second)
	expectClosed(t, c)
	if !strings.Contains(e.log.String(), "no create message") {
		t.Errorf("no log line:\n%s", e.log.String())
	}
	// a connection that sent its create in time is not touched by the timer
	m := e.create("a")
	e.clk.Advance(time.Minute)
	expectSilence(t, m)
}

func TestStopRemovesEverything(t *testing.T) {
	e := newEnv(t)
	m := e.create("a")
	s := openSlave(t, e.link("a"))
	events(t, m, true)
	e.cancel()
	e.srv.Wait()
	expectClosed(t, m)
	if _, err := os.Lstat(e.sock); err == nil {
		t.Error("socket file left behind")
	}
	if _, err := os.Lstat(e.link("a")); err == nil {
		t.Error("link left behind")
	}
	s.SetReadDeadline(time.Now().Add(time.Second))
	if _, err := s.Read(make([]byte, 1)); !hungUp(err) {
		t.Errorf("slave read: %v", err)
	}
}

func TestStartRefusals(t *testing.T) {
	dir := t.TempDir()
	log := logx.New(io.Discard, logx.Error)
	plain := filepath.Join(dir, "plain")
	os.WriteFile(plain, nil, 0o600)
	if err := New(Config{Socket: plain, Links: dir, Log: log}).Start(context.Background()); err == nil || !strings.Contains(err.Error(), "not a socket") {
		t.Errorf("file at the socket path: %v", err)
	}
	if err := New(Config{Socket: filepath.Join(dir, "s"), Links: filepath.Join(dir, "none"), Log: log}).Start(context.Background()); err == nil || !strings.Contains(err.Error(), "link directory") {
		t.Errorf("missing link directory: %v", err)
	}
	// a stale socket file is replaced
	sock := filepath.Join(dir, "stale")
	l, err := net.ListenUnix("unixpacket", &net.UnixAddr{Name: sock, Net: "unixpacket"})
	if err != nil {
		t.Skip(err)
	}
	l.SetUnlinkOnClose(false)
	l.Close()
	ctx, cancel := context.WithCancel(context.Background())
	s := New(Config{Socket: sock, Links: dir, Log: log})
	if err := s.Start(ctx); err != nil {
		t.Errorf("stale socket: %v", err)
	}
	cancel()
	s.Wait()
}

func TestTraceDumpAndStatsLine(t *testing.T) {
	e := newEnv(t, func(c *Config) { c.Log = logx.New(e0(c), logx.Trace) })
	m := e.create("mmd_bidcos")
	s := openSlave(t, e.link("mmd_bidcos"))
	events(t, m, true)
	s.Write([]byte{0xde, 0xad})
	recv(m, 3*time.Second)
	m.Write([]byte{'D', 0xbe, 0xef})
	readSlave(t, s, 2)
	waitFor(t, "counters", func() bool {
		c := e.st.Channel("mmd_bidcos")
		return c.ToMMDFrames.Load() == 1 && c.ToSlaveFrames.Load() == 1
	})
	log := traceBuf.String()
	for _, want := range []string{"slave->mmd 2 bytes: dead", "mmd->slave 2 bytes: beef"} {
		if !strings.Contains(log, want) {
			t.Errorf("trace log lacks %q:\n%s", want, log)
		}
	}
	line := e.st.String()
	for _, want := range []string{"loop[mmd_bidcos] ", "to_mmd_frames=1", "to_slave_bytes=2", "opens=1"} {
		if !strings.Contains(line, want) {
			t.Errorf("stats %q lacks %q", line, want)
		}
	}
}

var traceBuf = &lockedBuf{}

func e0(*Config) io.Writer { return traceBuf }

// hungUp: Linux answers a read on a slave whose master is gone with 0 bytes or EIO; rfd treats both as "not connected".
func hungUp(err error) bool { return errors.Is(err, io.EOF) || errors.Is(err, syscall.EIO) }
