// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Dirk Tostmann <tostmann@gmail.com> and contributors (bmcond)
// Copyright (C) 2025 Alexander Reinert (piVCCU)

// Package usb is the HB-RF-USB-2 transport (spec section 5): usbfs access, the CP210x vendor
// requests, the open sequence of 5.4, the run loop of 5.6 and the LED setting of section 15.
// Everything that touches the kernel sits behind the Bus and Device interfaces, so tests drive a
// fake usbfs. Only usbfs_linux.go uses package unsafe.
package usb

import (
	"errors"
	"fmt"
)

// USB descriptor types and the interface class the board uses (U-01).
const (
	descDevice    = 1
	descConfig    = 2
	descInterface = 4
	descEndpoint  = 5

	classVendor = 0xFF
	attrBulk    = 0x02
)

// Descriptor errors.
var (
	ErrTruncated   = errors.New("usb descriptors are truncated")
	ErrNoInterface = errors.New("interface 0 not found")
	ErrNoEndpoints = errors.New("interface 0 has no bulk IN and bulk OUT endpoint")
)

// Info is what the open sequence needs from the descriptors of one device.
type Info struct {
	VID, PID uint16
	Config   uint8 // bConfigurationValue of the first configuration
	Iface    uint8 // interface number, always 0 on this board
	In, Out  uint8 // endpoint addresses of the first bulk IN and bulk OUT endpoint of the interface
	MaxIn    int   // wMaxPacketSize of the IN endpoint
}

// ParseDevice reads only the device descriptor: vendor and product id (U-06). The node returns
// the descriptors in wire layout, which is the host byte order on the two target CPUs (U-07).
func ParseDevice(raw []byte) (vid, pid uint16, err error) {
	if len(raw) < 18 || raw[0] < 18 || raw[1] != descDevice {
		return 0, 0, ErrTruncated
	}
	return le16(raw[8:]), le16(raw[10:]), nil
}

// ParseInfo parses the device descriptor and the first configuration and picks the first bulk IN
// and bulk OUT endpoint of interface 0, alternate setting 0, instead of fixed numbers (U-01).
// Interface 0 must be class 0xFF (vendor specific). Other interfaces are ignored. A device without
// both endpoints is an error, never a crash.
func ParseInfo(raw []byte) (Info, error) {
	var in Info
	var err error
	if in.VID, in.PID, err = ParseDevice(raw); err != nil {
		return in, err
	}
	cfg := raw[raw[0]:]
	if len(cfg) < 9 || cfg[0] < 9 || cfg[1] != descConfig {
		return in, ErrTruncated
	}
	total := int(le16(cfg[2:]))
	if total < 9 || total > len(cfg) {
		return in, ErrTruncated
	}
	cfg = cfg[:total]
	in.Config = cfg[5]
	inIface := false
	found := false
	var haveIn, haveOut bool
	for off := int(cfg[0]); off < len(cfg); {
		l := int(cfg[off])
		if l < 2 || off+l > len(cfg) {
			return in, ErrTruncated
		}
		d := cfg[off : off+l]
		switch d[1] {
		case descInterface:
			if l < 9 {
				return in, ErrTruncated
			}
			inIface = d[2] == 0 && d[3] == 0 // interface 0, alternate setting 0
			if inIface {
				found = true
				if d[5] != classVendor {
					return in, fmt.Errorf("interface 0 is class %#02x, not vendor specific (0xff)", d[5])
				}
			}
		case descEndpoint:
			if l < 7 {
				return in, ErrTruncated
			}
			if !inIface || d[3]&3 != attrBulk {
				break
			}
			if d[2]&0x80 != 0 && !haveIn {
				in.In, in.MaxIn, haveIn = d[2], int(le16(d[4:])), true
			} else if d[2]&0x80 == 0 && !haveOut {
				in.Out, haveOut = d[2], true
			}
		}
		off += l
	}
	if !found {
		return in, ErrNoInterface
	}
	if !haveIn || !haveOut {
		return in, ErrNoEndpoints
	}
	return in, nil
}

func le16(b []byte) uint16 { return uint16(b[0]) | uint16(b[1])<<8 }
