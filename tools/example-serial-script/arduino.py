#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""An example SERIAL script for OBJEKAT.

The manifest's "serial" is a piece of a serial port's name: the app launches this script when a /dev/cu.* port whose name
contains it appears (an Arduino plugged in), stops it (SIGTERM) when the port goes, launches it again when it comes back.
It finds in its environment OBJEKAT_SOCKET and OBJEKAT_SERIAL_PORT (the port's path). The app never touches the port: the
script opens it and speaks whatever format it likes — here text lines, « pot 512 » from the Arduino (0…1023), « led 128 »
back to it (0…255). See arduino.ino.

What it does: the potentiometer sets the volume of the top-most object under the playhead (-60…+6 dB); the LED's
brightness shows that object's volume.

To be copied into ~/Library/Application Support/Objekat/Custom Scripts/<folder>/ (arduino.py executable), then switched on in the MIDI mapping window → Custom scripts. Standard library only.
"""

import json, os, select, signal, socket, sys, termios, tty

SOCK = os.environ.get("OBJEKAT_SOCKET")
PORT = os.environ.get("OBJEKAT_SERIAL_PORT")
LOW, HIGH = -60.0, 6.0


class Objekat:
    def __init__(self, path):
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.sock.connect(path)
        self.buffer, self.next_id = b"", 0

    def send(self, cmd, params=None):
        self.next_id += 1
        self.sock.sendall((json.dumps({"id": self.next_id, "cmd": cmd, "params": params or {}}) + "\n").encode())
        while b"\n" not in self.buffer:
            chunk = self.sock.recv(65536)
            if not chunk:
                sys.exit(0)                       # the app is gone: a device script ends with its socket
            self.buffer += chunk
        line, self.buffer = self.buffer.split(b"\n", 1)
        r = json.loads(line)
        if not r.get("ok"):
            raise RuntimeError(r.get("error"))
        return r["result"]


def open_serial(path, baud=termios.B115200):
    fd = os.open(path, os.O_RDWR | os.O_NOCTTY)
    tty.setraw(fd)
    attrs = termios.tcgetattr(fd)
    attrs[4] = attrs[5] = baud
    termios.tcsetattr(fd, termios.TCSANOW, attrs)
    return fd


def object_under_playhead(app):
    t = app.send("transport.state")["displayed"]
    objects = [o for o in app.send("object.list")["objects"]
               if o["kind"] in ("clip", "midi", "group") and o["start"] <= t < o["start"] + o["duration"]]
    return min(objects, key=lambda o: o["display_lane"]) if objects else None


def main():
    if not SOCK or not PORT:
        sys.stderr.write("Launched by OBJEKAT when the Arduino is plugged in — not by hand.\n")
        return 2
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    app = Objekat(SOCK)
    fd = open_serial(PORT)
    line, led = b"", None
    while True:
        # Wake on the port OR on the socket (its closing means the app is gone).
        ready, _, _ = select.select([fd, app.sock], [], [], 0.2)
        if app.sock in ready and not app.sock.recv(1, socket.MSG_PEEK):
            return 0
        target = object_under_playhead(app)
        if fd in ready:
            line += os.read(fd, 256)
            while b"\n" in line:
                one, line = line.split(b"\n", 1)
                parts = one.decode(errors="replace").split()
                if len(parts) == 2 and parts[0] == "pot" and target:
                    db = round(LOW + (HIGH - LOW) * int(parts[1]) / 1023, 1)
                    app.send("object.set_gain", {"ids": [target["id"]], "db": db})
                    target = object_under_playhead(app)
        want = round((target["volume_db"] - LOW) / (HIGH - LOW) * 255) if target else 0
        want = max(0, min(255, want))
        if want != led:
            os.write(fd, ("led %d\n" % want).encode())
            led = want


if __name__ == "__main__":
    sys.exit(main())
