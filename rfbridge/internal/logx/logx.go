// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Dirk Tostmann <tostmann@gmail.com> and contributors (bmcond)
// Copyright (C) 2025 Alexander Reinert (piVCCU)

// Package logx writes one line per event, "LEVEL message", without a timestamp: s6-log adds it.
package logx

import (
	"fmt"
	"io"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

// Level is a log level. A message is written when its level is at most the logger's level.
type Level int32

const (
	Error Level = iota
	Warn
	Info
	Debug
	Trace
)

var names = [...]string{"error", "warn", "info", "debug", "trace"}

func (l Level) String() string {
	if l < Error || l > Trace {
		return fmt.Sprintf("level%d", int32(l))
	}
	return names[l]
}

// ParseLevel accepts error, warn, info, debug and trace.
func ParseLevel(s string) (Level, error) {
	for i, n := range names {
		if s == n {
			return Level(i), nil
		}
	}
	return Info, fmt.Errorf("unknown log level %q (error, warn, info, debug, trace)", s)
}

// Logger is safe for concurrent use. The level can change at any time.
type Logger struct {
	mu    sync.Mutex
	w     io.Writer
	level atomic.Int32
}

func New(w io.Writer, l Level) *Logger {
	g := &Logger{w: w}
	g.level.Store(int32(l))
	return g
}

func (g *Logger) Level() Level         { return Level(g.level.Load()) }
func (g *Logger) SetLevel(l Level)     { g.level.Store(int32(l)) }
func (g *Logger) Enabled(l Level) bool { return l <= g.Level() }

// More makes the logger one step more verbose (SIGUSR1) and returns the new level.
func (g *Logger) More() Level { return g.step(1) }

// Less makes the logger one step less verbose (SIGUSR2) and returns the new level.
func (g *Logger) Less() Level { return g.step(-1) }

func (g *Logger) step(d int32) Level {
	for {
		old := g.level.Load()
		n := old + d
		if n < int32(Error) {
			n = int32(Error)
		}
		if n > int32(Trace) {
			n = int32(Trace)
		}
		if g.level.CompareAndSwap(old, n) {
			return Level(n)
		}
	}
}

func (g *Logger) write(name, msg string) {
	msg = strings.ReplaceAll(strings.TrimRight(msg, "\n"), "\n", " ")
	g.mu.Lock()
	fmt.Fprintf(g.w, "%s %s\n", name, msg)
	g.mu.Unlock()
}

// Logf writes the line when the level is enabled.
func (g *Logger) Logf(l Level, format string, args ...any) {
	if !g.Enabled(l) {
		return
	}
	g.write(l.String(), fmt.Sprintf(format, args...))
}

// Notef writes an info line whatever the level is. It reports level changes.
func (g *Logger) Notef(format string, args ...any) {
	g.write(Info.String(), fmt.Sprintf(format, args...))
}

func (g *Logger) Errorf(f string, a ...any) { g.Logf(Error, f, a...) }
func (g *Logger) Warnf(f string, a ...any)  { g.Logf(Warn, f, a...) }
func (g *Logger) Infof(f string, a ...any)  { g.Logf(Info, f, a...) }
func (g *Logger) Debugf(f string, a ...any) { g.Logf(Debug, f, a...) }
func (g *Logger) Tracef(f string, a ...any) { g.Logf(Trace, f, a...) }

// Every limits a message to one per interval. It counts what it suppressed.
type Every struct {
	mu         sync.Mutex
	interval   time.Duration
	next       time.Time
	suppressed int
}

func NewEvery(interval time.Duration) *Every { return &Every{interval: interval} }

// Allow reports whether a message may be written at time now. When it does, suppressed is the
// number of calls refused since the last allowed one.
func (e *Every) Allow(now time.Time) (ok bool, suppressed int) {
	e.mu.Lock()
	defer e.mu.Unlock()
	if now.Before(e.next) {
		e.suppressed++
		return false, 0
	}
	e.next = now.Add(e.interval)
	s := e.suppressed
	e.suppressed = 0
	return true, s
}
