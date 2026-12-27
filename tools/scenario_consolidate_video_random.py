#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Random gestures on a consolidated object with an image (M-VID-08), beside a plain picture taken as the truth.

    ./scenario_consolidate_video_random.py /tmp/v.sock /path/to/scratch [seed]

The same video is laid twice: once as a plain picture, once in a consolidated object. Every gesture is made on
both; the image of the second must be the first's, at the same instant of the file, at every step. Then everything
is undone: the project file is the one from before the gestures; and redone: the one from after.

Exit: 0 if every assertion passes, 1 otherwise.
"""
import json, os, random, sys
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from video_scenario_common import *  # noqa

if len(sys.argv) < 3:
    print(__doc__); sys.exit(2)
SOCK, SCRATCH = sys.argv[1], sys.argv[2]
SEED = int(sys.argv[3]) if len(sys.argv) > 3 else random.randrange(10 ** 6)
rng = random.Random(SEED)
FX = make_fixtures(os.path.join(SCRATCH, "fx"))
K = Checker(); check = K.check
GAP = 200.0          # the consolidated one, this much later

with ObjekatClient(SOCK) as c:
    S = c.send
    path = new_saved_project(c, os.path.join(SCRATCH, "cvr%d" % SEED), "r")
    r = S("video.import", {"path": os.path.join(FX, "silent.mp4"), "start": 5.0, "lane": 0})
    S("wait_idle", {"timeout_ms": 5000})
    plain = r["id"]
    g = S("video.import", {"path": os.path.join(FX, "aac_mp4.mp4"), "start": 5.0 + GAP, "lane": 0})["id"]
    S("wait_idle", {"timeout_ms": 5000})
    S("job.wait", {"id": S("consolidate.make", {"id": g})["job_id"], "timeout_ms": 60000})
    S("wait_idle", {"timeout_ms": 5000})
    pairs = [(plain, g)]

    def content():
        S("project.save"); d = json.load(open(path))
        for k in ("viewport", "leftPanel", "savedAt"): d.pop(k, None)
        def walk(o):
            if isinstance(o, dict): return {k: walk(v) for k, v in o.items() if k not in ("automationTouchOrder",)}
            if isinstance(o, list): return [walk(v) for v in o]
            return o
        return walk(d.get("items", d))

    def diff(a, b, at=""):
        """The first places where two contents differ, to say it in the failure."""
        if isinstance(a, dict) and isinstance(b, dict):
            return [d for k in sorted(set(a) | set(b)) for d in diff(a.get(k, "-"), b.get(k, "-"), at + "." + k)]
        if isinstance(a, list) and isinstance(b, list) and len(a) == len(b):
            return [d for i, (x, y) in enumerate(zip(a, b)) for d in diff(x, y, "%s[%d]" % (at, i))]
        return [] if a == b else ["%s: %s -> %s" % (at, str(a)[:120], str(b)[:120])]

    def row(oid): return S("object.get", {"id": oid})

    start_file, depth0 = content(), S("perf.census")["undo_depth"]
    wrong, done = [], []
    for step in range(60):
        if S("perf.census")["undo_depth"] > 44: break      # the stack keeps 50 steps
        a, b = rng.choice(pairs)
        o = row(a); at, dur = o["start"], o["duration"]
        what = rng.choice(["move", "trim", "speed", "reverse", "split", "fade", "mute"])
        if what == "move":
            d = round(rng.uniform(-2, 2), 3)
            if at + d < 0: continue
            S("object.move", {"id": a, "start": at + d, "lane": o["lane"]}); S("object.move", {"id": b, "start": at + d + GAP, "lane": o["lane"]})
        elif what == "trim":
            if dur < 0.5: continue
            d = round(dur * rng.uniform(0.6, 0.95), 3)
            for x in (a, b): S("object.set_duration", {"id": x, "duration": d})
        elif what == "speed":
            v = rng.choice([0.5, 0.75, 1.0, 1.5, 2.0])
            for x in (a, b): S("object.set_speed", {"id": x, "ratio": v})
        elif what == "reverse":
            v = rng.random() < 0.5
            for x in (a, b): S("object.set_reversed", {"id": x, "reversed": v})
        elif what == "fade":
            v = round(dur * rng.uniform(0, 0.4), 3)
            for x in (a, b): S("object.set_fade", {"id": x, "in": v, "out": v})
        elif what == "mute":
            v = rng.random() < 0.3
            for x in (a, b): S("object.set_mute", {"ids": [x], "muted": v})
        elif what == "split":
            if dur < 1 or len(pairs) > 6: continue
            t = round(at + dur * rng.uniform(0.2, 0.8), 3)
            before = {x["id"] for x in S("object.list")["objects"]}
            S("object.split_at", {"seconds": t, "ids": [a]}); S("object.split_at", {"seconds": t + GAP, "ids": [b]})
            born = [x for x in S("object.list")["objects"] if x["id"] not in before]
            left = [x for x in born if x["start"] < 100]; right = [x for x in born if x["start"] >= 100]
            if len(left) == len(right) == 1: pairs.append((left[0]["id"], right[0]["id"]))
        done.append(what)
        S("wait_idle", {"timeout_ms": 3000})
        for _ in range(3):
            t = rng.uniform(0, 25)
            x, y = (S("video.layers", {"t": u})["layers"] for u in (t, t + GAP))
            same = len(x) == len(y) and all(abs(p["source_time"] - q["source_time"]) < 2e-3 and abs(p["opacity"] - q["opacity"]) < 1e-3
                                            for p, q in zip(x, y))
            if not same: wrong.append((step, what, round(t, 3), [(p["source_time"], p["opacity"]) for p in x], [(p["source_time"], p["opacity"]) for p in y]))
    check("seed %d, %d gestures: the same image as the plain picture at every step" % (SEED, len(done)), not wrong, str(wrong[:2]))
    end_file = content()
    # Counted by the stack itself: a point that changed nothing is dropped on the way.
    n = 0
    while S("perf.census")["undo_depth"] > depth0: S("edit.undo"); n += 1
    S("wait_idle", {"timeout_ms": 5000})
    check("all undone (%d steps): the file from before" % n, not (d := diff(start_file, content())), str(d[:6]))
    for _ in range(n): S("edit.redo")
    S("wait_idle", {"timeout_ms": 5000})
    check("all redone: the file from after", not (d := diff(end_file, content())), str(d[:6]))
sys.exit(K.finish())
