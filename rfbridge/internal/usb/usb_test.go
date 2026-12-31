// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Dirk Tostmann <tostmann@gmail.com> and contributors (bmcond)
// Copyright (C) 2025 Alexander Reinert (piVCCU)

package usb

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"reflect"
	"strconv"
	"strings"
	"syscall"
	"testing"
	"time"
)

// ---- request builder (spec 9.2) ----

// 115200 is 0x0001C200, so the little endian data stage is 00 C2 01 00. The spec text of U-22 says
// 80 C2 01 00, which is the value 115328: a typo in the spec, the vendor driver sends 115200.

func TestRequestBuilder(t *testing.T) {
	cases := []struct {
		name  string
		req   Request
		typ   uint8
		code  uint8
		value uint16
		index uint16
		data  string
	}{
		{"IFC_ENABLE on", IfcEnable(0, true), 0x41, 0x00, 1, 0, ""},
		{"IFC_ENABLE off", IfcEnable(0, false), 0x41, 0x00, 0, 0, ""},
		{"SET_LINE_CTL 8N1", SetLineCtl(0), 0x41, 0x03, 0x0800, 0, ""},
		{"SET_BAUDRATE 115200", SetBaud(0, 115200), 0x41, 0x1E, 0, 0, "00c20100"},
		{"PURGE", Purge(0), 0x41, 0x12, 0x000F, 0, ""},
		{"latch A GPIO.0 high", WriteLatch(FormA, 0, 0x01, 0x01), 0x40, 0xFF, 0x37E1, 0x0101, ""},
		{"latch A GPIO.0 low", WriteLatch(FormA, 0, 0x01, 0x00), 0x40, 0xFF, 0x37E1, 0x0001, ""},
		{"latch B GPIO.0 high", WriteLatch(FormB, 0, 0x01, 0x01), 0x41, 0xFF, 0x37E1, 0, "0101"},
		{"latch B GPIO.0 low", WriteLatch(FormB, 0, 0x01, 0x00), 0x41, 0xFF, 0x37E1, 0, "0100"},
	}
	for _, c := range cases {
		r := c.req
		if r.Type != c.typ || r.Request != c.code || r.Value != c.value || r.Index != c.index || fmt.Sprintf("%x", r.Data) != c.data {
			t.Errorf("%s: type %#02x code %#02x value %#04x index %#04x data %x", c.name, r.Type, r.Request, r.Value, r.Index, r.Data)
		}
	}
	if r := ChipType(); r.Type != 0xC0 || r.Request != 0xFF || r.Value != 0x370B || len(r.Data) != 1 {
		t.Errorf("chip type read: %+v", r)
	}
	if r := ReadConfig(); r.Type != 0xC0 || r.Request != 0xFF || r.Value != 0x000E || len(r.Data) != 0x2A6 {
		t.Errorf("config read: type %#02x req %#02x value %#04x len %d", r.Type, r.Request, r.Value, len(r.Data))
	}
	// SET_MHS (0x07) and SET_FLOW (0x13) are never built (U-21, U-24).
	for _, r := range []Request{IfcEnable(0, true), SetLineCtl(0), SetBaud(0, 1), Purge(0)} {
		if r.Request == 0x07 || r.Request == 0x13 {
			t.Errorf("request %#02x must not exist", r.Request)
		}
	}
}

func TestResetPolarity(t *testing.T) {
	if resetLevel(false, true) != 1 || resetLevel(false, false) != 0 {
		t.Error("normal polarity: assert must be high, idle low (U-04)")
	}
	if resetLevel(true, true) != 0 || resetLevel(true, false) != 1 {
		t.Error("inverted polarity must swap the levels (U-31)")
	}
	cfg := make([]byte, configSize)
	if invertedReset(0x21, cfg) || invertedReset(0x22, cfg) {
		t.Error("empty configuration is not inverted")
	}
	cfg[587] = 8
	if !invertedReset(0x20, cfg) || !invertedReset(0x21, cfg) || invertedReset(0x22, cfg) {
		t.Error("byte 587 bit 3 applies to the types 0x20 and 0x21 only")
	}
	cfg[587], cfg[586] = 0, 1
	if invertedReset(0x21, cfg) || !invertedReset(0x22, cfg) {
		t.Error("byte 586 bit 0 applies to the type 0x22 only")
	}
	if invertedReset(0x22, cfg[:100]) {
		t.Error("a short configuration is not inverted")
	}
}

// ---- descriptor parser (U-01, U-06) ----

func TestDescriptorParserBoard(t *testing.T) {
	info, err := ParseInfo(boardDescriptors(0x10C4, 0x8C07))
	if err != nil {
		t.Fatal(err)
	}
	want := Info{VID: 0x10C4, PID: 0x8C07, Config: 1, Iface: 0, In: 0x82, Out: 0x02, MaxIn: 64}
	if info != want {
		t.Fatalf("%+v, want %+v", info, want)
	}
	vid, pid, err := ParseDevice(boardDescriptors(0x10C4, 0x8D81))
	if err != nil || vid != 0x10C4 || pid != 0x8D81 {
		t.Fatalf("%04x:%04x %v", vid, pid, err)
	}
}

