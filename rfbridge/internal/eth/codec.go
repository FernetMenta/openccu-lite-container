// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Dirk Tostmann <tostmann@gmail.com> and contributors (bmcond)
// Copyright (C) 2025 Alexander Reinert (piVCCU)

// Package eth is the HB-RF-ETH transport (spec section 6): the datagram codec, and a session that
// follows piVCCU's hb_rf_eth.c where the spec says so and bmcond's transport_eth.c elsewhere.
package eth

import "errors"

// Command codes (E-10 to E-18).
const (
	CmdHandshake  = 0
	CmdDisconnect = 1
	CmdKeepAlive  = 2
	CmdLED        = 3
	CmdReset      = 4
	CmdStart      = 5
	CmdStop       = 6
	CmdData       = 7
)

var (
	ErrShort = errors.New("datagram shorter than 4 bytes")
	ErrCRC   = errors.New("bad CRC")
)

// CRC16 is the checksum of E-02: initial value 0xD77F, polynomial 0x8005, most significant bit
// first, no reflection, no final xor.
func CRC16(b []byte) uint16 {
	crc := uint16(0xD77F)
	for _, c := range b {
		crc ^= uint16(c) << 8
		for i := 0; i < 8; i++ {
			if crc&0x8000 != 0 {
				crc = crc<<1 ^ 0x8005
			} else {
				crc <<= 1
			}
		}
	}
	return crc
}

// Encode builds a datagram: command, sequence, payload, CRC16 big endian (E-01).
func Encode(cmd, seq byte, payload []byte) []byte {
	d := make([]byte, 0, len(payload)+4)
	d = append(d, cmd, seq)
	d = append(d, payload...)
	crc := CRC16(d)
	return append(d, byte(crc>>8), byte(crc))
}

// Decode checks length and CRC and returns the parts. payload aliases d.
func Decode(d []byte) (cmd, seq byte, payload []byte, err error) {
	if len(d) < 4 {
		return 0, 0, nil, ErrShort
	}
	n := len(d) - 2
	if CRC16(d[:n]) != uint16(d[n])<<8|uint16(d[n+1]) {
		return 0, 0, nil, ErrCRC
	}
	return d[0], d[1], d[2:n], nil
}
