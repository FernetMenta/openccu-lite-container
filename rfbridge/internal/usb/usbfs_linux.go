// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Dirk Tostmann <tostmann@gmail.com> and contributors (bmcond)
// Copyright (C) 2025 Alexander Reinert (piVCCU)

package usb

// The real usbfs (spec 5.2). This is the only file that uses package unsafe. The structs follow
// linux/usbdevice_fs.h for a 64-bit kernel: amd64 and arm64 have the same layout, and the
// compile-time checks below fail the build on any other pointer size.

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"strconv"
	"sync"
	"syscall"
	"unsafe"
)

// ioctl numbers: _IOC(dir, 'U', nr, size) as in <asm-generic/ioctl.h>. The values were checked
// against a C program that prints the macros of linux/usbdevice_fs.h (see usbfs_linux_test.go).
const (
	iocWrite = 1
	iocRead  = 2
)

func ioc(dir, nr, size uintptr) uintptr { return dir<<30 | size<<16 | 'U'<<8 | nr }

type ctrlTransfer struct {
	requestType uint8
	request     uint8
	value       uint16
	index       uint16
	length      uint16
	timeout     uint32 // ms
	_           [4]byte
	data        uintptr
}

type getDriver struct {
	iface  uint32
	driver [256]byte
}

type disconnectClaim struct {
	iface  uint32
	flags  uint32
	driver [256]byte
}

type usbIoctl struct {
	ifno int32
	code int32
	data uintptr
}

type usbURB struct {
	typ          uint8
	endpoint     uint8
	_            [2]byte
	status       int32
	flags        uint32
	_            [4]byte
	buffer       uintptr
	bufferLength int32
	actualLength int32
	startFrame   int32
	streamID     uint32
	errorCount   int32
	signr        uint32
	usercontext  uintptr
}

// Compile-time size checks (both directions): the structs must have the kernel's 64-bit sizes.
const (
	_ = uint(56 - unsafe.Sizeof(usbURB{}))
	_ = uint(unsafe.Sizeof(usbURB{}) - 56)
	_ = uint(24 - unsafe.Sizeof(ctrlTransfer{}))
	_ = uint(unsafe.Sizeof(ctrlTransfer{}) - 24)
	_ = uint(260 - unsafe.Sizeof(getDriver{}))
	_ = uint(unsafe.Sizeof(getDriver{}) - 260)
	_ = uint(264 - unsafe.Sizeof(disconnectClaim{}))
	_ = uint(unsafe.Sizeof(disconnectClaim{}) - 264)
	_ = uint(16 - unsafe.Sizeof(usbIoctl{}))
	_ = uint(unsafe.Sizeof(usbIoctl{}) - 16)
)

var (
	ioctlControl         = ioc(iocRead|iocWrite, 0, unsafe.Sizeof(ctrlTransfer{}))
	ioctlGetDriver       = ioc(iocWrite, 8, unsafe.Sizeof(getDriver{}))
	ioctlSubmitURB       = ioc(iocRead, 10, unsafe.Sizeof(usbURB{}))
	ioctlDiscardURB      = ioc(0, 11, 0)
	ioctlReapURBNDelay   = ioc(iocWrite, 13, unsafe.Sizeof(uintptr(0)))
	ioctlClaimInterface  = ioc(iocRead, 15, unsafe.Sizeof(uint32(0)))
	ioctlReleaseIface    = ioc(iocRead, 16, unsafe.Sizeof(uint32(0)))
	ioctlIoctl           = ioc(iocRead|iocWrite, 18, unsafe.Sizeof(usbIoctl{}))
	ioctlDisconnectClaim = ioc(iocRead, 27, unsafe.Sizeof(disconnectClaim{}))
)

const (
	urbTypeBulk          = 3
	ioctlCodeConnect     = 0x5517 // USBDEVFS_CONNECT, _IO('U', 23), through USBDEVFS_IOCTL
	disconnectIfDriver   = 1      // USBDEVFS_DISCONNECT_CLAIM_IF_DRIVER
	controlTimeoutMillis = 1000
	pollOut              = 0x0004
	pollErr              = 0x0008
	pollHup              = 0x0010
	pollNval             = 0x0020
	pollIn               = 0x0001
)

