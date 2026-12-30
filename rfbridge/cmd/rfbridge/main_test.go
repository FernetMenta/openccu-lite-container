// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Dirk Tostmann <tostmann@gmail.com> and contributors (bmcond)
// Copyright (C) 2025 Alexander Reinert (piVCCU)

package main

import (
	"bytes"
	"encoding/binary"
	"errors"
	"io"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"testing"
	"time"
)

func TestMain(m *testing.M) {
	if os.Getenv("RFBRIDGE_TEST_AS_MAIN") == "1" { // the test binary plays the program
		main()
		return
	}
	os.Exit(m.Run())
}

func TestParse(t *testing.T) {
	cases := []struct {
		name string
		args []string
		code int // -1: options returned
	}{
		{"eth", []string{"-E", "box.local:3008"}, -1},
		{"eth default port", []string{"-E", "192.168.1.5"}, -1},
		{"usb", []string{"-U", "10c4:8c07"}, -1},
		{"all options", []string{"-E", "h:1", "--raw-uart=/tmp/x", "--usb-detach", "--log-level=debug", "--stats-interval=0", "--leds", "off", "--rt-prio=5", "--nice=-5"}, -1},
		{"seconds as interval", []string{"-E", "h", "--stats-interval", "30"}, -1},
		{"none", []string{}, 2},
		{"both", []string{"-U", "10c4:8c07", "-E", "h"}, 2},
		{"bad usb id", []string{"-U", "10c4"}, 2},
		{"bad usb hex", []string{"-U", "zzzz:0001"}, 2},
		{"bad port", []string{"-E", "h:99999"}, 2},
		{"empty host", []string{"-E", ":3008"}, 2},
		{"bad level", []string{"-E", "h", "--log-level=loud"}, 2},
		{"bad leds", []string{"-E", "h", "--leds=dim"}, 2},
		{"bad interval", []string{"-E", "h", "--stats-interval=soon"}, 2},
		{"unknown flag", []string{"-E", "h", "--frob"}, 2},
		{"extra argument", []string{"-E", "h", "x"}, 2},
		{"loop mode", []string{"-E", "h", "--loop-socket=/tmp/s", "--loop-links=/tmp"}, -1},
		{"loop mode, default links", []string{"-E", "h", "--loop-socket=/tmp/s"}, -1},
		{"links without socket", []string{"-E", "h", "--loop-links=/tmp"}, 2},
		{"help", []string{"-h"}, 0},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			var buf bytes.Buffer
			o, code := parse(c.args, &buf)
			if code != c.code || (code == -1) != (o != nil) {
				t.Fatalf("code %d options %v, want code %d\n%s", code, o, c.code, buf.String())
			}
			if code != -1 && !strings.Contains(buf.String(), "usage: rfbridge") {
				t.Errorf("no usage text:\n%s", buf.String())
			}
		})
	}
}

func TestParseValues(t *testing.T) {
	o, code := parse([]string{"-E", "box:4000", "--stats-interval=2m", "--log-level", "trace"}, &bytes.Buffer{})
	if code != -1 || o.ethHost != "box" || o.ethPort != 4000 || o.interval != 2*time.Minute || o.level.String() != "trace" || o.link != defaultLink {
		t.Fatalf("%+v %d", o, code)
	}
	o, _ = parse([]string{"-U", "10C4:8C07"}, &bytes.Buffer{})
	if o.usb != "10c4:8c07" || o.interval != 60*time.Second {
		t.Fatalf("%+v", o)
	}
}

func TestParseUSBID(t *testing.T) {
	if v, p := parseUSBID("10c4:8c07"); v != 0x10c4 || p != 0x8c07 {
		t.Fatalf("%04x:%04x", v, p)
	}
	if ledText("") != "untouched" || ledText("off") != "off" {
		t.Fatal("ledText")
	}
}

// udpBox answers the handshake like the HB-RF-ETH, just enough for the process test below.
func udpBox(t *testing.T) (port int, stop func()) {
	return udpBoxMute(t, new(atomic.Bool))
}

// udpBoxMute is udpBox that stops answering while mute is set.
func udpBoxMute(t *testing.T, mute *atomic.Bool) (port int, stop func()) {
	t.Helper()
	pc, err := net.ListenPacket("udp4", "127.0.0.1:0")
	if err != nil {
		t.Skip("no loopback UDP")
	}
	go func() {
		buf := make([]byte, 2048)
		for {
			n, from, err := pc.ReadFrom(buf)
			if err != nil {
				return
			}
			if n >= 6 && buf[0] == 0 && !mute.Load() {
				d := []byte{0, 0, 2, buf[1], 7}
				crc := uint16(0xD77F)
				for _, c := range d {
					crc ^= uint16(c) << 8
					for i := 0; i < 8; i++ {
						if crc&0x8000 != 0 {
							crc = crc<<1 ^ 0x8005
						} else {
							crc <<= 1
						}
					}
				}
				d = binary.BigEndian.AppendUint16(d, crc)
				pc.WriteTo(d, from)
			}
		}
	}()
	return pc.LocalAddr().(*net.UDPAddr).Port, func() { pc.Close() }
}

