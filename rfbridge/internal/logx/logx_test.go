// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Dirk Tostmann <tostmann@gmail.com> and contributors (bmcond)
// Copyright (C) 2025 Alexander Reinert (piVCCU)

package logx

import (
	"bytes"
	"strings"
	"testing"
	"time"
)

func TestLevelsAndFormat(t *testing.T) {
	var b bytes.Buffer
	g := New(&b, Info)
	g.Errorf("e %d", 1)
	g.Warnf("w")
	g.Infof("i\nsecond line")
	g.Debugf("d")
	g.Tracef("t")
	if got, want := b.String(), "error e 1\nwarn w\ninfo i second line\n"; got != want {
		t.Fatalf("got %q want %q", got, want)
	}
}

func TestMoreLessClamp(t *testing.T) {
	g := New(&bytes.Buffer{}, Info)
	if g.More() != Debug || g.More() != Trace || g.More() != Trace {
		t.Fatal("More")
	}
	for _, want := range []Level{Debug, Info, Warn, Error, Error} {
		if got := g.Less(); got != want {
			t.Fatalf("Less gave %v, want %v", got, want)
		}
	}
}

func TestNotefIgnoresLevel(t *testing.T) {
	var b bytes.Buffer
	g := New(&b, Error)
	g.Notef("log level now %s", g.Level())
	if b.String() != "info log level now error\n" {
		t.Fatalf("%q", b.String())
	}
}

func TestParseLevel(t *testing.T) {
	for _, n := range names {
		if l, err := ParseLevel(n); err != nil || l.String() != n {
			t.Errorf("%s: %v %v", n, l, err)
		}
	}
	if _, err := ParseLevel("INFO"); err == nil || !strings.Contains(err.Error(), "unknown log level") {
		t.Errorf("err %v", err)
	}
}

func TestEvery(t *testing.T) {
	e := NewEvery(time.Second)
	t0 := time.Unix(100, 0)
	if ok, _ := e.Allow(t0); !ok {
		t.Fatal("first must pass")
	}
	for i := 0; i < 3; i++ {
		if ok, _ := e.Allow(t0.Add(500 * time.Millisecond)); ok {
			t.Fatal("must be limited")
		}
	}
	if ok, n := e.Allow(t0.Add(time.Second)); !ok || n != 3 {
		t.Fatalf("ok %v suppressed %d", ok, n)
	}
}
