// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Dirk Tostmann <tostmann@gmail.com> and contributors (bmcond)
// Copyright (C) 2025 Alexander Reinert (piVCCU)

// rfbridge connects an HB-RF-USB-2 or an HB-RF-ETH radio module to a pseudo terminal that
// HMIPServer opens like a serial port. It replaces bmcond in the openccu-lite container.
package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"os/signal"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"sync/atomic"
	"syscall"
	"time"

	"rfbridge/internal/bridge"
	"rfbridge/internal/eth"
	"rfbridge/internal/logx"
	"rfbridge/internal/loop"
	"rfbridge/internal/prio"
	"rfbridge/internal/stats"
	"rfbridge/internal/usb"
)

const (
	defaultLink = "/run/openccu/raw-uart"
	defaultPort = 3008
	// exitChainRestart is the exit status of the loop mode after a reconnect (EX_TEMPFAIL).
	exitChainRestart = 75
	// exitReplug is the exit status after the USB module came back as another device: the container
	// has to be created again to reach the new node.
	exitReplug = 76
)

const usageText = `usage: rfbridge (-U VID:PID | -E HOST[:PORT]) [options]

Connects one radio module to a pseudo terminal. Exactly one of -U and -E is required.

  -U VID:PID           USB module (hex ids, for example 10c4:8c07)
  -E HOST[:PORT]       HB-RF-ETH box on UDP (default port 3008)
  --raw-uart=PATH      link to the pseudo terminal slave (default ` + defaultLink + `)
  --usb-detach         with -U: detach a kernel driver that holds the interface (off by default)
  --log-level=LEVEL    error, warn, info, debug or trace (default info)
  --stats-interval=D   period of the "stats" log line, seconds or a duration such as 30s;
                       0 switches it off (default 60s)
  --leds=on|off        switch the module LEDs on or off; when absent they are not touched
  --rt-prio=N          wanted SCHED_FIFO priority when RLIMIT_RTPRIO allows it; 0 = never (default 10)
  --nice=N             wanted nice value when RLIMIT_NICE allows it (default -20 = as low as allowed)
  -h                   this text

SIGUSR1 makes the log one level more verbose, SIGUSR2 one level less. SIGTERM and SIGINT stop the
bridge (exit status 0). Exit status 75: the module came back after a loss (loop mode). Exit status 76: the
USB module is present as another device (new bus or device number) than the node this process found. Log lines go to stderr as "LEVEL message", without a timestamp.
`

type options struct {
	usb      string // vid:pid, normalized to lower case
	ethHost  string
	ethPort  int
	link     string
	detach   bool
	level    logx.Level
	interval time.Duration
	leds     string
	rtPrio   int
	nice     int
	loopSock string // empty: loop mode off
	loopDir  string
}

// durationFlag accepts "60" (seconds) and "60s".
type durationFlag struct{ d *time.Duration }

func (f durationFlag) String() string {
	if f.d == nil {
		return ""
	}
	return f.d.String()
}

func (f durationFlag) Set(s string) error {
	if n, err := strconv.ParseUint(s, 10, 32); err == nil {
		*f.d = time.Duration(n) * time.Second
		return nil
	}
	d, err := time.ParseDuration(s)
	if err != nil || d < 0 {
		return fmt.Errorf("not a duration: %q", s)
	}
	*f.d = d
	return nil
}

var usbID = regexp.MustCompile(`^[0-9a-fA-F]{4}:[0-9a-fA-F]{4}$`)

func parseHostPort(s string) (string, int, error) {
	host, port := s, defaultPort
	if i := strings.LastIndex(s, ":"); i >= 0 {
		host = s[:i]
		p, err := strconv.Atoi(s[i+1:])
		if err != nil || p < 1 || p > 65535 {
			return "", 0, fmt.Errorf("bad port in %q", s)
		}
		port = p
	}
	if host == "" || strings.ContainsAny(host, " \t/") {
		return "", 0, fmt.Errorf("bad host in %q", s)
	}
	return host, port, nil
}

// parse returns the options, or an exit status when the program must stop (0 for -h, 2 for a usage error).
func parse(args []string, stderr io.Writer) (*options, int) {
	o := &options{link: defaultLink, interval: 60 * time.Second, rtPrio: 10, nice: -20}
	var level, eaddr, uaddr string
	fs := flag.NewFlagSet("rfbridge", flag.ContinueOnError)
	fs.SetOutput(io.Discard)
	fs.StringVar(&uaddr, "U", "", "")
	fs.StringVar(&eaddr, "E", "", "")
	fs.StringVar(&o.link, "raw-uart", o.link, "")
	fs.BoolVar(&o.detach, "usb-detach", false, "")
	fs.StringVar(&level, "log-level", "info", "")
	fs.Var(durationFlag{&o.interval}, "stats-interval", "")
	fs.StringVar(&o.leds, "leds", "", "")
	fs.IntVar(&o.rtPrio, "rt-prio", o.rtPrio, "")
	fs.IntVar(&o.nice, "nice", o.nice, "")
	fs.StringVar(&o.loopSock, "loop-socket", "", "")
	fs.StringVar(&o.loopDir, "loop-links", "", "")
	if err := fs.Parse(args); err != nil {
		if errors.Is(err, flag.ErrHelp) {
			fmt.Fprint(stderr, usageText)
			return nil, 0
		}
		return nil, usageError(stderr, err.Error())
	}
	if fs.NArg() > 0 {
		return nil, usageError(stderr, "unexpected argument "+strconv.Quote(fs.Arg(0)))
	}
	if (uaddr == "") == (eaddr == "") {
		return nil, usageError(stderr, "exactly one of -U and -E is required")
	}
	if uaddr != "" {
		if !usbID.MatchString(uaddr) {
			return nil, usageError(stderr, "-U wants VID:PID in hex, for example 10c4:8c07")
		}
		o.usb = strings.ToLower(uaddr)
	} else {
		var err error
		if o.ethHost, o.ethPort, err = parseHostPort(eaddr); err != nil {
			return nil, usageError(stderr, "-E: "+err.Error())
		}
	}
	var err error
	if o.level, err = logx.ParseLevel(level); err != nil {
		return nil, usageError(stderr, err.Error())
	}
	if o.leds != "" && o.leds != "on" && o.leds != "off" {
		return nil, usageError(stderr, "--leds wants on or off")
	}
	if o.link == "" {
		return nil, usageError(stderr, "--raw-uart needs a path")
	}
	if o.loopSock == "" && o.loopDir != "" {
		return nil, usageError(stderr, "--loop-links needs --loop-socket")
	}
	if o.loopSock != "" && o.loopDir == "" {
		o.loopDir = filepath.Dir(o.link)
	}
	if o.rtPrio < 0 || o.rtPrio > 99 || o.nice < -20 || o.nice > 19 {
		return nil, usageError(stderr, "--rt-prio is 0 to 99, --nice is -20 to 19")
	}
	return o, -1
}

