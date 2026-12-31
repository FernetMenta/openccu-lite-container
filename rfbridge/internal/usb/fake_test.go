// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Dirk Tostmann <tostmann@gmail.com> and contributors (bmcond)
// Copyright (C) 2025 Alexander Reinert (piVCCU)

package usb

import (
	"bytes"
	"context"
	"fmt"
	"sync"
	"syscall"
	"testing"
	"time"

	"rfbridge/internal/clock"
	"rfbridge/internal/logx"
	"rfbridge/internal/stats"
)

// Synthetic descriptors of an HB-RF-USB-2 for the tests. They are built from the facts of the board
// (spec U-01, HW: VID 0x10C4, PID 0x8C07, one vendor specific interface 0, bulk IN 0x82 and bulk OUT
// 0x02 with 64 bytes). They are not a capture from a real device.
func devDesc(vid, pid uint16) []byte {
	return []byte{18, 1, 0x10, 0x01, 0, 0, 0, 64, byte(vid), byte(vid >> 8), byte(pid), byte(pid >> 8), 0, 1, 1, 2, 3, 1}
}

func ifaceDesc(num, class, eps byte) []byte { return []byte{9, 4, num, 0, eps, class, 0, 0, 0} }
func epDesc(addr, attr byte, size uint16) []byte {
	return []byte{7, 5, addr, attr, byte(size), byte(size >> 8), 0}
}

func withConfig(dev []byte, parts ...[]byte) []byte {
	body := bytes.Join(parts, nil)
	total := 9 + len(body)
	cfg := []byte{9, 2, byte(total), byte(total >> 8), 1, 1, 0, 0x80, 50}
	return append(append(append([]byte(nil), dev...), cfg...), body...)
}

func boardDescriptors(vid, pid uint16) []byte {
	return withConfig(devDesc(vid, pid), ifaceDesc(0, 0xFF, 2), epDesc(0x82, 2, 64), epDesc(0x02, 2, 64))
}

// fakeBus is a usbfs with a few nodes.
type fakeBus struct {
	mu      sync.Mutex
	clk     clock.Clock
	order   []string
	desc    map[string][]byte
	openErr map[string]error
	readErr map[string]error
	listErr error
	opened  []string // paths opened read-write, in order
	devs    []*fakeDev
	setup   func(*fakeDev) // run on every new device
}

func newBus(clk clock.Clock) *fakeBus {
	return &fakeBus{clk: clk, desc: map[string][]byte{}, openErr: map[string]error{}, readErr: map[string]error{}}
}

func (b *fakeBus) add(path string, raw []byte) {
	b.mu.Lock()
	defer b.mu.Unlock()
	b.order = append(b.order, path)
	b.desc[path] = raw
}

func (b *fakeBus) remove(path string) {
	b.mu.Lock()
	defer b.mu.Unlock()
	for i, p := range b.order {
		if p == path {
			b.order = append(b.order[:i:i], b.order[i+1:]...)
			break
		}
	}
	delete(b.desc, path)
}

func (b *fakeBus) List() ([]string, error) {
	b.mu.Lock()
	defer b.mu.Unlock()
	if b.listErr != nil {
		return nil, b.listErr
	}
	return append([]string(nil), b.order...), nil
}

func (b *fakeBus) ReadDescriptors(path string) ([]byte, error) {
	b.mu.Lock()
	defer b.mu.Unlock()
	if err := b.readErr[path]; err != nil {
		return nil, err
	}
	return b.desc[path], nil
}

func (b *fakeBus) Open(path string) (Device, error) {
	b.mu.Lock()
	defer b.mu.Unlock()
	if err := b.openErr[path]; err != nil {
		return nil, err
	}
	b.opened = append(b.opened, path)
	d := newDev(b.clk)
	b.devs = append(b.devs, d)
	if b.setup != nil {
		b.setup(d)
	}
	return d, nil
}

func (b *fakeBus) Number(path string) (bus, dev int) {
	fmt.Sscanf(path, "/dev/bus/usb/%d/%d", &bus, &dev)
	return
}
func (b *fakeBus) last() *fakeDev {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.devs[len(b.devs)-1]
}

