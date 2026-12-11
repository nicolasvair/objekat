#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""An example CONTROLLER script for OBJEKAT.

The manifest's "controller" names a MIDI input: the app launches this script when that device is plugged in, stops it
(SIGTERM) when it goes, and launches it again when it comes back. It finds in its environment:
  • OBJEKAT_SOCKET        the command socket;
  • OBJEKAT_CONTROLLER    the device's name, as macOS gives it;
  • OBJEKAT_SCRIPT_TOKEN  its identity for control.claim / control.events.wait / midi.out.send.

What it does: encoder 1 (CC 0, channel 1, absolute 0…127) sets the volume of the top-most object under the playhead
(-60…+6 dB); the encoder's ring shows that object's volume, so moving the playhead onto another object moves the ring.
The claimed CC is the script's alone: the engine consumes it, the user's mappings on it are set aside.

To be copied into ~/Library/Application Support/Objekat/Plugins/<folder>/ (twister.py executable).
"""

import json
import os
import signal
import socket
import sys

SOCK = os.environ.get("OBJEKAT_SOCKET")
TOKEN = os.environ.get("OBJEKAT_SCRIPT_TOKEN")
CC, CHANNEL = 0, 1
LOW, HIGH = -60.0, 6.0


class Objekat:
    """A minimal JSON-lines client (copied out on purpose: a script depends on the socket, not on the repository)."""

    def __init__(self, path):
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.sock.settimeout(30)
        self.sock.connect(path)
        self.buffer = b""
        self.next_id = 0

    def send(self, cmd, params=None):
        self.next_id += 1
        request = {"id": self.next_id, "cmd": cmd, "params": params or {}}
        self.sock.sendall(json.dumps(request).encode("utf-8") + b"\n")
        while b"\n" not in self.buffer:
            chunk = self.sock.recv(65536)
            if not chunk:
                raise ConnectionError("connection closed by the application")
            self.buffer += chunk
        line, self.buffer = self.buffer.split(b"\n", 1)
        response = json.loads(line)
        if not response.get("ok"):
            raise RuntimeError(response.get("error"))
        return response["result"]


def db_to_cc(db):
    return max(0, min(127, round((db - LOW) / (HIGH - LOW) * 127)))


def cc_to_db(v):
    return round(LOW + (HIGH - LOW) * v / 127, 1)


def object_under_playhead(app):
    t = app.send("transport.state")["displayed"]
    objects = [o for o in app.send("object.list")["objects"]
               if o["kind"] in ("clip", "midi", "group") and o["start"] <= t < o["start"] + o["duration"]]
    return min(objects, key=lambda o: o["display_lane"]) if objects else None


def main():
    if not SOCK or not TOKEN:
        sys.stderr.write("Launched by OBJEKAT when its controller is plugged in — not by hand.\n")
        return 2
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    app = Objekat(SOCK)
    app.send("control.claim", {"token": TOKEN,
                               "sources": [{"type": "midiCC", "channel": CHANNEL, "number": CC}]})
    since, ring = 0, None
    while True:
        answer = app.send("control.events.wait", {"token": TOKEN, "since": since, "timeout_ms": 200})
        since = answer["last"]
        target = object_under_playhead(app)
        for e in answer["events"]:
            if e["type"] == "value" and target:
                app.send("object.set_gain", {"ids": [target["id"]], "db": cc_to_db(e["raw"])})
                target = object_under_playhead(app)
        # The ring follows the object under the playhead (and what the hand just did).
        want = db_to_cc(target["volume_db"]) if target else 0
        if want != ring:
            app.send("midi.out.send", {"token": TOKEN, "status": 0xB0 + CHANNEL - 1, "data1": CC, "data2": want})
            ring = want


if __name__ == "__main__":
    sys.exit(main())
