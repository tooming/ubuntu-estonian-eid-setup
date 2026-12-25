#!/usr/bin/env python3
"""A pretend USB smart card reader with a card in it, for testing.

Uses the Linux vhci-hcd driver, so Ubuntu sees a real USB device: udev runs its
rules on it and pcscd talks to it through the normal CCID driver. Needs root.
"""
import glob
import socket
import struct
import sys

VENDOR, PRODUCT = 0x08E6, 0x3437  # Gemalto PC Twin Reader
# What an Estonian ID card (2018 model) answers when it gets power.
ATR = bytes.fromhex("3BDB960080B1FE451F830012233F536549440F9000F1")

DEVICE = struct.pack("<BBHBBBBHHHBBBB", 18, 1, 0x0200, 0, 0, 0, 64, VENDOR, PRODUCT, 0x0100, 1, 2, 0, 1)
CCID = struct.pack(
    "<BBHBBIIIBIIBIIIIIBBHBB",
    54, 0x21,      # length, type
    0x0110, 0, 7,  # CCID 1.10, one slot, all voltages
    3,             # protocols T=0 and T=1
    4000, 4000, 0,  # clock
    10752, 344086, 0,  # data rate
    254, 0, 0,     # IFSD, synchronous protocols, mechanical
    0x000404BE,    # automatic everything, extended APDU
    65544,         # longest message
    0, 0, 0, 0, 1,  # class, envelope, LCD, PIN, busy slots
)
INTERFACE = struct.pack("<BBBBBBBBB", 9, 4, 0, 0, 2, 0x0B, 0, 0, 0)
ENDPOINTS = struct.pack("<BBBBHB", 7, 5, 0x01, 2, 512, 0) + struct.pack("<BBBBHB", 7, 5, 0x82, 2, 512, 0)
BODY = INTERFACE + CCID + ENDPOINTS
CONFIG = struct.pack("<BBHBBBBB", 9, 2, 9 + len(BODY), 1, 1, 0, 0x80, 50) + BODY
STRINGS = {1: "Gemalto", 2: "PC Twin Reader"}


def control(setup):
    """Answers a request on the control endpoint. None means not supported."""
    kind, request, value, _index, length = struct.unpack("<BBHHH", setup)
    if kind == 0x80 and request == 6:
        what, number = value >> 8, value & 0xFF
        if what == 1:
            return DEVICE[:length]
        if what == 2:
            return CONFIG[:length]
        if what == 3 and number == 0:
            return struct.pack("<BBH", 4, 3, 0x0409)[:length]
        if what == 3 and number in STRINGS:
            text = STRINGS[number].encode("utf-16-le")
            return (struct.pack("<BB", 2 + len(text), 3) + text)[:length]
        return None
    if request == 0 and kind & 0x80:
        return b"\0\0"[:length]
    if kind & 0x80:
        return None
    return b""


class Reader:
    def __init__(self):
        self.powered = False

    def answer(self, message):
        command, _length, slot, sequence = struct.unpack("<BIBB", message[:7])
        status = 0 if self.powered else 1  # card present: active or inactive
        if command == 0x62:  # power on
            self.powered = True
            return self.reply(0x80, slot, sequence, 0, ATR)
        if command == 0x63:  # power off
            self.powered = False
            return self.reply(0x81, slot, sequence, 1)
        if command == 0x65:  # status
            return self.reply(0x81, slot, sequence, status)
        if command == 0x6F:  # a command for the card: "file not found"
            return self.reply(0x80, slot, sequence, status, b"\x6a\x82")
        if command in (0x61, 0x6C, 0x6D):  # parameters, T=1
            return self.reply(0x82, slot, sequence, status, bytes([0x96, 0x10, 0, 0x45, 0, 254, 0]), 1)
        return self.reply(0x81, slot, sequence, status | 0x40)

    @staticmethod
    def reply(kind, slot, sequence, status, data=b"", extra=0):
        return struct.pack("<BIBBBBB", kind, len(data), slot, sequence, status, 0, extra) + data


def receive(sock, length):
    data = b""
    while len(data) < length:
        part = sock.recv(length - len(data))
        if not part:
            sys.exit("the kernel closed the connection")
        data += part
    return data


def serve(sock):
    reader = Reader()
    answers = []  # from the reader, waiting to be read
    waiting = []  # reads from the kernel, waiting for an answer

    def finish(seq, data=b"", status=0, sent=None):
        length = len(data) if sent is None else sent
        header = struct.pack(">IIIIIiIIII", 3, seq, 0, 0, 0, status, length, 0, 0xFFFFFFFF, 0)
        sock.sendall(header + b"\0" * 8 + data)

    while True:
        command, seq, _dev, incoming, endpoint = struct.unpack(">IIIII", receive(sock, 20))
        rest = receive(sock, 28)
        if command == 2:  # cancel
            target = struct.unpack(">I", rest[:4])[0]
            found = any(seq_ == target for seq_, _ in waiting)
            waiting[:] = [w for w in waiting if w[0] != target]
            sock.sendall(struct.pack(">IIIIIi", 4, seq, 0, 0, 0, -104 if found else 0) + b"\0" * 24)
            continue
        length = struct.unpack(">I", rest[4:8])[0]
        setup = rest[20:28]
        data = b"" if incoming else receive(sock, length)
        if endpoint == 0:
            result = control(setup)
            if result is None:
                finish(seq, status=-32)
            elif incoming:
                finish(seq, result)
            else:
                finish(seq, sent=length)
        elif incoming:
            waiting.append((seq, length))
        else:
            finish(seq, sent=length)
            if len(data) >= 10:
                answers.append(reader.answer(data))
        while waiting and answers:
            seq_, size = waiting.pop(0)
            finish(seq_, answers.pop(0)[:size])


def main():
    controller = glob.glob("/sys/devices/platform/vhci_hcd.0")
    if not controller:
        sys.exit("load the vhci-hcd kernel module first")
    ours, kernels = socket.socketpair(socket.AF_UNIX, socket.SOCK_STREAM)
    with open(controller[0] + "/attach", "w") as attach:
        attach.write(f"0 {kernels.fileno()} 65537 3")  # port 0, high speed
    print("reader attached", flush=True)
    serve(ours)


if __name__ == "__main__":
    main()
