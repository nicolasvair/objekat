#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Réunir — insert / delete / duplicate time WITHOUT cutting the groups the zone crosses.

    objekat.app/Contents/MacOS/objekat --headless --api --no-audio --no-recent --socket=/tmp/o.sock
    ./scenario_time_join.py /tmp/o.sock

`join_groups: true` on timesel.insert_time / ripple_delete / duplicate_time: the group keeps its id,
no second group appears, its window grows/shrinks, its children move inside, nested groups too, no
FX link is made for the group. `join_groups` absent headless = refused, nothing done.
"""
import math, os, struct, sys, tempfile, wave
HERE = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient, ObjekatError

SOCK = sys.argv[1]; fails = []
def check(label, ok, detail=""):
    print(("ok    " if ok else "FAIL  ") + label + ("" if ok else "  " + detail))
    if not ok: fails.append(label)
def ap(a, b, eps=1e-6): return abs(a - b) < eps

ROOT = tempfile.mkdtemp(prefix="join_"); TONE = os.path.join(ROOT, "tone.wav")
with wave.open(TONE, "wb") as w:
    w.setnchannels(1); w.setsampwidth(2); w.setframerate(44100)
    w.writeframes(b"".join(struct.pack("<h", int(8000 * math.sin(2 * math.pi * 220 * n / 44100)))
                           for n in range(44100 * 20)))

with ObjekatClient(SOCK) as c:
    def cmd(n, **p): return c.send(n, p or None)
    def objs(): return {o["id"]: o for o in cmd("object.list")["objects"]}
    def add(s, d, lane): return cmd("object.add", path=TONE, lane=lane, start=s, duration=d)["id"]
    def groups(): return [o for o in objs().values() if o["kind"] == "group"]
    def kids(gid): return sorted((round(o["start"], 6), round(o["duration"], 6))
                                 for o in objs().values() if o["parent"] == gid)
    def links(): return cmd("fxlink.list")["count"]

    def fixture():
        """G = [2, 9] on lane 0 holding a=[2,4] lane 0, b=[3,9] lane 1 ; after=[12,13] lane 1 top level.
        G carries a built-in plugin (an FX link would appear if it were copied)."""
        cmd("project.new")
        a = add(2.0, 2.0, 0); b = add(3.0, 6.0, 1); after = add(12.0, 1.0, 2)
        g = cmd("group.create", ids=[a, b])["id"]
        cmd("group.expand", id=g, expanded=True)
        cmd("plugin.add", host=g, identifier="reverb", format="TracktionInternal")
        cmd("wait_idle", timeout_ms=5000)
        return g, a, b, after

    # ── 1. insert time, joined ──────────────────────────────────────────────────────────────
    g, a, b, after = fixture()
    cmd("timesel.set", start=5.0, end=7.0, from_ruler=True)
    res = cmd("timesel.insert_time", join_groups=True)
    gs = groups()
    check("1: still ONE group, same id", len(gs) == 1 and gs[0]["id"] == g, str([x["id"] for x in gs]))
    check("1: the group grew by 2", ap(objs()[g]["start"], 2.0) and ap(objs()[g]["duration"], 9.0),
          str((objs()[g]["start"], objs()[g]["duration"])))
    check("1: b cut at 5, right half after the blank",
          kids(g) == [(2.0, 2.0), (3.0, 2.0), (7.0, 4.0)], str(kids(g)))
    check("1: the object after slid", ap(objs()[after]["start"], 14.0), str(objs()[after]["start"]))
    check("1: reported as joined", g in res.get("joined", []), str(res))
    check("1: no FX link for the group", links() <= 1, str(cmd("fxlink.list")))
    cmd("edit.undo")
    check("1: one undo gives it back", kids(g) == [(2.0, 2.0), (3.0, 6.0)] and ap(objs()[g]["duration"], 7.0),
          str(kids(g)))

    # ── 2. insert time, keep cut (as before) ───────────────────────────────────────────────
    cmd("timesel.set", start=5.0, end=7.0, from_ruler=True)
    cmd("timesel.insert_time", join_groups=False)
    check("2: keep cut gives two groups", len(groups()) == 2, str(len(groups())))
    cmd("edit.undo")

    # ── 3. headless with no answer: refused, untouched ────────────────────────────────────
    cmd("timesel.set", start=5.0, end=7.0, from_ruler=True)
    before = kids(g)
    try: cmd("timesel.insert_time"); refused = False
    except ObjekatError as e: refused = e.code == "invalid_state"
    check("3: no answer headless = refused, nothing done", refused and kids(g) == before and len(groups()) == 1, str(kids(g)))

    # ── 4. delete time, joined ──────────────────────────────────────────────────────────────
    g, a, b, after = fixture()
    cmd("timesel.set", start=5.0, end=7.0, from_ruler=True)
    cmd("timesel.ripple_delete", join_groups=True)
    gs = groups()
    check("4: still ONE group, same id", len(gs) == 1 and gs[0]["id"] == g, str(len(gs)))
    check("4: the group shrank by 2", ap(objs()[g]["start"], 2.0) and ap(objs()[g]["duration"], 5.0),
          str((objs()[g]["start"], objs()[g]["duration"])))
    check("4: b lost [5,7] and closed up", kids(g) == [(2.0, 2.0), (3.0, 2.0), (5.0, 2.0)], str(kids(g)))
    check("4: the object after came back", ap(objs()[after]["start"], 10.0), str(objs()[after]["start"]))
    cmd("edit.undo")
    check("4: one undo gives it back", kids(g) == [(2.0, 2.0), (3.0, 6.0)], str(kids(g)))

    # ── 5. duplicate zone, joined: the zone [4,6] copied inside G ─────────────────────────────
    g, a, b, after = fixture()
    links0 = links()
    cmd("timesel.set", start=4.0, end=6.0, from_ruler=True)
    cmd("timesel.duplicate_time", join_groups=True)
    gs = groups()
    check("5: still ONE group, same id", len(gs) == 1 and gs[0]["id"] == g, str(len(gs)))
    check("5: the group grew by 2", ap(objs()[g]["duration"], 9.0), str(objs()[g]["duration"]))
    # b=[3,9] cut at 6: [3,6] stays, copy of [4,6] at [6,8], right half [6,9]→[8,11]
    check("5: copy of b's zone laid in the blank, the rest pushed",
          kids(g) == [(2.0, 2.0), (3.0, 3.0), (6.0, 2.0), (8.0, 3.0)], str(kids(g)))
    check("5: the object after slid", ap(objs()[after]["start"], 14.0), str(objs()[after]["start"]))
    check("5: the group's plugin made no FX link", links() == links0, "%d → %d" % (links0, links()))
    ts = cmd("selection.get").get("time_selection") or {}
    check("5: the copy is selected", ap(ts.get("start", -1), 6.0) and ap(ts.get("end", -1), 8.0), str(ts))
    cmd("edit.undo")
    check("5: one undo gives it back", kids(g) == [(2.0, 2.0), (3.0, 6.0)] and len(groups()) == 1, str(kids(g)))

    # ── 6. nested: G ⊃ H, both straddle the instant ──────────────────────────────────────────
    cmd("project.new")
    x = add(2.0, 6.0, 0); y = add(2.0, 6.0, 1)
    h = cmd("group.create", ids=[x])["id"]
    g = cmd("group.create", ids=[h, y])["id"]
    cmd("group.expand", id=g, expanded=True); cmd("group.expand", id=h, expanded=True)
    cmd("wait_idle", timeout_ms=5000)
    cmd("timesel.set", start=4.0, end=5.0, from_ruler=True)
    res = cmd("timesel.insert_time", join_groups=True)
    gs = groups()
    check("6: still two groups (G and H), ids kept", sorted(x["id"] for x in gs) == sorted([g, h]), str(len(gs)))
    check("6: H grew too", ap(objs()[h]["duration"], 7.0), str(objs()[h]["duration"]))
    check("6: x inside H cut and pushed", kids(h) == [(2.0, 2.0), (5.0, 4.0)], str(kids(h)))
    check("6: both reported joined", set([g, h]) <= set(res.get("joined", [])), str(res))
    cmd("edit.undo")
    cmd("timesel.set", start=4.0, end=5.0, from_ruler=True)
    cmd("timesel.duplicate_time", join_groups=True)
    check("6: duplicate nested: still G and H", sorted(x["id"] for x in groups()) == sorted([g, h]), str(len(groups())))
    check("6: copy of x's zone inside H", kids(h) == [(2.0, 3.0), (5.0, 1.0), (6.0, 3.0)], str(kids(h)))

    # ── 7. what the zone holds WHOLE is copied under ids of its own, at every depth ─
    cmd("project.new")
    x = add(2.0, 1.0, 0); y = add(4.0, 1.0, 1); aux = cmd("aux.create", start=4.0, end=5.5, lane=2)["id"]
    z = add(4.0, 1.0, 3); h = cmd("group.create", ids=[z])["id"]
    w = add(5.0, 1.0, 4); g = cmd("group.create", ids=[x, y, aux, h, w])["id"]
    cmd("send.create", id=y, aux=aux)
    cmd("group.expand", id=g, expanded=True); cmd("group.expand", id=h, expanded=True); cmd("wait_idle", timeout_ms=5000)
    cmd("timesel.set", start=4.0, end=6.0, from_ruler=True)
    cmd("timesel.duplicate_time", join_groups=True)
    every = cmd("object.list")["objects"]; ids = [o["id"] for o in every]
    check("7: every id is unique", len(ids) == len(set(ids)), str(ids))
    check("7: the whole clips, the aux and the sub-group are doubled",
          len([o for o in every if o.get("parent") == g]) == 9, str(len(ids)))
    copy = [o["id"] for o in every if o["kind"] == "clip" and o.get("parent") == g and ap(o["start"], 6.0)]
    check("7: one copy of y in the blank", len(copy) == 1, str(copy))
    aux2 = [o["id"] for o in every if o["kind"] == "aux" and o["id"] != aux]
    fed = [s["aux"] for s in cmd("send.list", id=copy[0])["sends"]] if copy else []
    check("7: the copy feeds the copied aux", len(aux2) == 1 and fed == aux2, str(fed))

print("\n%d failure(s)" % len(fails)); sys.exit(1 if fails else 0)
