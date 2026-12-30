// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Dirk Tostmann <tostmann@gmail.com> and contributors (bmcond)
// Copyright (C) 2025 Alexander Reinert (piVCCU)

package usb

// Request is one control transfer on endpoint 0. Data is the buffer: sent for a host to device
// request, filled for a device to host one (bit 7 of Type); len(Data) is wLength.
type Request struct {
	Type, Request uint8
	Value, Index  uint16
	Data          []byte
}

// Request types and codes of the CP210x family (U-20 to U-34), taken from piVCCU's hb_rf_usb_2.c
// and bmcond's transport_usb.c, which agree on them.
const (
	reqHostToInterface = 0x41 // vendor, interface
	reqHostToDevice    = 0x40 // vendor, device
	reqDeviceToHost    = 0xC0

	cpIfcEnable  = 0x00 // U-20
	cpSetLineCtl = 0x03 // U-23
	cpPurge      = 0x12 // U-25
	cpSetBaud    = 0x1E // U-22
	cpVendor     = 0xFF // latch and chip information (U-26, U-27, U-34)

	valLine8N1    = 0x0800 // 8 data bits, no parity, one stop bit
	valPurgeAll   = 0x000F
	valWriteLatch = 0x37E1
	valChipType   = 0x370B
	valReadConfig = 0x000E
	configSize    = 0x02A6

	// Baud rate towards the module (U-03).
	baudRate = 115200
)

// IfcEnable is U-20: enable (1) or disable (0) the UART.
func IfcEnable(iface uint16, on bool) Request {
	v := uint16(0)
	if on {
		v = 1
	}
	return Request{Type: reqHostToInterface, Request: cpIfcEnable, Value: v, Index: iface}
}

// SetLineCtl is U-23: 8N1.
func SetLineCtl(iface uint16) Request {
	return Request{Type: reqHostToInterface, Request: cpSetLineCtl, Value: valLine8N1, Index: iface}
}

// SetBaud is U-22: the rate as a 32-bit little endian value in the data stage (115200 is 80 C2 01 00).
func SetBaud(iface uint16, rate uint32) Request {
	return Request{Type: reqHostToInterface, Request: cpSetBaud, Index: iface,
		Data: []byte{byte(rate), byte(rate >> 8), byte(rate >> 16), byte(rate >> 24)}}
}

// Purge is U-25: receive and transmit queues.
func Purge(iface uint16) Request {
	return Request{Type: reqHostToInterface, Request: cpPurge, Value: valPurgeAll, Index: iface}
}

// ChipType is the read of U-34: one byte, 0x20 to 0x22 for a CP2102N, 0x02 for a CP2102.
func ChipType() Request {
	return Request{Type: reqDeviceToHost, Request: cpVendor, Value: valChipType, Data: make([]byte, 1)}
}

// ReadConfig is the read of U-34: the 0x2A6 byte configuration of a CP2102N.
func ReadConfig() Request {
	return Request{Type: reqDeviceToHost, Request: cpVendor, Value: valReadConfig, Data: make([]byte, configSize)}
}

// LatchForm selects how the GPIO latch is written (U-26, U-27, U-28).
type LatchForm byte

const (
	// FormA is the vendor driver's: request type 0x40, no data stage, wIndex = state<<8 | mask.
	FormA LatchForm = 'A'
	// FormB is bmcond's: request type 0x41, data stage [mask, state], wIndex = interface.
	FormB LatchForm = 'B'
)

// WriteLatch builds the latch write for the GPIO lines in mask set to the levels in state.
func WriteLatch(form LatchForm, iface uint16, mask, state byte) Request {
	if form == FormB {
		return Request{Type: reqHostToInterface, Request: cpVendor, Value: valWriteLatch, Index: iface, Data: []byte{mask, state}}
	}
	return Request{Type: reqHostToDevice, Request: cpVendor, Value: valWriteLatch, Index: uint16(state)<<8 | uint16(mask)}
}

// Chip types (U-33).
const (
	chipCP2102      = 0x02 // no reset line, no LED lines
	chipCP2102NLow  = 0x20
	chipCP2102NHigh = 0x22
)

func hasGPIO(chip byte) bool { return chip >= chipCP2102NLow && chip <= chipCP2102NHigh }

// invertedReset reads the polarity flag out of the configuration (U-31, U-34): byte 587 bit 3 for
// the types 0x20 and 0x21, byte 586 bit 0 for 0x22.
func invertedReset(chip byte, cfg []byte) bool {
	switch chip {
	case 0x20, 0x21:
		return len(cfg) > 587 && cfg[587]&8 != 0
	case 0x22:
		return len(cfg) > 586 && cfg[586]&1 != 0
	}
	return false
}

// GPIO lines of the latch (U-04, U-05, piVCCU hb_rf_usb_2.c): line 0 is the module reset, lines 1
// to 3 are the red, green and blue LED.
const (
	gpioReset = 1 << 0
	gpioRed   = 1 << 1
	gpioGreen = 1 << 2
	gpioBlue  = 1 << 3
	gpioLEDs  = gpioRed | gpioGreen | gpioBlue
)

// resetLevel is the latch state of the reset line when asserted or idle; the levels swap when
// the board inverts the reset (U-31).
func resetLevel(inverted, assert bool) byte {
	if assert != inverted {
		return gpioReset
	}
	return 0
}
