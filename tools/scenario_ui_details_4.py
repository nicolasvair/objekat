#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Lot fix/ui-details-4 (12 December 2026): what of it a headless instance can reach.

    objekat.app/Contents/MacOS/objekat --headless --api --no-audio --no-recent --socket=/tmp/o.sock
    ./scenario_ui_details_4.py /tmp/o.sock
"""

import os, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient

SOCK = sys.argv[1]
BIP = os.path.join(HERE, "fixtures", "bip.wav")
ROOT = tempfile.mkdtemp(prefix="objk-ui4-", dir="/tmp")
ok, ko = 0, 0


def check(label, cond, detail=""):
    global ok, ko
    if cond:
        ok += 1
        print(f"  OK  {label}")
    else:
        ko += 1
        print(f"  KO  {label}  {detail}")


def section(title):
    print("\n── %s " % title + "─" * max(0, 70 - len(title)))


client = ObjekatClient(SOCK)
client.connect()


def cmd(_name, **params):
    return client.send(_name, params or None)


def settle():
    cmd("wait_idle", timeout_ms=30000)


def defs():
    return {d["id"]: d for d in cmd("consolidate.list")["definitions"]}


# ── 2 — the green ✓ forces the re-bake ──────────────────────────────────────────────────────
section("2 — consolidate.edit_commit force: re-bakes an unchanged content")
proj = os.path.join(ROOT, "p2"); os.makedirs(proj, exist_ok=True)
cmd("project.new")
cmd("project.save_as", path=os.path.join(proj, "p.objekat"))
solo = cmd("object.add", path=BIP, lane=0, start=0.0)["id"]
r = cmd("consolidate.make", id=solo); cmd("job.wait", id=r["job_id"], timeout_ms=60000); settle()
d = next(iter(defs()))
rev0 = defs()[d]["revision"]
cmd("consolidate.edit_begin", placement=solo); settle()
r = cmd("consolidate.edit_commit")
if r.get("job_id"): cmd("job.wait", id=r["job_id"], timeout_ms=60000)
settle()
check("no change, no force: nothing re-baked", defs()[d]["revision"] == rev0, str(defs()[d]))
cmd("consolidate.edit_begin", placement=solo); settle()
r = cmd("consolidate.edit_commit", force=True)
if r.get("job_id"): cmd("job.wait", id=r["job_id"], timeout_ms=60000)
settle()
check("no change, force: re-baked (revision + 1)", defs()[d]["revision"] == rev0 + 1, str(defs()[d]))
check("the session is closed", cmd("consolidate.state").get("editing") in (False, None))



# ── 5 — an overlap trims a group's WINDOW, never its children ──────────────────────────────
def walk(items):
    for o in items:
        yield o
        if o.get("kind", {}).get("type") == "group":
            yield from walk(o["kind"].get("children", []))


def find(oid):
    return next((o for o in walk(cmd("project.get_state")["items"]) if o["id"] == oid), None)


def children(oid):
    return find(oid)["kind"]["children"]


section("5 — trimming group A onto group B: B's window moves, its children stay")
cmd("project.new")
a1 = cmd("object.add", path=BIP, lane=0, start=0.0)["id"]
b1 = cmd("object.add", path=BIP, lane=0, start=1.0)["id"]
b2 = cmd("object.add", path=BIP, lane=1, start=1.0)["id"]
ga = cmd("group.create", ids=[a1])["id"]
gb = cmd("group.create", ids=[b1, b2])["id"]
settle()
b_kids0 = sorted((c["startTime"], c["duration"]) for c in children(gb))
b0 = find(gb)
cmd("debug.trim_drop", id=ga, edge="end", dt=0.8)   # A: 0…0.4 → 0…1.2, over B's head (1.0…1.4)
settle()
bA = find(gb)
check("B's start waits behind A's new end", abs(bA["startTime"] - 1.2) < 1e-6, str(bA["startTime"]))
check("B keeps its end", abs(bA["startTime"] + bA["duration"] - (b0["startTime"] + b0["duration"])) < 1e-6)
check("B's children are untouched (none cut, same starts and lengths)",
      sorted((c["startTime"], c["duration"]) for c in children(gb)) == b_kids0,
      str(children(gb)))
cmd("debug.trim_drop", id=ga, edge="end", dt=-0.8)  # A back
cmd("debug.trim_drop", id=gb, edge="start", dt=-0.2)  # B's edge pulled back over its own matter
settle()
bB = find(gb)
check("pulling B's edge back gives the matter back (no hole)",
      abs(bB["startTime"] - 1.0) < 1e-6 and sorted((c["startTime"], c["duration"]) for c in children(gb)) == b_kids0,
      str((bB["startTime"], children(gb))))


# ── 7 — a comment answers a time selection like an object ───────────────────────────────────
def comments():
    return cmd("comment.list")["comments"]


def box(c):
    return (round(c["start"], 6), round(c["duration"], 6))


section("7a — grouping a time selection takes the comments in, cut at the bounds")
cmd("project.new")
cmd("object.add", path=BIP, lane=0, start=1.0)
inside = cmd("comment.create", **{"from": 1.2, "to": 1.8, "lane": 0, "text": "in"})["comment"]
half = cmd("comment.create", **{"from": 2.5, "to": 3.5, "lane": 0, "text": "half"})["comment"]
other = cmd("comment.create", **{"from": 1.2, "to": 1.8, "lane": 3, "text": "other row"})["comment"]
cmd("timesel.set", start=1.0, end=3.0, lanes=[0])
r = cmd("timesel.group")
g = next(o["id"] for o in cmd("project.get_state")["items"] if o.get("kind", {}).get("type") == "group")
cs = {c["id"]: c for c in comments()}
check("the comment wholly inside enters the new group", cs[inside]["parent"] == g, str(cs[inside]))
check("the half comment is cut at the bound: its left piece in the group",
      cs[half]["parent"] == g and box(cs[half]) == (2.5, 0.5), str(cs[half]))
rest = [c for c in comments() if c["text"] == "half" and c["id"] != half]
check("…its right piece stays on the timeline, same text", len(rest) == 1 and rest[0]["parent"] is None
      and box(rest[0]) == (3.0, 0.5), str(rest))
check("a comment on another row stays out", cs[other]["parent"] is None, str(cs[other]))
cmd("edit.undo")
check("one undo gives the comments back whole",
      sorted(box(c) for c in comments() if c["text"] == "half") == [(2.5, 1.0)]
      and all(c["parent"] is None for c in comments()), str(comments()))

section("7b — deleting a time selection cuts the comments like objects")
cmd("project.new")
cmd("object.add", path=BIP, lane=0, start=0.0)
whole = cmd("comment.create", **{"from": 2.2, "to": 2.8, "lane": 0, "text": "whole"})["comment"]
tail = cmd("comment.create", **{"from": 1.0, "to": 2.5, "lane": 1, "text": "tail"})["comment"]
head = cmd("comment.create", **{"from": 2.5, "to": 4.0, "lane": 2, "text": "head"})["comment"]
round_ = cmd("comment.create", **{"from": 1.0, "to": 4.0, "lane": 3, "text": "round"})["comment"]
cmd("timesel.set", start=2.0, end=3.0, lanes=[0, 1, 2, 3])
cmd("timesel.delete")
cs = {c["id"]: c for c in comments()}
check("wholly inside: gone", whole not in cs)
check("over the end: the end cropped", tail in cs and box(cs[tail]) == (1.0, 1.0), str(cs.get(tail)))
check("over the start: the start cropped (it begins after the zone)",
      head in cs and box(cs[head]) == (3.0, 1.0), str(cs.get(head)))
pieces = sorted(box(c) for c in comments() if c["text"] == "round")
check("round the zone: split in two", pieces == [(1.0, 1.0), (3.0, 1.0)], str(pieces))
cmd("edit.undo")
check("one undo gives them back", len(comments()) == 4, str(comments()))

section("7c — copying / moving a zone takes the part of a comment inside it")
cmd("project.new")
cmd("object.add", path=BIP, lane=0, start=0.0)
cc = cmd("comment.create", **{"from": 1.0, "to": 3.0, "lane": 1, "text": "long"})["comment"]
cmd("timesel.set", start=2.0, end=4.0, lanes=[1])
r = cmd("timesel.copy")
cmd("timesel.set", start=6.0, end=6.5, lanes=[1])
cmd("clipboard.paste")
pasted = [c for c in comments() if c["id"] != cc]
check("the copy takes only the part inside the zone", len(pasted) == 1 and abs(pasted[0]["duration"] - 1.0) < 1e-6,
      str(pasted))
cmd("project.new")
cmd("object.add", path=BIP, lane=0, start=0.0)
cc = cmd("comment.create", **{"from": 1.0, "to": 3.0, "lane": 1, "text": "long"})["comment"]
cmd("timesel.set", start=2.0, end=4.0, lanes=[1])
cmd("debug.timesel_translate", dt=2.0)
pieces = sorted(box(c) for c in comments())
check("moving the zone carries the part inside, the part outside stays",
      pieces == [(1.0, 1.0), (4.0, 1.0)], str(pieces))

print(f"\n{ok} OK, {ko} KO")
sys.exit(1 if ko else 0)
