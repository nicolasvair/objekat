#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""The HAND dragging a speed point (automation.drag_point), with no screen.

  * one hand position = one result: a gesture is re-derived from its first frame, so a point
    taken out past its neighbour and brought back gives the same length and the same neighbours
    on the way back, and exactly the origin at the start;
  * a crop by the next object is not kept once the hand comes back;
  * the end stop is measured under the curve being drawn: the point never sits past the end;
  * one undo for the gesture; a gesture never closed does not haunt the next edit.

    objekat.app/Contents/MacOS/objekat --headless --api --no-audio --no-recent --socket=/tmp/o.sock
    ./scenario_speed_drag.py /tmp/o.sock <scratch dir>

Exit: 0 if every assertion passes, 1 otherwise.
"""

import math, os, struct, sys, wave

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient

if len(sys.argv) != 3:
    print(__doc__)
    sys.exit(2)
SOCK, TMP = sys.argv[1], sys.argv[2]
os.makedirs(TMP, exist_ok=True)
SR = 48000
fails = []


def check(label, ok, detail=""):
    print(("ok    " if ok else "FAIL  ") + label + ("" if ok else "  " + str(detail)))
    if not ok:
        fails.append(label)


SINE = os.path.join(TMP, "sine4s.wav")
with wave.open(SINE, "wb") as w:
    w.setnchannels(1); w.setsampwidth(2); w.setframerate(SR)
    w.writeframes(b"".join(struct.pack("<h", int(8000 * math.sin(2 * math.pi * 440 * i / SR)))
                           for i in range(4 * SR)))

with ObjekatClient(SOCK) as c:
    def cmd(name, **params):
        return c.send(name, params or None)

    def sp(i):
        return [p for l in cmd("automation.list", id=i)["lanes"] if l["param"] == "speed" for p in l["points"]]

    def dur(i):
        return cmd("object.get", id=i)["duration"]

    def state(i):
        return dur(i), [(p["t"], p["v"]) for p in sp(i)]

    def drag(i, idx, ts, v=None, end=True):
        """One gesture: a frame per t. Returns the state after each frame."""
        out = []
        for k, t in enumerate(ts):
            kw = dict(id=i, param="speed", index=idx, t=t,
                      new_gesture=(k == 0), end=(end and k == len(ts) - 1))
            if v is not None:
                kw["v"] = v
            cmd("automation.drag_point", **kw)
            out.append(state(i))
        return out

    def close(a, b, eps=1e-6):
        da, pa = a
        db, pb = b
        return abs(da - db) < eps and len(pa) == len(pb) and all(
            abs(x[0] - y[0]) < eps and abs(x[1] - y[1]) < 1e-4 for x, y in zip(pa, pb))

    # --- 1. out past the neighbour and back: the way back is the way out -----------------------
    cmd("project.new")
    oid = cmd("object.add", path=SINE, lane=0, start=0.0)["id"]
    cmd("automation.set_points", id=oid, param="speed",
        points=[{"t": 0, "v": 0}, {"t": 1.0, "v": -5}, {"t": 2.0, "v": 0}])
    origin = state(oid)
    out_ts = [1.25, 1.5, 1.75, 2.0, 2.25, 2.5, 2.75, 3.0]
    back_ts = list(reversed(out_ts[:-1])) + [1.0]
    frames = drag(oid, 1, out_ts + back_ts)
    way_out = dict(zip(out_ts, frames[:len(out_ts)]))
    way_back = dict(zip(back_ts, frames[len(out_ts):]))
    for t in out_ts[:-1]:
        check("t=%.2f: same length and neighbours out and back" % t, close(way_out[t], way_back[t]),
              (way_out[t], way_back[t]))
    check("back at the start: exactly the origin", close(frames[-1], origin), (frames[-1], origin))
    check("the dragged point stays where the hand put it", abs(sp(oid)[1]["t"] - 1.0) < 1e-9, sp(oid))

    # --- 2. one undo for the gesture ------------------------------------------------------------
    drag(oid, 1, [1.5, 2.5])
    cmd("edit.undo")
    check("one undo gives the origin back", close(state(oid), origin), (state(oid), origin))

    # --- 3. the neighbour's crop is not kept ----------------------------------------------------
    cmd("project.new")
    oid = cmd("object.add", path=SINE, lane=0, start=0.0)["id"]
    cmd("object.add", path=SINE, lane=0, start=3.0)
    cmd("automation.set_points", id=oid, param="speed",
        points=[{"t": 0, "v": 0}, {"t": 0.5, "v": 0}, {"t": 1.0, "v": 0}])
    origin = state(oid)
    frames = drag(oid, 1, [0.5, 0.5, 0.5], v=-12, end=False)
    check("slowed down: cropped by the neighbour at 3.0 s", abs(frames[-1][0] - 3.0) < 1e-6, frames[-1])
    frames = drag(oid, 1, [0.5], v=0, end=True)
    # new_gesture=True above opened a NEW gesture from the cropped state; replay inside ONE gesture
    cmd("edit.undo"); cmd("edit.undo")
    check("undo x2: origin", close(state(oid), origin), (state(oid), origin))
    for k, (v) in enumerate([-12, -12, 0]):
        cmd("automation.drag_point", id=oid, param="speed", index=1, t=0.5, v=v,
            new_gesture=(k == 0), end=(k == 2))
    check("one gesture slowed then put back: the length comes back whole",
          close(state(oid), origin), (state(oid), origin))

    # --- 4. the end stop, under the curve being drawn -------------------------------------------
    cmd("project.new")
    oid = cmd("object.add", path=SINE, lane=0, start=0.0)["id"]
    cmd("automation.set_points", id=oid, param="speed",
        points=[{"t": 0, "v": 0}, {"t": 1.0, "v": 12}, {"t": 1.5, "v": 0}])
    ts = [1.2 + 0.2 * k for k in range(20)]
    frames = drag(oid, 1, ts)
    past = [(t, f) for t, f in zip(ts, frames) if f[1][1][0] > f[0] + 1e-6]
    check("the point never sits past the end", not past, past[:2])
    d, pts = frames[-1]
    check("pushed far: held exactly at the end", abs(pts[1][0] - d) < 1e-6, frames[-1])
    held = [f for f in frames if abs(f[1][1][0] - f[0]) < 1e-6]
    check("once held it stays put (no hopping)",
          all(close(held[0], h) for h in held[1:]), held[:3])
    # a slow point pushed right: the length moves under the hand, the point stays on matter
    cmd("project.new")
    oid = cmd("object.add", path=SINE, lane=0, start=0.0)["id"]
    cmd("automation.set_points", id=oid, param="speed",
        points=[{"t": 0, "v": 0}, {"t": 1.0, "v": -12}])
    d0 = dur(oid)
    frames = drag(oid, 1, [2.0, 4.0, 6.0])
    check("slow point pushed far: held at the end", abs(frames[-1][1][1][0] - frames[-1][0]) < 1e-6, frames)
    check("slow point: never past the end", all(f[1][1][0] <= f[0] + 1e-6 for f in frames), frames)

    # --- 5. a gesture never closed does not haunt the next edit ---------------------------------
    cmd("project.new")
    oid = cmd("object.add", path=SINE, lane=0, start=0.0)["id"]
    cmd("automation.set_points", id=oid, param="speed",
        points=[{"t": 0, "v": 0}, {"t": 1.0, "v": 5}, {"t": 2.0, "v": 0}])
    drag(oid, 1, [1.3], end=False)
    cmd("automation.set_points", id=oid, param="speed",
        points=[{"t": 0, "v": 0}, {"t": 0.5, "v": -3}])
    pts = sp(oid)
    check("set_points after an open gesture: exactly what was asked",
          [(p["t"], p["v"]) for p in pts] == [(0, 0), (0.5, -3)], pts)

print("ALL PASS" if not fails else "FAILED: %d" % len(fails))
sys.exit(1 if fails else 0)