func TestDescriptorParserOtherLayouts(t *testing.T) {
	dev := devDesc(0x10C4, 0x8C07)
	// Endpoint numbers are read, not assumed (U-01).
	info, err := ParseInfo(withConfig(dev, ifaceDesc(0, 0xFF, 2), epDesc(0x01, 2, 64), epDesc(0x81, 2, 64)))
	if err != nil || info.In != 0x81 || info.Out != 0x01 {
		t.Errorf("swapped order: %+v %v", info, err)
	}
	// An interrupt endpoint is skipped, extra interfaces are ignored.
	info, err = ParseInfo(withConfig(dev,
		ifaceDesc(0, 0xFF, 3), epDesc(0x83, 3, 8), epDesc(0x85, 2, 64), epDesc(0x05, 2, 64),
		ifaceDesc(1, 0xFF, 2), epDesc(0x86, 2, 64), epDesc(0x06, 2, 64)))
	if err != nil || info.In != 0x85 || info.Out != 0x05 {
		t.Errorf("extra interface: %+v %v", info, err)
	}
	// Endpoints that belong to interface 1 do not count for interface 0.
	_, err = ParseInfo(withConfig(dev, ifaceDesc(0, 0xFF, 0), ifaceDesc(1, 0xFF, 2), epDesc(0x86, 2, 64), epDesc(0x06, 2, 64)))
	if !errors.Is(err, ErrNoEndpoints) {
		t.Errorf("endpoints of interface 1: %v", err)
	}
	// Wrong class.
	_, err = ParseInfo(withConfig(dev, ifaceDesc(0, 0x03, 2), epDesc(0x82, 2, 64), epDesc(0x02, 2, 64)))
	if err == nil || !strings.Contains(err.Error(), "not vendor specific") {
		t.Errorf("wrong class: %v", err)
	}
	// Missing endpoint.
	_, err = ParseInfo(withConfig(dev, ifaceDesc(0, 0xFF, 1), epDesc(0x82, 2, 64)))
	if !errors.Is(err, ErrNoEndpoints) {
		t.Errorf("only IN: %v", err)
	}
	_, err = ParseInfo(withConfig(dev, ifaceDesc(0, 0xFF, 1), epDesc(0x02, 2, 64)))
	if !errors.Is(err, ErrNoEndpoints) {
		t.Errorf("only OUT: %v", err)
	}
	// No interface 0.
	_, err = ParseInfo(withConfig(dev, ifaceDesc(2, 0xFF, 2), epDesc(0x82, 2, 64), epDesc(0x02, 2, 64)))
	if !errors.Is(err, ErrNoInterface) {
		t.Errorf("no interface 0: %v", err)
	}
}

func TestDescriptorParserTruncated(t *testing.T) {
	full := boardDescriptors(0x10C4, 0x8C07)
	for n := 0; n < len(full); n++ {
		if _, err := ParseInfo(full[:n]); err == nil {
			t.Fatalf("%d of %d bytes accepted", n, len(full))
		}
	}
	for n := 0; n < 18; n++ {
		if _, _, err := ParseDevice(full[:n]); err == nil {
			t.Fatalf("device descriptor of %d bytes accepted", n)
		}
	}
	// A descriptor with a zero length must not loop.
	bad := append([]byte(nil), full...)
	bad[18+9] = 0
	if _, err := ParseInfo(bad); !errors.Is(err, ErrTruncated) {
		t.Errorf("zero length descriptor: %v", err)
	}
	if _, err := ParseInfo(nil); err == nil {
		t.Error("nil accepted")
	}
}

// ---- open sequence with a fake usbfs (spec 5.4, 9.2) ----

func names(d *fakeDev) string { return strings.Join(d.names(), ",") }

func TestOpenSequenceAndResetTiming(t *testing.T) {
	e := newEnv(t, "")
	r := e.openAsync(context.Background())
	waitFor(t, "assert timer", func() bool { return e.clk.Pending() == 1 })
	d := e.bus.last()
	start := e.clk.Now()
	// The reset line is asserted and the module is held for 50 ms, nothing else happens meanwhile.
	if got := names(d); got != "getdriver,claim,chiptype,readconfig,linectl,baud,enable,purge,submit in,latchA 0101" {
		t.Fatalf("calls before the hold: %s", got)
	}
	e.clk.Advance(49 * time.Millisecond)
	time.Sleep(5 * time.Millisecond)
	if n := len(d.find("latchA 0001")); n != 0 {
		t.Fatal("released after 49 ms")
	}
	e.clk.Advance(1 * time.Millisecond)
	waitFor(t, "release", func() bool { return len(d.find("latchA 0001")) == 1 })
	waitFor(t, "wait timer", func() bool { return e.clk.Pending() == 1 })
	select {
	case err := <-r.errc:
		t.Fatalf("Open returned before the 50 ms wait: %v", err)
	case <-time.After(5 * time.Millisecond):
	}
	e.clk.Advance(50 * time.Millisecond)
	if err := r.wait(t); err != nil {
		t.Fatal(err)
	}
	asserted := d.find("latchA 0101")[0].at.Sub(start)
	released := d.find("latchA 0001")[0].at.Sub(start)
	if asserted != 0 || released != 50*time.Millisecond {
		t.Errorf("assert at +%v, release at +%v, want +0 and +50ms", asserted, released)
	}
	if up := e.clk.Now().Sub(start); up != 100*time.Millisecond {
		t.Errorf("up after %v, want 100 ms", up)
	}
	if got := d.names()[len(d.names())-1]; got != "latchA 0001" {
		t.Errorf("last call %q", got)
	}
	// Request bytes of the setup.
	want := map[string]Request{
		"linectl": SetLineCtl(0), "baud": SetBaud(0, 115200), "enable": IfcEnable(0, true),
		"purge": Purge(0),
	}
	for name, w := range want {
		c := d.find(name)
		if len(c) != 1 || !reflect.DeepEqual(c[0].req, w) {
			t.Errorf("%s: %+v, want %+v", name, c, w)
		}
	}
	if e.st.Resets.Load() != 1 {
		t.Errorf("resets %d", e.st.Resets.Load())
	}
	if !strings.Contains(e.log.String(), "info usb: opened "+boardPath) {
		t.Errorf("log:\n%s", e.log.String())
	}
	// IN transfer: 256 bytes on the endpoint found in the descriptors.
	if d.pendIn == nil || d.pendIn.Endpoint != 0x82 || len(d.pendIn.Buf) != 256 {
		t.Errorf("IN URB %+v", d.pendIn)
	}
	// No MHS, no flow control request was sent.
	for _, c := range d.calls {
		if c.req.Request == 0x07 || c.req.Request == 0x13 {
			t.Errorf("forbidden request %#02x sent", c.req.Request)
		}
	}
}