func TestProcessStopsOnSignal(t *testing.T) {
	if _, err := os.Stat("/dev/ptmx"); err != nil {
		t.Skip("no /dev/ptmx")
	}
	port, stop := udpBox(t)
	defer stop()
	link := filepath.Join(t.TempDir(), "raw-uart")
	for _, sig := range []syscall.Signal{syscall.SIGTERM, syscall.SIGINT} {
		cmd := exec.Command(os.Args[0], "-E", "127.0.0.1:"+itoa(port), "--raw-uart="+link, "--log-level=debug", "--stats-interval=0")
		cmd.Env = append(os.Environ(), "RFBRIDGE_TEST_AS_MAIN=1")
		var out lockedBuf
		cmd.Stderr = &out
		if err := cmd.Start(); err != nil {
			t.Fatal(err)
		}
		deadline := time.Now().Add(5 * time.Second)
		for !strings.Contains(out.String(), "handshake OK") && time.Now().Before(deadline) {
			time.Sleep(20 * time.Millisecond)
		}
		if _, err := os.Lstat(link); err != nil {
			cmd.Process.Kill()
			t.Fatalf("no link: %v\n%s", err, out.String())
		}
		// SIGUSR1 raises the level one step
		cmd.Process.Signal(syscall.SIGUSR1)
		time.Sleep(100 * time.Millisecond)
		begin := time.Now()
		cmd.Process.Signal(sig)
		done := make(chan error, 1)
		go func() { done <- cmd.Wait() }()
		select {
		case err := <-done:
			if err != nil {
				t.Fatalf("%v: exit %v\n%s", sig, err, out.String())
			}
		case <-time.After(3 * time.Second):
			cmd.Process.Kill()
			t.Fatalf("%v: not stopped\n%s", sig, out.String())
		}
		if d := time.Since(begin); d > time.Second {
			t.Errorf("%v: stop took %v", sig, d)
		}
		if _, err := os.Lstat(link); err == nil {
			t.Errorf("%v: link left behind", sig)
		}
		for _, want := range []string{"handshake OK", "log level now trace", "stats frames_rx=0"} {
			if !strings.Contains(out.String(), want) {
				t.Errorf("%v: log lacks %q:\n%s", sig, want, out.String())
			}
		}
		if strings.Contains(out.String(), "\n20") || strings.HasPrefix(out.String(), "20") {
			t.Errorf("log lines carry a timestamp:\n%s", out.String())
		}
	}
}

func itoa(n int) string { return strconv.Itoa(n) }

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

func TestParseLoop(t *testing.T) {
	o, _ := parse([]string{"-E", "h", "--raw-uart=/run/x/raw-uart", "--loop-socket=/run/x/mmd.sock"}, &bytes.Buffer{})
	if o.loopSock != "/run/x/mmd.sock" || o.loopDir != "/run/x" {
		t.Fatalf("%+v", o)
	}
	o, _ = parse([]string{"-E", "h"}, &bytes.Buffer{})
	if o.loopSock != "" || o.loopDir != "" {
		t.Fatalf("loop mode is on without a flag: %+v", o)
	}
}

type process struct {
	cmd  *exec.Cmd
	out  *lockedBuf
	done chan error
}

func startProcess(t *testing.T, args ...string) *process {
	t.Helper()
	cmd := exec.Command(os.Args[0], args...)
	cmd.Env = append(os.Environ(), "RFBRIDGE_TEST_AS_MAIN=1")
	p := &process{cmd: cmd, out: &lockedBuf{}, done: make(chan error, 1)}
	cmd.Stderr = p.out
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	go func() { p.done <- cmd.Wait() }()
	t.Cleanup(func() { cmd.Process.Kill() })
	return p
}

func (p *process) waitLog(t *testing.T, want string, d time.Duration) {
	t.Helper()
	deadline := time.Now().Add(d)
	for !strings.Contains(p.out.String(), want) {
		if time.Now().After(deadline) {
			t.Fatalf("log lacks %q:\n%s", want, p.out.String())
		}
		time.Sleep(20 * time.Millisecond)
	}
}

func exitCode(err error) int {
	if err == nil {
		return 0
	}
	var ee *exec.ExitError
	if errors.As(err, &ee) {
		return ee.ExitCode()
	}
	return -1
}

