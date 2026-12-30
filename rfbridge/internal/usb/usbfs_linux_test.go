// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Dirk Tostmann <tostmann@gmail.com> and contributors (bmcond)
// Copyright (C) 2025 Alexander Reinert (piVCCU)

package usb

import (
	"errors"
	"os"
	"path/filepath"
	"syscall"
	"testing"
	"unsafe"
)

// The numbers below were printed by a C program that includes linux/usbdevice_fs.h (gcc, amd64,
// 2026-12-29). The same macros give the same values on arm64: the structs have no architecture
// dependent members on a 64-bit kernel.
func TestIoctlNumbersAndStructSizes(t *testing.T) {
	cases := []struct {
		name string
		got  uintptr
		want uintptr
	}{
		{"USBDEVFS_CONTROL", ioctlControl, 0xc0185500},
		{"USBDEVFS_GETDRIVER", ioctlGetDriver, 0x41045508},
		{"USBDEVFS_SUBMITURB", ioctlSubmitURB, 0x8038550a},
		{"USBDEVFS_DISCARDURB", ioctlDiscardURB, 0x550b},
		{"USBDEVFS_REAPURBNDELAY", ioctlReapURBNDelay, 0x4008550d},
		{"USBDEVFS_CLAIMINTERFACE", ioctlClaimInterface, 0x8004550f},
		{"USBDEVFS_RELEASEINTERFACE", ioctlReleaseIface, 0x80045510},
		{"USBDEVFS_IOCTL", ioctlIoctl, 0xc0105512},
		{"USBDEVFS_DISCONNECT_CLAIM", ioctlDisconnectClaim, 0x8108551b},
	}
	for _, c := range cases {
		if c.got != c.want {
			t.Errorf("%s = %#x, want %#x", c.name, c.got, c.want)
		}
	}
	if ioctlCodeConnect != 0x5517 {
		t.Errorf("USBDEVFS_CONNECT %#x", ioctlCodeConnect)
	}
	var u usbURB
	if unsafe.Sizeof(u) != 56 || unsafe.Offsetof(u.status) != 4 || unsafe.Offsetof(u.flags) != 8 ||
		unsafe.Offsetof(u.buffer) != 16 || unsafe.Offsetof(u.bufferLength) != 24 ||
		unsafe.Offsetof(u.actualLength) != 28 || unsafe.Offsetof(u.usercontext) != 48 {
		t.Errorf("usbdevfs_urb layout: size %d", unsafe.Sizeof(u))
	}
	var c ctrlTransfer
	if unsafe.Sizeof(c) != 24 || unsafe.Offsetof(c.timeout) != 8 || unsafe.Offsetof(c.data) != 16 {
		t.Errorf("usbdevfs_ctrltransfer layout: size %d", unsafe.Sizeof(c))
	}
}

func TestFSListAndReadDescriptors(t *testing.T) {
	root := t.TempDir()
	must := func(err error) {
		t.Helper()
		if err != nil {
			t.Fatal(err)
		}
	}
	raw := boardDescriptors(0x10C4, 0x8C07)
	must(os.MkdirAll(filepath.Join(root, "001"), 0o755))
	must(os.MkdirAll(filepath.Join(root, "002"), 0o755))
	must(os.WriteFile(filepath.Join(root, "001", "005"), raw, 0o644))
	must(os.WriteFile(filepath.Join(root, "002", "001"), raw[:20], 0o644))
	must(os.WriteFile(filepath.Join(root, "001", "notanode"), nil, 0o644))
	fs := FS{Root: root}
	list, err := fs.List()
	if err != nil || len(list) != 2 || filepath.Base(list[0]) != "005" || filepath.Base(list[1]) != "001" {
		t.Fatalf("%v %v", list, err)
	}
	got, err := fs.ReadDescriptors(list[0])
	if err != nil || string(got) != string(raw) {
		t.Fatalf("read: %v", err)
	}
	if info, err := ParseInfo(got); err != nil || info.In != 0x82 {
		t.Fatalf("%+v %v", info, err)
	}
	if _, err := (FS{Root: filepath.Join(root, "missing")}).List(); !errors.Is(err, os.ErrNotExist) {
		t.Errorf("missing root: %v", err)
	}
	if _, err := fs.ReadDescriptors(filepath.Join(root, "001", "none")); !errors.Is(err, syscall.ENOENT) {
		t.Errorf("missing node: %v", err)
	}
	if _, err := fs.Open(filepath.Join(root, "001", "none")); !errors.Is(err, syscall.ENOENT) {
		t.Errorf("open missing: %v", err)
	}
	if (FS{}).root() != "/dev/bus/usb" {
		t.Error("default root")
	}
}

// A regular file is not a usbfs node: the ioctls fail with ENOTTY, and nothing crashes. The poll
// and wake path is the real one.
func TestNodeOnARegularFile(t *testing.T) {
	root := t.TempDir()
	p := filepath.Join(root, "node")
	if err := os.WriteFile(p, []byte("x"), 0o644); err != nil {
		t.Fatal(err)
	}
	d, err := FS{}.Open(p)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := d.GetDriver(0); !errors.Is(err, syscall.ENOTTY) {
		t.Errorf("GetDriver: %v", err)
	}
	if err := d.Claim(0); !errors.Is(err, syscall.ENOTTY) {
		t.Errorf("Claim: %v", err)
	}
	if _, err := d.Control(Purge(0)); !errors.Is(err, syscall.ENOTTY) {
		t.Errorf("Control: %v", err)
	}
	u := &URB{Endpoint: 0x82, Buf: make([]byte, 256), Tag: "in"}
	if err := d.Submit(u); !errors.Is(err, syscall.ENOTTY) {
		t.Errorf("Submit: %v", err)
	}
	if _, err := d.Reap(); !errors.Is(err, syscall.ENOTTY) {
		t.Errorf("Reap: %v", err)
	}
	d.Wake()
	ev, err := d.Wait()
	if err != nil || ev&EvWake == 0 {
		t.Errorf("Wait after Wake: %v %v", ev, err)
	}
	if err := d.Close(); err != nil {
		t.Error(err)
	}
	d.Wake() // after Close: no write to a closed descriptor
	if err := d.Close(); err != nil {
		t.Error(err)
	}
}
