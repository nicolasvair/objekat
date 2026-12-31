#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""The MIDI editor: the frame round several notes, and where the editor is shown (docs/spec/interface/midi.md).

  P  the places (I-MID-23): under the clip, at the bottom of the timeline, its window refused with no interface, one
     detached editor at a time, the notes kept by a move, closed with its clip
  K  who has the keys (I-MID-43): opening the detached editor gives them to it, closing it gives them back; with nothing taken in
     it, copy, cut and paste never reach the timeline's objects
  F  the frame (I-MID-22): starts and lengths stretched in proportion, one undo step, the clip's start as the left
     edge's stop, refusals, and the notes the frame does not hold left alone

    ./scenario_midi_editor.py /path/to/objekat.app

Headless only (never a window). Exit: 0 if every assertion passes, 1 otherwise, 2 on bad usage.
"""
import os, subprocess, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient, ObjekatError

if len(sys.argv) < 2 or not os.path.exists(os.path.join(sys.argv[1], "Contents", "MacOS", "objekat")):
    print(__doc__)
    sys.exit(2)

BIN = os.path.join(sys.argv[1], "Contents", "MacOS", "objekat")
SOCK = "/tmp/objk-midieditor-%d.sock" % os.getpid()
FAILS, TOTAL = [], [0]


def check(label, ok, detail=""):
    TOTAL[0] += 1
    print(("ok    %s" % label) if ok else ("FAIL  %s  %s" % (label, detail)))
    if not ok:
        FAILS.append(label)


def near(a, b):
    return abs(a - b) < 1e-6


proc = subprocess.Popen([BIN, "--headless", "--api", "--no-audio", "--no-recent", "--language=en", "--socket=" + SOCK],
                        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, env=dict(os.environ, OBJ_SKIP_REAL_CARD="1"))
try:
    for _ in range(240):
        if os.path.exists(SOCK):
            break
        time.sleep(0.25)
    c = ObjekatClient(SOCK).connect()

    def cmd(name, **kw):
        return c.send(name, kw or None)

    def refused(name, **kw):
        try:
            cmd(name, **kw)
            return None
        except ObjekatError as e:
            return e.code

    cmd("project.new")
    spb = 60.0 / cmd("transport.state")["tempo"]

    def clip(start, length, lane, spec):
        i = cmd("midi.create_clip", start=start * spb, end=(start + length) * spb, lane=lane)["id"]
        return i, [cmd("midi.add_note", id=i, pitch=p, start_beat=s, length_beats=l)["note"]["id"] for p, s, l in spec]

    def shape(i):
        return [(n["start_beat"], n["length_beats"]) for n in sorted(cmd("midi.list_notes", id=i)["notes"], key=lambda n: n["pitch"])]

    def same(got, want):
        return len(got) == len(want) and all(near(a, x) and near(b, y) for (a, b), (x, y) in zip(got, want))

    # ── F ──
    a, na = clip(4, 16, 0, [(60, 1, 1), (62, 3, 0.5), (64, 4, 1), (70, 6, 1)])
    before = shape(a)
    r = cmd("midi.stretch_notes", id=a, note_ids=na[:3], edge="right", to=9)
    check("F1 right edge: factor 2", near(r["factor"], 2), r)
    check("F1 starts and lengths in proportion, the note outside the frame untouched",
          same(shape(a), [(1, 2), (5, 1), (7, 2), (6, 1)]), shape(a))
    cmd("edit.undo")
    check("F2 ONE undo gives everything back", same(shape(a), before), shape(a))
    r = cmd("midi.stretch_notes", id=a, note_ids=na[:3], edge="left", to=3)
    check("F3 left edge: the last end stands", same(shape(a), [(3, 0.5), (4, 0.25), (4.5, 0.5), (6, 1)]), shape(a))
    cmd("edit.undo")
    cmd("midi.stretch_notes", id=a, note_ids=na[:3], edge="left", to=-3)
    check("F4 the left edge stops at the clip's start", near(shape(a)[0][0], 0) and near(sum(shape(a)[2]), 5), shape(a))
    cmd("edit.undo")
    check("F5 one note has no frame", refused("midi.stretch_notes", id=a, note_ids=na[:1], edge="right", to=9) == "bad_params")
    check("F5 top is no edge of this frame", refused("midi.stretch_notes", id=a, note_ids=na[:2], edge="top", to=9) == "bad_params")
    check("F5 nothing moved", same(shape(a), before), shape(a))

    # ── P ──
    def roll(i, **kw):
        r = cmd("midi.piano_roll", id=i, **kw)
        return r["place"], r["piano_roll_open"]

    b, _ = clip(4, 4, 2, [(60, 0, 1)])
    check("P1 opens under its clip by default", roll(a, open=True) == ("clip", True))
    cmd("midi.select_notes", id=a, note_ids=na[:2])
    check("P2 moves to the bottom of the timeline", roll(a, open=True, place="dock") == ("dock", True))
    sel = cmd("selection.get")
    check("P2 the notes stay selected, the editor stays the keyboard's context",
          sorted(sel["selected_note_ids"]) == sorted(na[:2]) and sel["focused_midi_clip"] == a, sel)
    check("P3 open without a place leaves it where it is", roll(a, open=True) == ("dock", True))
    check("P4 another clip's editor takes the zone", roll(b, open=True, place="dock") == ("dock", True))
    check("P4 the first one is closed", refused("midi.focus", id=a) == "invalid_state")
    check("P5 no window with no interface", refused("midi.piano_roll", id=b, open=True, place="window") == "invalid_state")
    check("P5 the refusal moved nothing", roll(b, open=True) == ("dock", True))
    check("P6 back under its clip", roll(b, open=True, place="clip") == ("clip", True))
    check("P6 an unknown place is refused", refused("midi.piano_roll", id=b, open=True, place="top") == "bad_params")
    roll(b, open=True, place="dock")
    check("P7 a detached editor answers midi.focus", cmd("midi.focus", id=b)["focused_midi_clip"] == b)
    check("P8 closes", roll(b, open=False) == (None, False))
    check("P8 a closed editor is no context", refused("midi.focus", id=b) == "invalid_state")

    # ── K ──
    def focus():
        return cmd("selection.get")["focused_midi_clip"]

    roll(b, open=True, place="dock")
    check("K1 opening it gives it the keys", focus() == b, focus())
    count = len(cmd("object.list")["objects"])
    cmd("selection.set", ids=[a])
    check("K2 an object selected, nothing taken in the editor: copied, cut, pasted, nothing", 
          [cmd("edit." + k).get("branch") for k in ("copy", "cut", "paste")] == ["none"] * 3 and len(cmd("object.list")["objects"]) == count)
    roll(b, open=False)
    check("K3 closing it gives them back", focus() is None, focus())
    cmd("selection.set", ids=[a])
    check("K3 ... to the objects", cmd("edit.copy").get("branch") == "objects")
    roll(b, open=True, place="dock")
    cmd("project.new")
    n, _ = clip(4, 4, 0, [(60, 0, 1)])
    check("P9 a new project starts with no editor", refused("midi.focus", id=n) == "invalid_state")

finally:
    proc.terminate()
    proc.wait(15)

print("\n%d/%d" % (TOTAL[0] - len(FAILS), TOTAL[0]))
sys.exit(1 if FAILS else 0)
