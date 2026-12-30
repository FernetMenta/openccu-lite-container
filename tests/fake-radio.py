#!/usr/bin/env python3
"""Fake HB-RF-ETH radio box on UDP, for tests/smoke-radio.sh. Python 3 standard library only.

Protocol (transport_eth.c of bmcond): a datagram is cmd, seq, data..., crc16 (2 bytes, big endian).
CRC16: init 0xd77f, polynomial 0x8005, MSB first. cmd 0 handshake (host sends [2, E]; the reply is
[2, S, B]: version 2, S the sequence byte of the request, B the box's endpoint id, 7 when E is 0 and E
otherwise, so a client that resumes with a non-zero id gets it back), 1 disconnect, 2 keep-alive
(echoed), 3 LED write (logged as "led=XX"), 4 reset (logged), 5 start the UART tunnel, 6 stop it,
7 UART data. Like the real box the tunnel is closed after every handshake: UART data (cmd 7) from the
host is dropped (logged as "drop") until cmd 5 arrives. The box only talks to the last host that sent
a valid packet. Binds 127.0.0.1 only.

  fake-radio.py [--port N] [--rx FILE] [--log FILE] [--cmd FIFO]

--port N   UDP port, 0 picks a free one. Prints "PORT=<n>" on stdout when ready.
--rx FILE  every cmd 7 payload received from the host is appended to FILE as raw bytes.
--log FILE one line per valid packet and per bad packet.
--cmd FIFO lines are read from this FIFO (created when missing): "send HEX" sends the bytes to the
           host as cmd 7, "garbage N" sends N random, oversized or bad-CRC datagrams to the host,
           "quit" ends the program. EOF on the FIFO is ignored.
--module   also play an RPI-RF-MOD radio module behind the UART: frames from the host (0xfd, length,
           destination, counter, command, data, crc16; 0xfc escapes) are parsed, logged as
           "frame dst=.. cnt=.. cmd=.. data=.." and the requests of the module probe
           (detect_radio_module: identify, start bootloader/app, MCU type, version, HmIP and BidCos
           addresses, SGTIN) are answered. Other frames are only logged. Made-up identity, no keys.
--dual     implies --module and plays a dual-protocol module (DualCoPro firmware) for the shared mode:
           the identify answer is DualCoPro_App as an Identify frame (type 0), and the multimacd init
           requests are answered (HmIpStack SetDefaultIp and SetSendAttempts, duty cycle, serial
           number, timestamp). Requests that are not answered are logged as "UNANSWERED".
"""
import argparse
import os
import random
import socket
import struct
import sys
import threading
import time


def crc16(data):
    crc = 0xD77F
    for byte in data:
        crc ^= byte << 8
        for _ in range(8):
            crc = ((crc << 1) ^ 0x8005) & 0xFFFF if crc & 0x8000 else (crc << 1) & 0xFFFF
    return crc


def packet(cmd, seq, data=b""):
    body = bytes([cmd, seq]) + data
    return body + struct.pack(">H", crc16(body))


# The made-up module: type 4 (RPI-RF-MOD), firmware 4.4.18, HmIP radio address 0x12ab34,
# SGTIN 3014F711A0000EDA8994A1B2, BidCos address 0xffa1b2.
MODULE_SGTIN = bytes.fromhex("3014F711A0000EDA8994A1B2")
def hm_frame(dst, cnt, cmd, data=b""):
    body = bytes([0xFD]) + struct.pack(">H", len(data) + 3) + bytes([dst, cnt, cmd]) + data
    raw = body + struct.pack(">H", crc16(body))
    out = bytearray(raw[:1])
    for byte in raw[1:]:
        if byte in (0xFC, 0xFD):
            out += bytes([0xFC, byte & 0x7F])
        else:
            out.append(byte)
    return bytes(out)
