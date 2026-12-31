// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Dirk Tostmann <tostmann@gmail.com> and contributors (bmcond)
// Copyright (C) 2025 Alexander Reinert (piVCCU)

package usb

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"

	"rfbridge/internal/clock"
	"rfbridge/internal/logx"
	"rfbridge/internal/stats"
)

// Sizes and timing (U-14, U-30, U-40 to U-43).
const (
	Chunk       = 11 // bytes per OUT transfer (piVCCU TX_CHUNK_SIZE)
	InSize      = 256
	ResetAssert = 50 * time.Millisecond // U-30
	ResetWait   = 50 * time.Millisecond // U-30, one constant
	RetryDelay  = 2 * time.Second       // U-43

	iface        = 0
	failLogEvery = 30 * time.Second
	inRetryMax   = 100 // U-42
	inRetryDelay = 10 * time.Millisecond
	queueMax     = 4096 // bytes waiting for the OUT endpoint
)

var (
	// ErrNotFound is the reason when no device matches or none can be opened (S-11). Its text is
	// the string the smoke suite greps.
	ErrNotFound = errors.New("not found / no permission")
	// ErrDown is returned by Write while the link is not up (M-03).
	ErrDown = errors.New("usb: link is down")
	// ErrLost is returned by Run when the device is gone or a transfer failed (U-41, U-42).
	ErrLost = errors.New("usb: device lost")
)

// Config of a Transport.
type Config struct {
	VID, PID uint16
	Detach   bool            // --usb-detach (S-06)
	LEDs     string          // "on", "off" or "" (nothing written)
	Bus      Bus             // default: the usbfs below /dev/bus/usb
	Sys      string          // the host's USB device list for Replugged, default /sys/bus/usb/devices
	Clock    clock.Clock     // default: the system clock
	Log      *logx.Logger    // required
	Stats    *stats.Counters // required
	Pin      func()          // optional: called first in the I/O goroutine (priority, thread lock)
}

// session is one opened device.
type session struct {
	dev  Device
	path string
	info Info

	chip     byte
	inverted bool
	detached string // kernel driver this bridge detached, attached again at close (U-44)
	claimed  bool
	enabled  bool // IFC_ENABLE 1 was sent

	in, out      *URB
	inSubmitted  bool
	outSubmitted bool
	gone         bool // the device is known to be gone: no more requests at teardown

	queue []byte // bytes for the OUT endpoint, guarded by Transport.mu
	space chan struct{}
	down  chan struct{}
	once  sync.Once
}

func (s *session) markDown() { s.once.Do(func() { close(s.down) }) }

// Transport is the USB link to one module. Open, Run and Close are called from the supervisor
// goroutine one after another; Write may come from another goroutine.
type Transport struct {
	cfg Config
	clk clock.Clock

	mu sync.Mutex // protects s, up and the queue of the session
	s  *session
	up bool

	latch     LatchForm // form of the latch write that worked, 0 until known (U-28)
	node      [2]int    // bus and device number of the last opened node, 0 until one was opened
	pending   [2]int    // a different node seen by the last Replugged call
	lastFail  string
	lastFailT time.Time
}

// New returns a Transport.
func New(cfg Config) *Transport {
	if cfg.Bus == nil {
		cfg.Bus = FS{}
	}
	if cfg.Clock == nil {
		cfg.Clock = clock.Real{}
	}
	return &Transport{cfg: cfg, clk: cfg.Clock}
}

// Name describes the link in log lines.
func (t *Transport) Name() string { return fmt.Sprintf("usb %04x:%04x", t.cfg.VID, t.cfg.PID) }

// RetryDelay is the pause after a failed attempt (U-43).
func (t *Transport) RetryDelay() time.Duration { return RetryDelay }

func (t *Transport) log() *logx.Logger { return t.cfg.Log }

func (t *Transport) pin() {
	if t.cfg.Pin != nil {
		t.cfg.Pin()
	}
}

// failed counts and logs a failed attempt: at once the first time, again when the reason changes
// and then at most every 30 s (U-43).
func (t *Transport) failed(err error) error {
	t.cfg.Stats.Errors.Add(1)
	msg := err.Error()
	now := t.clk.Now()
	if msg != t.lastFail || now.Sub(t.lastFailT) >= failLogEvery {
		t.lastFail, t.lastFailT = msg, now
		t.log().Warnf("usb %04x:%04x: %s", t.cfg.VID, t.cfg.PID, msg)
	} else {
		t.log().Debugf("usb %04x:%04x: %s", t.cfg.VID, t.cfg.PID, msg)
	}
	return err
}