func ioctlRaw(fd int, req uintptr, arg unsafe.Pointer) (int, error) {
	for {
		r, _, e := syscall.Syscall(syscall.SYS_IOCTL, uintptr(fd), req, uintptr(arg))
		if e == syscall.EINTR {
			continue
		}
		if e != 0 {
			return int(r), e
		}
		return int(r), nil
	}
}

// FS is the usbfs below Root (default /dev/bus/usb).
type FS struct{ Root string }

func (f FS) root() string {
	if f.Root == "" {
		return "/dev/bus/usb"
	}
	return f.Root
}

// List returns the nodes BBB/DDD below the root, sorted by name.
func (f FS) List() ([]string, error) {
	if _, err := os.Stat(f.root()); err != nil {
		return nil, err
	}
	all, err := filepath.Glob(filepath.Join(f.root(), "[0-9]*", "[0-9]*"))
	if err != nil {
		return nil, err
	}
	var out []string
	for _, p := range all {
		if _, err := strconv.Atoi(filepath.Base(p)); err == nil {
			out = append(out, p)
		}
	}
	return out, nil
}

// ReadDescriptors reads up to 4 KiB of descriptors from the node. A read needs read access only.
func (f FS) ReadDescriptors(path string) ([]byte, error) {
	fd, err := syscall.Open(path, syscall.O_RDONLY|syscall.O_CLOEXEC, 0)
	if err != nil {
		return nil, &os.PathError{Op: "open", Path: path, Err: err}
	}
	defer syscall.Close(fd)
	buf := make([]byte, 4096)
	n, err := syscall.Read(fd, buf)
	if err != nil {
		return nil, &os.PathError{Op: "read", Path: path, Err: err}
	}
	return buf[:n], nil
}

// Open opens the node read-write.
func (f FS) Open(path string) (Device, error) {
	fd, err := syscall.Open(path, syscall.O_RDWR|syscall.O_CLOEXEC, 0)
	if err != nil {
		return nil, &os.PathError{Op: "open", Path: path, Err: err}
	}
	var p [2]int
	if err := syscall.Pipe2(p[:], syscall.O_CLOEXEC|syscall.O_NONBLOCK); err != nil {
		syscall.Close(fd)
		return nil, err
	}
	return &node{fd: fd, wakeR: p[0], wakeW: p[1], pending: map[*usbURB]*URB{}}, nil
}

// Number is the bus and device number of the node: its device number is 189:((bus-1)*128 + device-1).
func (f FS) Number(path string) (int, int) {
	var st syscall.Stat_t
	if syscall.Stat(path, &st) != nil || (st.Rdev>>8)&0xfff != 189 {
		return 0, 0
	}
	minor := int(st.Rdev&0xff | (st.Rdev>>12)&0xfff00)
	return minor/128 + 1, minor%128 + 1
}

type node struct {
	fd           int
	wakeR, wakeW int
	mu           sync.Mutex
	closed       bool
	pending      map[*usbURB]*URB // keeps the Go buffers alive while the kernel owns them
}

func (n *node) GetDriver(iface int) (string, error) {
	g := getDriver{iface: uint32(iface)}
	if _, err := ioctlRaw(n.fd, ioctlGetDriver, unsafe.Pointer(&g)); err != nil {
		if errors.Is(err, syscall.ENODATA) {
			return "", ErrNoDriver
		}
		return "", err
	}
	name := g.driver[:]
	for i, c := range name {
		if c == 0 {
			name = name[:i]
			break
		}
	}
	return string(name), nil
}

func (n *node) Claim(iface int) error {
	v := uint32(iface)
	_, err := ioctlRaw(n.fd, ioctlClaimInterface, unsafe.Pointer(&v))
	return err
}

func (n *node) Release(iface int) error {
	v := uint32(iface)
	_, err := ioctlRaw(n.fd, ioctlReleaseIface, unsafe.Pointer(&v))
	return err
}

func (n *node) DisconnectClaim(iface int, driver string) error {
	d := disconnectClaim{iface: uint32(iface), flags: disconnectIfDriver}
	copy(d.driver[:len(d.driver)-1], driver)
	_, err := ioctlRaw(n.fd, ioctlDisconnectClaim, unsafe.Pointer(&d))
	return err
}

