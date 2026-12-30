// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Dirk Tostmann <tostmann@gmail.com> and contributors (bmcond)
// Copyright (C) 2025 Alexander Reinert (piVCCU)

package eth

import (
	"bytes"
	"context"
	"encoding/hex"
	"errors"
	"math/rand"
	"strings"
	"syscall"
	"testing"
	"time"
)

func TestCRCCheckValues(t *testing.T) {
	if got := CRC16(nil); got != 0xD77F {
		t.Fatalf("empty: %#04x", got)
	}
	if got := CRC16([]byte("123456789")); got != 0xD2D4 {
		t.Fatalf("123456789: %#04x", got)
	}
}

func TestEncodeVectors(t *testing.T) {
	cases := []struct {
		cmd, seq byte
		payload  []byte
		hex      string
	}{
		{0, 1, []byte{2, 0}, "00010200263c"},
		{2, 5, nil, "02057f13"},
		{7, 9, []byte("ab"), "070961620" + "1d6"},
		{1, 3, nil, "01037507"},
	}
	for _, c := range cases {
		got := Encode(c.cmd, c.seq, c.payload)
		if hex.EncodeToString(got) != c.hex {
			t.Errorf("cmd %d seq %d: %x, want %s", c.cmd, c.seq, got, c.hex)
		}
		cmd, seq, p, err := Decode(got)
		if err != nil || cmd != c.cmd || seq != c.seq || !bytes.Equal(p, c.payload) {
			t.Errorf("round trip of %s: %d %d %x %v", c.hex, cmd, seq, p, err)
		}
	}
}

func TestDecodeRejects(t *testing.T) {
	good := Encode(7, 1, []byte("hello"))
	if _, _, _, err := Decode(good[:3]); !errors.Is(err, ErrShort) {
		t.Errorf("short: %v", err)
	}
	if _, _, _, err := Decode(nil); !errors.Is(err, ErrShort) {
		t.Errorf("nil: %v", err)
	}
	for i := 0; i < len(good)*8; i++ { // every single flipped bit, also in the command byte
		bad := append([]byte(nil), good...)
		bad[i/8] ^= 1 << (i % 8)
		if _, _, _, err := Decode(bad); !errors.Is(err, ErrCRC) {
			t.Fatalf("flipped bit %d accepted (%v)", i, err)
		}
	}
	long := Encode(7, 1, make([]byte, 1496))
	if _, _, p, err := Decode(long); err != nil || len(p) != 1496 {
		t.Errorf("long: %d %v", len(p), err)
	}
}

func TestCodecRoundTripRandom(t *testing.T) {
	r := rand.New(rand.NewSource(3))
	for i := 0; i < 500; i++ {
		p := make([]byte, r.Intn(1497))
		r.Read(p)
		cmd, seq := byte(r.Intn(256)), byte(r.Intn(256))
		c, s, got, err := Decode(Encode(cmd, seq, p))
		if err != nil || c != cmd || s != seq || !bytes.Equal(got, p) {
			t.Fatalf("round %d failed: %v", i, err)
		}
	}
}

func TestHandshakeOrderSequenceAndLog(t *testing.T) {
	e := newEnv(t)
	if err := e.open(context.Background(), true); err != nil {
		t.Fatal(err)
	}
	recs := e.box.records()
	if got := e.box.cmds(); !bytes.Equal(got, []byte{CmdHandshake, CmdStart, CmdReset}) {
		t.Fatalf("commands %v, want handshake, start, reset", got)
	}
	for i, r := range recs { // one counter, first value 1
		if r.seq != byte(i+1) {
			t.Errorf("datagram %d has sequence %d", i, r.seq)
		}
	}
	if !bytes.Equal(recs[0].payload, []byte{ProtocolVersion, 0}) {
		t.Errorf("handshake payload % x, want 02 00", recs[0].payload)
	}
	if e.st.Resets.Load() != 1 {
		t.Errorf("resets %d", e.st.Resets.Load())
	}
	if n, _, _, _ := e.st.Handshake.Snapshot(); n != 1 {
		t.Errorf("handshake latency observations %d", n)
	}
	log := e.log.String()
	for _, want := range []string{"info connect attempt to radio.example:3008", "info handshake OK"} {
		if !strings.Contains(log, want) {
			t.Errorf("log lacks %q:\n%s", want, log)
		}
	}
	if strings.Contains(log, "reconnect") {
		t.Errorf("first connect logged as reconnect:\n%s", log)
	}
}

