// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Dirk Tostmann <tostmann@gmail.com> and contributors (bmcond)
// Copyright (C) 2025 Alexander Reinert (piVCCU)

// rfmeasure is the measuring tool of spec section 8.2. It works against either bridge, because it
// only uses the PTY and /proc:
//
//	rfmeasure [--count N] [--interval D] [--request NAME] PATH    (T-1)
//	rfmeasure --proc PID --seconds N                              (the /proc parts of T-4)
package main

import (
	"errors"
	"flag"
	"fmt"
	"io"
	"math"
	"os"
	"sort"
	"strings"
	"syscall"
	"time"
)

const usageText = `usage: rfmeasure [options] PATH
       rfmeasure --proc PID --seconds N
T-1: opens the PTY at PATH like hmipserver, sends one module request frame, times the full answer
frame, repeats, and prints min, p50, p95, p99 and max in microseconds. The PTY slave must be raw, as
the bridge makes it.
  --count N         number of requests (default 1000)
  --interval D      time between request starts, seconds or a duration such as 20ms (default 20ms)
  --timeout D       wait for an answer (default 1s); a request without answer counts as lost
  --request NAME    identify (default, dst fe cmd 01), sgtin (dst fe cmd 04) or version (dst 01 cmd 02)
T-4: samples /proc/PID for N seconds: CPU ticks (utime + stime), context switches per second, threads,
RSS and the scheduler run delay, summed over all threads of the process. CPU ticks are in USER_HZ
(100 per second on Linux).
  --proc PID        process to sample
  --seconds N       length of the sample (default 60)
`

// requests are the module requests detect_radio_module sends (tests/fake-radio.py answers them).
var requests = map[string]struct{ dst, cmd byte }{
	"identify": {0xFE, 0x01},
	"sgtin":    {0xFE, 0x04},
	"version":  {0x01, 0x02},
}

// durationFlag accepts "20" (seconds) and "20ms".
type durationFlag struct{ d *time.Duration }

func (f durationFlag) String() string {
	if f.d == nil {
		return ""
	}
	return f.d.String()
}

func (f durationFlag) Set(s string) error {
	if n, err := time.ParseDuration(s); err == nil && n >= 0 {
		*f.d = n
		return nil
	}
	var sec float64
	if _, err := fmt.Sscanf(s, "%g", &sec); err != nil || sec < 0 || math.IsNaN(sec) || math.IsInf(sec, 0) {
		return fmt.Errorf("not a duration: %q", s)
	}
	*f.d = time.Duration(sec * float64(time.Second))
	return nil
}

func run(args []string, stdout, stderr io.Writer) int {
	var (
		count    = 1000
		interval = 20 * time.Millisecond
		timeout  = time.Second
		request  = "identify"
		pid      = 0
		seconds  = 60.0
	)
	fs := flag.NewFlagSet("rfmeasure", flag.ContinueOnError)
	fs.SetOutput(io.Discard)
	fs.IntVar(&count, "count", count, "")
	fs.Var(durationFlag{&interval}, "interval", "")
	fs.Var(durationFlag{&timeout}, "timeout", "")
	fs.StringVar(&request, "request", request, "")
	fs.IntVar(&pid, "proc", 0, "")
	fs.Float64Var(&seconds, "seconds", seconds, "")
	if err := fs.Parse(args); err != nil {
		if errors.Is(err, flag.ErrHelp) {
			fmt.Fprint(stderr, usageText)
			return 0
		}
		return usage(stderr, err.Error())
	}
	if pid != 0 {
		if fs.NArg() != 0 || pid < 1 || seconds <= 0 {
			return usage(stderr, "--proc wants a PID and --seconds above 0, and no PATH")
		}
		r, err := sampleProc(procRoot, pid, time.Duration(seconds*float64(time.Second)), realSleep)
		if err != nil {
			fmt.Fprintf(stderr, "rfmeasure: %v\n", err)
			return 1
		}
		fmt.Fprintln(stdout, r)
		return 0
	}
	if fs.NArg() != 1 {
		return usage(stderr, "exactly one PATH is required")
	}
	req, ok := requests[request]
	if !ok {
		return usage(stderr, "--request is identify, sgtin or version")
	}
	if count < 1 || interval < 0 || timeout <= 0 {
		return usage(stderr, "--count must be at least 1, --timeout above 0")
	}
	f, err := os.OpenFile(fs.Arg(0), os.O_RDWR|syscall.O_NOCTTY, 0)
	if err != nil {
		fmt.Fprintf(stderr, "rfmeasure: %v\n", err)
		return 1
	}
	defer f.Close()
	res, err := measure(f, measureConfig{count: count, interval: interval, timeout: timeout, dst: req.dst, cmd: req.cmd})
	if err != nil {
		fmt.Fprintf(stderr, "rfmeasure: %v\n", err)
		return 1
	}
	fmt.Fprint(stdout, res)
	if len(res.samples) == 0 {
		return 1
	}
	return 0
}