func TestInvertedResetPolarity(t *testing.T) {
	e := newEnv(t, "")
	e.bus.setup = func(d *fakeDev) { d.cfg[587] = 8; d.chip = 0x21 }
	if err := e.open(); err != nil {
		t.Fatal(err)
	}
	d := e.bus.last()
	if got := names(d); !strings.HasSuffix(got, "latchA 0001,latchA 0101") {
		t.Errorf("inverted: assert must write GPIO.0 low, then release high: %s", got)
	}
	if !strings.Contains(e.log.String(), "inverts the module reset") {
		t.Error("polarity not logged")
	}
}

func TestChipTypes(t *testing.T) {
	// CP2102 (eQ-3 HmIP-RFUSB): UART setup only, no latch write, also not for the LEDs (U-33).
	e := newEnv(t, "off")
	e.bus.setup = func(d *fakeDev) { d.chip = 0x02 }
	if err := e.openNoReset(); err != nil {
		t.Fatal(err)
	}
	d := e.bus.last()
	if got := names(d); got != "getdriver,claim,chiptype,linectl,baud,enable,purge,submit in" {
		t.Errorf("CP2102 calls: %s", got)
	}
	if e.st.Resets.Load() != 0 {
		t.Error("CP2102 was reset")
	}
	// Any other chip type fails the attempt with a message, and the node is closed again.
	e = newEnv(t, "")
	e.bus.setup = func(d *fakeDev) { d.chip = 0x30 }
	err := e.openNoReset()
	if err == nil || !strings.Contains(err.Error(), "unsupported chip type 0x30") {
		t.Fatalf("chip 0x30: %v", err)
	}
	if got := names(e.bus.last()); !strings.HasSuffix(got, "release,close") {
		t.Errorf("failed attempt did not clean up: %s", got)
	}
	// A failing chip type read falls back to a CP2102N with normal polarity (U-31).
	e = newEnv(t, "")
	e.bus.setup = func(d *fakeDev) {
		d.ctlErr = func(r Request) error {
			if r.Type == reqDeviceToHost {
				return syscall.EIO
			}
			return nil
		}
	}
	if err := e.open(); err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(e.log.String(), "assuming a CP2102N") {
		t.Errorf("log:\n%s", e.log.String())
	}
}

// ---- not found, permission, driver bound (S-11, U-43, S-06) ----

func TestNotFoundMessageAndRateRules(t *testing.T) {
	e := newEnv(t, "")
	e.bus.remove(boardPath)
	e.bus.add("/dev/bus/usb/001/009", boardDescriptors(0x10C4, 0xEA60)) // the Sonoff dongle (U-45)
	err := e.openNoReset()
	if !errors.Is(err, ErrNotFound) || !strings.Contains(err.Error(), "not found / no permission") {
		t.Fatalf("error %v", err)
	}
	line := "warn usb 10c4:8c07: not found / no permission"
	if n := strings.Count(e.log.String(), line); n != 1 {
		t.Fatalf("first failure logged %d times:\n%s", n, e.log.String())
	}
	if len(e.bus.openedPaths()) != 0 {
		t.Fatal("a device with another id was opened")
	}
	// Same reason again: not at warn for 30 s (every 2 s retry), then once more.
	for i := 0; i < 14; i++ {
		e.clk.Advance(2 * time.Second)
		_ = e.openNoReset()
	}
	if n := strings.Count(e.log.String(), line); n != 1 {
		t.Errorf("repeats logged at warn within 28 s: %d", n)
	}
	e.clk.Advance(2 * time.Second)
	_ = e.openNoReset()
	if n := strings.Count(e.log.String(), line); n != 2 {
		t.Errorf("after 30 s: %d lines, want 2", n)
	}
	// A different reason is logged at once.
	e.bus.listErr = &errString{"stat /dev/bus/usb: no such file or directory"}
	_ = e.openNoReset()
	if !strings.Contains(e.log.String(), "no such file or directory") {
		t.Errorf("changed reason not logged:\n%s", e.log.String())
	}
	if e.st.Errors.Load() != 17 {
		t.Errorf("errors %d, want 17", e.st.Errors.Load())
	}
}

type errString struct{ s string }

func (e *errString) Error() string { return e.s }

