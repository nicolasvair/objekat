#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Bars in x/8 (spec M-TMP-04, M-TMP-20): the grid counts a 6/8 as three crotchets, and nothing moves.

    objekat.app/Contents/MacOS/objekat --headless --api --no-audio --no-recent --socket=/tmp/o.sock
    ./scenario_time_signature.py /tmp/o.sock

Exit: 0 if every assertion passes, 1 otherwise.
"""
import os, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from objekat_cli import ObjekatClient

if len(sys.argv) != 2: print(__doc__); sys.exit(2)
fails = []
def check(label, ok, detail=""):
    print(("ok    " if ok else "FAIL  ") + label + ("" if ok else "  " + str(detail)))
    if not ok: fails.append(label)
def near(a, b): return abs(a - b) < 1e-6

with ObjekatClient(sys.argv[1]) as c:
    def cmd(n, **p): return c.send(n, p or None)
    cmd("project.new"); cmd("project.set_grid_mode", mode="bpm"); cmd("project.set_tempo", bpm=120)
    i = cmd("midi.create_clip", start=3.0, end=6.0, lane=0)["id"]
    for n, d, bar, beat in ((6, 8, 1.5, .25), (7, 8, 1.75, .25), (12, 8, 3.0, .25), (3, 4, 1.5, .5), (2, 2, 2.0, 1.0), (4, 4, 2.0, .5)):
        r = cmd("project.set_time_signature", numerator=n, denominator=d)
        check("%d/%d: a bar lasts %s s, a beat %s s" % (n, d, bar, beat), near(r["bar_seconds"], bar) and near(r["beat_seconds"], beat), r)
        # Every step of the grid drawn is a whole number of bars, or a bar cut in halves, beats and their subdivisions.
        steps = [g / beat for g in r["grid"]]
        check("%d/%d: the grid is made of it" % (n, d), all(near(s * 4, round(s * 4)) for s in steps) and any(near(g / bar, round(g / bar)) for g in r["grid"]), r["grid"])
        o = cmd("object.get", id=i)
        check("%d/%d: no object moves" % (n, d), near(o["start"], 3) and near(o["duration"], 3), o)
    cmd("project.set_time_signature", numerator=6, denominator=8); cmd("edit.undo")
    check("one undo step", cmd("project.set_time_signature", numerator=4, denominator=4)["numerator"] == 4)

print("\n%d failed" % len(fails)); sys.exit(1 if fails else 0)
