// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Dirk Tostmann <tostmann@gmail.com> and contributors (bmcond)
// Copyright (C) 2025 Alexander Reinert (piVCCU)

// Package loop is the user-space replacement of the kernel module eq3_char_loop for the shared
// BidCos-RF and HmIP mode (design: radio-protocol.md, section 17). multimacd connects to one
// AF_UNIX SOCK_SEQPACKET socket, once per slave device. Each connection creates one slave, which
// is a pseudo terminal with a link (for example /run/openccu/mmd_hmip) that rfd or HMIPServer
// open like a serial port. The package tells multimacd when a client opens or closes the slave,
// as the module does through POLLPRI and EQ3LOOP_IOCGEVENTS.
//
// Wire format. One message per sendmsg, the first byte is the type, the rest is the payload:
//
//	'C' multimacd to master   name of the slave, 1 to 63 bytes, no NUL (replaces IOCSCREATESLAVE)
//	'R' master to multimacd   int32 errno, 0 = created; the only answer to 'C'
//	'E' master to multimacd   uint32 events and state, the bits of IOCGEVENTS
//	'D' both ways             data, 1 to 1024 bytes
//
// Integers use the byte order of the host (both sides are on the same machine). The largest
// message is 1025 bytes. The first message of a connection must be 'C'; any other message, a
// message of the wrong size, or an unknown type ends the connection.
package loop

// Message types.
const (
	TypeCreate = 'C'
	TypeReply  = 'R'
	TypeEvents = 'E'
	TypeData   = 'D'
)

// Event bits of an 'E' message, the same values as eq3_char_loop.
const (
	EvOpened = 1      // the slave was opened (0 to 1 openers) since the last 'E'
	EvClosed = 2      // the slave was closed (1 to 0 openers) since the last 'E'
	StOpen   = 0x8000 // state: the slave is open now
)

// Limits.
const (
	MaxChannels = 4    // EQ3LOOP_NUMBER_OF_CHANNELS
	MaxName     = 63   // bytes copied by eq3loop_ioctl_ctrl
	MaxData     = 1024 // payload of one 'D' message (BUFSIZE of eq3_char_loop and of multimacd's buffers)
	MaxMessage  = 1 + MaxData
)