// find does step 1 and 2 of 5.4: scan the nodes, keep the ones with the VID:PID, open the first one
// that opens and has the endpoints.
func (t *Transport) find() (*session, error) {
	bus := t.cfg.Bus
	paths, err := bus.List()
	if err != nil {
		return nil, fmt.Errorf("%w (%v)", ErrNotFound, err)
	}
	var openErr, readErr, descErr error
	matches := 0
	for _, p := range paths {
		raw, err := bus.ReadDescriptors(p)
		if err != nil {
			readErr = err
			continue
		}
		vid, pid, err := ParseDevice(raw)
		if err != nil || vid != t.cfg.VID || pid != t.cfg.PID { // exact match only (U-45)
			continue
		}
		matches++
		t.node[0], t.node[1] = bus.Number(p)
		info, err := ParseInfo(raw)
		if err != nil {
			descErr = fmt.Errorf("%s: %w", p, err)
			continue
		}
		dev, err := bus.Open(p)
		if err != nil {
			openErr = err
			continue
		}
		return &session{dev: dev, path: p, info: info, space: make(chan struct{}, 1), down: make(chan struct{})}, nil
	}
	switch {
	case openErr != nil:
		return nil, fmt.Errorf("%w (%v)", ErrNotFound, openErr)
	case descErr != nil:
		return nil, descErr
	case matches == 0 && readErr != nil:
		return nil, fmt.Errorf("%w (%v)", ErrNotFound, readErr)
	}
	return nil, fmt.Errorf("%w (no device with this id among %d nodes)", ErrNotFound, len(paths))
}

// Replugged reports that the module is back under another bus and device number than the node
// last opened, seen by two calls in a row (so udev has set mode and symlink by then). A container
// cannot open that node, the container has to be created again. It reads the host's sysfs.
func (t *Transport) Replugged() bool {
	if t.node == ([2]int{}) {
		return false
	}
	root := t.cfg.Sys
	if root == "" {
		root = "/sys/bus/usb/devices"
	}
	var found [2]int
	dirs, _ := filepath.Glob(filepath.Join(root, "*", "idVendor"))
	for _, v := range dirs {
		d := filepath.Dir(v)
		if sysfsHex(v) != t.cfg.VID || sysfsHex(filepath.Join(d, "idProduct")) != t.cfg.PID {
			continue
		}
		n := [2]int{sysfsInt(filepath.Join(d, "busnum")), sysfsInt(filepath.Join(d, "devnum"))}
		if n == t.node {
			t.pending = [2]int{}
			return false
		}
		found = n
	}
	if found == ([2]int{}) {
		t.pending = [2]int{}
		return false
	}
	seen := found == t.pending
	t.pending = found
	return seen
}

func sysfsInt(path string) int {
	b, _ := os.ReadFile(path)
	n, _ := strconv.Atoi(strings.TrimSpace(string(b)))
	return n
}

func sysfsHex(path string) uint16 {
	b, _ := os.ReadFile(path)
	n, _ := strconv.ParseUint(strings.TrimSpace(string(b)), 16, 16)
	return uint16(n)
}

// ctl makes one control transfer and stops early when ctx has ended.
func (t *Transport) ctl(ctx context.Context, s *session, r Request, what string) error {
	if err := ctx.Err(); err != nil {
		return err
	}
	if _, err := s.dev.Control(r); err != nil {
		if goneCtl(err) {
			s.gone = true
		}
		return fmt.Errorf("%s: %w", what, err)
	}
	return nil
}

// sleep waits for d on the clock, or until ctx ends.
func (t *Transport) sleep(ctx context.Context, d time.Duration) error {
	if d <= 0 {
		return ctx.Err()
	}
	tm := t.clk.NewTimer(d)
	defer tm.Stop()
	select {
	case <-tm.C():
		return nil
	case <-ctx.Done():
		return ctx.Err()
	}
}

// writeLatch writes GPIO lines (U-26 to U-28): form A first, form B when A fails, and the form that
// worked is kept for the later writes.
func (t *Transport) writeLatch(ctx context.Context, s *session, mask, state byte, what string) error {
	forms := []LatchForm{FormA, FormB}
	if t.latch != 0 {
		forms = []LatchForm{t.latch}
	}
	var err error
	for _, f := range forms {
		if err = t.ctl(ctx, s, WriteLatch(f, iface, mask, state), what); err == nil {
			if t.latch != f {
				t.latch = f
				t.log().Infof("usb: GPIO latch accepted in form %c", f)
			}
			return nil
		}
		if goneCtl(err) || ctx.Err() != nil {
			return err
		}
		t.log().Debugf("usb: latch form %c failed: %v", f, err)
	}
	return err
}