func TestHandshakeRejectsWrongReplies(t *testing.T) {
	cases := map[string]func(req []byte) []byte{
		"wrong version":     func(req []byte) []byte { return Encode(0, 0, []byte{3, req[1], 7}) },
		"wrong sequence":    func(req []byte) []byte { return Encode(0, 0, []byte{2, req[1] + 1, 7}) },
		"constant sequence": func(req []byte) []byte { return Encode(0, 0, []byte{2, 200, 7}) },
		"too long":          func(req []byte) []byte { return Encode(0, 0, []byte{2, req[1], 7, 0}) },
		"too short":         func(req []byte) []byte { return Encode(0, 0, []byte{2, req[1]}) },
		"wrong command":     func(req []byte) []byte { return Encode(2, 0, []byte{2, req[1], 7}) },
		"bad crc":           func(req []byte) []byte { d := Encode(0, 0, []byte{2, req[1], 7}); d[6] ^= 1; return d },
	}
	for name, reply := range cases {
		t.Run(name, func(t *testing.T) {
			e := newEnv(t)
			e.box.reply = reply
			if err := e.openFail(); err == nil {
				t.Fatal("Open accepted the reply")
			}
			if e.box.count(CmdStart) != 0 {
				t.Error("command 5 sent after a rejected handshake")
			}
			if !e.box.cur().isClosed() {
				t.Error("socket left open")
			}
		})
	}
}

func TestHandshakeNoReply(t *testing.T) {
	e := newEnv(t)
	e.box.alive = false
	if err := e.openFail(); err == nil || !strings.Contains(err.Error(), "no handshake reply") {
		t.Fatalf("err %v", err)
	}
	if !strings.Contains(e.log.String(), "warn connect attempt 1 to radio.example:3008 failed") {
		t.Errorf("log:\n%s", e.log.String())
	}
	if e.tr.RetryDelay() != 500*time.Millisecond {
		t.Errorf("retry delay %v, want a fixed 500 ms", e.tr.RetryDelay())
	}
	if e.st.Errors.Load() == 0 {
		t.Error("failure not counted")
	}
}

func TestDialFailure(t *testing.T) {
	e := newEnv(t)
	e.box.dialErr = errors.New("no such host")
	err := e.tr.Open(context.Background())
	if err == nil || !strings.Contains(err.Error(), "no such host") {
		t.Fatalf("err %v", err)
	}
}

func TestKeepAliveCadence(t *testing.T) {
	e := newEnv(t)
	if err := e.open(context.Background(), true); err != nil {
		t.Fatal(err)
	}
	e.run()
	before := e.box.count(CmdKeepAlive)
	for i := 0; i < 4; i++ {
		e.box.send(CmdKeepAlive, 0, nil) // the box sends one per second too
		e.step(time.Second, time.Second)
	}
	if got := e.box.count(CmdKeepAlive) - before; got != 4 {
		t.Fatalf("%d keep-alives in 4 s, want 4", got)
	}
}

func TestLossAfterFiveSecondsOfSilence(t *testing.T) {
	e := newEnv(t)
	if err := e.open(context.Background(), true); err != nil {
		t.Fatal(err)
	}
	r := e.run()
	e.step(4*time.Second, time.Second)
	if _, done := r.done(); done {
		t.Fatal("lost after 4 s")
	}
	e.step(time.Second, time.Second)
	waitFor(t, "loss", func() bool { _, d := r.done(); return d })
	if !strings.Contains(e.log.String(), "info reconnect attempt") {
		t.Errorf("log lacks 'reconnect attempt':\n%s", e.log.String())
	}
	if _, err := e.tr.Write([]byte("x")); !errors.Is(err, ErrDown) {
		t.Errorf("Write after loss: %v", err)
	}
}

func TestOnlyCommands2And7KeepTheLinkAlive(t *testing.T) {
	e := newEnv(t)
	if err := e.open(context.Background(), true); err != nil {
		t.Fatal(err)
	}
	r := e.run()
	for i := 0; i < 4; i++ { // valid datagrams that do not count
		e.box.send(CmdLED, 0, []byte{1})
		e.box.send(CmdStop, 0, nil)
		e.box.send(CmdHandshake, 0, []byte{2, 1, 7})
		e.step(time.Second, time.Second)
	}
	e.box.send(CmdData, 0, []byte("x")) // data at 4 s counts
	settle()
	e.step(4*time.Second, time.Second)
	if err, done := r.done(); done {
		t.Fatalf("lost at 8 s although data came at 4 s (%v)", err)
	}
	e.step(time.Second, time.Second)
	waitFor(t, "loss at 9 s", func() bool { err, d := r.done(); return d && errors.Is(err, ErrLost) })
}

