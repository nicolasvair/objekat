#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""A new OBJEKAT custom script — edit freely. See ../README.md for everything a script can do.

The manifest declares two named controls, "knob" and "button". Bind them in OBJEKAT (MIDI mapping window → Custom
scripts → Learn), switch the script on, and:
  • knob   sets the volume of the top-most object under the playhead (-96…0 dB, a mapping's own range), and is lit
           back with it;
  • button plays / stops.
Everything the script prints shows in the sheet's log.
"""

import json
import os
import signal
import socket
import sys

SOCK = os.environ.get("OBJEKAT_SOCKET")
TOKEN = os.environ.get("OBJEKAT_SCRIPT_TOKEN")
LOW, HIGH = -96.0, 0.0              # dB: a volume mapping's default range


class Objekat:
    """A minimal JSON-lines client for the command socket."""

    def __init__(self, path):
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.sock.connect(path)
        self.buffer = b""
        self.next_id = 0

    def send(self, cmd, params=None):
        self.next_id += 1
        self.sock.sendall((json.dumps({"id": self.next_id, "cmd": cmd, "params": params or {}}) + "\n").encode())
        while b"\n" not in self.buffer:
            chunk = self.sock.recv(65536)
            if not chunk:
                sys.exit(0)                  # the app is gone: a custom script ends with its socket
            self.buffer += chunk
        line, self.buffer = self.buffer.split(b"\n", 1)
        answer = json.loads(line)
        if not answer.get("ok"):
            raise RuntimeError("%s: %s" % (cmd, answer.get("error")))
        return answer["result"]


def object_under_playhead(app):
    t = app.send("transport.state")["displayed"]
    objects = [o for o in app.send("object.list")["objects"]
               if o["kind"] in ("clip", "midi", "group") and o["start"] <= t < o["start"] + o["duration"]]
    return min(objects, key=lambda o: o["display_lane"]) if objects else None


def main():
    if not SOCK or not TOKEN:
        sys.stderr.write("Launched by OBJEKAT, not by hand.\n")
        return 2
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    app = Objekat(SOCK)
    print("started")
    since, lit, idle = 0, None, 0
    while True:
        answer = app.send("control.events.wait", {"token": TOKEN, "since": since, "timeout_ms": 1000})
        since = answer["last"]
        knob = None                          # a knob sends dozens of values a second: only the LAST one of a batch counts
        for e in answer["events"]:
            if e["type"] == "device":
                print("input", e["device"], "is there" if e["present"] else "went away")
            elif e["control"] == "knob" and e["type"] == "value":
                knob = e["value"]
            elif e["control"] == "button" and e["type"] == "press":
                playing = app.send("transport.state")["playing"]
                app.send("transport.stop" if playing else "transport.play")
        # The object list is read once per batch — and, with nothing happening, once every few seconds (the playhead
        # may have moved onto another object): never once per event.
        idle = 0 if answer["events"] else idle + 1
        if not answer["events"] and idle % 3:
            continue
        target = object_under_playhead(app)
        if knob is not None and target:
            db = round(LOW + (HIGH - LOW) * knob, 1)
            app.send("object.set_gain", {"ids": [target["id"]], "db": db})   # a burst is ONE undo point
            target["volume_db"] = db
        # The knob's LED follows the object under the playhead.
        want = round((target["volume_db"] - LOW) / (HIGH - LOW), 3) if target else 0
        want = max(0, min(1, want))
        if want != lit:
            app.send("control.send", {"token": TOKEN, "control": "knob", "value": want})
            lit = want


if __name__ == "__main__":
    sys.exit(main())
