#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""A comment selected ALONE answers the object keys (11 December 2026): ⌘L loops on its span, ↑ / ↓ adopt its
frame and move the time selection, ⌘C / ⌘V / ⌘D copy it.

    objekat.app/Contents/MacOS/objekat --headless --api --no-audio --no-recent --socket=/tmp/o.sock
    ./scenario_comment_as_object.py /tmp/o.sock
"""

import sys, os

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
c.send("project.new", {})
c.send("object.add", {"path": BIP, "lane": 0, "start": 0.0})   # some matter below, so the rows exist
c.send("object.add", {"path": BIP, "lane": 4, "start": 0.0})
cm = c.send("comment.create", {"from": 2.0, "to": 5.0, "lane": 2})
cid = cm["comment"]
check("comment created", cid is not None, cm)

def select_comment():
    c.send("selection.clear", {})
    c.send("marker.select", {"items": [{"comment": cid}]})

# ⌘L — the loop on the comment's span.
select_comment()
r = c.send("debug.loop_from_selection", {})
check("⌘L loops on the comment", r["enabled"] and r["region"] == [2.0, 5.0], r)

# ↑ / ↓ — the frame of the comment is adopted and walks.
select_comment()
r = c.send("timesel.step_lane", {"by": 1})
tsel = r.get("time_selection") or {}
check("↓ adopts the comment's frame and moves it", r.get("moved") is True and bool(tsel), r)
check("the frame keeps the comment's span, one row down",
      tsel.get("start") == 2 and tsel.get("end") == 5 and tsel.get("lanes") == [3], tsel)

# ⌘C / ⌘V and ⌘D.
select_comment()
r = c.send("clipboard.copy", {})
check("⌘C copies the comment", r["comments"] == 1, r)
n0 = len(c.send("comment.list", {})["comments"])
c.send("clipboard.paste", {})
check("⌘V lays a copy", len(c.send("comment.list", {})["comments"]) == n0 + 1)
select_comment()
c.send("object.duplicate", {})
check("⌘D lays a copy", len(c.send("comment.list", {})["comments"]) == n0 + 2)

print(f"{ok} OK, {ko} KO")
sys.exit(1 if ko else 0)
