#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Réunir on AUXES — insert / delete / duplicate time without cutting the aux the zone crosses.

    objekat.app/Contents/MacOS/objekat --headless --api --no-audio --no-recent --socket=/tmp/o.sock
    ./scenario_time_join_aux.py /tmp/o.sock

An aux has no content: joined, its WINDOW alone follows (grows by the blank, shrinks by the hole),
it keeps its id and its senders, and a duplicated zone gives no copy of it. Same inside a joined
group. `join_groups: false` still cuts it in two, as before.
"""
import math, os, struct, sys, tempfile, wave
HERE = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient

SOCK = sys.argv[1]; fails = []
def check(label, ok, detail=""):
    print(("ok    " if ok else "FAIL  ") + label + ("" if ok else "  " + detail))
    if not ok: fails.append(label)
def ap(a, b, eps=1e-6): return abs(a - b) < eps

ROOT = tempfile.mkdtemp(prefix="joinaux_"); TONE = os.path.join(ROOT, "tone.wav")
with wave.open(TONE, "wb") as w:
    w.setnchannels(1); w.setsampwidth(2); w.setframerate(44100)
    w.writeframes(b"".join(struct.pack("<h", int(8000 * math.sin(2 * math.pi * 220 * n / 44100)))
                           for n in range(44100 * 20)))

with ObjekatClient(SOCK) as c:
    def cmd(n, **p): return c.send(n, p or None)
    def objs(): return {o["id"]: o for o in cmd("object.list")["objects"]}
    def add(s, d, lane): return cmd("object.add", path=TONE, lane=lane, start=s, duration=d)["id"]
    def auxes(): return sorted(((round(o["start"], 6), round(o["duration"], 6)), o["id"])
                               for o in objs().values() if o["kind"] == "aux")
    def windows(): return [w for w, _ in auxes()]
    def sends_to(src, aux): return aux in str(cmd("send.list", id=src))

    def fixture():
        """src=[0,12] lane 0 sends to X=[2,9] lane 1 ; after=[14,15] lane 2."""
        cmd("project.new")
        src = add(0.0, 12.0, 0)
        x = cmd("aux.create", start=2.0, end=9.0, lane=1)["id"]
        after = add(14.0, 1.0, 2)
        cmd("send.create", id=src, aux=x)
        cmd("wait_idle", timeout_ms=5000)
        return src, x, after

    # ── 1. insert time, joined ──────────────────────────────────────────────────────────────
    src, x, after = fixture()
    check("0: the send exists", sends_to(src, x), str(cmd("send.list", id=src)))
    cmd("timesel.set", start=5.0, end=7.0, from_ruler=True)
    res = cmd("timesel.insert_time", join_groups=True)
    check("1: still ONE aux, same id", [i for _, i in auxes()] == [x], str(auxes()))
    check("1: the aux grew by 2", windows() == [(2.0, 9.0)], str(windows()))
    check("1: the object after slid", ap(objs()[after]["start"], 16.0), str(objs()[after]["start"]))
    check("1: reported as joined", x in res.get("joined", []), str(res))
    check("1: the send still reaches it", sends_to(src, x), str(cmd("send.list", id=src)))
    cmd("edit.undo")
    check("1: one undo gives it back", windows() == [(2.0, 7.0)], str(windows()))

    # ── 2. insert time, keep cut (as before) ───────────────────────────────────────────────
    cmd("timesel.set", start=5.0, end=7.0, from_ruler=True)
    cmd("timesel.insert_time", join_groups=False)
    check("2: keep cut gives two auxes", windows() == [(2.0, 3.0), (7.0, 4.0)], str(windows()))
    cmd("edit.undo")

    # ── 3. delete time, joined ──────────────────────────────────────────────────────────────
    cmd("timesel.set", start=4.0, end=6.0, from_ruler=True)
    cmd("timesel.ripple_delete", join_groups=True)
    check("3: still ONE aux, same id", [i for _, i in auxes()] == [x], str(auxes()))
    check("3: the aux shrank by 2", windows() == [(2.0, 5.0)], str(windows()))
    check("3: the object after came back", ap(objs()[after]["start"], 12.0), str(objs()[after]["start"]))
    cmd("edit.undo")
    check("3: one undo gives it back", windows() == [(2.0, 7.0)], str(windows()))

    # ── 4. duplicate zone, joined: no copy of the aux, it plays on ──────────────────────────
    cmd("timesel.set", start=4.0, end=6.0, from_ruler=True)
    cmd("timesel.duplicate_time", join_groups=True)
    check("4: still ONE aux, same id", [i for _, i in auxes()] == [x], str(auxes()))
    check("4: the aux grew by the zone", windows() == [(2.0, 9.0)], str(windows()))
    check("4: the object after slid", ap(objs()[after]["start"], 16.0), str(objs()[after]["start"]))
    cmd("edit.undo")
    check("4: one undo gives it back", windows() == [(2.0, 7.0)], str(windows()))

    # ── 5. an aux INSIDE a joined group follows the group ───────────────────────────────────
    cmd("project.new")
    a = add(2.0, 7.0, 0)
    x = cmd("aux.create", start=2.0, end=9.0, lane=1)["id"]
    g = cmd("group.create", ids=[a, x])["id"]
    cmd("group.expand", id=g, expanded=True)
    cmd("wait_idle", timeout_ms=5000)
    check("5: the aux is in the group", objs()[x]["parent"] == g, str(objs()[x]))
    cmd("timesel.set", start=5.0, end=7.0, from_ruler=True)
    cmd("timesel.insert_time", join_groups=True)
    check("5: insert: one aux, grown, still in G", windows() == [(2.0, 9.0)] and objs()[x]["parent"] == g,
          str(auxes()))
    check("5: the group grew too", ap(objs()[g]["duration"], 9.0), str(objs()[g]["duration"]))
    cmd("edit.undo")
    cmd("timesel.set", start=4.0, end=6.0, from_ruler=True)
    cmd("timesel.ripple_delete", join_groups=True)
    check("5: delete: one aux, shrunk", windows() == [(2.0, 5.0)], str(auxes()))
    cmd("edit.undo")
    cmd("timesel.set", start=4.0, end=6.0, from_ruler=True)
    cmd("timesel.duplicate_time", join_groups=True)
    check("5: duplicate: one aux, grown", windows() == [(2.0, 9.0)], str(auxes()))

print("\n%d failure(s)" % len(fails)); sys.exit(1 if fails else 0)