func (b *fakeBus) openedPaths() []string {
	b.mu.Lock()
	defer b.mu.Unlock()
	return append([]string(nil), b.opened...)
}

// call is one entry of the call log of a fake device.
type call struct {
	name string
	at   time.Time
	req  Request
}

// fakeDev is one open node. IN data is injected by the test; OUT transfers complete at once unless
// holdOut is set.
type fakeDev struct {
	clk clock.Clock

	mu       sync.Mutex
	calls    []call
	driver   string
	chip     byte
	cfg      []byte
	ctlErr   func(Request) error
	claimErr error
	done     []*URB
	pendIn   *URB
	pendOut  *URB
	holdOut  bool
	outData  [][]byte
	inflight int
	maxOut   int
	gone     bool
	woke     bool
	wakeups  int // returns of Wait
	closed   bool
	notify   chan struct{}
}

func newDev(clk clock.Clock) *fakeDev {
	return &fakeDev{clk: clk, chip: 0x22, cfg: make([]byte, configSize), notify: make(chan struct{}, 1)}
}

func (d *fakeDev) poke() {
	select {
	case d.notify <- struct{}{}:
	default:
	}
}

func (d *fakeDev) rec(name string, r Request) {
	d.calls = append(d.calls, call{name: name, at: d.clk.Now(), req: r})
}

func (d *fakeDev) names() []string {
	d.mu.Lock()
	defer d.mu.Unlock()
	out := make([]string, len(d.calls))
	for i, c := range d.calls {
		out[i] = c.name
	}
	return out
}

func (d *fakeDev) find(name string) []call {
	d.mu.Lock()
	defer d.mu.Unlock()
	var out []call
	for _, c := range d.calls {
		if c.name == name {
			out = append(out, c)
		}
	}
	return out
}

func (d *fakeDev) GetDriver(i int) (string, error) {
	d.mu.Lock()
	defer d.mu.Unlock()
	d.rec("getdriver", Request{})
	if d.driver == "" {
		return "", ErrNoDriver
	}
	return d.driver, nil
}

func (d *fakeDev) Claim(i int) error {
	d.mu.Lock()
	defer d.mu.Unlock()
	d.rec("claim", Request{})
	if d.claimErr != nil {
		return d.claimErr
	}
	if d.driver != "" {
		return syscall.EBUSY
	}
	return nil
}

func (d *fakeDev) DisconnectClaim(i int, drv string) error {
	d.mu.Lock()
	defer d.mu.Unlock()
	d.rec("disconnect-claim "+drv, Request{})
	d.driver = ""
	return nil
}

func (d *fakeDev) Release(i int) error {
	d.mu.Lock()
	defer d.mu.Unlock()
	d.rec("release", Request{})
	return nil
}

func (d *fakeDev) Connect(i int) error {
	d.mu.Lock()
	defer d.mu.Unlock()
	d.rec("connect", Request{})
	return nil
}

// ctlName names a request the way the spec does.
func ctlName(r Request) string {
	switch {
	case r.Type == reqDeviceToHost && r.Value == valChipType:
		return "chiptype"
	case r.Type == reqDeviceToHost && r.Value == valReadConfig:
		return "readconfig"
	case r.Request == cpSetLineCtl:
		return "linectl"
	case r.Request == cpSetBaud:
		return "baud"
	case r.Request == cpIfcEnable && r.Value == 1:
		return "enable"
	case r.Request == cpIfcEnable:
		return "disable"
	case r.Request == cpPurge:
		return "purge"
	case r.Request == cpVendor && r.Value == valWriteLatch && r.Type == reqHostToDevice:
		return fmt.Sprintf("latchA %04x", r.Index)
	case r.Request == cpVendor && r.Value == valWriteLatch:
		return fmt.Sprintf("latchB %02x", r.Data)
	}
	return fmt.Sprintf("ctl %02x %02x %04x %04x", r.Type, r.Request, r.Value, r.Index)
}