func TestConnectionRefusedIsIgnored(t *testing.T) {
	e := newEnv(t)
	if err := e.open(context.Background(), true); err != nil {
		t.Fatal(err)
	}
	r := e.run()
	c := e.box.cur()
	for i := 0; i < 3; i++ {
		c.errs <- syscall.ECONNREFUSED
		e.box.mu.Lock()
		e.box.failNext = syscall.ECONNREFUSED
		e.box.mu.Unlock()
		e.step(time.Second, time.Second)
	}
	if _, done := r.done(); done {
		t.Fatal("ECONNREFUSED ended the session before the 5 s rule")
	}
	if e.st.Errors.Load() == 0 {
		t.Error("refusals not counted")
	}
	e.step(2*time.Second, time.Second)
	waitFor(t, "loss by silence", func() bool { err, d := r.done(); return d && errors.Is(err, ErrLost) })
}

func TestReconnect(t *testing.T) {
	e := newEnv(t)
	if err := e.open(context.Background(), true); err != nil {
		t.Fatal(err)
	}
	r := e.run()
	first := e.box.cur()
	e.step(5*time.Second, time.Second)
	waitFor(t, "loss", func() bool { _, d := r.done(); return d })
	startsBefore := e.box.count(CmdStart)
	e.tr.Close()
	if !first.isClosed() {
		t.Fatal("old socket not closed")
	}
	if e.box.count(CmdDisconnect) != 0 {
		t.Error("command 1 sent for a link that was already lost")
	}

	if err := e.open(context.Background(), false); err != nil {
		t.Fatal(err)
	}
	e.box.mu.Lock()
	dials, hosts, hsE := e.box.dials, append([]string(nil), e.box.hosts...), append([]byte(nil), e.box.hsE...)
	e.box.mu.Unlock()
	if dials != 2 || hosts[0] != "radio.example" || hosts[1] != "radio.example" {
		t.Errorf("dials %d hosts %v: the name must be resolved and a socket made for every attempt", dials, hosts)
	}
	if e.box.cur() == first {
		t.Error("the socket was reused")
	}
	if !bytes.Equal(hsE, []byte{0, 7}) {
		t.Errorf("endpoint ids in the handshakes % x, want 00 07", hsE)
	}
	if e.box.count(CmdStart) != startsBefore+1 {
		t.Error("command 5 not sent after the second handshake")
	}
	if e.box.count(CmdReset) != 1 {
		t.Errorf("command 4 sent %d times, want once per process", e.box.count(CmdReset))
	}
	if !strings.Contains(e.log.String(), "info reconnect OK") {
		t.Errorf("log lacks 'reconnect OK':\n%s", e.log.String())
	}
	if strings.Count(e.log.String(), "handshake OK") != 1 {
		t.Errorf("'handshake OK' must appear once:\n%s", e.log.String())
	}
	if _, err := e.tr.Write([]byte("abc")); err != nil {
		t.Errorf("Write after reconnect: %v", err)
	}
}

func TestGarbageIsDropped(t *testing.T) {
	e := newEnv(t)
	if err := e.open(context.Background(), true); err != nil {
		t.Fatal(err)
	}
	r := e.run()
	rnd := rand.New(rand.NewSource(7))
	c := e.box.cur()
	invalid := 0
	push := func(d []byte) {
		if _, _, _, err := Decode(d); err != nil && len(d) > 0 { // an empty datagram is not delivered
			invalid++
		}
		c.in <- d
	}
	for i := 0; i < 200; i++ {
		switch i % 4 {
		case 0:
			d := make([]byte, rnd.Intn(40))
			rnd.Read(d)
			push(d)
		case 1:
			d := make([]byte, 3000)
			rnd.Read(d)
			push(d)
		case 2:
			d := Encode(CmdData, byte(i), []byte("junk"))
			d[len(d)-1] ^= 0xFF
			push(d)
		case 3:
			push(Encode([]byte{3, 6, 9, 255}[(i/4)%4], byte(i), []byte{1, 2, 3}))
		}
	}
	waitFor(t, "datagrams consumed", func() bool { return len(e.tr.rx) == 0 })
	// The run loop may still be handling the last datagrams it took from the channel.
	waitFor(t, "bad datagrams counted", func() bool { return e.st.Bad.Load() >= uint64(invalid) })
	settle()
	if got := r.received(); len(got) != 0 {
		t.Fatalf("garbage reached the sink: % x", got)
	}
	if got := e.st.Bad.Load(); got != uint64(invalid) {
		t.Errorf("bad %d, want %d", got, invalid)
	}
	if _, done := r.done(); done {
		t.Fatal("Run ended")
	}
	e.box.send(CmdData, 1, []byte("after garbage"))
	waitFor(t, "valid data after garbage", func() bool { return string(r.received()) == "after garbage" })
}

