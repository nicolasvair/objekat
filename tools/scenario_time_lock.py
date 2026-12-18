#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Time lock (the toolbar's padlock) — a move keeps every start, only the row changes.

    objekat.app/Contents/MacOS/objekat --headless --api --no-audio --no-recent --socket=/tmp/o.sock
    ./scenario_time_lock.py /tmp/o.sock        (a DEBUG build: debug.move_drop / debug.timesel_translate)

Locked: the release of a move (debug.move_drop = the drag's own commit) and a carried zone
(debug.timesel_translate) keep the starts whatever `dt`; the row still changes, a group is still
entered; ⌥ copies at the same instant; object.move with a new start is refused. Unlocked: as before.
Saved with the project, off in a fresh one. Trims and insert time are untouched.
"""
import math, os, struct, sys, tempfile, wave
HERE = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient, ObjekatError

SOCK = sys.argv[1]; fails = []
def check(label, ok, detail=""):
    print(("ok    " if ok else "FAIL  ") + label + ("" if ok else "  " + detail))
    if not ok: fails.append(label)
def ap(a, b, eps=1e-6): return abs(a - b) < eps

ROOT = tempfile.mkdtemp(prefix="lock_"); TONE = os.path.join(ROOT, "tone.wav")
with wave.open(TONE, "wb") as w:
    w.setnchannels(1); w.setsampwidth(2); w.setframerate(44100)
    w.writeframes(b"".join(struct.pack("<h", int(8000 * math.sin(2 * math.pi * 220 * n / 44100)))
                           for n in range(44100 * 20)))

with ObjekatClient(SOCK) as c:
    def cmd(n, **p): return c.send(n, p or None)
    def objs(): return {o["id"]: o for o in cmd("object.list")["objects"]}
    def add(s, d, lane): return cmd("object.add", path=TONE, lane=lane, start=s, duration=d)["id"]
    def state(): return cmd("project.get_state")

    cmd("project.new")
    check("0: a fresh project is unlocked", not state().get("timeLocked", False), str(state().get("timeLocked")))
    a = add(2.0, 1.0, 0); b = add(6.0, 1.0, 3)
    cmd("project.set_time_lock", locked=True)

    # ── 1. the drag's release: diagonal travel → the row changes, the start does not ─────────
    r = cmd("debug.move_drop", id=a, dt=1.5, dl=1)
    o = objs()[a]
    check("1: locked move keeps the start", ap(o["start"], 2.0), str(o["start"]))
    check("1: locked move changes the row", o["lane"] == 1, str((o["lane"], r)))
    # ⌥ copy: lands at the same instant on another row
    before = set(objs())
    cmd("debug.move_drop", id=a, dt=-1.0, dl=1, alt=True)
    new = [o for i, o in objs().items() if i not in before]
    check("1: locked ⌥ copy at the same instant", len(new) == 1 and ap(new[0]["start"], 2.0), str(new))
    cmd("edit.undo")

    # ── 2. entering a group: same instant ────────────────────────────────────────────────────
    g = cmd("group.create", ids=[b])["id"]
    cmd("group.expand", id=g, expanded=True)
    cmd("wait_idle", timeout_ms=5000)
    row_a = objs()[a]["lane"]; row_g = objs()[b].get("display_lane", objs()[g]["lane"] + 1)
    r = cmd("debug.move_drop", id=a, dt=3.0, dl=row_g - row_a)
    o = objs()[a]
    check("2: locked move into a group: entered", o["parent"] == g, str((o["parent"], r)))
    check("2: locked move into a group: same start", ap(o["start"], 2.0), str(o["start"]))
    cmd("edit.undo")

    # ── 3. a carried time selection keeps its range ──────────────────────────────────────────
    cmd("timesel.set", start=1.5, end=3.5, lanes=[objs()[a]["lane"]])
    cmd("debug.timesel_translate", dt=2.0, dl=1)
    o = objs()[a]
    check("3: locked zone translate keeps the start", ap(o["start"], 2.0), str(o["start"]))
    check("3: locked zone translate changes the row", o["lane"] == row_a + 1, str(o["lane"]))
    cmd("edit.undo")
    cmd("timesel.clear")

    # ── 4. object.move: a new start is refused, a new lane is not ────────────────────────────
    try:
        cmd("object.move", id=a, start=5.0); refused = False
    except ObjekatError:
        refused = True
    check("4: object.move start refused when locked", refused and ap(objs()[a]["start"], 2.0), str(objs()[a]))
    cmd("object.move", id=a, lane=4)
    check("4: object.move lane still works", objs()[a]["lane"] == 4, str(objs()[a]["lane"]))

    # ── 5. other gestures on time are untouched ──────────────────────────────────────────────
    cmd("object.set_duration", id=a, duration=2.0)
    check("5: a trim still works", ap(objs()[a]["duration"], 2.0), str(objs()[a]["duration"]))
    cmd("timesel.set", start=1.0, end=1.5, from_ruler=True)
    cmd("timesel.insert_time")
    check("5: insert time still pushes", ap(objs()[a]["start"], 2.5), str(objs()[a]["start"]))
    cmd("timesel.clear")

    # ── 6. saved with the project ────────────────────────────────────────────────────────────
    path = os.path.join(ROOT, "lock.objekat")
    cmd("project.save_as", path=path)
    cmd("project.new")
    check("6: a new project is unlocked again", not state().get("timeLocked", False), str(state().get("timeLocked")))
    cmd("project.open", path=path); cmd("wait_idle", timeout_ms=5000)
    check("6: reopened locked", state().get("timeLocked") is True, str(state().get("timeLocked")))

    # ── 7. unlocked: as before ───────────────────────────────────────────────────────────────
    cmd("project.set_time_lock", locked=False)
    a = [i for i, o in objs().items() if o["kind"] != "group" and o["parent"] is None][0]
    s0 = objs()[a]["start"]
    cmd("debug.move_drop", id=a, dt=1.0, dl=0)
    check("7: unlocked move travels in time", ap(objs()[a]["start"], s0 + 1.0), str(objs()[a]["start"]))

print("\n%d failure(s)" % len(fails)); sys.exit(1 if fails else 0)
