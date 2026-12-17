#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Duplicate time zone (⌥⌘D) — a scenario that ASSERTS.

    objekat.app/Contents/MacOS/objekat --headless --api --no-audio --no-recent --socket=/tmp/o.sock
    ./scenario_duplicate_time.py /tmp/o.sock

`timesel.duplicate_time`: the zone is copied right after itself, what follows is pushed by its
length, an object straddling the zone's end is cut there, one undo gives everything back, the copy
stays selected. And `ripple_delete` (the ruler's "Delete time") closes the zone back up.
"""
import math, os, struct, sys, tempfile, wave
HERE = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient, ObjekatError

SOCK = sys.argv[1]; fails = []
def check(label, ok, detail=""):
    print(("ok    " if ok else "FAIL  ") + label + ("" if ok else "  " + detail))
    if not ok: fails.append(label)
def approx(a, b, eps=1e-6): return abs(a - b) < eps

ROOT = tempfile.mkdtemp(prefix="dup_"); TONE = os.path.join(ROOT, "tone.wav")
with wave.open(TONE, "wb") as w:
    w.setnchannels(1); w.setsampwidth(2); w.setframerate(44100)
    w.writeframes(b"".join(struct.pack("<h", int(8000 * math.sin(2 * math.pi * 220 * n / 44100)))
                           for n in range(44100 * 10)))

with ObjekatClient(SOCK) as c:
    def cmd(n, **p): return c.send(n, p or None)
    def objs(): return {o["id"]: o for o in cmd("object.list")["objects"]}
    def spans(): return sorted((round(o["start"], 6), round(o["duration"], 6), o["lane"]) for o in objs().values())
    def add(s, d, lane): return cmd("object.add", path=TONE, lane=lane, start=s, duration=d)["id"]

    # 1. zone [2,4] ; A=[2,3] inside, B=[3.5,5] straddles the end, C=[6,7] after.
    cmd("project.new")
    a = add(2.0, 1.0, 0); b = add(3.5, 1.5, 1); cc = add(6.0, 1.0, 2)
    cmd("wait_idle", timeout_ms=5000)
    before = spans()
    cmd("timesel.set", start=2.0, end=4.0, from_ruler=True)
    res = cmd("timesel.duplicate_time")
    check("1: reports the length", approx(res["duplicated"], 2.0), str(res))
    got = spans()
    want = sorted([(2.0, 1.0, 0), (4.0, 1.0, 0),            # A and its copy
                   (3.5, 0.5, 1), (5.5, 0.5, 1), (6.0, 1.0, 1),  # B cut at 4, copy, right half pushed
                   (8.0, 1.0, 2)])                          # C pushed by 2
    check("1: zone doubled, the rest pushed by 2", got == want, str(got))
    ts = cmd("selection.get").get("time_selection") or {}
    check("1: the copy is selected", approx(ts.get("start", -1), 4.0) and approx(ts.get("end", -1), 6.0), str(ts))
    cmd("edit.undo")
    check("1: ONE undo gives everything back", spans() == before, str(spans()))
    cmd("edit.redo")
    check("1: redo doubles again", spans() == want, str(spans()))

    # 2. Delete time over the copy closes it back up (the same span positions as before).
    cmd("timesel.set", start=4.0, end=6.0, from_ruler=True)
    cmd("timesel.ripple_delete")
    got = spans()
    check("2: delete time over the copy: C back at 6", (6.0, 1.0, 2) in got and (4.0, 1.0, 0) not in got, str(got))

    # 3. nothing after the zone: the copy still lands.
    cmd("project.new")
    add(0.0, 1.0, 0); cmd("wait_idle", timeout_ms=5000)
    cmd("timesel.set", start=0.0, end=1.0, from_ruler=True)
    cmd("timesel.duplicate_time")
    check("3: copy lands with nothing after", spans() == [(0.0, 1.0, 0), (1.0, 1.0, 0)], str(spans()))

print("\n%d failure(s)" % len(fails)); sys.exit(1 if fails else 0)
