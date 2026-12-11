#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""⌘R from the sound list, and several objects renamed at once (11 December 2026).

    objekat.app/Contents/MacOS/objekat --headless --api --no-audio --no-recent --socket=/tmp/o.sock
    ./scenario_rename_many.py /tmp/o.sock

Exit: 0 if everything passes.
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
c.send("app.set_dialog_policy", {"policy": "assume_no"})

# Three objects, laid out of time order on purpose: the numbering must follow the TIME, not the creation.
late = c.send("object.add", {"path": BIP, "lane": 0, "start": 4.0})["id"]
early = c.send("object.add", {"path": BIP, "lane": 2, "start": 0.0})["id"]
mid_hi = c.send("object.add", {"path": BIP, "lane": 1, "start": 2.0})["id"]
mid_lo = c.send("object.add", {"path": BIP, "lane": 3, "start": 2.0})["id"]

def name(i):
    return c.send("object.get", {"id": i})["name"]

# ⌘R on ONE object while the sound list holds the keyboard: the field opens in the LIST, not on the block.
c.send("selection.set", {"ids": [early]})
r = c.send("debug.rename_shortcut", {"claim": "sound_list"})
check("list ⌘R → target object", r["target"] == "object" and r["id"] == early, r)
check("list ⌘R → field in the list", r["renaming_list"] == early and r["renaming_id"] is None, r)
r = c.send("debug.rename_shortcut", {})
check("timeline ⌘R → field on the block", r["renaming_id"] == early and r["renaming_list"] is None, r)

# ⌘R on SEVERAL objects: the route says so, the alert is answered "no" → nothing renamed.
before = [name(i) for i in (late, early, mid_hi, mid_lo)]
c.send("selection.set", {"ids": [late, early, mid_hi, mid_lo]})
r = c.send("debug.rename_shortcut", {})
check("several → target objects", r["target"] == "objects" and len(r["ids"]) == 4, r)
check("alert cancelled → nothing renamed", [name(i) for i in (late, early, mid_hi, mid_lo)] == before)
r = c.send("debug.rename_shortcut", {"claim": "sound_list"})
check("several from the list → target objects", r["target"] == "objects", r)

# Answered "yes" (the suggested name): numbered in time order.
c.send("app.set_dialog_policy", {"policy": "assume_yes"})
c.send("debug.rename_shortcut", {})
base = name(early).rsplit(" ", 1)[0]
check("alert OK → numbered in time order",
      [name(i) for i in (early, mid_hi, mid_lo, late)] == [f"{base} {n}" for n in (1, 2, 3, 4)],
      [name(i) for i in (early, mid_hi, mid_lo, late)])

# The machine's door: a typed name, one undo point for the lot.
r = c.send("object.rename_many", {"ids": [late, early, mid_hi, mid_lo], "name": "Kick"})
check("rename_many order", r["ids"] == [early, mid_hi, mid_lo, late], r)
check("rename_many names", r["names"] == ["Kick 1", "Kick 2", "Kick 3", "Kick 4"], r)
c.send("edit.undo", {})
check("one undo point for the batch",
      [name(i) for i in (early, mid_hi, mid_lo, late)] == [f"{base} {n}" for n in (1, 2, 3, 4)],
      [name(i) for i in (early, mid_hi, mid_lo, late)])
r = c.send("object.rename_many", {"ids": [late, early], "name": "   "})
check("empty name → nothing", r["ids"] == [], r)

print(f"{ok} OK, {ko} KO")
sys.exit(1 if ko else 0)