func (n *node) Connect(iface int) error {
	c := usbIoctl{ifno: int32(iface), code: ioctlCodeConnect}
	_, err := ioctlRaw(n.fd, ioctlIoctl, unsafe.Pointer(&c))
	return err
}

func (n *node) Control(r Request) (int, error) {
	c := ctrlTransfer{requestType: r.Type, request: r.Request, value: r.Value, index: r.Index,
		length: uint16(len(r.Data)), timeout: controlTimeoutMillis}
	if len(r.Data) > 0 {
		c.data = uintptr(unsafe.Pointer(&r.Data[0]))
	}
	got, err := ioctlRaw(n.fd, ioctlControl, unsafe.Pointer(&c))
	runtime.KeepAlive(r.Data)
	return got, err
}

func (n *node) Submit(u *URB) error {
	raw := &usbURB{typ: urbTypeBulk, endpoint: u.Endpoint, bufferLength: int32(len(u.Buf))}
	if len(u.Buf) > 0 {
		raw.buffer = uintptr(unsafe.Pointer(&u.Buf[0]))
	}
	u.raw = raw
	n.mu.Lock()
	n.pending[raw] = u
	n.mu.Unlock()
	if _, err := ioctlRaw(n.fd, ioctlSubmitURB, unsafe.Pointer(raw)); err != nil {
		n.mu.Lock()
		delete(n.pending, raw)
		n.mu.Unlock()
		return err
	}
	return nil
}

func (n *node) Reap() (*URB, error) {
	var p uintptr
	if _, err := ioctlRaw(n.fd, ioctlReapURBNDelay, unsafe.Pointer(&p)); err != nil {
		if errors.Is(err, syscall.EAGAIN) {
			return nil, ErrAgain
		}
		return nil, err
	}
	n.mu.Lock()
	defer n.mu.Unlock()
	for raw, u := range n.pending {
		if uintptr(unsafe.Pointer(raw)) == p {
			delete(n.pending, raw)
			u.Actual = int(raw.actualLength)
			u.Status = 0
			if raw.status < 0 {
				u.Status = syscall.Errno(-raw.status)
			}
			return u, nil
		}
	}
	return nil, fmt.Errorf("usbfs returned an unknown URB %#x", p)
}

func (n *node) Discard(u *URB) error {
	raw, ok := u.raw.(*usbURB)
	if !ok {
		return nil
	}
	_, err := ioctlRaw(n.fd, ioctlDiscardURB, unsafe.Pointer(raw))
	return err
}

type pollFD struct {
	fd      int32
	events  int16
	revents int16
}

// Wait polls the node and the wake pipe with ppoll (present on amd64 and arm64) without a timeout:
// an idle bridge sleeps in the kernel (U-14).
func (n *node) Wait() (Event, error) {
	fds := [2]pollFD{{fd: int32(n.fd), events: pollOut}, {fd: int32(n.wakeR), events: pollIn}}
	for {
		_, _, e := syscall.Syscall6(syscall.SYS_PPOLL, uintptr(unsafe.Pointer(&fds[0])), 2, 0, 0, 0, 0)
		if e == syscall.EINTR {
			continue
		}
		if e != 0 {
			return 0, e
		}
		break
	}
	var ev Event
	if fds[0].revents&pollOut != 0 {
		ev |= EvDone
	}
	if fds[0].revents&(pollHup|pollErr|pollNval) != 0 {
		ev |= EvGone
	}
	if fds[1].revents&pollIn != 0 {
		var b [16]byte
		syscall.Read(n.wakeR, b[:])
		ev |= EvWake
	}
	return ev, nil
}

func (n *node) Wake() {
	n.mu.Lock()
	defer n.mu.Unlock()
	if !n.closed {
		syscall.Write(n.wakeW, []byte{1})
	}
}

func (n *node) Close() error {
	n.mu.Lock()
	defer n.mu.Unlock()
	if n.closed {
		return nil
	}
	n.closed = true
	err := syscall.Close(n.fd)
	syscall.Close(n.wakeR)
	syscall.Close(n.wakeW)
	return err
}