// createSlave plays multimacd: connects to the loop socket and creates one slave.
func createSlave(t *testing.T, sock, name string) *net.UnixConn {
	t.Helper()
	c, err := net.DialUnix("unixpacket", nil, &net.UnixAddr{Name: sock, Net: "unixpacket"})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { c.Close() })
	c.Write(append([]byte{'C'}, name...))
	b := make([]byte, 64)
	c.SetReadDeadline(time.Now().Add(3 * time.Second))
	n, err := c.Read(b)
	if err != nil || n != 5 || b[0] != 'R' || binary.NativeEndian.Uint32(b[1:]) != 0 {
		t.Fatalf("create %s: %v % x", name, err, b[:n])
	}
	return c
}

func TestLoopModeServesAndStops(t *testing.T) {
	if _, err := os.Stat("/dev/ptmx"); err != nil {
		t.Skip("no /dev/ptmx")
	}
	port, stop := udpBox(t)
	defer stop()
	dir := t.TempDir()
	sock, link := filepath.Join(dir, "mmd.sock"), filepath.Join(dir, "raw-uart")
	p := startProcess(t, "-E", "127.0.0.1:"+itoa(port), "--raw-uart="+link, "--loop-socket="+sock, "--stats-interval=0", "--log-level=debug")
	p.waitLog(t, "loop: listening", 5*time.Second)
	m := createSlave(t, sock, "mmd_hmip")
	if _, err := os.Lstat(filepath.Join(dir, "mmd_hmip")); err != nil {
		t.Fatalf("no slave link: %v", err)
	}
	_ = m
	p.cmd.Process.Signal(syscall.SIGTERM)
	select {
	case err := <-p.done:
		if exitCode(err) != 0 {
			t.Fatalf("exit %v\n%s", err, p.out.String())
		}
	case <-time.After(3 * time.Second):
		t.Fatalf("not stopped\n%s", p.out.String())
	}
	for _, f := range []string{sock, link, filepath.Join(dir, "mmd_hmip")} {
		if _, err := os.Lstat(f); err == nil {
			t.Errorf("%s left behind", f)
		}
	}
	if !strings.Contains(p.out.String(), "stats frames_rx=0") || !strings.Contains(p.out.String(), "loop[mmd_hmip] ") {
		t.Errorf("final stats line lacks the loop counters:\n%s", p.out.String())
	}
}

func TestLoopModeSocketErrorIsFatal(t *testing.T) {
	port, stop := udpBox(t)
	defer stop()
	dir := t.TempDir()
	plain := filepath.Join(dir, "plain")
	os.WriteFile(plain, nil, 0o600)
	p := startProcess(t, "-E", "127.0.0.1:"+itoa(port), "--raw-uart="+filepath.Join(dir, "raw-uart"), "--loop-socket="+plain)
	select {
	case err := <-p.done:
		if exitCode(err) != 1 || !strings.Contains(p.out.String(), "not a socket") {
			t.Fatalf("exit %v\n%s", err, p.out.String())
		}
	case <-time.After(3 * time.Second):
		t.Fatalf("still running\n%s", p.out.String())
	}
}

// A lost and recovered radio link ends the process with status 75 in loop mode and closes the
// loop sockets, so that the supervisor restarts multimacd and its clients (Task 25 decision 3).
func TestLoopModeReconnectExits75(t *testing.T) {
	if testing.Short() {
		t.Skip("takes about 8 s (the box must stay silent for the 5 s loss timeout)")
	}
	if _, err := os.Stat("/dev/ptmx"); err != nil {
		t.Skip("no /dev/ptmx")
	}
	var mute atomic.Bool
	port, stop := udpBoxMute(t, &mute)
	defer stop()
	dir := t.TempDir()
	sock := filepath.Join(dir, "mmd.sock")
	p := startProcess(t, "-E", "127.0.0.1:"+itoa(port), "--raw-uart="+filepath.Join(dir, "raw-uart"), "--loop-socket="+sock, "--stats-interval=0")
	p.waitLog(t, "handshake OK", 5*time.Second)
	m := createSlave(t, sock, "mmd_hmip")
	mute.Store(true)
	p.waitLog(t, "reconnect attempt: no data", 10*time.Second)
	mute.Store(false)
	select {
	case err := <-p.done:
		if exitCode(err) != exitChainRestart {
			t.Fatalf("exit %v, want %d\n%s", err, exitChainRestart, p.out.String())
		}
	case <-time.After(10 * time.Second):
		t.Fatalf("no exit after the reconnect\n%s", p.out.String())
	}
	m.SetReadDeadline(time.Now().Add(time.Second))
	if _, err := m.Read(make([]byte, 8)); err == nil {
		t.Error("loop connection still delivers data")
	} else if !errors.Is(err, io.EOF) && !errors.Is(err, syscall.ECONNRESET) {
		t.Errorf("loop connection not closed: %v", err)
	}
	if !strings.Contains(p.out.String(), "supervisor restarts") {
		t.Errorf("no log line about the restart:\n%s", p.out.String())
	}
}
