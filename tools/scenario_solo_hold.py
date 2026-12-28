#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""The held "s" key: clicking the last soloed object out leaves SILENCE, the mode staying on.

`solo.hold` / `solo.click` / `solo.release` are the hand's gesture. Asserted on the solo state AND on
exported files (the engine, not the model alone): two impulses on two lanes, X at 1 s, Y at 1.5 s.

    objekat.app/Contents/MacOS/objekat --headless --api --no-audio --no-recent --socket=/tmp/sh.sock
    ./scenario_solo_hold.py /tmp/sh.sock /tmp/trial_solo_hold/project.objekat

Exit: 0 if everything passes, 1 otherwise.
"""

import os, sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient, ObjekatError
import bridge_scenario_common as B

if len(sys.argv) != 3:
    print(__doc__)
    sys.exit(2)
SOCK, PROJ = sys.argv[1:]
DIR = os.path.dirname(PROJ)
os.makedirs(DIR, exist_ok=True)
T = B.Tally(ObjekatError)
check = T.check
SR = B.SR

B._write24(os.path.join(DIR, "x.wav"), [0.2 if i == SR else 0.0 for i in range(3 * SR)])
B._write24(os.path.join(DIR, "y.wav"), [0.1 if i == SR + SR // 2 else 0.0 for i in range(3 * SR)])

with ObjekatClient(SOCK) as c:
    c.send("debug.export_keeps_solo", {"on": True})   # a file ignores the solo (S-EXP-04): this is how it is heard
    c.send("project.new")
    c.send("project.save_as", {"path": PROJ})
    x = c.send("object.add", {"path": os.path.join(DIR, "x.wav"), "lane": 0, "start": 0.0})["id"]
    y = c.send("object.add", {"path": os.path.join(DIR, "y.wav"), "lane": 1, "start": 0.0})["id"]

    n = [0]

    def heard():
        """(X heard, Y heard), read on an export."""
        c.send("wait_idle")
        n[0] += 1
        path = os.path.join(DIR, "%02d.wav" % n[0])
        r = c.send("export.run", {"format": "wav", "sample_rate": SR, "dithering": False,
                                  "start": 0.0, "end": 3.0, "path": path})
        c.send("job.wait", {"id": r["job_id"], "timeout_ms": 180000})
        s = B.read_wav(path)[0]
        return tuple(abs(s[int(round(t * SR))]) > 0.01 for t in (1.0, 1.5))

    def select(ids):
        c.send("selection.set", {"ids": ids})

    try:
        c.send("solo.click", {"id": x})
        check("solo.click without a hold is refused", False)
    except ObjekatError:
        check("solo.click without a hold is refused", True)

    select([x])
    s = T.step("hold on X", lambda: c.send("solo.hold"))
    check("X soloed", s["temporary"] == [x], s)
    check("only X heard", heard() == (True, False))

    s = T.step("click X out", lambda: c.send("solo.click", {"id": x}))
    check("layer kept, empty", s["temporary"] == [] and s["active"] is True, s)
    check("silence", heard() == (False, False))

    s = T.step("click Y", lambda: c.send("solo.click", {"id": y}))
    check("Y soloed", s["temporary"] == [y], s)
    check("only Y heard", heard() == (False, True))

    c.send("solo.click", {"id": y})
    s = T.step("release", lambda: c.send("solo.release"))
    check("solo gone", s["temporary"] is None and s["active"] is False, s)
    check("full mix back", heard() == (True, True))

    # A CONFIRMED solo clicked out under "s": silence too, and it stays out after the release.
    c.send("solo.set", {"ids": [x]})
    select([])
    c.send("solo.hold")
    s = T.step("click the confirmed X out", lambda: c.send("solo.click", {"id": x}))
    check("silence over a removed confirmed solo",
          s["confirmed"] == [] and s["temporary"] == [] and s["active"] is True, s)
    check("silence (confirmed case)", heard() == (False, False))
    s = c.send("solo.release")
    check("released: full mix", s["active"] is False and heard() == (True, True), s)

    # Esc / solo.clear also leaves the silent state.
    select([x])
    c.send("solo.hold")
    c.send("solo.click", {"id": x})
    s = T.step("solo.clear from silence", lambda: c.send("solo.clear"))
    check("cleared", s["temporary"] is None and s["active"] is False, s)

sys.exit(T.finish())
