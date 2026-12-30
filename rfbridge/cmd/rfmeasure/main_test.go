// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Dirk Tostmann <tostmann@gmail.com> and contributors (bmcond)
// Copyright (C) 2025 Alexander Reinert (piVCCU)

package main

import (
	"bytes"
	"encoding/hex"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"

	"rfbridge/internal/pty"
)

// Vectors computed with tests/fake-radio.py (hm_frame), which the emulated module uses.
func TestBuildFrameVectors(t *testing.T) {
	cases := []struct {
		dst, cnt, cmd byte
		data          []byte
		hex           string
	}{
		{0xFE, 0, 1, nil, "fd0003fe0001141e"},
		{0xFE, 1, 1, nil, "fd0003fe0101921d"},
		{0xFE, 0xFD, 1, nil, "fd0003fefc7d011a12"}, // counter 0xFD is escaped
		{0xFE, 0xFC, 1, nil, "fd0003fefc7c019c11"},
		{0xFE, 5, 5, []byte("\x01HMIP_TRX_App"), "fd0010fe050501484d49505f5452585f417070c9fe"},
	}
	for _, c := range cases {
		want, _ := hex.DecodeString(strings.ReplaceAll(c.hex, " ", ""))
		got := buildFrame(c.dst, c.cnt, c.cmd, c.data)
		if !bytes.Equal(got, want) {
			t.Errorf("dst %02x cnt %02x cmd %02x: %x, want %x", c.dst, c.cnt, c.cmd, got, want)
		}
	}
}

func TestFrameParser(t *testing.T) {
	var p frameParser
	frames := p.feed(append([]byte{1, 2, 3}, buildFrame(0xFE, 5, 5, []byte("\x01HMIP_TRX_App"))...))
	if len(frames) != 1 || frames[0].dst != 0xFE || frames[0].cnt != 5 || frames[0].cmd != 5 || string(frames[0].data) != "\x01HMIP_TRX_App" {
		t.Fatalf("%+v", frames)
	}
	// Escaped bytes in counter and data, one byte at a time.
	var got []frame
	for _, b := range buildFrame(0x01, 0xFD, 0x04, []byte{0xFC, 0xFD, 0x7F}) {
		got = append(got, p.feed([]byte{b})...)
	}
	if len(got) != 1 || got[0].cnt != 0xFD || !bytes.Equal(got[0].data, []byte{0xFC, 0xFD, 0x7F}) {
		t.Fatalf("%+v", got)
	}
	// A bad CRC is counted and dropped, the next frame is fine.
	bad := buildFrame(0xFE, 7, 5, nil)
	bad[len(bad)-1] ^= 1
	frames = p.feed(append(bad, buildFrame(0xFE, 8, 5, nil)...))
	if len(frames) != 1 || frames[0].cnt != 8 || p.Bad != 1 {
		t.Fatalf("%+v bad %d", frames, p.Bad)
	}
	// An absurd length is noise, the parser recovers at the next start byte.
	frames = p.feed(append([]byte{0xFD, 0xFF, 0xFF, 1, 2}, buildFrame(0xFE, 9, 5, nil)...))
	if len(frames) != 1 || frames[0].cnt != 9 {
		t.Fatalf("%+v", frames)
	}
}

func TestPercentile(t *testing.T) {
	var s []time.Duration
	for i := 1; i <= 100; i++ {
		s = append(s, time.Duration(i)*time.Microsecond)
	}
	for q, want := range map[float64]time.Duration{0.50: 50, 0.95: 95, 0.99: 99, 1: 100, 0.001: 1, 0: 1} {
		if got := percentile(s, q); got != want*time.Microsecond {
			t.Errorf("p%v = %v, want %v", q, got, want)
		}
	}
	if percentile(nil, 0.5) != 0 || percentile(s[:1], 0.99) != time.Microsecond {
		t.Error("edge cases")
	}
}

func TestResultString(t *testing.T) {
	r := result{count: 5, lost: 1, samples: []time.Duration{400 * time.Microsecond, 100 * time.Microsecond, 300 * time.Microsecond, 200 * time.Microsecond}}
	want := "requests=5 answered=4 lost=1 bad_frames=0\nround trip in microseconds: min=100 p50=200 p95=400 p99=400 max=400\n"
	if got := r.String(); got != want {
		t.Errorf("%q", got)
	}
	if got := (result{count: 3, lost: 3}).String(); !strings.Contains(got, "no answer received") {
		t.Errorf("%q", got)
	}
}