func TestNoPermissionToOpen(t *testing.T) {
	e := newEnv(t, "")
	e.bus.openErr[boardPath] = fmt.Errorf("open %s: %w", boardPath, syscall.EACCES)
	err := e.openNoReset()
	if !errors.Is(err, ErrNotFound) || !strings.Contains(err.Error(), "permission denied") {
		t.Fatalf("%v", err)
	}
	e = newEnv(t, "")
	e.bus.readErr[boardPath] = syscall.EACCES
	if err := e.openNoReset(); !errors.Is(err, ErrNotFound) {
		t.Fatalf("unreadable node: %v", err)
	}
}

func TestBrokenDescriptorsFailTheAttempt(t *testing.T) {
	e := newEnv(t, "")
	e.bus.desc[boardPath] = withConfig(devDesc(0x10C4, 0x8C07), ifaceDesc(0, 0xFF, 1), epDesc(0x82, 2, 64))
	err := e.openNoReset()
	if err == nil || !errors.Is(err, ErrNoEndpoints) {
		t.Fatalf("%v", err)
	}
}

func TestDriverBoundWithoutDetach(t *testing.T) {
	e := newEnv(t, "")
	e.bus.setup = func(d *fakeDev) { d.driver = "cp210x" }
	err := e.openNoReset()
	want := "interface 0 is held by kernel driver cp210x, not detaching (start with --usb-detach on a test host)"
	if err == nil || !strings.Contains(err.Error(), want) {
		t.Fatalf("%v", err)
	}
	d := e.bus.last()
	if got := names(d); got != "getdriver,close" {
		t.Errorf("calls %s: must not claim, detach or write anything", got)
	}
}

func TestDriverDetachAndAttachAgain(t *testing.T) {
	e := newEnv(t, "")
	e.tr.cfg.Detach = true
	e.bus.setup = func(d *fakeDev) { d.driver = "hb_rf_usb_2" }
	if err := e.open(); err != nil {
		t.Fatal(err)
	}
	d := e.bus.last()
	got := names(d)
	if !strings.HasPrefix(got, "getdriver,disconnect-claim hb_rf_usb_2,chiptype,") || strings.Contains(got, "claim,chiptype") {
		t.Errorf("detach: %s", got)
	}
	e.tr.Close()
	if got := names(d); !strings.HasSuffix(got, "release,connect,close") {
		t.Errorf("the detached driver must be attached after the release: %s", got)
	}
	// Without a detach by this bridge nothing is attached.
	e = newEnv(t, "")
	if err := e.open(); err != nil {
		t.Fatal(err)
	}
	e.tr.Close()
	if strings.Contains(names(e.bus.last()), "connect") {
		t.Error("attached a driver it did not detach")
	}
}

func TestClaimBusyMessage(t *testing.T) {
	e := newEnv(t, "")
	e.bus.setup = func(d *fakeDev) { d.claimErr = syscall.EBUSY }
	err := e.openNoReset()
	if err == nil || !strings.Contains(err.Error(), "claim interface 0: busy") {
		t.Fatalf("%v", err)
	}
	if got := names(e.bus.last()); got != "getdriver,claim,close" {
		t.Errorf("calls %s", got)
	}
}

// ---- latch forms (U-26 to U-28) ----

func TestLatchFallsBackToFormB(t *testing.T) {
	e := newEnv(t, "off")
	e.bus.setup = func(d *fakeDev) {
		d.ctlErr = func(r Request) error {
			if r.Type == reqHostToDevice { // form A: the stall of a device that does not know it
				return syscall.EPIPE
			}
			return nil
		}
	}
	if err := e.open(); err != nil {
		t.Fatal(err)
	}
	d := e.bus.last()
	got := names(d)
	if !strings.Contains(got, "latchA 0101,latchB 0101,latchB 0100,latchB 0e00") {
		t.Fatalf("fallback order: %s", got)
	}
	// Form B asserts with data [mask, state].
	if c := d.find("latchB 0101")[0].req; c.Type != 0x41 || !bytes.Equal(c.Data, []byte{1, 1}) {
		t.Errorf("form B request %+v", c)
	}
	if n := strings.Count(e.log.String(), "GPIO latch accepted in form B"); n != 1 {
		t.Errorf("form logged %d times:\n%s", n, e.log.String())
	}
	// The next open uses form B at once.
	e.tr.Close()
	d.ctlErr = nil
	if err := e.open(); err != nil {
		t.Fatal(err)
	}
	if strings.Contains(names(e.bus.last()), "latchA") {
		t.Errorf("form A tried again: %s", names(e.bus.last()))
	}
}

func TestFormAConfirmedAndFailingResetIsNotFatal(t *testing.T) {
	e := newEnv(t, "")
	e.bus.setup = func(d *fakeDev) {
		d.ctlErr = func(r Request) error {
			if r.Request == cpVendor && r.Value == valWriteLatch {
				return syscall.EIO
			}
			return nil
		}
	}
	if err := e.openNoReset(); err != nil {
		t.Fatalf("a failed pulse must not fail the open: %v", err)
	}
	if !strings.Contains(e.log.String(), "reset pulse failed") {
		t.Errorf("log:\n%s", e.log.String())
	}
}

// ---- LEDs (spec section 15, O-11) ----

