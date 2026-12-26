#!/usr/bin/env python3
"""An object written TWICE in the file under one id, side by side in a group or on the timeline (seen in a real project), is
heard once, under both engines (2026-12-25).

    objekat --headless --api --no-recent --virtual-audio [--engine=rust] --socket=/tmp/ro.sock
    scenario_repeated_object.py /tmp/ro.sock
"""
import json, math, os, sys, tempfile
HERE = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient
from bridge_scenario_common import SR, _write24, read_wav, rms, db
TMP = tempfile.mkdtemp(prefix="repeated_"); SRC = os.path.join(TMP, "tone.wav"); fails = []
_write24(SRC, [0.2 * math.sin(2 * math.pi * 440 * i / SR) for i in range(SR * 2)])
def check(name, ok, detail=""):
    fails.append(name) if not ok else None; print("%s  %s   %s" % ("ok  " if ok else "FAIL", name, detail))
with ObjekatClient(sys.argv[1]) as c:
    c.send("app.set_dialog_policy", {"policy": "assume_yes"}); c.send("project.new")
    kids = [c.send("object.add", {"path": SRC, "lane": 0, "start": s})["id"] for s in (0.0, 3.0)]
    c.send("group.create", {"ids": kids}); c.send("object.add", {"path": SRC, "lane": 5, "start": 6.0})
    P = os.path.join(TMP, "p", "p.objekat"); os.makedirs(os.path.dirname(P)); c.send("project.save_as", {"path": P}); c.send("wait_idle", {"timeout_ms": 60000})
    def level(path, name):
        c.send("project.open", {"path": path}); c.send("wait_idle", {"timeout_ms": 60000}); out = os.path.join(TMP, name + ".wav")
        c.send("job.wait", {"id": c.send("export.run", {"path": out, "format": "wav", "bit_depth": 24, "start": 0, "end": 8})["job_id"]})
        x = read_wav(out)[0]; return [db(rms(x, t + .5, t + 1.5)) for t in (0.0, 3.0, 6.0)]
    once = level(P, "once")
    text = open(P, encoding="utf-8").read(); doc = json.loads(text[text.index("{"):]); items = doc["items"]
    def children(o): return next(v["children"] for v in ([o["kind"]] + [x for x in o["kind"].values() if isinstance(x, dict)]) if "children" in v)
    group = next(o for o in items if "children" in json.dumps(o["kind"])); lone = next(o for o in items if o is not group)
    children(group).append(children(group)[0]); items.append(lone)
    Q = os.path.join(TMP, "p", "q.objekat"); open(Q, "w", encoding="utf-8").write(json.dumps(doc)); twice = level(Q, "twice")
    for what, a, b in zip(("the repeated child of a group", "its neighbour", "the repeated object of the timeline"), once, twice):
        check("%s sounds as if written once" % what, a > -40 and abs(a - b) < .1, "%.2f dB, %.2f dB" % (a, b))
print("\n%d failed" % len(fails)); sys.exit(1 if fails else 0)
