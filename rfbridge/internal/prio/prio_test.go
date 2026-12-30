// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Dirk Tostmann <tostmann@gmail.com> and contributors (bmcond)
// Copyright (C) 2025 Alexander Reinert (piVCCU)

package prio

import (
	"bytes"
	"errors"
	"strings"
	"syscall"
	"testing"

	"rfbridge/internal/logx"
)

type fakeSys struct {
	rt, nice           uint64
	schedErr           error
	niceErr            error
	gotPolicy, gotPrio int
	gotNice            int
	schedCalls         int
	niceCalls          int
}

func (f *fakeSys) Rlimit(r int) (uint64, error) {
	if r == RLimitRTPrio {
		return f.rt, nil
	}
	return f.nice, nil
}

func (f *fakeSys) SetScheduler(policy, prio int) error {
	f.schedCalls++
	f.gotPolicy, f.gotPrio = policy, prio
	return f.schedErr
}

func (f *fakeSys) SetNice(n int) error {
	f.niceCalls++
	f.gotNice = n
	return f.niceErr
}

func TestApply(t *testing.T) {
	const fallback = "info priority: not granted (RLIMIT_RTPRIO=0, RLIMIT_NICE=0), running at nice 0"
	cases := []struct {
		name      string
		sys       fakeSys
		cfg       Config
		mode      Mode
		rtprio    int
		nice      int
		logPrefix string
	}{
		{"rtprio granted, capped by the request", fakeSys{rt: 50}, Config{RTPrio: 10, Nice: -20}, FIFO, 10, 0, "info priority: SCHED_FIFO 10"},
		{"rtprio granted, capped by the limit", fakeSys{rt: 4}, Config{RTPrio: 10, Nice: -20}, FIFO, 4, 0, "info priority: SCHED_FIFO 4"},
		{"unlimited rtprio", fakeSys{rt: ^uint64(0)}, Config{RTPrio: 10}, FIFO, 10, 0, "info priority: SCHED_FIFO 10"},
		{"rtprio 0, nice granted down to the limit", fakeSys{nice: 30}, Config{RTPrio: 10, Nice: -20}, Nice, 0, -10, "info priority: nice -10"},
		{"nice request is lower than the limit allows", fakeSys{nice: 40}, Config{RTPrio: 10, Nice: -5}, Nice, 0, -5, "info priority: nice -5"},
		{"nothing granted", fakeSys{}, Config{RTPrio: 10, Nice: -20}, None, 0, 0, fallback},
		{"rtprio switched off by the user, nice used", fakeSys{rt: 50, nice: 25}, Config{RTPrio: 0, Nice: -20}, Nice, 0, -5, "info priority: nice -5"},
		{"EPERM from sched_setscheduler falls back to nice", fakeSys{rt: 50, nice: 30, schedErr: syscall.EPERM}, Config{RTPrio: 10, Nice: -20}, Nice, 0, -10, "info priority: nice -10"},
		{"EPERM from both", fakeSys{rt: 50, nice: 30, schedErr: syscall.EPERM, niceErr: syscall.EPERM}, Config{RTPrio: 10, Nice: -20},
			None, 0, 0, "info priority: not granted (RLIMIT_RTPRIO=50, RLIMIT_NICE=30), running at nice 0"},
		{"limit 20 means nice 0 at best, nothing to gain", fakeSys{nice: 20}, Config{Nice: -20}, None, 0, 0, "info priority: not granted"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			var buf bytes.Buffer
			log := logx.New(&buf, logx.Info)
			sys := tc.sys
			p := Apply(tc.cfg, &sys, log)
			if p.Mode != tc.mode || p.RTPrio != tc.rtprio || p.Nice != tc.nice {
				t.Fatalf("plan %+v, want mode %d rtprio %d nice %d", p, tc.mode, tc.rtprio, tc.nice)
			}
			if !strings.HasPrefix(buf.String(), tc.logPrefix) {
				t.Fatalf("log %q, want prefix %q", buf.String(), tc.logPrefix)
			}
			if strings.Count(buf.String(), "\n") != 1 {
				t.Fatalf("want exactly one line at info level, got %q", buf.String())
			}
		})
	}
}

func TestThreadAppliesPlan(t *testing.T) {
	sys := &fakeSys{}
	if err := (Plan{Mode: FIFO, RTPrio: 7}).Thread(sys); err != nil || sys.gotPolicy != SchedFIFO || sys.gotPrio != 7 {
		t.Fatalf("fifo: %v %+v", err, sys)
	}
	if err := (Plan{Mode: Nice, Nice: -3}).Thread(sys); err != nil || sys.gotNice != -3 {
		t.Fatalf("nice: %v %+v", err, sys)
	}
	sys2 := &fakeSys{}
	if err := (Plan{}).Thread(sys2); err != nil || sys2.schedCalls+sys2.niceCalls != 0 {
		t.Fatalf("none must not call the system: %v %+v", err, sys2)
	}
	sys3 := &fakeSys{schedErr: errors.New("x")}
	if err := (Plan{Mode: FIFO, RTPrio: 1}).Thread(sys3); err == nil {
		t.Fatal("error not returned")
	}
}

// The real system must never panic or exit, whatever the limits are.
func TestApplyRealSystem(t *testing.T) {
	var buf bytes.Buffer
	p := Apply(Config{RTPrio: 10, Nice: -20}, OS{}, logx.New(&buf, logx.Info))
	if buf.Len() == 0 {
		t.Fatalf("no log line, plan %+v", p)
	}
	t.Logf("%s (plan %s)", strings.TrimSpace(buf.String()), p)
}