// parseUSBID splits a validated "vid:pid" (parse has checked the form).
func parseUSBID(s string) (vid, pid uint16) {
	v, _ := strconv.ParseUint(s[:4], 16, 16)
	p, _ := strconv.ParseUint(s[5:], 16, 16)
	return uint16(v), uint16(p)
}

func ledText(s string) string {
	if s == "" {
		return "untouched"
	}
	return s
}

func usageError(w io.Writer, msg string) int {
	fmt.Fprintf(w, "rfbridge: %s\n\n%s", msg, usageText)
	return 2
}

func run(args []string, stderr io.Writer) int {
	o, code := parse(args, stderr)
	if o == nil {
		return code
	}
	log := logx.New(stderr, o.level)
	st := stats.New()

	sigCtx, stop := signal.NotifyContext(context.Background(), syscall.SIGTERM, syscall.SIGINT)
	defer stop()
	ctx, cancel := context.WithCancel(sigCtx)
	defer cancel()

	// SIGUSR1 / SIGUSR2: one step more / less verbose.
	levels := make(chan os.Signal, 4)
	signal.Notify(levels, syscall.SIGUSR1, syscall.SIGUSR2)
	defer signal.Stop(levels)
	go func() {
		for {
			select {
			case s := <-levels:
				if s == syscall.SIGUSR1 {
					log.More()
				} else {
					log.Less()
				}
				log.Notef("log level now %s", log.Level())
			case <-ctx.Done():
				return
			}
		}
	}()

	plan := prio.Apply(prio.Config{RTPrio: o.rtPrio, Nice: o.nice}, prio.OS{}, log)
	pin := func() { prio.Pin(plan, prio.OS{}) }

	var t bridge.Transport
	var replug atomic.Bool
	if o.usb != "" {
		vid, pid := parseUSBID(o.usb)
		log.Infof("rfbridge starting: usb %s, link %s, log level %s, leds %s", o.usb, o.link, o.level, ledText(o.leds))
		ut := usb.New(usb.Config{VID: vid, PID: pid, Detach: o.detach, LEDs: o.leds, Log: log, Stats: st, Pin: pin})
		t = ut
	} else {
		log.Infof("rfbridge starting: eth %s:%d, link %s, log level %s, leds %s", o.ethHost, o.ethPort, o.link, o.level, ledText(o.leds))
		t = eth.New(eth.Config{Host: o.ethHost, Port: o.ethPort, Log: log, Stats: st, Pin: pin, LEDs: o.leds})
	}
	bcfg := bridge.Config{Link: o.link, Transport: t, Log: log, Stats: st, StatsInterval: o.interval, Pin: pin}
	if ut, ok := t.(*usb.Transport); ok {
		bcfg.OnOpenFailed = func() {
			if ut.Replugged() {
				log.Warnf("radio module is back as another USB device: stopping with status %d so that the container is created again with the new node", exitReplug)
				replug.Store(true)
				cancel()
			}
		}
	}
	var srv *loop.Server
	var restart atomic.Bool
	if o.loopSock != "" {
		st.Loop = stats.NewLoop()
		srv = loop.New(loop.Config{Socket: o.loopSock, Links: o.loopDir, Log: log, Stats: st.Loop, Pin: pin})
		if err := srv.Start(ctx); err != nil {
			log.Errorf("%v", err)
			return 1
		}
		// Decision 3 of task 25: a module that came back was reset, multimacd and its clients
		// no longer match it. Stop with a defined status; the loop server closes its sockets
		// on the way out, and the supervisor restarts the chain.
		bcfg.OnReconnect = func() {
			log.Warnf("radio module is back after a loss and was reset: stopping with status %d so that the supervisor restarts multimacd and its clients", exitChainRestart)
			restart.Store(true)
			cancel()
		}
	}
	err := bridge.Run(ctx, bcfg)
	cancel()
	if srv != nil {
		srv.Wait()
	}
	if err != nil {
		log.Errorf("%v", err)
		return 1
	}
	if replug.Load() {
		log.Infof("rfbridge stopped for a new USB node")
		return exitReplug
	}
	if restart.Load() {
		log.Infof("rfbridge stopped for a chain restart")
		return exitChainRestart
	}
	log.Infof("rfbridge stopped")
	return 0
}

func main() { os.Exit(run(os.Args[1:], os.Stderr)) }
