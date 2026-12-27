#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""An example TOOL for OBJEKAT: a button in the timeline's bar, with a key (N).

Each click on an object numbers it: "01 kick", "02 snare"… Objects selected together are numbered in the order they play.

Shows the contract of a tool, and nothing more:
  • the manifest's `tool` declares the button, its title and its key; the app draws it and arms it;
  • each click launches this program ONCE. What was clicked comes through the environment:
      OBJEKAT_OBJECT_IDS   the object, or the whole selection when it is part of it (absent: a click in the void)
      OBJEKAT_TOOL_TIME    the time clicked, in seconds, on the grid        OBJEKAT_TOOL_LANE   the lane
  • what it remembers (here: the next number) is kept IN THE PROJECT by `extension.data.set`, never in a file of its own:
    OBJEKAT_EXTENSION_TOKEN says whose data it is;
  • everything one click changes goes in ONE `batch`: one ⌘Z takes it back, the counter included.

To be copied into ~/Library/Application Support/Objekat/Extensions/<your-extension>/ .
"""

import json
import os
import re
import socket
import sys


class Objekat:
    """A minimal JSON-lines client — deliberately copied out rather than imported: a third-party
    script must depend only on the socket, not on the layout of OBJEKAT's repository."""

    def __init__(self, path):
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.sock.settimeout(60)
        self.sock.connect(path)
        self.buffer = b""
        self.next_id = 0

    def send(self, cmd, params=None):
        self.next_id += 1
        request = {"id": self.next_id, "cmd": cmd}
        if params:
            request["params"] = params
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


def main():
    app = Objekat(os.environ["OBJEKAT_SOCKET"])
    token = os.environ["OBJEKAT_EXTENSION_TOKEN"]
    ids = [i for i in os.environ.get("OBJEKAT_OBJECT_IDS", "").split(",") if i]
    if not ids:
        return 0                                        # a click in the void

    number = app.send("extension.data.get", {"token": token})["data"].get("next", 1)
    commands = []
    for oid in ids:
        name = re.sub(r"^\d\d+ ", "", app.send("object.get", {"id": oid})["name"])
        commands.append({"cmd": "object.rename", "params": {"id": oid, "name": "%02d %s" % (number, name)}})
        number += 1
    commands.append({"cmd": "extension.data.set", "params": {"token": token, "values": {"next": number}}})
    app.send("batch", {"commands": commands})
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (ConnectionError, RuntimeError) as error:
        sys.stderr.write("%s\n" % error)               # shown to the user with the exit code
        sys.exit(1)