func TestLEDLatchValues(t *testing.T) {
	cases := []struct {
		setting     string
		mask, state byte
		ok          bool
		index       uint16
	}{
		{"on", 0x0E, 0x06, true, 0x060E},
		{"off", 0x0E, 0x00, true, 0x000E},
		{"", 0, 0, false, 0},
		{"dim", 0, 0, false, 0},
	}
	for _, c := range cases {
		m, s, ok := LEDLatch(c.setting)
		if m != c.mask || s != c.state || ok != c.ok {
			t.Errorf("%q: %#02x %#02x %v", c.setting, m, s, ok)
		}
		if ok {
			if r := WriteLatch(FormA, 0, m, s); r.Index != c.index || r.Type != 0x40 || r.Value != 0x37E1 {
				t.Errorf("%q form A: %+v", c.setting, r)
			}
		}
	}
	if on, _, _ := LEDLatch("on"); on != gpioRed|gpioGreen|gpioBlue || gpioRed != 2 || gpioGreen != 4 || gpioBlue != 8 {
		t.Error("LED lines are GPIO.1 red, GPIO.2 green, GPIO.3 blue")
	}
}

func TestLEDsAfterResetPulseAndAfterEveryReopen(t *testing.T) {
	for _, c := range []struct{ setting, led string }{{"on", "latchA 060e"}, {"off", "latchA 000e"}} {
		e := newEnv(t, c.setting)
		if err := e.open(); err != nil {
			t.Fatal(err)
		}
		d := e.bus.last()
		if got := names(d); !strings.HasSuffix(got, "latchA 0101,latchA 0001,"+c.led) {
			t.Fatalf("%s: LED write must follow the reset pulse: %s", c.setting, got)
		}
		// Replug: a second node, a second pulse and the LEDs again.
		e.tr.Close()
		if err := e.open(); err != nil {
			t.Fatal(err)
		}
		if got := names(e.bus.last()); !strings.HasSuffix(got, "latchA 0101,latchA 0001,"+c.led) {
			t.Fatalf("%s: after reopen: %s", c.setting, got)
		}
		if e.st.Resets.Load() != 2 {
			t.Errorf("resets %d", e.st.Resets.Load())
		}
	}
	// Unset: no write of the LED lines at all.
	e := newEnv(t, "")
	if err := e.open(); err != nil {
		t.Fatal(err)
	}
	for _, c := range e.bus.last().calls {
		if c.req.Request == cpVendor && c.req.Value == valWriteLatch && c.req.Index&0x0E != 0 {
			t.Errorf("LED lines written without a setting: %+v", c.req)
		}
	}
}

// ---- run loop (U-14, U-40 to U-42) ----

// crc16 is the frame check of the radio module protocol: CRC-16 with polynomial 0x8005, start value
// 0xFFFF, over the bytes after the start byte 0xFD (verified against the frames of the trace).
func crc16(b []byte) uint16 {
	c := uint16(0xFFFF)
	for _, x := range b {
		c ^= uint16(x) << 8
		for i := 0; i < 8; i++ {
			if c&0x8000 != 0 {
				c = c<<1 ^ 0x8005
			} else {
				c <<= 1
			}
		}
	}
	return c
}

// identifyAnswer is the module's answer to an identify request with sequence number seq, as in the
// trace of 2026-12-30: fd 00 11 fe <seq> 05 01 "DualCoPro_App" <crc16>.
func identifyAnswer(seq byte) []byte {
	body := append([]byte{0x00, 0x11, 0xFE, seq, 0x05, 0x01}, "DualCoPro_App"...)
	c := crc16(body)
	return append(append([]byte{0xFD}, body...), byte(c>>8), byte(c))
}

// TestRunKeepsBytesOfTheTraceWithRawFF is the regression test of the dropped bytes (task 7, window
// of 2026-12-30). The CP2102N of the HB-RF-USB-2 sends a data byte 0xFF as it is. The answers with
// the sequence numbers 0x5A (CRC FFF8) and 0xA6 (CRC 75FF) of the trace have an 0xFF in the CRC; the
// bridge used to take it for an escape, dropped it and the byte after it (both CRC bytes of 0x5A,
// the second CRC byte of 0xA6 and, because the escape state outlived the transfer, the start byte
// of the next answer). The answers arrive as the chip delivers them: one transfer each.
func TestRunKeepsBytesOfTheTraceWithRawFF(t *testing.T) {
	e := newEnv(t, "")
	if err := e.open(); err != nil {
		t.Fatal(err)
	}
	d := e.bus.last()
	r := e.run()
	var want []byte
	for _, seq := range []byte{0x59, 0x5A, 0xA5, 0xA6, 0xA7, 0xA8} {
		a := identifyAnswer(seq)
		want = append(want, a...)
		d.deliver(a)
		waitFor(t, "next IN URB", d.hasPendingIn)
	}
	if c := crc16(identifyAnswer(0x5A)[1:20]); c != 0xFFF8 {
		t.Fatalf("test data: CRC of 0x5A is %#04x, the trace says 0xFFF8", c)
	}
	// The IN URB is armed again only after the data went to the sink, so all of it is in by now.
	if got := r.data(); !bytes.Equal(got, want) {
		t.Errorf("bytes lost:\n got % x\nwant % x", got, want)
	}
	if err := r.stop(t); err != nil {
		t.Fatal(err)
	}
}

