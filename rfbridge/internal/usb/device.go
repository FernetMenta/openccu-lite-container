// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Dirk Tostmann <tostmann@gmail.com> and contributors (bmcond)
// Copyright (C) 2025 Alexander Reinert (piVCCU)

package usb

import (
	"errors"
	"syscall"
	"time"
)

// Bus finds and opens usbfs nodes (U-06): the nodes are /dev/bus/usb/BBB/DDD, no /sys is needed.
type Bus interface {
	// List returns the node paths. A missing /dev/bus/usb is an error the caller reports as "not found".
	List() ([]string, error)
	// ReadDescriptors reads the descriptors of the node at path (device, then configurations).
	ReadDescriptors(path string) ([]byte, error)
	// Open opens the node read-write.
	Open(path string) (Device, error)
	// Number returns the host's bus and device number of the node, from its device number
	// (0, 0 when unknown). The path inside a container need not match the host's.
	Number(path string) (bus, dev int)
}

// Event is what Wait reports.
type Event uint8

// Events of Wait.
const (
	EvDone Event = 1 << iota // a URB completed (POLLOUT on the node, U-14)
	EvGone                   // the device is gone (POLLHUP) or the node was released (POLLERR), U-41
	EvWake                   // Wake was called
)

// URB is one bulk transfer. The same value goes to Submit and comes back from Reap.
type URB struct {
	Endpoint uint8
	Buf      []byte        // OUT: the bytes to send (len is the length), IN: room for the answer
	Actual   int           // set at Reap: bytes transferred
	Status   syscall.Errno // set at Reap: 0 or the error of the transfer (U-41, U-42)
	Tag      string        // "in" or "out", for logs
	sentAt   time.Time     // clock reading at Submit, for the URB latency
	raw      any           // the implementation's own state
}

// Device is one open usbfs node. Control, Submit, Reap, Discard and Wake may be called from
// different goroutines; Wait is called by one goroutine at a time.
type Device interface {
	// GetDriver returns the kernel driver bound to the interface, or ErrNoDriver (U-10).
	GetDriver(iface int) (string, error)
	Claim(iface int) error
	// DisconnectClaim detaches the named driver and claims in one call (U-12).
	DisconnectClaim(iface int, driver string) error
	Release(iface int) error
	// Connect lets the kernel bind a driver to the interface again (U-44).
	Connect(iface int) error
	// Control makes one control transfer (U-13) and returns the number of bytes transferred.
	Control(r Request) (int, error)
	Submit(u *URB) error
	// Reap returns a completed URB, or ErrAgain when none is ready (U-14).
	Reap() (*URB, error)
	Discard(u *URB) error
	// Wait sleeps until a URB completed, the device is gone or Wake was called.
	Wait() (Event, error)
	Wake()
	Close() error
}

var (
	// ErrNoDriver means no kernel driver is bound to the interface.
	ErrNoDriver = errors.New("no kernel driver bound")
	// ErrAgain means Reap found no completed URB.
	ErrAgain = errors.New("no completed URB")
)

// isGone reports an error that means the device is no longer there (U-41, O-8): no such device,
// broken pipe (a stall), shutdown or a protocol error.
func isGone(err error) bool {
	return errors.Is(err, syscall.ENODEV) || errors.Is(err, syscall.EPIPE) ||
		errors.Is(err, syscall.ESHUTDOWN) || errors.Is(err, syscall.EPROTO)
}

// goneCtl is isGone for control transfers: there a stall (EPIPE) only means the device refused the
// request, for example the wrong latch form (U-28), and is not a loss.
func goneCtl(err error) bool {
	return errors.Is(err, syscall.ENODEV) || errors.Is(err, syscall.ESHUTDOWN) || errors.Is(err, syscall.EPROTO)
}