func (d *fakeDev) Control(r Request) (int, error) {
	d.mu.Lock()
	defer d.mu.Unlock()
	d.rec(ctlName(r), r)
	if d.gone {
		return 0, syscall.ENODEV
	}
	if d.ctlErr != nil {
		if err := d.ctlErr(r); err != nil {
			return 0, err
		}
	}
	if r.Type == reqDeviceToHost {
		switch r.Value {
		case valChipType:
			r.Data[0] = d.chip
		case valReadConfig:
			copy(r.Data, d.cfg)
		}
		return len(r.Data), nil
	}
	return len(r.Data), nil
}

func (d *fakeDev) Submit(u *URB) error {
	d.mu.Lock()
	defer d.mu.Unlock()
	d.rec("submit "+u.Tag, Request{})
	if d.gone {
		return syscall.ENODEV
	}
	if u.Tag == "in" {
		d.pendIn = u
		return nil
	}
	d.inflight++
	if d.inflight > d.maxOut {
		d.maxOut = d.inflight
	}
	d.outData = append(d.outData, append([]byte(nil), u.Buf...))
	if d.holdOut {
		d.pendOut = u
		return nil
	}
	u.Actual = len(u.Buf)
	u.Status = 0
	d.inflight--
	d.done = append(d.done, u)
	d.poke()
	return nil
}

// completeOut completes the held OUT transfer.
func (d *fakeDev) completeOut(status syscall.Errno) {
	d.mu.Lock()
	defer d.mu.Unlock()
	u := d.pendOut
	d.pendOut = nil
	u.Actual, u.Status = len(u.Buf), status
	d.inflight--
	d.done = append(d.done, u)
	d.poke()
}

// deliver completes the pending IN transfer with data.
func (d *fakeDev) deliver(data []byte) {
	d.mu.Lock()
	defer d.mu.Unlock()
	u := d.pendIn
	d.pendIn = nil
	u.Actual = copy(u.Buf, data)
	u.Status = 0
	d.done = append(d.done, u)
	d.poke()
}

// failIn completes the pending IN transfer with an error.
func (d *fakeDev) failIn(status syscall.Errno) {
	d.mu.Lock()
	defer d.mu.Unlock()
	u := d.pendIn
	d.pendIn = nil
	u.Actual, u.Status = 0, status
	d.done = append(d.done, u)
	d.poke()
}

func (d *fakeDev) hasPendingIn() bool {
	d.mu.Lock()
	defer d.mu.Unlock()
	return d.pendIn != nil
}

// unplug makes the device vanish: the pending transfers fail with ENODEV and the node reports a hang-up.
func (d *fakeDev) unplug() {
	d.mu.Lock()
	defer d.mu.Unlock()
	d.gone = true
	for _, u := range []*URB{d.pendIn, d.pendOut} {
		if u != nil {
			u.Status = syscall.ENODEV
			d.done = append(d.done, u)
		}
	}
	d.pendIn, d.pendOut = nil, nil
	d.poke()
}

func (d *fakeDev) Reap() (*URB, error) {
	d.mu.Lock()
	defer d.mu.Unlock()
	if len(d.done) == 0 {
		return nil, ErrAgain
	}
	u := d.done[0]
	d.done = d.done[1:]
	return u, nil
}

func (d *fakeDev) Discard(u *URB) error {
	d.mu.Lock()
	defer d.mu.Unlock()
	d.rec("discard "+u.Tag, Request{})
	return nil
}

func (d *fakeDev) Wait() (Event, error) {
	for {
		d.mu.Lock()
		var ev Event
		if len(d.done) > 0 {
			ev |= EvDone
		}
		if d.gone {
			ev |= EvGone
		}
		if d.woke {
			ev |= EvWake
			d.woke = false
		}
		if ev != 0 {
			d.wakeups++
		}
		d.mu.Unlock()
		if ev != 0 {
			return ev, nil
		}
		<-d.notify
	}
}

func (d *fakeDev) Wake() {
	d.mu.Lock()
	d.woke = true
	d.mu.Unlock()
	d.poke()
}

func (d *fakeDev) Close() error {
	d.mu.Lock()
	defer d.mu.Unlock()
	d.rec("close", Request{})
	d.closed = true
	return nil
}

// lockedBuf is a log sink that tests read while goroutines write.
type lockedBuf struct {
	mu sync.Mutex
	b  bytes.Buffer
}

