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

print(f"\n{ok} OK, {ko} KO")
sys.exit(1 if ko else 0)
