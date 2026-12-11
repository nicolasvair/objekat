#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""A group copied in one tab and pasted in another at 60 s: its CONTENT lands at 60 s too, in the model AND in
the engine (an export re-read at RMS) — reported on 11 December 2026 as « the group at 1 min, its content at 0 »,
not reproduced on main 6cebbbf3; kept as a regression guard. Plain and nested groups.

    objekat.app/Contents/MacOS/objekat --headless --api --no-audio --no-recent --socket=/tmp/o.sock
    ./scenario_cross_paste_group_offset.py /tmp/o.sock
"""

import sys, os, wave, struct, math, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient

SOCK = sys.argv[1]
BIP = os.path.join(HERE, "fixtures", "bip.wav")
ok, ko = 0, 0


def check(label, cond, detail=""):
    global ok, ko
    if cond:
        ok += 1
        print(f"  OK  {label}")
    else:
        ko += 1
        print(f"  KO  {label}  {detail}")


c = ObjekatClient(SOCK).__enter__()
c.send("app.set_dialog_policy", {"policy": "assume_yes"})
c.send("project.new", {})
tab1 = c.send("tab.list", {})["tabs"][0]["id"]
c.send("tab.new", {})
tab2 = [t["id"] for t in c.send("tab.list", {})["tabs"] if t["id"] != tab1][0]
c.send("tab.select", {"id": tab2})
a = c.send("object.add", {"path": BIP, "lane": 0, "start": 0.0})["id"]
b = c.send("object.add", {"path": BIP, "lane": 1, "start": 0.5})["id"]
d = c.send("object.add", {"path": BIP, "lane": 2, "start": 0.2})["id"]
inner = c.send("group.create", {"ids": [a, b]})["id"]
outer = c.send("group.create", {"ids": [inner, d]})["id"]
c.send("selection.set", {"ids": [outer]})
c.send("clipboard.copy", {})
c.send("tab.select", {"id": tab1})
c.send("transport.seek", {"seconds": 60.0})
gid = c.send("clipboard.paste", {})["ids"][0]

starts = []
def walk(i):
    o = c.send("object.get", {"id": i})
    if o["kind"] == "group":
        c.send("group.expand", {"id": i, "expanded": True})
        for x in c.send("object.list", {})["objects"]:
            if x.get("parent") == i:
                walk(x["id"])
    else:
        starts.append(o["start"])
walk(gid)
check("the pasted group starts at 60 s", c.send("object.get", {"id": gid})["start"] == 60)
check("its content follows it (60, 60.5, 60.2)", sorted(starts) == [60, 60.2, 60.5], starts)

out = os.path.join(tempfile.mkdtemp(), "xp.wav")
j = c.send("export.run", {"format": "wav", "sample_rate": 44100, "bit_depth": 16, "dithering": False,
                          "start": 0.0, "end": 61.5, "path": out})
c.send("job.wait", {"id": j["job_id"], "timeout_ms": 120000})
w = wave.open(out)
sr, ch = w.getframerate(), w.getnchannels()
s = struct.unpack("<%dh" % (w.getnframes() * ch), w.readframes(w.getnframes()))
def rms(t0, t1):
    seg = s[int(t0 * sr) * ch:int(t1 * sr) * ch]
    return math.sqrt(sum(x * x for x in seg) / max(1, len(seg)))
check("the engine plays nothing at 0 s", rms(0, 1.5) < 1, rms(0, 1.5))
check("…and the content at 60 s", rms(60, 61.5) > 100, rms(60, 61.5))

print(f"{ok} OK, {ko} KO")
sys.exit(1 if ko else 0)