// setup runs steps 3 to 8 of 5.4 on a freshly opened device.
func (t *Transport) setup(ctx context.Context, s *session) error {
	d := s.dev
	// 3: a bound kernel driver.
	drv, err := d.GetDriver(iface)
	switch {
	case errors.Is(err, ErrNoDriver):
	case err != nil:
		return fmt.Errorf("get driver: %w", err)
	case !t.cfg.Detach:
		return fmt.Errorf("interface %d is held by kernel driver %s, not detaching (start with --usb-detach on a test host)", iface, drv)
	default:
		if err := d.DisconnectClaim(iface, drv); err != nil {
			return fmt.Errorf("detach kernel driver %s: %w", drv, err)
		}
		s.detached, s.claimed = drv, true
		t.log().Infof("usb: detached kernel driver %s from interface %d", drv, iface)
	}
	// 4: claim.
	if !s.claimed {
		if err := d.Claim(iface); err != nil {
			if errors.Is(err, syscall.EBUSY) {
				return fmt.Errorf("claim interface %d: busy, held by another driver or process: %w", iface, err)
			}
			return fmt.Errorf("claim interface %d: %w", iface, err)
		}
		s.claimed = true
	}
	// Chip type and polarity (U-31, U-33, U-34), before the UART setup as in the vendor probe.
	if err := t.chipInfo(ctx, s); err != nil {
		return err
	}
	// 5: line settings, UART on. EMBED_EVENTS is not sent (U-29): the CP2102N of the HB-RF-USB-2
	// does not escape a data byte 0xFF in that mode, so the bytes are plain data, as with bmcond.
	if err := t.ctl(ctx, s, SetLineCtl(iface), "set line control"); err != nil {
		return err
	}
	if err := t.ctl(ctx, s, SetBaud(iface, baudRate), "set baud rate"); err != nil {
		return err
	}
	s.enabled = true // from here on the teardown disables the UART
	if err := t.ctl(ctx, s, IfcEnable(iface, true), "enable UART"); err != nil {
		return err
	}
	// 6: purge, then arm the IN URB.
	if err := t.ctl(ctx, s, Purge(iface), "purge"); err != nil {
		return err
	}
	s.in = &URB{Endpoint: s.info.In, Buf: make([]byte, InSize), Tag: "in"}
	s.out = &URB{Endpoint: s.info.Out, Buf: make([]byte, Chunk), Tag: "out"}
	if err := d.Submit(s.in); err != nil {
		return fmt.Errorf("submit IN URB: %w", err)
	}
	s.inSubmitted = true
	// 7: reset pulse (CP2102N only), then the LED setting.
	if hasGPIO(s.chip) {
		if err := t.resetPulse(ctx, s); err != nil {
			return err
		}
		if err := t.setLEDs(ctx, s); err != nil {
			return err
		}
	} else {
		t.log().Debugf("usb: chip type %#02x has no reset line and no LED lines", s.chip)
	}
	return nil
}

// chipInfo reads the chip type and, for a CP2102N, the polarity of the reset line.
func (t *Transport) chipInfo(ctx context.Context, s *session) error {
	r := ChipType()
	if err := t.ctl(ctx, s, r, "read chip type"); err != nil {
		if goneCtl(err) || ctx.Err() != nil {
			return err
		}
		// bmcond assumes a CP2102N with the normal polarity, so does the port when the read fails (U-31).
		t.log().Warnf("usb: %v, assuming a CP2102N with normal reset polarity", err)
		s.chip = chipCP2102NLow
		return nil
	}
	s.chip = r.Data[0]
	switch {
	case hasGPIO(s.chip):
		c := ReadConfig()
		if err := t.ctl(ctx, s, c, "read chip configuration"); err != nil {
			if goneCtl(err) || ctx.Err() != nil {
				return err
			}
			t.log().Warnf("usb: %v, assuming normal reset polarity", err)
			return nil
		}
		s.inverted = invertedReset(s.chip, c.Data)
		if s.inverted {
			t.log().Infof("usb: the board inverts the module reset line")
		}
	case s.chip == chipCP2102:
	default:
		return fmt.Errorf("unsupported chip type %#02x (expected 0x02 or 0x20 to 0x22)", s.chip)
	}
	return nil
}