func TestDataBothWays(t *testing.T) {
	e := newEnv(t)
	if err := e.open(context.Background(), true); err != nil {
		t.Fatal(err)
	}
	r := e.run()
	e.box.send(CmdData, 0, []byte("from the module"))
	e.box.send(CmdData, 0, []byte{0, 1, 2, 0xFF, 0xFC})
	waitFor(t, "data", func() bool { return len(r.received()) == 15+5 })
	if got := r.received(); !bytes.Equal(got, append([]byte("from the module"), 0, 1, 2, 0xFF, 0xFC)) {
		t.Fatalf("got % x", got)
	}

	payload := make([]byte, 3000)
	rand.New(rand.NewSource(1)).Read(payload)
	n, err := e.tr.Write(payload)
	if err != nil || n != 3000 {
		t.Fatalf("Write: %d %v", n, err)
	}
	e.box.mu.Lock()
	got := append([]byte(nil), e.box.data...)
	e.box.mu.Unlock()
	if !bytes.Equal(got, payload) {
		t.Fatal("data to the box differs")
	}
	var sizes []int
	var seqs []byte
	for _, rec := range e.box.records() {
		if rec.cmd == CmdData {
			sizes = append(sizes, len(rec.payload))
			seqs = append(seqs, rec.seq)
		}
	}
	if len(sizes) != 3 || sizes[0] != 1468 || sizes[1] != 1468 || sizes[2] != 64 {
		t.Errorf("chunk sizes %v, want 1468 1468 64", sizes)
	}
	if seqs[1] != seqs[0]+1 || seqs[2] != seqs[1]+1 {
		t.Errorf("sequences %v are not consecutive", seqs)
	}
}

func TestWriteIsDiscardedWhileDown(t *testing.T) {
	e := newEnv(t)
	if n, err := e.tr.Write([]byte("before open")); n != 0 || !errors.Is(err, ErrDown) {
		t.Fatalf("before Open: %d %v", n, err)
	}
	if e.box.dials != 0 {
		t.Fatal("Write dialed")
	}
}

func TestSequenceWrapsAt255(t *testing.T) {
	e := newEnv(t)
	if err := e.open(context.Background(), true); err != nil {
		t.Fatal(err)
	}
	for i := 0; i < 300; i++ {
		if _, err := e.tr.Write([]byte{byte(i)}); err != nil {
			t.Fatal(err)
		}
	}
	recs := e.box.records()
	seen255 := false
	for i, r := range recs {
		if r.seq != byte(i+1) { // byte arithmetic wraps like the counter
			t.Fatalf("datagram %d has sequence %d, want %d", i, r.seq, byte(i+1))
		}
		if r.seq == 255 && i+1 < len(recs) {
			seen255 = true
			if recs[i+1].seq != 0 {
				t.Fatalf("255 is followed by %d", recs[i+1].seq)
			}
		}
	}
	if !seen255 {
		t.Fatal("the test did not reach 255")
	}
}

func TestCancelDuringHandshakeWait(t *testing.T) {
	e := newEnv(t)
	e.box.alive = false
	ctx, cancel := context.WithCancel(context.Background())
	errc := make(chan error, 1)
	go func() { errc <- e.tr.Open(ctx) }()
	waitFor(t, "handshake timer", func() bool { return e.clk.Pending() >= 1 })
	cancel()
	select {
	case err := <-errc:
		if !errors.Is(err, context.Canceled) {
			t.Fatalf("err %v", err)
		}
	case <-time.After(time.Second):
		t.Fatal("Open did not stop")
	}
	if !e.box.cur().isClosed() {
		t.Error("socket left open")
	}
}

func TestCancelDuringResetWait(t *testing.T) {
	e := newEnv(t)
	ctx, cancel := context.WithCancel(context.Background())
	errc := make(chan error, 1)
	go func() { errc <- e.tr.Open(ctx) }()
	waitFor(t, "reset wait timer", func() bool { return e.clk.Pending() >= 2 })
	cancel()
	if err := <-errc; !errors.Is(err, context.Canceled) {
		t.Fatalf("err %v", err)
	}
	if !e.box.cur().isClosed() || e.box.count(CmdDisconnect) != 1 {
		t.Error("socket or disconnect command missing")
	}
}

func TestCloseSendsDisconnectOnce(t *testing.T) {
	e := newEnv(t)
	if err := e.open(context.Background(), true); err != nil {
		t.Fatal(err)
	}
	conn := e.box.cur()
	e.tr.Close()
	e.tr.Close()
	if e.box.count(CmdDisconnect) != 1 {
		t.Errorf("command 1 sent %d times", e.box.count(CmdDisconnect))
	}
	if !conn.isClosed() {
		t.Error("socket open")
	}
}

func TestRunStopsOnCancel(t *testing.T) {
	e := newEnv(t)
	if err := e.open(context.Background(), true); err != nil {
		t.Fatal(err)
	}
	r := e.run()
	r.cancel()
	select {
	case err := <-r.errc:
		if err != nil {
			t.Fatalf("err %v", err)
		}
	case <-time.After(time.Second):
		t.Fatal("Run did not stop")
	}
}