// TestRunPassesEveryByteValueAcrossTransferBoundaries sends the byte values 0 to 0xFF mixed with 0xFF 00 and 0xFF 01 pairs, cut at every
// position into two transfers: the stream must come out unchanged (no state outlives a transfer).
func TestRunPassesEveryByteValueAcrossTransferBoundaries(t *testing.T) {
	e := newEnv(t, "")
	if err := e.open(); err != nil {
		t.Fatal(err)
	}
	d := e.bus.last()
	r := e.run()
	var all []byte
	for i := 0; i < 250; i++ {
		all = append(all, byte(i))
	}
	all = append(all, 0xFE, 0xFF, 0x00, 0xFF, 0x01, 0xFF)
	var want []byte
	for cut := 0; cut <= len(all); cut += 7 {
		want = append(want, all...)
		d.deliver(all[:cut])
		waitFor(t, "IN URB", d.hasPendingIn)
		d.deliver(all[cut:])
		waitFor(t, "IN URB", d.hasPendingIn)
	}
	if got := r.data(); !bytes.Equal(got, want) {
		t.Errorf("stream changed: %d bytes, want %d", len(got), len(want))
	}
	if err := r.stop(t); err != nil {
		t.Fatal(err)
	}
}

// TestNoEmbeddedEventsAndFewWakeUps covers the wake-up rate of task 7 (538 voluntary context
// switches per second against 11 of bmcond). The probable cause, not measured on hardware, is
// EMBED_EVENTS (request 0x15), which bmcond does not send: the chip then reports line and modem
// status changes as IN transfers without data, and each one wakes the bridge. The bridge must not
// send the request, an idle loop must not wake, and one request with one answer must cost one
// wake-up per OUT chunk and per IN transfer, no more. The fake chip cannot show the idle events.
func TestNoEmbeddedEventsAndFewWakeUps(t *testing.T) {
	e := newEnv(t, "")
	if err := e.open(); err != nil {
		t.Fatal(err)
	}
	d := e.bus.last()
	for _, c := range d.calls {
		if c.req.Request == 0x15 {
			t.Fatalf("EMBED_EVENTS (0x15) was sent: %+v", c.req)
		}
	}
	d.holdOut = true
	r := e.run()
	waitFor(t, "armed", d.hasPendingIn)
	time.Sleep(50 * time.Millisecond) // idle: nothing may wake the loop
	d.mu.Lock()
	idle := d.wakeups
	d.mu.Unlock()
	if idle > 1 {
		t.Errorf("%d wake-ups while idle", idle)
	}
	if n, err := e.tr.Write(make([]byte, 20)); n != 20 || err != nil { // two OUT chunks
		t.Fatalf("Write: %d %v", n, err)
	}
	for i := 0; i < 2; i++ {
		waitFor(t, "OUT URB", func() bool { d.mu.Lock(); defer d.mu.Unlock(); return len(d.outData) == i+1 && d.pendOut != nil })
		d.completeOut(0)
	}
	d.deliver(identifyAnswer(1))
	waitFor(t, "armed again", d.hasPendingIn)
	if err := r.stop(t); err != nil {
		t.Fatal(err)
	}
	d.mu.Lock()
	n := d.wakeups
	d.mu.Unlock()
	if n > idle+7 {
		t.Errorf("%d wake-ups for one request and one answer", n-idle)
	}
}

func TestWriteGoesOutInChunksOfElevenOneAtATime(t *testing.T) {
	e := newEnv(t, "")
	if err := e.open(); err != nil {
		t.Fatal(err)
	}
	d := e.bus.last()
	d.holdOut = true
	r := e.run()
	data := make([]byte, 25)
	for i := range data {
		data[i] = byte(i + 1)
	}
	if n, err := e.tr.Write(data); n != 25 || err != nil {
		t.Fatalf("Write: %d %v", n, err)
	}
	for i, want := range [][]byte{data[:11], data[11:22], data[22:]} {
		waitFor(t, fmt.Sprintf("OUT URB %d", i), func() bool {
			d.mu.Lock()
			defer d.mu.Unlock()
			return len(d.outData) == i+1 && d.pendOut != nil
		})
		time.Sleep(2 * time.Millisecond)
		d.mu.Lock()
		if len(d.outData) != i+1 {
			t.Fatalf("the next chunk was submitted before the previous one completed")
		}
		got := d.outData[i]
		ep := d.pendOut.Endpoint
		d.mu.Unlock()
		if !bytes.Equal(got, want) || ep != 0x02 {
			t.Errorf("chunk %d: % x on %#02x", i, got, ep)
		}
		d.completeOut(0)
	}
	if d.maxOut != 1 {
		t.Errorf("%d OUT transfers in flight at once", d.maxOut)
	}
	waitFor(t, "last completion", func() bool { n, _, _, _ := e.st.URB.Snapshot(); return n == 3 })
	if err := r.stop(t); err != nil {
		t.Fatal(err)
	}
	if n, _, _, _ := e.st.URB.Snapshot(); n != 3 {
		t.Errorf("URB latency observations %d", n)
	}
}

func TestWriteBlocksWhenTheQueueIsFullAndStopsWhenDown(t *testing.T) {
	e := newEnv(t, "")
	if err := e.open(); err != nil {
		t.Fatal(err)
	}
	d := e.bus.last()
	d.holdOut = true
	r := e.run()
	done := make(chan error, 1)
	go func() {
		_, err := e.tr.Write(make([]byte, queueMax+500))
		done <- err
	}()
	select {
	case err := <-done:
		t.Fatalf("Write returned with a full queue: %v", err)
	case <-time.After(30 * time.Millisecond):
	}
	d.unplug()
	select {
	case err := <-done:
		if !errors.Is(err, ErrDown) {
			t.Fatalf("Write: %v", err)
		}
	case <-time.After(3 * time.Second):
		t.Fatal("Write did not return after the loss")
	}
	if err := r.wait(t); !errors.Is(err, ErrLost) {
		t.Fatalf("Run: %v", err)
	}
}

