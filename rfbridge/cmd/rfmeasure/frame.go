// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Dirk Tostmann <tostmann@gmail.com> and contributors (bmcond)
// Copyright (C) 2025 Alexander Reinert (piVCCU)

package main

import (
	"encoding/binary"

	"rfbridge/internal/eth"
)

// Module frame layout of the RPI-RF-MOD (as tests/fake-radio.py parses it and detect_radio_module
// sends it): 0xFD, length (2 bytes, big endian, = data + 3), destination, counter, command, data,
// CRC16 (big endian, same polynomial and start value as the ETH datagram, over everything before it).
// After the first byte, 0xFC and 0xFD are sent as 0xFC followed by the byte with bit 7 cleared.
const (
	frameStart = 0xFD
	frameEsc   = 0xFC
	maxFrame   = 1024 // longer lengths are taken as noise
)

// frame is a parsed module frame.
type frame struct {
	dst, cnt, cmd byte
	data          []byte
}

// buildFrame returns the wire bytes of a frame.
func buildFrame(dst, cnt, cmd byte, data []byte) []byte {
	body := []byte{frameStart, 0, 0, dst, cnt, cmd}
	binary.BigEndian.PutUint16(body[1:], uint16(len(data)+3))
	body = append(body, data...)
	body = binary.BigEndian.AppendUint16(body, eth.CRC16(body))
	out := []byte{frameStart}
	for _, b := range body[1:] {
		if b == frameEsc || b == frameStart {
			out = append(out, frameEsc, b&0x7F)
		} else {
			out = append(out, b)
		}
	}
	return out
}

// frameParser cuts frames out of a byte stream. Frames with a wrong CRC are counted and dropped.
type frameParser struct {
	raw     []byte
	started bool
	esc     bool
	Bad     int
}

// feed adds bytes and returns the frames completed by them.
func (p *frameParser) feed(b []byte) []frame {
	var out []frame
	for _, c := range b {
		if c == frameStart {
			p.raw, p.started, p.esc = append(p.raw[:0], frameStart), true, false
			continue
		}
		if !p.started {
			continue
		}
		switch {
		case p.esc:
			p.raw = append(p.raw, c|0x80)
			p.esc = false
		case c == frameEsc:
			p.esc = true
			continue
		default:
			p.raw = append(p.raw, c)
		}
		if len(p.raw) < 3 {
			continue
		}
		n := int(p.raw[1])<<8 | int(p.raw[2])
		if n > maxFrame {
			p.started = false
			continue
		}
		if len(p.raw) < n+5 {
			continue
		}
		raw := p.raw[:n+5]
		p.started = false
		if binary.BigEndian.Uint16(raw[len(raw)-2:]) != eth.CRC16(raw[:len(raw)-2]) {
			p.Bad++
			continue
		}
		out = append(out, frame{dst: raw[3], cnt: raw[4], cmd: raw[5], data: append([]byte(nil), raw[6:len(raw)-2]...)})
	}
	return out
}
