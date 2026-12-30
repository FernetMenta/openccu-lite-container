// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Dirk Tostmann <tostmann@gmail.com> and contributors (bmcond)
// Copyright (C) 2025 Alexander Reinert (piVCCU)

package main

import (
	"fmt"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

// procRoot is /proc; tests point it at a fixture.
var procRoot = "/proc"

func realSleep(d time.Duration) { time.Sleep(d) }

// procSample is one reading of /proc/PID. The counters are summed over all threads: the files
// directly under /proc/PID describe the thread group leader only for the context switches and the
// scheduler statistics, and a Go program does its work on other threads.
type procSample struct {
	utime, stime       uint64 // clock ticks (USER_HZ)
	voluntary, invol   uint64 // context switches
	runNS, delayNS     uint64 // /proc/PID/task/*/schedstat: time on the CPU and time waiting on a run queue
	slices             uint64
	threads, rssKB     int
	haveSched, haveCtx bool
}

// parseStat returns utime and stime, fields 14 and 15 of /proc/PID/stat. The command name in
// brackets may contain spaces and brackets, so the fields are counted from the last ')'.
func parseStat(s string) (utime, stime uint64, err error) {
	i := strings.LastIndexByte(s, ')')
	if i < 0 {
		return 0, 0, fmt.Errorf("no command name in stat")
	}
	f := strings.Fields(s[i+1:])
	if len(f) < 13 { // state is field 3, so stime (field 15) is f[12]
		return 0, 0, fmt.Errorf("stat has %d fields after the command name", len(f))
	}
	if utime, err = strconv.ParseUint(f[11], 10, 64); err != nil {
		return 0, 0, fmt.Errorf("utime: %w", err)
	}
	if stime, err = strconv.ParseUint(f[12], 10, 64); err != nil {
		return 0, 0, fmt.Errorf("stime: %w", err)
	}
	return utime, stime, nil
}

// statusValue finds "Key:\tvalue ..." in a status file and returns the first number.
func statusValue(status, key string) (uint64, bool) {
	for _, line := range strings.Split(status, "\n") {
		k, v, ok := strings.Cut(line, ":")
		if !ok || k != key {
			continue
		}
		f := strings.Fields(v)
		if len(f) == 0 {
			return 0, false
		}
		n, err := strconv.ParseUint(f[0], 10, 64)
		return n, err == nil
	}
	return 0, false
}

func readProc(root string, pid int) (procSample, error) {
	var s procSample
	dir := filepath.Join(root, strconv.Itoa(pid))
	b, err := os.ReadFile(filepath.Join(dir, "stat"))
	if err != nil {
		return s, err
	}
	if s.utime, s.stime, err = parseStat(string(b)); err != nil {
		return s, fmt.Errorf("%s: %w", filepath.Join(dir, "stat"), err)
	}
	if b, err = os.ReadFile(filepath.Join(dir, "status")); err != nil {
		return s, err
	}
	if n, ok := statusValue(string(b), "Threads"); ok {
		s.threads = int(n)
	}
	if n, ok := statusValue(string(b), "VmRSS"); ok {
		s.rssKB = int(n)
	}
	tasks, err := os.ReadDir(filepath.Join(dir, "task"))
	if err != nil {
		return s, err
	}
	for _, t := range tasks {
		td := filepath.Join(dir, "task", t.Name())
		if b, err := os.ReadFile(filepath.Join(td, "status")); err == nil { // a thread may have ended
			v, ok1 := statusValue(string(b), "voluntary_ctxt_switches")
			n, ok2 := statusValue(string(b), "nonvoluntary_ctxt_switches")
			if ok1 && ok2 {
				s.voluntary += v
				s.invol += n
				s.haveCtx = true
			}
		}
		if b, err := os.ReadFile(filepath.Join(td, "schedstat")); err == nil {
			f := strings.Fields(string(b))
			if len(f) == 3 {
				r, e1 := strconv.ParseUint(f[0], 10, 64)
				d, e2 := strconv.ParseUint(f[1], 10, 64)
				n, e3 := strconv.ParseUint(f[2], 10, 64)
				if e1 == nil && e2 == nil && e3 == nil {
					s.runNS += r
					s.delayNS += d
					s.slices += n
					s.haveSched = true
				}
			}
		}
	}
	return s, nil
}

// procReport is the T-4 result of one sample period.
type procReport struct {
	pid     int
	period  time.Duration
	start   procSample
	end     procSample
	missing []string
}

func sub(a, b uint64) uint64 {
	if a < b { // a thread ended between the samples
		return 0
	}
	return a - b
}

// sampleProc reads /proc/PID, waits for the period and reads again.
func sampleProc(root string, pid int, period time.Duration, sleep func(time.Duration)) (procReport, error) {
	r := procReport{pid: pid, period: period}
	var err error
	if r.start, err = readProc(root, pid); err != nil {
		return r, err
	}
	sleep(period)
	if r.end, err = readProc(root, pid); err != nil {
		return r, fmt.Errorf("the process ended during the sample: %w", err)
	}
	if !r.end.haveCtx {
		r.missing = append(r.missing, "context switches")
	}
	if !r.end.haveSched {
		r.missing = append(r.missing, "schedstat (kernel without CONFIG_SCHED_INFO)")
	}
	return r, nil
}

// String prints one line of key=value pairs, rates per second of the sample period.
func (r procReport) String() string {
	sec := r.period.Seconds()
	ticks := sub(r.end.utime+r.end.stime, r.start.utime+r.start.stime)
	per := func(v uint64) float64 { return float64(v) / sec }
	var b strings.Builder
	fmt.Fprintf(&b, "proc pid=%d seconds=%.1f cpu_ticks=%d (utime=%d stime=%d) cpu_ticks_per_s=%.2f",
		r.pid, sec, ticks, sub(r.end.utime, r.start.utime), sub(r.end.stime, r.start.stime), per(ticks))
	fmt.Fprintf(&b, " ctx_voluntary_per_s=%.2f ctx_involuntary_per_s=%.2f threads=%d rss_kb=%d",
		per(sub(r.end.voluntary, r.start.voluntary)), per(sub(r.end.invol, r.start.invol)), r.end.threads, r.end.rssKB)
	fmt.Fprintf(&b, " run_ms_per_s=%.3f run_delay_ms_per_s=%.3f timeslices_per_s=%.2f",
		per(sub(r.end.runNS, r.start.runNS))/1e6, per(sub(r.end.delayNS, r.start.delayNS))/1e6, per(sub(r.end.slices, r.start.slices)))
	if len(r.missing) > 0 {
		fmt.Fprintf(&b, " missing=%q", strings.Join(r.missing, ", "))
	}
	return b.String()
}