// resetPulse is 5.5: assert 50 ms, release, wait 50 ms. A failed write is logged and the open goes
// on (U-32); a device that is gone or a stopped context ends it.
func (t *Transport) resetPulse(ctx context.Context, s *session) error {
	t.cfg.Stats.Resets.Add(1)
	if err := t.writeLatch(ctx, s, gpioReset, resetLevel(s.inverted, true), "reset assert"); err != nil {
		if goneCtl(err) || ctx.Err() != nil {
			return err
		}
		t.log().Warnf("usb: reset pulse failed: %v (continuing)", err)
		return nil
	}
	err := t.sleep(ctx, ResetAssert)
	// The line is released even when the wait was cut short: the module must not stay in reset.
	rerr := t.writeLatch(context.Background(), s, gpioReset, resetLevel(s.inverted, false), "reset release")
	if err != nil {
		return err
	}
	if rerr != nil {
		if goneCtl(rerr) {
			return rerr
		}
		t.log().Warnf("usb: reset release failed: %v (continuing)", rerr)
	}
	if err := t.sleep(ctx, ResetWait); err != nil {
		return err
	}
	t.log().Debugf("usb: module reset (polarity %s)", map[bool]string{false: "normal", true: "inverted"}[s.inverted])
	return nil
}

// setLEDs writes the LED lines after the reset pulse, on every open (plan item 13). Unset writes nothing.
func (t *Transport) setLEDs(ctx context.Context, s *session) error {
	mask, state, ok := LEDLatch(t.cfg.LEDs)
	if !ok {
		return nil
	}
	if err := t.writeLatch(ctx, s, mask, state, "LED latch"); err != nil {
		if goneCtl(err) || ctx.Err() != nil {
			return err
		}
		t.log().Warnf("usb: LED setting failed: %v (continuing)", err)
		return nil
	}
	t.log().Debugf("usb: LEDs %s (latch mask %#02x, state %#02x)", t.cfg.LEDs, mask, state)
	return nil
}

// Open makes one attempt (5.4). It returns when the device is up, when the attempt failed, or when
// ctx ended. The failure is logged by the rules of U-43.
func (t *Transport) Open(ctx context.Context) error {
	t.Close() // a session left over from a loss
	s, err := t.find()
	if err != nil {
		return t.failed(err)
	}
	if err := t.setup(ctx, s); err != nil {
		t.teardown(s)
		if ctx.Err() != nil {
			return ctx.Err()
		}
		return t.failed(err)
	}
	t.mu.Lock()
	t.s, t.up = s, true
	t.mu.Unlock()
	t.lastFail = ""
	t.log().Infof("usb: opened %s (%s, chip type %#02x)", s.path, t.Name(), s.chip)
	return nil
}

// Write queues PTY bytes for the OUT endpoint, which sends them in chunks of 11 bytes (U-40). It
// waits while the queue is full (a UART is as slow) and returns ErrDown at once while the link is
// not up (M-03).
func (t *Transport) Write(p []byte) (int, error) {
	done := 0
	for done < len(p) {
		t.mu.Lock()
		s := t.s
		if s == nil || !t.up {
			t.mu.Unlock()
			return done, ErrDown
		}
		n := queueMax - len(s.queue)
		if n > len(p)-done {
			n = len(p) - done
		}
		if n > 0 {
			s.queue = append(s.queue, p[done:done+n]...)
			done += n
		}
		t.mu.Unlock()
		if n > 0 {
			s.dev.Wake()
		}
		if done == len(p) {
			break
		}
		select {
		case <-s.space:
		case <-s.down:
			return done, ErrDown
		}
	}
	return done, nil
}

// nextChunk takes up to Chunk bytes from the queue.
func (t *Transport) nextChunk(s *session, dst []byte) int {
	t.mu.Lock()
	defer t.mu.Unlock()
	n := copy(dst, s.queue)
	s.queue = s.queue[:copy(s.queue, s.queue[n:])]
	return n
}

// lose ends the link: Write returns ErrDown from now on, the supervisor calls Close.
func (t *Transport) lose(s *session, err error) error {
	t.mu.Lock()
	if t.s == s {
		t.up = false
	}
	t.mu.Unlock()
	s.markDown()
	if isGone(err) {
		s.gone = true
	}
	t.log().Infof("usb: lost %s: %v", t.Name(), err)
	return fmt.Errorf("%w: %v", ErrLost, err)
}

