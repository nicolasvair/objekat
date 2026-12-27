#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Infinite buses and exact edges under the zone gestures, and the drag of several infinite buses.

    objekat.app/Contents/MacOS/objekat --headless --api --no-audio --no-recent --socket=/tmp/o.sock
    ./scenario_duplicate_time_infinite.py /tmp/o.sock        (DEBUG build: part D needs debug.*)

A. a zone never copies an infinite bus (duplicate time, ⌘D, ⌘C/⌘V); an infinite group's own content
   is doubled inside it, folded or open.
B. delete time closes up the inside of an infinite group, folded or open.
C. a group / aux that covers the zone and ends exactly with it can be joined: it lengthens.
D. several infinite buses (and what is selected with them) change rows as one block.
E. the hidden window of an infinite bus never counts: carried with a clip it stays in time, a zone
   does not carry it, nothing overwrites it, and delete time shortens its curves.
"""
import math, os, struct, sys, tempfile, wave
HERE = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient

SOCK = sys.argv[1]; fails = []
def check(label, ok, detail=""):
    print(("ok    " if ok else "FAIL  ") + label + ("" if ok else "  " + str(detail)))
    if not ok: fails.append(label)

ROOT = tempfile.mkdtemp(prefix="dupinf_"); TONE = os.path.join(ROOT, "tone.wav")
with wave.open(TONE, "wb") as w:
    w.setnchannels(1); w.setsampwidth(2); w.setframerate(44100)
    w.writeframes(b"".join(struct.pack("<h", int(8000 * math.sin(2 * math.pi * 220 * n / 44100)))
                           for n in range(44100 * 30)))

with ObjekatClient(SOCK) as c:
    def cmd(n, **p): return c.send(n, p or None)
    def olist(): return cmd("object.list")["objects"]
    def objs(): return {o["id"]: o for o in olist()}
    def add(s, d, lane): return cmd("object.add", path=TONE, lane=lane, start=s, duration=d)["id"]
    def inf(i): cmd("object.set_infinite", id=i, on=True)
    def spans(kind=None, parent="any"):
        return sorted((round(o["start"], 4), round(o["start"] + o["duration"], 4)) for o in olist()
                      if (kind is None or o["kind"] == kind) and (parent == "any" or o["parent"] == parent))
    def count(kind): return sum(o["kind"] == kind for o in olist())
    def zone(a, b, ruler=True): cmd("timesel.set", start=float(a), end=float(b), from_ruler=ruler)
    def unfold(g): cmd("group.expand", id=g, expanded=True)
    def idle(): cmd("wait_idle", timeout_ms=5000)
    def sends_to(src, aux): return aux in str(cmd("send.list", id=src))

    # ── A. infinite aux ─────────────────────────────────────────────────────────────────────
    def aux_fixture():
        cmd("project.new")
        s = add(4, 2, 0); x = cmd("aux.create", start=2.0, end=9.0, lane=1)["id"]
        inf(x); cmd("send.create", id=s, aux=x); idle()
        return s, x
    for name, gesture in (("duplicate time", lambda: cmd("timesel.duplicate_time")),
                          ("⌘D", lambda: cmd("object.duplicate"))):
        s, x = aux_fixture(); zone(4, 6); gesture()
        check("A %s: still ONE aux" % name, count("aux") == 1, olist())
        copy = [o["id"] for o in olist() if o["kind"] == "clip" and o["id"] != s]
        check("A %s: the clip is copied" % name, spans("clip") == [(4, 6), (6, 8)], spans("clip"))
        check("A %s: the copy feeds the same aux" % name, len(copy) == 1 and sends_to(copy[0], x), copy)
        cmd("edit.undo")
        check("A %s: one undo" % name, spans("clip") == [(4, 6)] and count("aux") == 1, olist())
    s, x = aux_fixture(); zone(4, 6); cmd("timesel.copy"); cmd("timesel.set", start=10.0, end=12.0, lanes=[0]); cmd("clipboard.paste")
    check("A ⌘C ⌘V: still ONE aux, the clip pasted", count("aux") == 1 and (10, 12) in spans("clip"), olist())

    # An infinite aux ITSELF selected is still copied.
    s, x = aux_fixture()
    cmd("selection.set", ids=[x]); cmd("object.duplicate")
    check("A object ⌘D of the aux itself: copied as before", count("aux") == 2, olist())

    # ── A. infinite group ───────────────────────────────────────────────────────────────────
    def group_fixture(opened):
        cmd("project.new")
        a = add(3, 2, 0); b = add(12, 1, 0); g = cmd("group.create", ids=[a, b])["id"]
        inf(g); cmd("group.expand", id=g, expanded=opened); idle()
        return a, b, g
    for opened in (False, True):
        t = "open" if opened else "folded"
        a, b, g = group_fixture(opened); zone(2, 6); cmd("timesel.duplicate_time"); unfold(g)
        check("A infinite group %s: no second group" % t, count("group") == 1, olist())
        check("A infinite group %s: content doubled inside, the rest pushed" % t,
              spans("clip", g) == [(3, 5), (7, 9), (16, 17)], spans("clip", g))
        cmd("edit.undo"); unfold(g)
        check("A infinite group %s: one undo" % t, spans("clip", g) == [(3, 5), (12, 13)], spans("clip", g))
        a, b, g = group_fixture(opened); zone(10, 13); cmd("object.duplicate"); unfold(g)
        check("A ⌘D infinite group %s: inside, nothing pushed" % t,
              count("group") == 1 and spans("clip", g) == [(3, 5), (12, 13), (15, 16)], olist())

        # ── B. delete time ──────────────────────────────────────────────────────────────────
        a, b, g = group_fixture(opened); zone(4, 8); cmd("timesel.ripple_delete"); unfold(g)
        check("B delete time, infinite group %s: closed up inside" % t,
              spans("clip", g) == [(3, 4), (8, 9)], spans("clip", g))
        cmd("edit.undo"); unfold(g)
        check("B delete time %s: one undo" % t, spans("clip", g) == [(3, 5), (12, 13)], spans("clip", g))

        # the group's comments follow its content, both ways
        def notes(): return sorted(round(x["start"], 4) for x in cmd("comment.list")["comments"])
        a, b, g = group_fixture(True)
        for at in (3.0, 12.0): cmd("comment.create", **{"from": at, "to": at + 0.5, "lane": 1, "parent": g, "text": "n"})
        cmd("group.expand", id=g, expanded=opened)
        zone(2, 6); cmd("timesel.duplicate_time"); unfold(g)
        check("A comments, infinite group %s: copied / pushed" % t, notes() == [3, 7, 16], notes())
        cmd("edit.undo"); cmd("group.expand", id=g, expanded=opened)
        zone(6, 8); cmd("timesel.ripple_delete"); unfold(g)
        check("B comments, infinite group %s: closed up" % t, notes() == [3, 10], notes())

        # a finite sub-group across the hole, cut or joined
        for join, want in ((False, 2), (True, 1)):
            cmd("project.new")
            a = add(2, 3, 0); b = add(7, 3, 0); sub = cmd("group.create", ids=[a, b])["id"]
            z = add(14, 1, 0); g = cmd("group.create", ids=[sub, z])["id"]
            inf(g); cmd("group.expand", id=g, expanded=opened); idle()
            zone(4, 8); cmd("timesel.ripple_delete", join_groups=join); unfold(g)
            subs = spans("group", g)
            check("B sub-group %s join=%s" % (t, join),
                  subs == ([(2, 6)] if join else [(2, 4), (4, 6)]) and (10, 11) in spans("clip", g), olist())

    # ── C. exact edges ──────────────────────────────────────────────────────────────────────
    def aux():
        cmd("project.new"); x = cmd("aux.create", start=2.0, end=9.0, lane=1)["id"]; idle(); return x
    def grp():
        cmd("project.new"); a = add(2, 3, 0); b = add(6, 3, 1)
        g = cmd("group.create", ids=[a, b])["id"]; idle(); return g
    for name, make, kind in (("aux", aux, "aux"), ("group", grp, "group")):
        for (lo, hi), want in (((5, 9), [(2, 13)]), ((2, 9), [(2, 16)]), ((2, 5), [(2, 12)]),
                               ((0, 9), [(2, 9), (11, 18)])):
            i = make(); zone(lo, hi); cmd("timesel.duplicate_time", join_groups=True)
            check("C %s [2,9], zone [%d,%d] joined" % (name, lo, hi),
                  spans(kind, None) == want and i in objs(), spans(kind, None))
        cmd("edit.undo")
        i = make(); zone(5, 9); cmd("timesel.duplicate_time", join_groups=False)
        check("C %s keep cut: the copy beside it, as before" % name,
              spans(kind, None) == [(2, 9), (9, 13)], spans(kind, None))
        i = make(); zone(5, 9); cmd("timesel.duplicate_time", join_groups=True); cmd("edit.undo")
        check("C %s: one undo" % name, spans(kind, None) == [(2, 9)], spans(kind, None))
        i = make(); zone(9, 11)
        try: cmd("timesel.insert_time", join_groups=True)
        except Exception: pass
        check("C %s: INSERT time at its end leaves it alone" % name, spans(kind, None) == [(2, 9)], spans(kind, None))
    g = grp(); zone(5, 9); cmd("timesel.duplicate_time", join_groups=True); unfold(g)
    check("C group: its content is doubled inside", spans("clip", g) == [(2, 5), (6, 9), (10, 13)], spans("clip", g))
    # nested: a sub-group ending with the zone too
    cmd("project.new")
    a = add(2, 7, 0); sub = cmd("group.create", ids=[a])["id"]; b = add(2, 1, 1)
    g = cmd("group.create", ids=[sub, b])["id"]; idle()
    zone(5, 9); cmd("timesel.duplicate_time", join_groups=True); unfold(g)
    check("C nested: both lengthen", spans("group") == [(2, 13), (2, 13)], spans("group"))
    # a clip alone is still copied
    cmd("project.new"); add(2, 7, 0); idle(); zone(2, 9); cmd("timesel.duplicate_time", join_groups=True)
    check("C a clip is copied", spans("clip") == [(2, 9), (9, 16)], spans("clip"))
    # a zone traced INSIDE an open group, ending with it
    g = grp(); unfold(g); rows = sorted(o["display_lane"] for o in olist() if o["parent"] == g)
    cmd("timesel.set", start=5.0, end=9.0, lanes=rows); cmd("timesel.duplicate_time")
    check("C zone inside an open group, at its end: the window follows",
          spans("group") == [(2, 13)] and spans("clip", g) == [(2, 5), (6, 9), (10, 13)], olist())

    # ── D. several infinite buses ───────────────────────────────────────────────────────────
    def buses(rows_inf, rows_clip=()):
        cmd("project.new"); out = []
        for l in rows_inf: out.append(cmd("aux.create", start=2.0, end=9.0, lane=l)["id"])
        for i in out: inf(i)
        clips = [add(3, 2, l) for l in rows_clip]; idle()
        return out, clips
    def lanes(*ids): o = objs(); return [o[i]["lane"] for i in ids]
    def drag(i, dl, sel): cmd("selection.set", ids=list(sel)); return cmd("debug.move_infinite_block", id=i, dl=dl)

    (x, y), _ = buses((1, 2)); r = drag(x, 2, (x, y))
    check("D two buses, two rows down", r["moved"] and lanes(x, y) == [3, 4], (r, lanes(x, y)))
    cmd("edit.undo"); check("D one undo", lanes(x, y) == [1, 2], lanes(x, y))
    r = drag(y, -5, (x, y)); check("D stopped at row 0 as a block", lanes(x, y) == [0, 1], (r, lanes(x, y)))
    (x, y, z), _ = buses((0, 1, 2)); r = drag(x, 1, (x, y))
    check("D a row held by another bus: refused whole", not r["moved"] and lanes(x, y, z) == [0, 1, 2], lanes(x, y, z))
    (x, y), (k,) = buses((0, 3), (4,)); r = drag(x, 1, (x, y))
    check("D one row taken by a clip: refused whole", not r["moved"] and lanes(x, y, k) == [0, 3, 4], (r, lanes(x, y, k)))
    (x, y), (k,) = buses((0, 1), (2,)); r = drag(x, 1, (x, y, k))
    check("D a clip selected with them goes along", lanes(x, y, k) == [1, 2, 3], lanes(x, y, k))
    check("D … and never in time", spans("clip") == [(3, 5)], spans("clip"))
    cmd("edit.undo"); check("D mixed: one undo", lanes(x, y, k) == [0, 1, 2], lanes(x, y, k))
    (x, y), (k,) = buses((0, 1), (3,)); r = drag(x, 1, (x,))
    check("D one bus alone: refused too", not r["moved"] and lanes(x, y) == [0, 1], lanes(x, y))
    (x, y), _ = buses((0, 1))
    cmd("project.set_time_lock", locked=True); r = drag(x, 1, (x, y))
    check("D time locked: rows still move", lanes(x, y) == [1, 2], (r, lanes(x, y)))

    # ── E. the hidden window never counts ───────────────────────────────────────────────────
    def mix(clips=((4, 0),), row=1):
        cmd("project.new"); x = cmd("aux.create", start=2.0, end=9.0, lane=row)["id"]; inf(x)
        ks = [add(s, 2, l) for s, l in clips]; idle(); return x, ks
    def at(*ids): o = objs(); return [(round(o[i]["start"], 4), round(o[i]["duration"], 4), o[i]["lane"]) if i in o else None for i in ids]
    x, (k,) = mix(); cmd("debug.move_drop", id=k, ids=[x], dt=3.0, dl=0)
    check("E clip + aux dragged: only the clip moves in time", at(k, x) == [(7, 2, 0), (2, 7, 1)], at(k, x))
    cmd("edit.undo"); check("E … one undo", at(k, x) == [(4, 2, 0), (2, 7, 1)], at(k, x))
    cmd("debug.move_drop", id=k, ids=[x], dt=-9.0, dl=0)
    check("E the aux does not hold the clip back before 0", at(k, x) == [(0, 2, 0), (2, 7, 1)], at(k, x))
    def turned_down(name, **kw):
        try: cmd(name, **kw); return False
        except Exception as e: return "infinite bus" in str(e)
    x, (k, m) = mix(((4, 0), (5, 2)))
    check("E the aux landing on a clip's row: refused", turned_down("debug.move_drop", id=k, ids=[x], dt=1.0, dl=1)
          and at(k, x, m) == [(4, 2, 0), (2, 7, 1), (5, 2, 2)], at(k, x, m))
    x, (k,) = mix()
    check("E a clip dropped on the aux's row: refused", turned_down("debug.move_drop", id=k, dt=0.0, dl=1)
          and at(k, x) == [(4, 2, 0), (2, 7, 1)] and len(olist()) == 2, olist())
    g0 = add(1, 2, 5); g = cmd("group.create", ids=[g0])["id"]; inf(g); cmd("group.expand", id=g, expanded=True)
    cmd("debug.move_drop", id=k, ids=[g], dt=2.0, dl=0)
    check("E an infinite group carried along: its content stays in time", at(g0)[0][:2] == (1, 2) and at(k)[0][0] == 6, olist())

    x, (k,) = mix(); cmd("timesel.set", start=1.0, end=10.0, lanes=[0, 1]); cmd("debug.timesel_translate", dt=3.0)
    check("E zone carried: the aux stays", at(k, x) == [(7, 2, 0), (2, 7, 1)], at(k, x))
    cmd("edit.undo"); cmd("timesel.set", start=1.0, end=10.0, lanes=[0, 1])
    check("E zone carried onto the aux's row: refused", turned_down("debug.timesel_translate", dt=0.0, dl=1)
          and at(k, x) == [(4, 2, 0), (2, 7, 1)], at(k, x))
    a, b, g = group_fixture(True); rows = sorted({o["display_lane"] for o in olist()})
    cmd("timesel.set", start=0.0, end=14.0, lanes=rows); cmd("debug.timesel_translate", dt=3.0)
    check("E zone over an OPEN infinite group: its content moves, not the bus",
          spans("clip", g) == [(6, 8), (15, 16)], olist())

    def curve(i): return [(round(q["t"], 3), round(q["v"], 3)) for l in cmd("automation.list", id=i)["lanes"] for q in l["points"]]
    def auto(i): cmd("automation.set_points", id=i, param="volume", points=[{"t": t, "v": v} for t, v in ((0, 0), (10, -10), (20, 0))])
    x, (k,) = mix(); auto(x); zone(4, 8); cmd("timesel.ripple_delete")
    # An infinite bus's curve is read from the TIMELINE's zero (@see SoundObject.automationOrigin), whatever
    # start the aux keeps (2 s here): the zone 4–8 s takes 4–8 s of its curve.
    check("E delete time shortens the aux's curve", curve(x) == [(0, 0), (4, -8), (6, -10), (16, 0)], curve(x))
    cmd("edit.undo"); check("E … one undo", curve(x) == [(0, 0), (10, -10), (20, 0)], curve(x))
    zone(5, 7); cmd("timesel.insert_time"); zone(5, 7); cmd("timesel.ripple_delete")
    check("E insert then delete time: the aux's curve is back in place",
          curve(x)[0] == (0, 0) and curve(x)[-2:] == [(10, -10), (20, 0)], curve(x))
    x, (k, m) = mix(((4, 0), (12, 0))); auto(x); cmd("selection.set", ids=[k, x]); cmd("object.ripple_delete")
    check("E ⌥⌫ on clip + aux: the clip's span only", spans("clip") == [(10, 12)] and curve(x)[-1] == (18, 0), (olist(), curve(x)))
    x, (k,) = mix(); auto(x); cmd("selection.set", ids=[x])
    try: cmd("object.ripple_delete"); refused = False
    except Exception: refused = True
    check("E ⌥⌫ on the aux alone: refused, nothing touched", refused and curve(x)[-1] == (20, 0) and at(k) == [(4, 2, 0)], olist())

print("\n%d failure(s)" % len(fails)); sys.exit(1 if fails else 0)