func (l *lockedBuf) Write(p []byte) (int, error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	return l.b.Write(p)
}

func (l *lockedBuf) String() string {
	l.mu.Lock()
	defer l.mu.Unlock()
	return l.b.String()
}

type env struct {
	t   *testing.T
	clk *clock.Fake
	bus *fakeBus
	log *lockedBuf
	st  *stats.Counters
	tr  *Transport
}

const boardPath = "/dev/bus/usb/001/005"

// newEnv has the board at boardPath and a Transport that looks for 10c4:8c07.
func newEnv(t *testing.T, leds string) *env {
	t.Helper()
	e := &env{t: t, clk: clock.NewFake(), log: &lockedBuf{}, st: stats.New()}
	e.bus = newBus(e.clk)
	e.bus.add(boardPath, boardDescriptors(0x10C4, 0x8C07))
	e.tr = New(Config{VID: 0x10C4, PID: 0x8C07, LEDs: leds, Bus: e.bus, Clock: e.clk, Log: logx.New(e.log, logx.Trace), Stats: e.st})
	return e
}

func waitFor(t *testing.T, what string, cond func() bool) {
	t.Helper()
	deadline := time.Now().Add(3 * time.Second)
	for !cond() {
		if time.Now().After(deadline) {
			t.Fatalf("timeout waiting for %s", what)
		}
		time.Sleep(200 * time.Microsecond)
	}
}

// openResult is what a background Open returns.
type openResult struct{ errc chan error }

func (e *env) openAsync(ctx context.Context) openResult {
	r := openResult{errc: make(chan error, 1)}
	go func() { r.errc <- e.tr.Open(ctx) }()
	return r
}

func (r openResult) wait(t *testing.T) error {
	t.Helper()
	select {
	case err := <-r.errc:
		return err
	case <-time.After(3 * time.Second):
		t.Fatal("Open did not return")
		return nil
	}
}

// open plays a whole Open of a CP2102N: it advances the fake clock over the 50 ms and 50 ms of the
// reset pulse, one wait at a time, so the timestamps in the call log are exact.
func (e *env) open() error {
	e.t.Helper()
	r := e.openAsync(context.Background())
	for i := 0; i < 2; i++ {
		waitFor(e.t, "reset timer", func() bool { return e.clk.Pending() >= 1 })
		e.clk.Advance(50 * time.Millisecond)
	}
	return r.wait(e.t)
}

// openNoReset is Open for a chip without a reset line or for a failing attempt: no timers.
func (e *env) openNoReset() error {
	e.t.Helper()
	return e.tr.Open(context.Background())
}

// runner runs Run in the background.
type runner struct {
	cancel context.CancelFunc
	errc   chan error
	mu     sync.Mutex
	got    []byte
}

func (e *env) run() *runner {
	ctx, cancel := context.WithCancel(context.Background())
	r := &runner{cancel: cancel, errc: make(chan error, 1)}
	go func() {
		r.errc <- e.tr.Run(ctx, func(b []byte) {
			r.mu.Lock()
			r.got = append(r.got, b...)
			r.mu.Unlock()
		})
	}()
	return r
}

func (r *runner) data() []byte {
	r.mu.Lock()
	defer r.mu.Unlock()
	return append([]byte(nil), r.got...)
}

func (r *runner) stop(t *testing.T) error {
	t.Helper()
	r.cancel()
	return r.wait(t)
}

func (r *runner) wait(t *testing.T) error {
	t.Helper()
	select {
	case err := <-r.errc:
		return err
	case <-time.After(3 * time.Second):
		t.Fatal("Run did not return")
		return nil
	}
}

// autoAdvance moves the fake clock by 10 ms steps until stopped, for tests that only need timers to fire.
func autoAdvance(clk *clock.Fake) (stop func()) {
	done := make(chan struct{})
	var wg sync.WaitGroup
	wg.Add(1)
	go func() {
		defer wg.Done()
		for {
			select {
			case <-done:
				return
			default:
			}
			if clk.Pending() > 0 {
				clk.Advance(10 * time.Millisecond)
			}
			time.Sleep(100 * time.Microsecond)
		}
	}()
	return func() { close(done); wg.Wait() }
}