func usage(w io.Writer, msg string) int {
	fmt.Fprintf(w, "rfmeasure: %s\n\n%s", msg, usageText)
	return 2
}

func main() { os.Exit(run(os.Args[1:], os.Stdout, os.Stderr)) }

// conn is the PTY: the *os.File of the slave in the program, a pipe end or a test double elsewhere.
type conn interface {
	io.ReadWriter
	SetReadDeadline(time.Time) error
}

type measureConfig struct {
	count         int
	interval      time.Duration
	timeout       time.Duration
	dst, cmd      byte
	now           func() time.Time // default time.Now (monotonic)
	sleep         func(time.Duration)
	drainDeadline time.Duration // default 1 ms
}

// result of a T-1 run.
type result struct {
	count   int
	lost    int
	bad     int // frames with a wrong CRC seen on the way
	samples []time.Duration
}

// measure runs the T-1 loop: for each request flush stale input, write the frame, wait for the frame
// with the same destination and counter, record the time from just before the write to its last byte.
func measure(c conn, cfg measureConfig) (result, error) {
	if cfg.now == nil {
		cfg.now = time.Now
	}
	if cfg.sleep == nil {
		cfg.sleep = time.Sleep
	}
	if cfg.drainDeadline == 0 {
		cfg.drainDeadline = time.Millisecond
	}
	res := result{count: cfg.count}
	buf := make([]byte, 4096)
	var parser frameParser
	for i := 0; i < cfg.count; i++ {
		begin := cfg.now()
		if err := drain(c, buf, cfg); err != nil {
			return res, err
		}
		cnt := byte(i)
		req := buildFrame(cfg.dst, cnt, cfg.cmd, nil)
		parser = frameParser{Bad: parser.Bad}
		start := cfg.now()
		if _, err := c.Write(req); err != nil {
			return res, fmt.Errorf("write: %w", err)
		}
		got, err := await(c, buf, &parser, cfg, start, cfg.dst, cnt)
		if err != nil {
			return res, err
		}
		if got {
			res.samples = append(res.samples, cfg.now().Sub(start))
		} else {
			res.lost++
		}
		if i+1 < cfg.count {
			if wait := cfg.interval - cfg.now().Sub(begin); wait > 0 {
				cfg.sleep(wait)
			}
		}
	}
	res.bad = parser.Bad
	return res, nil
}

// drain reads what is waiting (answers that came too late, events) until the PTY is quiet.
func drain(c conn, buf []byte, cfg measureConfig) error {
	for {
		if err := c.SetReadDeadline(cfg.now().Add(cfg.drainDeadline)); err != nil {
			return err
		}
		n, err := c.Read(buf)
		if err != nil {
			if errors.Is(err, os.ErrDeadlineExceeded) {
				return nil
			}
			return fmt.Errorf("read: %w", err)
		}
		if n == 0 {
			return nil
		}
	}
}

// await reads until the matching answer frame is complete or the timeout passed.
func await(c conn, buf []byte, p *frameParser, cfg measureConfig, start time.Time, dst, cnt byte) (bool, error) {
	deadline := start.Add(cfg.timeout)
	for {
		if err := c.SetReadDeadline(deadline); err != nil {
			return false, err
		}
		n, err := c.Read(buf)
		for _, f := range p.feed(buf[:n]) {
			if f.dst == dst && f.cnt == cnt {
				return true, nil
			}
		}
		if err != nil {
			if errors.Is(err, os.ErrDeadlineExceeded) {
				return false, nil
			}
			return false, fmt.Errorf("read: %w", err)
		}
	}
}

// percentile of sorted values: the smallest value with at least q of the samples at or below it.
func percentile(sorted []time.Duration, q float64) time.Duration {
	n := len(sorted)
	if n == 0 {
		return 0
	}
	i := int(math.Ceil(q*float64(n))) - 1
	if i < 0 {
		i = 0
	}
	if i >= n {
		i = n - 1
	}
	return sorted[i]
}

// String is the report: one header line and one line with the numbers.
func (r result) String() string {
	var b strings.Builder
	fmt.Fprintf(&b, "requests=%d answered=%d lost=%d bad_frames=%d\n", r.count, len(r.samples), r.lost, r.bad)
	if len(r.samples) == 0 {
		b.WriteString("no answer received\n")
		return b.String()
	}
	s := append([]time.Duration(nil), r.samples...)
	sort.Slice(s, func(i, j int) bool { return s[i] < s[j] })
	us := func(d time.Duration) int64 { return d.Microseconds() }
	fmt.Fprintf(&b, "round trip in microseconds: min=%d p50=%d p95=%d p99=%d max=%d\n",
		us(s[0]), us(percentile(s, 0.50)), us(percentile(s, 0.95)), us(percentile(s, 0.99)), us(s[len(s)-1]))
	return b.String()
}
