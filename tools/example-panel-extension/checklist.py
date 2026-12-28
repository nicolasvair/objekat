#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""An example PERMANENT PANEL for OBJEKAT: a checklist that stays open beside the timeline and belongs to the project.

Shows the contract of a permanent panel, and nothing more:
  • the manifest's `panel` declares it; the user opens and closes it from the Extensions menu, and a project left with it open
    opens it again;
  • this program runs for as long as the panel is open. It declares the controls once (`extension.panel.open` with its token),
    then waits: `extension.panel.wait` answers when the hand moved something, or when the panel's data changed without it (⌘Z);
  • what is ticked is kept IN THE PROJECT by `extension.data.set`: one tick, one undo step;
  • it exits when its socket closes (the app stops it when the panel is closed or the project leaves).

To be copied into ~/Library/Application Support/Objekat/Extensions/<your-extension>/ .
"""

import json
import os
import socket
import sys

CONTROLS = [
    {"id": "levels", "kind": "bool", "label": "Levels checked", "value": False},
    {"id": "fades", "kind": "bool", "label": "Fades checked", "value": False},
    {"id": "names", "kind": "bool", "label": "Names checked", "value": False},
    {"id": "stage", "kind": "choice", "label": "Stage", "value": "edit",
     "options": [{"id": "edit", "label": "Edit"}, {"id": "mix", "label": "Mix"}, {"id": "done", "label": "Done"}]},
]
DEFAULTS = {c["id"]: c["value"] for c in CONTROLS}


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

    def stored():
        answer = app.send("extension.data.get", {"token": token})
        return dict(DEFAULTS, **answer["data"]), answer["data_rev"]

    values, seen = stored()
    panel = app.send("extension.panel.open", {
        "token": token, "controls": [dict(c, value=values[c["id"]]) for c in CONTROLS]})["panel_id"]
    rev = 0
    while True:
        state = app.send("extension.panel.wait", {"panel_id": panel, "since_rev": rev, "timeout_ms": 5000})
        if state["state"] != "open":
            return 0
        rev = state["rev"]
        if state["data_rev"] != seen:                   # undone, redone, or written by a tool of ours
            values, seen = stored()
            app.send("extension.panel.update", {"panel_id": panel, "values": values})
        elif state["values"] != values:                 # the hand
            try:
                seen = app.send("extension.data.set", {"token": token, "values": state["values"]})["data_rev"]
                values = state["values"]
            except RuntimeError:                        # refused (an export is reading the project): the box goes back
                app.send("extension.panel.update", {"panel_id": panel, "values": values})


if __name__ == "__main__":
    try:
        sys.exit(main())
    except ConnectionError:
        sys.exit(0)                                     # the app is gone, or has stopped us
    except RuntimeError as error:
        sys.stderr.write("%s\n" % error)
        sys.exit(1)