// module plays the radio module behind a PTY: it answers the frames it parses.
type module struct {
	p      *pty.PTY
	mu     sync.Mutex
	seen   []frame
	answer func(f frame) [][]byte // nil answers nothing
}

func startModule(t *testing.T, answer func(f frame) [][]byte) (*module, string) {
	t.Helper()
	link := filepath.Join(t.TempDir(), "raw-uart")
	p, err := pty.Open(link)
	if err != nil {
		t.Skipf("no PTY here: %v", err)
	}
	m := &module{p: p, answer: answer}
	go func() {
		var parser frameParser
		buf := make([]byte, 1024)
		for {
			n, err := p.Read(buf)
			for _, f := range parser.feed(buf[:n]) {
				m.mu.Lock()
				m.seen = append(m.seen, f)
				m.mu.Unlock()
				for _, a := range answer(f) {
					p.Write(a)
				}
			}
			if err != nil {
				return
			}
		}
	}()
	t.Cleanup(func() { p.Close() })
	return m, link
}

func echo(f frame) [][]byte {
	return [][]byte{buildFrame(f.dst, f.cnt, 0x05, []byte("\x01HMIP_TRX_App"))}
}

func TestMeasureAgainstAPTYModule(t *testing.T) {
	m, link := startModule(t, echo)
	f, err := os.OpenFile(link, os.O_RDWR|syscall.O_NOCTTY, 0)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	res, err := measure(f, measureConfig{count: 30, interval: 0, timeout: time.Second, dst: 0xFE, cmd: 0x01})
	if err != nil {
		t.Fatal(err)
	}
	if len(res.samples) != 30 || res.lost != 0 {
		t.Fatalf("answered %d lost %d", len(res.samples), res.lost)
	}
	for _, d := range res.samples {
		if d <= 0 || d > time.Second {
			t.Fatalf("sample %v", d)
		}
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	if len(m.seen) != 30 {
		t.Fatalf("module saw %d requests", len(m.seen))
	}
	for i, fr := range m.seen {
		if fr.dst != 0xFE || fr.cmd != 1 || fr.cnt != byte(i) {
			t.Errorf("request %d: %+v", i, fr)
		}
	}
}

func TestMeasureLostWrongCounterAndBadFrame(t *testing.T) {
	// No answer: every request is lost after the timeout.
	_, link := startModule(t, func(frame) [][]byte { return nil })
	f, err := os.OpenFile(link, os.O_RDWR|syscall.O_NOCTTY, 0)
	if err != nil {
		t.Fatal(err)
	}
	res, err := measure(f, measureConfig{count: 3, timeout: 30 * time.Millisecond, dst: 0xFE, cmd: 1})
	f.Close()
	if err != nil || res.lost != 3 || len(res.samples) != 0 {
		t.Fatalf("%+v %v", res, err)
	}
	// A wrong counter and a bad CRC come first: neither counts, the right frame does.
	_, link = startModule(t, func(f frame) [][]byte {
		bad := buildFrame(f.dst, f.cnt, 5, nil)
		bad[len(bad)-1] ^= 0xFF
		return [][]byte{buildFrame(f.dst, f.cnt+1, 5, nil), bad, buildFrame(f.dst, f.cnt, 5, nil)}
	})
	f, err = os.OpenFile(link, os.O_RDWR|syscall.O_NOCTTY, 0)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	res, err = measure(f, measureConfig{count: 4, timeout: time.Second, dst: 0xFE, cmd: 1})
	if err != nil || len(res.samples) != 4 || res.bad != 4 {
		t.Fatalf("%+v %v", res, err)
	}
}

func TestMeasureDrainsLateAnswers(t *testing.T) {
	// The module answers each request twice. The second copy is stale for the next request (same
	// destination, other counter) and must not be taken for its answer.
	_, link := startModule(t, func(f frame) [][]byte {
		a := buildFrame(f.dst, f.cnt, 5, nil)
		return [][]byte{a, a}
	})
	f, err := os.OpenFile(link, os.O_RDWR|syscall.O_NOCTTY, 0)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	res, err := measure(f, measureConfig{count: 10, interval: 5 * time.Millisecond, timeout: time.Second, dst: 0xFE, cmd: 1})
	if err != nil || len(res.samples) != 10 || res.lost != 0 {
		t.Fatalf("%+v %v", res, err)
	}
}

func TestMeasureKeepsTheInterval(t *testing.T) {
	_, link := startModule(t, echo)
	f, err := os.OpenFile(link, os.O_RDWR|syscall.O_NOCTTY, 0)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	start := time.Now()
	if _, err := measure(f, measureConfig{count: 5, interval: 20 * time.Millisecond, timeout: time.Second, dst: 0xFE, cmd: 1}); err != nil {
		t.Fatal(err)
	}
	// 4 gaps of 20 ms between request starts: about 80 ms, at least 75 ms.
	if d := time.Since(start); d < 75*time.Millisecond || d > time.Second {
		t.Errorf("5 requests took %v", d)
	}
}

func TestRunT1(t *testing.T) {
	_, link := startModule(t, echo)
	var out, errb bytes.Buffer
	if code := run([]string{"--count", "8", "--interval", "1ms", link}, &out, &errb); code != 0 {
		t.Fatalf("exit %d: %s", code, errb.String())
	}
	if !strings.Contains(out.String(), "requests=8 answered=8 lost=0") || !strings.Contains(out.String(), "min=") || !strings.Contains(out.String(), "p99=") {
		t.Errorf("%q", out.String())
	}
	// "20" means seconds, 0 is allowed.
	out.Reset()
	if code := run([]string{"--count", "2", "--interval", "0", "--request", "version", link}, &out, &errb); code != 0 {
		t.Fatalf("exit %d: %s", code, errb.String())
	}
	if code := run([]string{"--count", "1", "--timeout", "0.05", "--request", "sgtin", "/nonexistent/path"}, &out, &errb); code != 1 {
		t.Errorf("missing path: exit %d", code)
	}
}

func TestRunUsageErrors(t *testing.T) {
	for _, args := range [][]string{
		nil, {"a", "b"}, {"--count", "0", "x"}, {"--request", "nope", "x"}, {"--interval", "soon", "x"},
		{"--proc", "-1"}, {"--proc", "5", "x"}, {"--proc", "5", "--seconds", "0"}, {"--bogus"},
	} {
		var out, errb bytes.Buffer
		if code := run(args, &out, &errb); code != 2 || !strings.Contains(errb.String(), "usage: rfmeasure") {
			t.Errorf("%v: exit %d %q", args, code, errb.String())
		}
	}
	var out, errb bytes.Buffer
	if code := run([]string{"-h"}, &out, &errb); code != 0 || !strings.Contains(errb.String(), "usage: rfmeasure") {
		t.Errorf("-h: %d", code)
	}
}

func TestDurationFlag(t *testing.T) {
	var d time.Duration
	f := durationFlag{&d}
	for in, want := range map[string]time.Duration{"20ms": 20 * time.Millisecond, "2": 2 * time.Second, "0.5": 500 * time.Millisecond, "0": 0, "1m": time.Minute} {
		if err := f.Set(in); err != nil || d != want {
			t.Errorf("%q: %v %v", in, d, err)
		}
	}
	for _, in := range []string{"-1", "x", "-5ms", "NaN", "Inf"} {
		if err := f.Set(in); err == nil {
			t.Errorf("%q accepted", in)
		}
	}
	if f.String() == "" {
		t.Error("String")
	}
}

// ---- /proc ----

const statFixture = "4242 (rf bridge) (x)) S 1 4242 4242 0 -1 4194560 100 0 0 0 %d %d 0 0 20 0 5 0 12345 1000000 100 18446744073709551615"

func writeProcFixture(t *testing.T, root string, utime, stime int, tasks map[string][5]uint64, threads, rss int) {
	t.Helper()
	dir := filepath.Join(root, "4242")
	write := func(p, s string) {
		t.Helper()
		if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(p, []byte(s), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	write(filepath.Join(dir, "stat"), strings.Replace(strings.Replace(statFixture, "%d", strconv.Itoa(utime), 1), "%d", strconv.Itoa(stime), 1)+"\n")
	write(filepath.Join(dir, "status"), "Name:\trf bridge\nThreads:\t"+strconv.Itoa(threads)+"\nVmRSS:\t   "+strconv.Itoa(rss)+" kB\nvoluntary_ctxt_switches:\t1\nnonvoluntary_ctxt_switches:\t1\n")
	for tid, v := range tasks { // v: voluntary, involuntary, run ns, delay ns (slices = 7)
		write(filepath.Join(dir, "task", tid, "status"), "Name:\tt\nvoluntary_ctxt_switches:\t"+strconv.FormatUint(v[0], 10)+"\nnonvoluntary_ctxt_switches:\t"+strconv.FormatUint(v[1], 10)+"\n")
		write(filepath.Join(dir, "task", tid, "schedstat"), strconv.FormatUint(v[2], 10)+" "+strconv.FormatUint(v[3], 10)+" 7\n")
	}
}

func TestParseStat(t *testing.T) {
	u, s, err := parseStat("4242 (rf bridge) (x)) S 1 4242 4242 0 -1 4194560 100 0 0 0 31 17 0 0 20 0 5 0")
	if err != nil || u != 31 || s != 17 {
		t.Fatalf("%d %d %v", u, s, err)
	}
	for _, bad := range []string{"", "4242 rfbridge S 1", "4242 (x) S 1 2", "4242 (x) S 1 4242 4242 0 -1 4194560 100 0 0 0 abc 17 0"} {
		if _, _, err := parseStat(bad); err == nil {
			t.Errorf("%q accepted", bad)
		}
	}
}

func TestSampleProcFixture(t *testing.T) {
	root := t.TempDir()
	writeProcFixture(t, root, 100, 50, map[string][5]uint64{"4242": {10, 2, 1_000_000_000, 5_000_000, 0}, "4243": {20, 1, 500_000_000, 1_000_000, 0}}, 2, 5000)
	sleep := func(time.Duration) { // 10 s later
		writeProcFixture(t, root, 130, 60, map[string][5]uint64{"4242": {110, 12, 1_500_000_000, 25_000_000, 0}, "4243": {70, 1, 700_000_000, 6_000_000, 0}}, 3, 5200)
	}
	r, err := sampleProc(root, 4242, 10*time.Second, sleep)
	if err != nil {
		t.Fatal(err)
	}
	got := r.String()
	for _, want := range []string{
		"proc pid=4242 seconds=10.0", "cpu_ticks=40 (utime=30 stime=10) cpu_ticks_per_s=4.00",
		"ctx_voluntary_per_s=15.00", "ctx_involuntary_per_s=1.00", "threads=3 rss_kb=5200",
		"run_ms_per_s=70.000", "run_delay_ms_per_s=2.500", "timeslices_per_s=0.00",
	} {
		if !strings.Contains(got, want) {
			t.Errorf("report lacks %q:\n%s", want, got)
		}
	}
	if strings.Contains(got, "missing=") {
		t.Errorf("unexpected missing note: %s", got)
	}
	// A process that does not exist.
	if _, err := sampleProc(root, 99999, time.Second, func(time.Duration) {}); err == nil {
		t.Error("missing process accepted")
	}
}

func TestSampleProcWithoutSchedstat(t *testing.T) {
	root := t.TempDir()
	writeProcFixture(t, root, 1, 1, map[string][5]uint64{"4242": {1, 1, 0, 0, 0}}, 1, 100)
	if err := os.Remove(filepath.Join(root, "4242", "task", "4242", "schedstat")); err != nil {
		t.Fatal(err)
	}
	r, err := sampleProc(root, 4242, time.Second, func(time.Duration) {})
	if err != nil || !strings.Contains(r.String(), "missing=") {
		t.Fatalf("%v %s", err, r)
	}
}

func TestRunProcOnThisProcess(t *testing.T) {
	var out, errb bytes.Buffer
	args := []string{"--proc", strconv.Itoa(os.Getpid()), "--seconds", "0.2"}
	if code := run(args, &out, &errb); code != 0 {
		t.Fatalf("exit %d: %s", code, errb.String())
	}
	if !strings.HasPrefix(out.String(), "proc pid="+strconv.Itoa(os.Getpid())) || !strings.Contains(out.String(), "threads=") || !strings.Contains(out.String(), "rss_kb=") {
		t.Errorf("%q", out.String())
	}
	if code := run([]string{"--proc", "2147483000", "--seconds", "0.1"}, &out, &errb); code != 1 {
		t.Errorf("missing pid: exit %d", code)
	}
}
