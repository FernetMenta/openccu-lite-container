// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Dirk Tostmann <tostmann@gmail.com> and contributors (bmcond)
// Copyright (C) 2025 Alexander Reinert (piVCCU)

package pty

import (
	"bytes"
	"errors"
	"io"
	"math/rand"
	"os"
	"path/filepath"
	"syscall"
	"testing"
	"time"
)

func openPTY(t *testing.T) (*PTY, string) {
	t.Helper()
	if _, err := os.Stat("/dev/ptmx"); err != nil {
		t.Skip("no /dev/ptmx")
	}
	link := filepath.Join(t.TempDir(), "raw-uart")
	p, err := Open(link)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { p.Close() })
	return p, link
}

func openSlave(t *testing.T, link string) *os.File {
	t.Helper()
	f, err := os.OpenFile(link, os.O_RDWR|syscall.O_NOCTTY, 0)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { f.Close() })
	return f
}

func allBytes() []byte {
	b := make([]byte, 256)
	for i := range b {
		b[i] = byte(i)
	}
	return b
}

func cpu() time.Duration {
	var r syscall.Rusage
	syscall.Getrusage(syscall.RUSAGE_SELF, &r)
	return time.Duration(r.Utime.Nano() + r.Stime.Nano())
}

func TestAllByteValuesBothWays(t *testing.T) {
	p, link := openPTY(t)
	s := openSlave(t, link)
	want := append(allBytes(), func() []byte { b := make([]byte, 3000); rand.New(rand.NewSource(1)).Read(b); return b }()...)

	// master to slave
	w, d, err := p.Write(want[:256])
	if err != nil || w != 256 || d != 0 {
		t.Fatalf("write: %d %d %v", w, d, err)
	}
	s.SetReadDeadline(time.Now().Add(3 * time.Second))
	got := make([]byte, 256)
	if _, err := io.ReadFull(s, got); err != nil || !bytes.Equal(got, want[:256]) {
		t.Fatalf("master to slave: %v\n got % x", err, got)
	}

	// slave to master, 256 values and 3000 random bytes
	go s.Write(want)
	back := make([]byte, 0, len(want))
	buf := make([]byte, 4096)
	deadline := time.Now().Add(3 * time.Second)
	for len(back) < len(want) && time.Now().Before(deadline) {
		n, err := p.Read(buf)
		if err != nil {
			t.Fatal(err)
		}
		back = append(back, buf[:n]...)
	}
	if !bytes.Equal(back, want) {
		t.Fatalf("slave to master: got %d bytes, differ from the %d sent", len(back), len(want))
	}
}

func TestIdleUsesNoCPU(t *testing.T) {
	p, _ := openPTY(t)
	done := make(chan struct{})
	go func() {
		p.Read(make([]byte, 64))
		close(done)
	}()
	time.Sleep(100 * time.Millisecond) // let the reader park
	before := cpu()
	time.Sleep(time.Second)
	if used := cpu() - before; used > 10*time.Millisecond {
		t.Fatalf("idle CPU %v in 1 s, want below 10 ms", used)
	}
	select {
	case <-done:
		t.Fatal("Read returned while idle")
	default:
	}
}

func TestCloseAndReopenWithoutSpin(t *testing.T) {
	p, link := openPTY(t)
	reads := make(chan error, 8)
	go func() {
		buf := make([]byte, 64)
		for {
			_, err := p.Read(buf)
			if err != nil {
				reads <- err
				return
			}
		}
	}()
	for i := 0; i < 3; i++ {
		s := openSlave(t, link)
		s.Write([]byte("x"))
		time.Sleep(20 * time.Millisecond)
		s.Close()
	}
	time.Sleep(100 * time.Millisecond)
	before := cpu()
	time.Sleep(time.Second)
	if used := cpu() - before; used > 10*time.Millisecond {
		t.Fatalf("CPU %v in 1 s after the slave was closed, want below 10 ms", used)
	}
	select {
	case err := <-reads:
		t.Fatalf("Read failed after the client closed the slave: %v", err)
	default:
	}
}

func TestFullPTYDropsAndContinues(t *testing.T) {
	p, link := openPTY(t)
	data := make([]byte, 40000)
	w, d, err := p.Write(data)
	if err != nil {
		t.Fatal(err)
	}
	if w == 0 || w >= len(data) || d != len(data)-w {
		t.Fatalf("written %d dropped %d of %d", w, d, len(data))
	}
	if w < 4096 || w > 24000 {
		t.Logf("note: PTY accepted %d bytes before EAGAIN (spec P-07 says about 20480)", w)
	}
	// data written before the first client opens is delivered to that client
	s := openSlave(t, link)
	s.SetReadDeadline(time.Now().Add(2 * time.Second))
	got := 0
	buf := make([]byte, 8192)
	for got < w {
		n, err := s.Read(buf)
		if err != nil {
			t.Fatalf("after %d of %d bytes: %v", got, w, err)
		}
		got += n
	}
	// the PTY works again
	if w2, d2, err := p.Write([]byte("abc")); err != nil || w2 != 3 || d2 != 0 {
		t.Fatalf("write after drain: %d %d %v", w2, d2, err)
	}
}

func TestLinkReplacedAndRemoved(t *testing.T) {
	if _, err := os.Stat("/dev/ptmx"); err != nil {
		t.Skip("no /dev/ptmx")
	}
	dir := t.TempDir()
	link := filepath.Join(dir, "raw-uart")
	if err := os.Symlink("/nonexistent", link); err != nil {
		t.Fatal(err)
	}
	p, err := Open(link)
	if err != nil {
		t.Fatal(err)
	}
	if got, _ := os.Readlink(link); got != p.SlaveName() {
		t.Fatalf("link points to %q, want %q", got, p.SlaveName())
	}
	p.Close()
	if _, err := os.Lstat(link); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("link still there after Close: %v", err)
	}
}

func TestNonLinkRefused(t *testing.T) {
	if _, err := os.Stat("/dev/ptmx"); err != nil {
		t.Skip("no /dev/ptmx")
	}
	path := filepath.Join(t.TempDir(), "raw-uart")
	if err := os.WriteFile(path, []byte("keep"), 0o600); err != nil {
		t.Fatal(err)
	}
	p, err := Open(path)
	if p != nil || !errors.Is(err, ErrNotLink) {
		t.Fatalf("got %v %v, want ErrNotLink", p, err)
	}
	if b, _ := os.ReadFile(path); string(b) != "keep" {
		t.Fatal("the file was touched")
	}
}

func TestUnwritableDirectory(t *testing.T) {
	if _, err := os.Stat("/dev/ptmx"); err != nil {
		t.Skip("no /dev/ptmx")
	}
	if os.Getuid() == 0 {
		t.Skip("root ignores directory modes")
	}
	dir := t.TempDir()
	if err := os.Chmod(dir, 0o500); err != nil {
		t.Fatal(err)
	}
	defer os.Chmod(dir, 0o700)
	if p, err := Open(filepath.Join(dir, "raw-uart")); err == nil {
		p.Close()
		t.Fatal("no error for an unwritable directory")
	}
}

func TestLinkNotRemovedWhenReplaced(t *testing.T) {
	p, link := openPTY(t)
	os.Remove(link)
	os.Symlink("/other", link)
	p.Close()
	if got, _ := os.Readlink(link); got != "/other" {
		t.Fatalf("Close removed a link that is not ours: %q", got)
	}
}
