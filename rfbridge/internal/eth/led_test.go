// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Dirk Tostmann <tostmann@gmail.com> and contributors (bmcond)
// Copyright (C) 2025 Alexander Reinert (piVCCU)
package eth

import (
	"bytes"
	"context"
	"testing"
)

func TestLEDPayloadBytes(t *testing.T) {
	cases := []struct {
		setting string
		want    byte
		ok      bool
	}{
		{"on", 0x03, true}, // red and green lit, blue dark
		{"off", 0x00, true},
		{"", 0, false},
		{"dim", 0, false},
	}
	for _, c := range cases {
		got, ok := LEDPayload(c.setting)
		if got != c.want || ok != c.ok {
			t.Errorf("%q: %#02x %v, want %#02x %v", c.setting, got, ok, c.want, c.ok)
		}
	}
}

// Command 3 follows command 5 (and the reset wait) on every handshake, never comes earlier, and
// carries exactly the payload byte of the setting. Unset sends none.
func TestLEDCommandAfterStartOnEveryHandshake(t *testing.T) {
	for _, c := range []struct {
		setting string
		payload byte
	}{{"on", 0x03}, {"off", 0x00}} {
		e := newEnv(t)
		e.tr.cfg.LEDs = c.setting
		if err := e.open(context.Background(), true); err != nil {
			t.Fatal(err)
		}
		if got := e.box.cmds(); !bytes.Equal(got, []byte{CmdHandshake, CmdStart, CmdReset, CmdLED}) {
			t.Fatalf("%s: commands %v, want handshake, start, reset, LED", c.setting, got)
		}
		recs := e.box.records()
		if !bytes.Equal(recs[3].payload, []byte{c.payload}) {
			t.Errorf("%s: payload % x, want %02x", c.setting, recs[3].payload, c.payload)
		}
		// Wire bytes of the datagram: command 3, sequence 4, one payload byte, CRC.
		want := Encode(CmdLED, 4, []byte{c.payload})
		if want[0] != 3 || len(want) != 5 {
			t.Errorf("%s: datagram % x", c.setting, want)
		}
		// A second session (reconnect): command 5 and 3 again, no second reset.
		e.tr.Close()
		if err := e.open(context.Background(), false); err != nil {
			t.Fatal(err)
		}
		if got := e.box.cmds(); !bytes.HasSuffix(got, []byte{CmdHandshake, CmdStart, CmdLED}) || e.box.count(CmdReset) != 1 {
			t.Fatalf("%s: after reconnect %v", c.setting, got)
		}
		e.tr.Close()
	}
}

func TestNoLEDCommandWhenUnset(t *testing.T) {
	e := newEnv(t)
	if err := e.open(context.Background(), true); err != nil {
		t.Fatal(err)
	}
	if e.box.count(CmdLED) != 0 {
		t.Fatalf("command 3 sent without a setting: %v", e.box.cmds())
	}
}