func TestWriteWhileDownIsRefused(t *testing.T) {
	e := newEnv(t, "")
	if n, err := e.tr.Write([]byte("x")); n != 0 || !errors.Is(err, ErrDown) {
		t.Fatalf("%d %v", n, err)
	}
	if n, err := e.tr.Write(nil); n != 0 || err != nil {
		t.Fatalf("empty write: %d %v", n, err)
	}
}

func TestENODEVMidRunThenReopenResetsAgain(t *testing.T) {
	e := newEnv(t, "on")
	if err := e.open(); err != nil {
		t.Fatal(err)
	}
	d1 := e.bus.last()
	r := e.run()
	waitFor(t, "IN URB", d1.hasPendingIn)
	d1.unplug()
	err := r.wait(t)
	if !errors.Is(err, ErrLost) {
		t.Fatalf("Run returned %v", err)
	}
	if _, werr := e.tr.Write([]byte("x")); !errors.Is(werr, ErrDown) {
		t.Errorf("Write after the loss: %v", werr)
	}
	e.tr.Close()
	// A gone device gets no PURGE or disable and no release, only the local close.
	if got := names(d1); strings.HasSuffix(got, "disable,release,close") || !strings.HasSuffix(got, "close") {
		t.Errorf("teardown of a gone device: %s", got)
	}
	// Re-plug under a new node number: second pulse, LEDs again, new transfers.
	e.bus.remove(boardPath)
	e.bus.add("/dev/bus/usb/001/006", boardDescriptors(0x10C4, 0x8C07))
	if err := e.open(); err != nil {
		t.Fatal(err)
	}
	d2 := e.bus.last()
	if d2 == d1 || e.st.Resets.Load() != 2 {
		t.Errorf("second device %v, resets %d", d2 != d1, e.st.Resets.Load())
	}
	if got := names(d2); !strings.HasSuffix(got, "latchA 0101,latchA 0001,latchA 060e") {
		t.Errorf("second open: %s", got)
	}
	if got := e.bus.openedPaths(); !reflect.DeepEqual(got, []string{boardPath, "/dev/bus/usb/001/006"}) {
		t.Errorf("opened %v", got)
	}
	if !strings.Contains(e.log.String(), "usb: lost usb 10c4:8c07") {
		t.Errorf("loss not logged:\n%s", e.log.String())
	}
}

func TestHangUpWithoutURBErrorIsLost(t *testing.T) {
	e := newEnv(t, "")
	if err := e.open(); err != nil {
		t.Fatal(err)
	}
	d := e.bus.last()
	r := e.run()
	waitFor(t, "IN URB", d.hasPendingIn)
	d.mu.Lock()
	d.gone = true // POLLHUP, no completed URB
	d.mu.Unlock()
	d.poke()
	if err := r.wait(t); !errors.Is(err, ErrLost) {
		t.Fatalf("Run: %v", err)
	}
}

func TestOUTErrorIsLostAndStallOnINIsLost(t *testing.T) {
	e := newEnv(t, "")
	if err := e.open(); err != nil {
		t.Fatal(err)
	}
	d := e.bus.last()
	d.holdOut = true
	r := e.run()
	if _, err := e.tr.Write([]byte("ab")); err != nil {
		t.Fatal(err)
	}
	waitFor(t, "OUT URB", func() bool { d.mu.Lock(); defer d.mu.Unlock(); return d.pendOut != nil })
	d.completeOut(syscall.EIO) // not a gone error, but any OUT error ends the link (U-42)
	err := r.wait(t)
	if !errors.Is(err, ErrLost) || !strings.Contains(err.Error(), "OUT URB") {
		t.Fatalf("Run: %v", err)
	}
	e.tr.Close()

	e = newEnv(t, "")
	if err := e.open(); err != nil {
		t.Fatal(err)
	}
	d = e.bus.last()
	r = e.run()
	waitFor(t, "IN URB", d.hasPendingIn)
	d.failIn(syscall.EPIPE)
	if err := r.wait(t); !errors.Is(err, ErrLost) {
		t.Fatalf("stall: %v", err)
	}
}

func TestUnknownINErrorIsRetriedAtMost100Times(t *testing.T) {
	e := newEnv(t, "")
	if err := e.open(); err != nil {
		t.Fatal(err)
	}
	d := e.bus.last()
	stop := autoAdvance(e.clk)
	defer stop()
	r := e.run()
	// 100 errors in a row are retried, and a good transfer resets the count.
	for i := 0; i < inRetryMax; i++ {
		waitFor(t, "IN URB", d.hasPendingIn)
		d.failIn(syscall.EIO)
		waitFor(t, "resubmit", d.hasPendingIn)
	}
	d.deliver([]byte{9})
	waitFor(t, "data", func() bool { return len(r.data()) == 1 })
	for i := 0; i < inRetryMax; i++ {
		waitFor(t, "IN URB", d.hasPendingIn)
		d.failIn(syscall.EIO)
		waitFor(t, "resubmit", d.hasPendingIn)
	}
	// The 101st in a row ends the link.
	d.failIn(syscall.EIO)
	err := r.wait(t)
	if !errors.Is(err, ErrLost) || !strings.Contains(err.Error(), "100 times in a row") {
		t.Fatalf("Run: %v", err)
	}
}

// ---- shutdown (U-44) ----