class Module:
    """Parses the UART stream from the host and answers the module probe."""
    def __init__(self, note, dual=False):
        self.note = note
        self.dual = dual
        self.buf = bytearray()
        self.app = True
    def feed(self, data):
        replies = []
        for byte in data:
            if byte == 0xFD:
                self.buf = bytearray([0xFD])
                continue
            if not self.buf:
                continue
            self.buf.append(byte)
            frame = self.decode()
            if frame is not None:
                self.buf = bytearray()
                replies += self.answer(*frame)
        return replies
    def decode(self):
        raw = bytearray()
        esc = False
        for byte in self.buf:
            if esc:
                raw.append(byte | 0x80)
                esc = False
            elif byte == 0xFC:
                esc = True
            else:
                raw.append(byte)
        if len(raw) < 3:
            return None
        n = (raw[1] << 8) | raw[2]
        if len(raw) < n + 5:
            return None
        raw = bytes(raw[: n + 5])
        if struct.unpack(">H", raw[-2:])[0] != crc16(raw[:-2]):
            self.note("frame bad crc " + raw.hex(" "))
            return (None, None, None, b"")
        return (raw[3], raw[4], raw[5], raw[6:-2])
    def answer(self, dst, cnt, cmd, data):
        if dst is None:
            return []
        self.note("frame dst=%02x cnt=%02x cmd=%02x data=%s" % (dst, cnt, cmd, data.hex()))
        if dst == 0xFE and cmd == 0x01:  # identify
            name = (b"DualCoPro_App" if self.dual else b"HMIP_TRX_App") if self.app else b"HMIP_TRX_Bl"
            if self.dual:  # multimacd's MacController expects an Identify frame (type 0), not a Response
                return [hm_frame(0xFE, cnt, 0x00, name)]
            return [hm_frame(0xFE, cnt, 0x05, b"\x01" + name)]
        if dst == 0xFE and cmd in (0x02, 0x03):  # start bootloader / app
            self.app = cmd == 0x03
            return [hm_frame(0xFE, cnt, 0x05, b"\x01")]
        if dst == 0xFE and cmd == 0x04:  # SGTIN
            return [hm_frame(0xFE, cnt, 0x05, b"\x01" + MODULE_SGTIN)]
        if dst == 0x01 and cmd == 0x09:  # MCU type
            return [hm_frame(0x01, cnt, 0x04, b"\x01\x04")]
        if dst == 0x01 and cmd == 0x02:  # firmware version
            return [hm_frame(0x01, cnt, 0x04, bytes([1, 4, 4, 18, 0, 0, 0, 0, 0, 0]))]
        if dst == 0x02 and cmd == 0x01:  # HmIP radio address
            return [hm_frame(0x02, cnt, 0x06, bytes([1, 0x12, 0xAB, 0x34]))]
        if dst == 0x03 and cmd == 0x08:  # BidCos radio address
            return [hm_frame(0x03, cnt, 0x01, bytes([1, 0xFF, 0xA1, 0xB2]))]
        if self.dual and dst == 0x02 and cmd in (0x00, 0x0D):  # HmIpStack SetDefaultIp, SetSendAttempts: Response, ack
            return [hm_frame(0x02, cnt, 0x06, b"\x01")]
        if self.dual and dst == 0x01 and cmd == 0x03:  # duty cycle (TrxAdapter GetDutyCycle)
            return [hm_frame(0x01, cnt, 0x04, bytes([1, 5]))]
        if self.dual and dst == 0x03 and cmd == 0x07:  # serial number (LowLevelMac)
            return [hm_frame(0x03, cnt, 0x01, b"\x01" + b"EQ31234567")]
        if self.dual and dst == 0x03 and cmd == 0x02:  # timestamp (LowLevelMac)
            return [hm_frame(0x03, cnt, 0x01, bytes([1, 0x12, 0x34]))]
        self.note("UNANSWERED dst=%02x cnt=%02x cmd=%02x data=%s" % (dst, cnt, cmd, data.hex()))
        return []