// Run serves the open device until ctx ends (nil) or the device is lost (U-14, U-40 to U-42).
func (t *Transport) Run(ctx context.Context, sink func([]byte)) error {
	t.pin()
	t.mu.Lock()
	s := t.s
	t.mu.Unlock()
	if s == nil {
		return ErrDown
	}
	stop := make(chan struct{})
	defer close(stop)
	go func() {
		select {
		case <-ctx.Done():
			s.dev.Wake()
		case <-stop:
		}
	}()
	retries := 0
	for {
		if ctx.Err() != nil {
			return nil
		}
		if !s.outSubmitted {
			if n := t.nextChunk(s, s.out.Buf[:Chunk]); n > 0 {
				select {
				case s.space <- struct{}{}:
				default:
				}
				s.out.Buf = s.out.Buf[:n]
				s.out.sentAt = t.clk.Now()
				if err := s.dev.Submit(s.out); err != nil {
					return t.lose(s, fmt.Errorf("submit OUT URB: %w", err))
				}
				s.outSubmitted = true
			}
		}
		ev, err := s.dev.Wait()
		if err != nil {
			return t.lose(s, fmt.Errorf("wait: %w", err))
		}
		if ctx.Err() != nil {
			return nil
		}
		for {
			u, err := s.dev.Reap()
			if errors.Is(err, ErrAgain) {
				break
			}
			if err != nil {
				return t.lose(s, fmt.Errorf("reap: %w", err))
			}
			if err := t.completed(ctx, s, u, sink, &retries); err != nil {
				if ctx.Err() != nil {
					return nil
				}
				return t.lose(s, err)
			}
		}
		if ev&EvGone != 0 {
			return t.lose(s, fmt.Errorf("device gone: %w", syscall.ENODEV))
		}
	}
}

// completed handles one reaped URB. An error means the link is lost.
func (t *Transport) completed(ctx context.Context, s *session, u *URB, sink func([]byte), retries *int) error {
	switch u {
	case s.out:
		s.outSubmitted = false
		t.cfg.Stats.URB.Observe(t.clk.Now().Sub(u.sentAt))
		if u.Status != 0 { // U-42: any error of an OUT transfer ends the link
			return fmt.Errorf("OUT URB: %w", u.Status)
		}
		select {
		case s.space <- struct{}{}:
		default:
		}
		return nil
	case s.in:
		s.inSubmitted = false
		if u.Status == 0 {
			*retries = 0
			if u.Actual > 0 {
				sink(u.Buf[:u.Actual])
			}
		} else {
			if isGone(u.Status) {
				return fmt.Errorf("IN URB: %w", u.Status)
			}
			if ctx.Err() != nil {
				return nil
			}
			*retries++
			if *retries > inRetryMax { // U-42
				return fmt.Errorf("IN URB failed %d times in a row, last: %w", inRetryMax, u.Status)
			}
			t.cfg.Stats.Errors.Add(1)
			t.log().Debugf("usb: IN URB: %v (retry %d)", u.Status, *retries)
			if err := t.sleep(ctx, inRetryDelay); err != nil {
				return nil
			}
		}
		if err := s.dev.Submit(u); err != nil {
			return fmt.Errorf("submit IN URB: %w", err)
		}
		s.inSubmitted = true
	}
	return nil
}

// Close ends the link in the order of U-44 and is safe to call more than once.
func (t *Transport) Close() {
	t.mu.Lock()
	s := t.s
	t.s, t.up = nil, false
	t.mu.Unlock()
	if s == nil {
		return
	}
	s.markDown()
	t.teardown(s)
}

// teardown is U-44: discard the URBs, purge, UART off, release the interface, attach a driver
// that this bridge detached, close the node. Errors are ignored: the device may be gone. When the
// device is known to be gone only the local resources are freed.
func (t *Transport) teardown(s *session) {
	d := s.dev
	if s.inSubmitted {
		_ = d.Discard(s.in)
	}
	if s.outSubmitted {
		_ = d.Discard(s.out)
	}
	if s.enabled && !s.gone {
		_, _ = d.Control(Purge(iface))
		_, _ = d.Control(IfcEnable(iface, false))
	}
	if s.claimed && !s.gone {
		_ = d.Release(iface)
		if s.detached != "" {
			if err := d.Connect(iface); err != nil {
				t.log().Debugf("usb: attach kernel driver %s again: %v", s.detached, err)
			}
		}
	}
	_ = d.Close()
}