func TestShutdownOrder(t *testing.T) {
	e := newEnv(t, "")
	if err := e.open(); err != nil {
		t.Fatal(err)
	}
	d := e.bus.last()
	d.holdOut = true
	r := e.run()
	if _, err := e.tr.Write([]byte("abc")); err != nil {
		t.Fatal(err)
	}
	waitFor(t, "OUT URB", func() bool { d.mu.Lock(); defer d.mu.Unlock(); return d.pendOut != nil })
	if err := r.stop(t); err != nil {
		t.Fatalf("Run on cancel: %v", err)
	}
	before := len(d.names())
	e.tr.Close()
	got := d.names()[before:]
	want := []string{"discard in", "discard out", "purge", "disable", "release", "close"}
	if !reflect.DeepEqual(got, want) {
		t.Errorf("shutdown order %v, want %v", got, want)
	}
	if req := d.find("disable")[0].req; !reflect.DeepEqual(req, IfcEnable(0, false)) {
		t.Errorf("disable request %+v", req)
	}
	// Close twice is harmless, and Write is refused afterwards.
	e.tr.Close()
	if len(d.names()) != before+len(want) {
		t.Error("second Close did something")
	}
	if _, err := e.tr.Write([]byte("x")); !errors.Is(err, ErrDown) {
		t.Errorf("Write after Close: %v", err)
	}
}

func TestCancelDuringResetWaitReleasesTheLine(t *testing.T) {
	e := newEnv(t, "")
	ctx, cancel := context.WithCancel(context.Background())
	r := e.openAsync(ctx)
	waitFor(t, "assert timer", func() bool { return e.clk.Pending() == 1 })
	cancel()
	if err := r.wait(t); !errors.Is(err, context.Canceled) {
		t.Fatalf("Open: %v", err)
	}
	d := e.bus.last()
	got := names(d)
	if !strings.Contains(got, "latchA 0101,latchA 0001,") || !strings.HasSuffix(got, "discard in,purge,disable,release,close") {
		t.Errorf("cancel during the hold: %s", got)
	}
}

func TestRunStopsOnCancelQuickly(t *testing.T) {
	e := newEnv(t, "")
	if err := e.open(); err != nil {
		t.Fatal(err)
	}
	r := e.run()
	waitFor(t, "IN URB", e.bus.last().hasPendingIn)
	start := time.Now()
	if err := r.stop(t); err != nil {
		t.Fatal(err)
	}
	if time.Since(start) > 500*time.Millisecond {
		t.Errorf("stop took %v", time.Since(start))
	}
}

func TestRunWithoutOpen(t *testing.T) {
	e := newEnv(t, "")
	if err := e.tr.Run(context.Background(), func([]byte) {}); !errors.Is(err, ErrDown) {
		t.Fatalf("%v", err)
	}
}

func TestNameAndRetryDelay(t *testing.T) {
	e := newEnv(t, "")
	if e.tr.Name() != "usb 10c4:8c07" || e.tr.RetryDelay() != 2*time.Second {
		t.Errorf("%s %v", e.tr.Name(), e.tr.RetryDelay())
	}
}

// sysDev writes one entry of a fake /sys/bus/usb/devices.
func sysDev(t *testing.T, root, name string, vid, pid string, bus, dev int) {
	t.Helper()
	d := filepath.Join(root, name)
	if err := os.MkdirAll(d, 0o755); err != nil {
		t.Fatal(err)
	}
	for k, v := range map[string]string{"idVendor": vid, "idProduct": pid, "busnum": strconv.Itoa(bus), "devnum": strconv.Itoa(dev)} {
		if err := os.WriteFile(filepath.Join(d, k), []byte(v+"\n"), 0o644); err != nil {
			t.Fatal(err)
		}
	}
}

func TestReplugged(t *testing.T) {
	root := t.TempDir()
	e := newEnv(t, "")
	e.tr.cfg.Sys = root
	sysDev(t, root, "1-1", "10c4", "8c07", 1, 5) // the board, as boardPath
	sysDev(t, root, "usb1", "1d6b", "0002", 1, 1)
	if e.tr.Replugged() {
		t.Fatal("true before any node was opened")
	}
	if err := e.open(); err != nil {
		t.Fatal(err)
	}
	if e.tr.node != [2]int{1, 5} {
		t.Fatalf("node %v", e.tr.node)
	}
	if e.tr.Replugged() {
		t.Error("the same node is still there")
	}
	os.RemoveAll(filepath.Join(root, "1-1"))
	if e.tr.Replugged() {
		t.Error("the module is gone, not back")
	}
	sysDev(t, root, "1-2", "10c4", "8c07", 1, 6)
	if e.tr.Replugged() {
		t.Error("true at the first sight, udev may not be done")
	}
	if !e.tr.Replugged() {
		t.Error("false at the second sight of the new node")
	}
	// The old node returns (a USB error, no re-enumeration): not a re-plug.
	sysDev(t, root, "1-1", "10c4", "8c07", 1, 5)
	if e.tr.Replugged() {
		t.Error("true although the old node is back")
	}
}

func TestRepluggedKnowsAnUnopenableNode(t *testing.T) {
	root := t.TempDir()
	e := newEnv(t, "")
	e.tr.cfg.Sys = root
	e.bus.openErr[boardPath] = fmt.Errorf("open: %w", syscall.EACCES)
	sysDev(t, root, "1-2", "10c4", "8c07", 1, 6)
	if err := e.openNoReset(); err == nil {
		t.Fatal("open succeeded")
	}
	e.tr.Replugged()
	if !e.tr.Replugged() {
		t.Error("a node that matched but did not open is not remembered")
	}
}