def main():
    ap = argparse.ArgumentParser(description="fake HB-RF-ETH box for tests")
    ap.add_argument("--port", type=int, default=3008)
    ap.add_argument("--rx")
    ap.add_argument("--log")
    ap.add_argument("--cmd")
    ap.add_argument("--module", action="store_true")
    ap.add_argument("--dual", action="store_true", help="the module says DualCoPro_App and answers the multimacd init sequence")
    args = ap.parse_args()

    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    sock.bind(("127.0.0.1", args.port))
    log = open(args.log, "a", buffering=1) if args.log else None
    rx = open(args.rx, "ab", buffering=0) if args.rx else None
    state = {"host": None, "seq": 0, "stop": False, "started": False}
    lock = threading.Lock()

    def note(text):
        if log:
            log.write("%.3f %s\n" % (time.time(), text))

    def send(data):
        host = state["host"]
        if host is not None:
            sock.sendto(data, host)

    def receive():
        while not state["stop"]:
            try:
                data, addr = sock.recvfrom(4096)
            except OSError:
                return
            if len(data) < 4 or struct.unpack(">H", data[-2:])[0] != crc16(data[:-2]):
                note("bad packet len=%d" % len(data))
                continue
            state["host"] = addr
            cmd, seq, payload = data[0], data[1], data[2:-2]
            note("cmd=%d seq=%d len=%d" % (cmd, seq, len(payload)))
            if cmd == 0:
                # hello = [protover, E]; reply = [2, request seq, B], B = 7 for E = 0, else E
                eid = payload[1] if len(payload) > 1 else 0
                state["started"] = False
                note("hello e=%d" % eid)
                send(packet(0, seq, bytes([2, seq, eid or 7])))
            elif cmd == 2:
                send(packet(2, 0))
            elif cmd == 3:
                note("led=%s" % payload.hex())
            elif cmd == 5:
                state["started"] = True
            elif cmd == 6:
                state["started"] = False
            elif cmd == 7:
                if not state["started"]:
                    note("drop %d bytes: tunnel not started" % len(payload))
                    continue
                if rx:
                    rx.write(payload)
                if module:
                    for reply in module.feed(payload):
                        with lock:
                            state["seq"] = (state["seq"] + 1) & 0xFF
                            send(packet(7, state["seq"], reply))

    module = Module(note, args.dual) if (args.module or args.dual) else None
    def garbage(count):
        rnd = random.Random(1)
        for i in range(count):
            kind = i % 4
            if kind == 0:
                data = bytes(rnd.randrange(256) for _ in range(rnd.randrange(0, 40)))
            elif kind == 1:
                data = bytes(rnd.randrange(256) for _ in range(3000))
            elif kind == 2:
                data = packet(7, i & 0xFF, b"bad crc")[:-1] + b"\x00"
            else:
                data = packet(rnd.choice([3, 6, 9, 255]), i & 0xFF, b"unknown command")
            send(data)

    def commands():
        while not state["stop"]:
            with open(args.cmd) as fifo:
                for line in fifo:
                    word = line.split()
                    if not word:
                        continue
                    if word[0] == "send" and len(word) == 2:
                        with lock:
                            state["seq"] = (state["seq"] + 1) & 0xFF
                            send(packet(7, state["seq"], bytes.fromhex(word[1])))
                    elif word[0] == "garbage" and len(word) == 2:
                        garbage(int(word[1]))
                    elif word[0] == "quit":
                        state["stop"] = True
                        return
            time.sleep(0.05)

    threading.Thread(target=receive, daemon=True).start()
    if args.cmd:
        if not os.path.exists(args.cmd):
            os.mkfifo(args.cmd)
        threading.Thread(target=commands, daemon=True).start()
    print("PORT=%d" % sock.getsockname()[1], flush=True)
    try:
        while not state["stop"]:
            time.sleep(0.1)
    except KeyboardInterrupt:
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
