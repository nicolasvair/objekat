#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Curves and marks under a tempo change, and the marks of an infinite bus (audit 2026-11-16, #3 and #1).

    objekat.app/Contents/MacOS/objekat --headless --api --no-audio --no-recent --socket=/tmp/o.sock
    ./scenario_audit_tempo_marks.py /tmp/o.sock

  T  tempo 120 -> 100: the points and marks of a MIDI clip stretch with its notes (both grid modes), those
     of a group and of an aux in mode BPM only, those of an audio clip never; ⌘Z and the way back are exact
  I  infinite bus: its marks stay in place through on/off, are reachable outside the hidden window,
     and follow insert / delete time together with its curve; one undo

Exit: 0 if every assertion passes, 1 otherwise.
"""
import math, os, shutil, struct, sys, tempfile, wave
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from objekat_cli import ObjekatClient

if len(sys.argv) != 2: print(__doc__); sys.exit(2)
fails = []; count = 0
def check(label, ok, detail=""):
    global count; count += 1
    print(("ok    " if ok else "FAIL  ") + label + ("" if ok else "  " + str(detail)))
    if not ok: fails.append(label)

ROOT = tempfile.mkdtemp(prefix="tempomarks_"); TONE = os.path.join(ROOT, "tone.wav")
with wave.open(TONE, "wb") as w:
    w.setnchannels(1); w.setsampwidth(2); w.setframerate(44100)
    w.writeframes(b"".join(struct.pack("<h", int(8000 * math.sin(2 * math.pi * 220 * n / 44100)))
                           for n in range(44100 * 10)))
R = 1.2
def near(a, b): return len(a) == len(b) and all(abs(x - y) < 1e-4 for x, y in zip(a, b))

with ObjekatClient(sys.argv[1]) as c:
    def cmd(n, **p): return c.send(n, p or None)
    def curve(i): return [q["t"] for l in cmd("automation.list", id=i)["lanes"] for q in l["points"]]
    def marks(i): return [x for m in cmd("object.list_markers", object=i)["markers"] for x in (m["time"], m["duration"])]
    def absm(i): return [round(m["absolute_time"], 4) for m in cmd("object.list_markers", object=i)["markers"]]
    def seen(i): return [m["audible"] for m in cmd("object.list_markers", object=i)["markers"]]
    def dress(i):
        cmd("automation.set_points", id=i, param="volume", points=[{"t": t, "v": v} for t, v in ((0, 0), (1, -10), (3, 0))])
        cmd("object.add_marker", object=i, rel=1.0, name="p")
        cmd("object.add_marker", object=i, rel=2.0, duration=1.5, name="r")
    def fresh(mode):
        cmd("project.new"); cmd("project.set_grid_mode", mode="time"); cmd("project.set_tempo", bpm=120)
        cmd("project.set_grid_mode", mode=mode)
    C0, M0 = [0, 1, 3], [1, 0, 2, 1.5]
    x12 = lambda l: [v * R for v in l]

    def midi():
        i = cmd("midi.create_clip", start=2.0, end=6.0, lane=0)["id"]
        cmd("midi.add_note", id=i, pitch=60, start_beat=0, length_beats=1); return i
    def audio(): return cmd("object.add", path=TONE, lane=0, start=2.0, duration=4.0)["id"]
    def group(): return cmd("group.create", ids=[audio()])["id"]
    def aux(): return cmd("aux.create", start=2.0, end=6.0, lane=1)["id"]
    def nested():      # a MIDI clip inside a group
        i = midi(); g = cmd("group.create", ids=[i])["id"]; cmd("group.expand", id=g, expanded=True)
        return i
    for mode in ("bpm", "time"):
        for name, make, stretches in (("midi", midi, True), ("midi in a group", nested, True), ("audio", audio, False),
                                      ("group", group, mode == "bpm"), ("aux", aux, mode == "bpm")):
            fresh(mode); i = make(); dress(i)
            check("T fixture %s (%s)" % (name, mode), near(curve(i), C0) and near(marks(i), M0), (curve(i), marks(i)))
            cmd("project.set_tempo", bpm=100)
            wc, wm = (x12(C0), x12(M0)) if stretches else (C0, M0)
            check("T %s (%s): curve %s" % (name, mode, "stretched" if stretches else "kept"), near(curve(i), wc), curve(i))
            check("T %s (%s): marks %s" % (name, mode, "stretched" if stretches else "kept"), near(marks(i), wm), marks(i))
            cmd("edit.undo")
            check("T %s (%s): undo is exact" % (name, mode), near(curve(i), C0) and near(marks(i), M0), (curve(i), marks(i)))
            cmd("project.set_tempo", bpm=100); cmd("project.set_tempo", bpm=120)
            check("T %s (%s): there and back" % (name, mode), near(curve(i), C0) and near(marks(i), M0), (curve(i), marks(i)))

    # An infinite bus in mode BPM: curve from the timeline's zero, marks from the stored start (2 s -> 2.4 s).
    fresh("bpm"); x = aux(); cmd("object.set_infinite", id=x, on=True)
    cmd("automation.set_points", id=x, param="volume", points=[{"t": 0, "v": 0}, {"t": 10, "v": -10}])
    cmd("object.add_marker", object=x, at=10.0, name="far")
    cmd("project.set_tempo", bpm=100)
    check("T infinite bus (bpm): point and mark at the same instant", near(curve(x), [0, 12]) and absm(x) == [12], (curve(x), absm(x)))

    # ── the infinite bus ────────────────────────────────────────────────────────────────────
    def bus(kind):
        fresh("time")
        i = aux() if kind == "aux" else group()
        cmd("object.add_marker", object=i, at=3.0, name="in"); cmd("object.set_infinite", id=i, on=True); return i
    def zone(a, b): cmd("timesel.set", start=float(a), end=float(b), from_ruler=True)
    for kind in ("aux", "group"):
        x = bus(kind)
        check("I %s: the mark stays in place when infinite goes on" % kind, absm(x) == [3], absm(x))
        cmd("object.add_marker", object=x, at=1.0, name="before"); cmd("object.add_marker", object=x, at=20.0, name="after")
        check("I %s: marks outside the hidden window are shown" % kind, absm(x) == [1, 3, 20] and all(seen(x)), (absm(x), seen(x)))
        cmd("automation.set_points", id=x, param="volume", points=[{"t": t, "v": v} for t, v in ((0, 0), (20, -10), (30, 0))])
        zone(5, 7); cmd("timesel.insert_time")
        check("I %s insert time: the mark after goes with its point" % kind,
              absm(x) == [1, 3, 22] and any(abs(t - 22) < 1e-4 for t in curve(x)), (absm(x), curve(x)))
        cmd("edit.undo"); check("I %s … one undo" % kind, absm(x) == [1, 3, 20] and near(curve(x), [0, 20, 30]), (absm(x), curve(x)))
        zone(2.5, 5); cmd("timesel.ripple_delete")
        check("I %s delete time: the mark inside goes, the one after follows" % kind, absm(x) == [1, 17.5], absm(x))
        cmd("edit.undo"); check("I %s … one undo too" % kind, absm(x) == [1, 3, 20], absm(x))
        cmd("object.set_infinite", id=x, on=False)
        check("I %s: infinite off, nothing lost, the outside ones wait behind the edges" % kind,
              absm(x) == [1, 3, 20] and seen(x) == [False, True, False], (absm(x), seen(x)))
    # Marks ALONE (no curve): the insertion must still count as an edit.
    x = bus("aux"); cmd("object.add_marker", object=x, at=20.0); zone(5, 7); cmd("timesel.insert_time")
    check("I a bus with marks and no curve: insert time acts", absm(x) == [3, 22], absm(x))

shutil.rmtree(ROOT, True)
print("\n%d assertions, %d failed" % (count, len(fails))); sys.exit(1 if fails else 0)
