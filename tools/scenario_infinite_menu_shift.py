#!/usr/bin/env python3
"""Infinite buses: the ⌥ copy and the menu's 'Infinite' entry; ⇧-click and the tails of crossfades.

    objekat.app/Contents/MacOS/objekat --headless --api --no-audio --no-recent --socket=/tmp/o.sock
    ./scenario_infinite_menu_shift.py /tmp/o.sock        (DEBUG build: part A needs debug.*)

A. ⌥ + the drag of an infinite bus lays a COPY: the original stays, a copy on an occupied row gets its
   own row just below, the sends inside the block go to the copies, one undo.
B. the object menu's `set_infinite`: the whole selection in one undo, absent when one object cannot be.
C. a ⇧-click leaves out the clips it only reaches through their crossfade, on either side.

Exit: 0 if every assertion passes, 1 otherwise.
"""
import os, sys
HERE = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient, ObjekatError

SOCK = sys.argv[1]; BIP = os.path.join(HERE, "fixtures", "bip.wav"); fails = []
def check(label, ok, detail=""):
    print(("ok    " if ok else "FAIL  ") + label + ("" if ok else "  " + str(detail)))
    if not ok: fails.append(label)

with ObjekatClient(SOCK) as c:
    def cmd(n, **p): return c.send(n, p or None)
    def olist():
        out = cmd("object.list")["objects"]
        for o in out: o["infinite"] = cmd("object.get", id=o["id"])["infinite"]   # not in the list
        return out
    def objs(): return {o["id"]: o for o in olist()}
    def clip(start, dur, lane): return cmd("object.add", path=BIP, lane=lane, start=start, duration=dur)["id"]
    def aux(lane, on=True, start=2.0, end=9.0):
        i = cmd("aux.create", start=start, end=end, lane=lane)["id"]
        if on: cmd("object.set_infinite", id=i, on=True)
        return i
    def rows(*ids): o = objs(); return [o[i]["lane"] if i in o else None for i in ids]
    def inf(*ids): o = objs(); return [o[i]["infinite"] for i in ids]
    def sel(): return set(cmd("selection.get")["ids"])
    def drop(i, dl, ids, alt=True):
        cmd("selection.set", ids=list(ids)); before = set(objs())
        r = cmd("debug.move_infinite_block", id=i, dl=dl, alt=alt)
        return r["moved"], sorted((o for o in olist() if o["id"] not in before), key=lambda o: o["lane"])
    def undo(): cmd("edit.undo")

    # ── A. the ⌥ copy ───────────────────────────────────────────────────────────────────────
    cmd("project.new"); x = aux(1)
    ok, new = drop(x, 2, [x])
    check("A empty row: one copy, infinite, the original stays",
          ok and [(o["lane"], o["kind"], o["infinite"]) for o in new] == [(3, "aux", True)] and rows(x) == [1], new)
    check("A the copy is what is selected", sel() == {o["id"] for o in new}, sel())
    undo(); check("A one undo", set(objs()) == {x} and rows(x) == [1], olist())
    ok, new = drop(x, 0, [x]); check("A let go on its own row: nothing", not ok and not new, new)
    ok, new = drop(x, 2, [x], alt=False); check("A without ⌥: a move, no copy", ok and not new and rows(x) == [3], new)

    cmd("project.new"); x = aux(0); k = clip(1, 1, 1); m = clip(1, 1, 2)
    ok, new = drop(x, 1, [x])
    check("A occupied row: the copy on its own row below, the clips whole",
          ok and [o["lane"] for o in new] == [2] and rows(x, k, m) == [0, 1, 3]
          and all(objs()[i]["duration"] == 1 for i in (k, m)), (new, rows(x, k, m)))
    undo(); check("A … one undo", rows(x, k, m) == [0, 1, 2] and len(objs()) == 3, olist())

    cmd("project.new"); x, y = aux(0), aux(1); k = clip(1, 1, 2)
    cmd("send.set_level", id=x, aux=y, db=-6.0)
    ok, new = drop(x, 1, [x, y])
    check("A two buses, one row down: x y x' y', then the clip", ok and len(new) == 2 and rows(x, y) == [0, 1]
          and len({o["lane"] for o in olist()}) == 5, [(o["id"][:4], o["lane"]) for o in olist()])
    to = [s["aux"] for o in new for s in cmd("send.list", id=o["id"])["sends"]]
    check("A the send inside the block goes to the copy", len(to) == 1 and to[0] in {o["id"] for o in new}, to)
    undo(); check("A two buses: one undo", rows(x, y, k) == [0, 1, 2] and len(objs()) == 3, olist())

    cmd("project.new"); x = aux(0); k = clip(1, 1, 1)
    ok, new = drop(x, 3, [x, k])
    check("A a clip selected with it is copied, not in time",
          ok and [(o["kind"], o["lane"], o["start"]) for o in new if o["kind"] == "clip"] == [("clip", 4, 1)]
          and len(new) == 2 and rows(x, k) == [0, 1], new)

    g0 = clip(1, 1, 8); g = cmd("group.create", ids=[g0])["id"]; cmd("object.set_infinite", id=g, on=True)
    ok, new = drop(g, 2, [g])
    check("A an infinite group: copied, folded", ok and [o["kind"] for o in new] == ["group"], new)
    cmd("group.expand", id=new[0]["id"], expanded=True)
    check("A … with its content", [o["kind"] for o in olist() if o["parent"] == new[0]["id"]] == ["clip"], olist())

    # A clip grabbed with ⌥, an infinite selected beside it: two infinites were left on ONE row.
    cmd("project.new"); k = clip(1, 1, 0); x = aux(1); before = set(objs())
    cmd("debug.move_drop", id=k, ids=[x], dt=3.0, dl=0, alt=True)
    buses = [o["lane"] for o in olist() if o["kind"] == "aux"]
    check("A ⌥ on the clip: the infinite copy has its own row", len(buses) == 2 and len(set(buses)) == 2, olist())
    undo(); check("A … one undo", set(objs()) == before and rows(k, x) == [0, 1], olist())

    # ── B. the menu ─────────────────────────────────────────────────────────────────────────
    def entry(i, **kw):
        e = [e for e in cmd("selection.context_click", id=i, zone="body", apply=False, **kw)["entries"]
             if e["action"] == "set_infinite"]
        return e[0] if e else None
    def toggle(i): cmd("selection.context_action", id=i, action="set_infinite")

    cmd("project.new"); x, y = aux(0, on=False), aux(0, on=False, start=20.0, end=25.0)
    k0 = clip(1, 1, 1); k1 = clip(1, 1, 3); g = cmd("group.create", ids=[k1])["id"]
    g_row = rows(g)[0]
    cmd("selection.set", ids=[x]); check("B one aux: offered, unticked", (entry(x) or {}).get("checked") is False, entry(x))
    cmd("selection.set", ids=[x, y, g]); start = rows(x, y, g, k0)
    toggle(x)
    check("B auxes and group: all infinite", inf(x, y, g) == [True] * 3, inf(x, y, g))
    check("B … each on its own row", len({o["lane"] for o in olist() if o["parent"] is None}) == 4, olist())
    check("B … ticked now", (entry(x) or {}).get("checked") is True, entry(x))
    undo(); check("B … one undo", inf(x, y, g) == [False] * 3 and rows(x, y, g, k0) == start, olist())
    cmd("object.set_infinite", id=y, on=True); cmd("selection.set", ids=[x, y, g])
    check("B mixed: unticked", (entry(x) or {}).get("checked") is False, entry(x))
    toggle(x); check("B mixed: all on", inf(x, y, g) == [True] * 3, inf(x, y, g))
    toggle(x); check("B again: all off", inf(x, y, g) == [False] * 3, inf(x, y, g))
    undo(); check("B … one undo", inf(x, y, g) == [True] * 3, inf(x, y, g))
    toggle(x)
    cmd("selection.set", ids=[x, k0]); check("B a clip in the selection: absent", entry(x) is None, entry(x))
    cmd("selection.set", ids=[k0]); check("B a clip alone: absent", entry(k0) is None, entry(k0))
    cmd("group.expand", id=g, expanded=True); a2 = aux(9, on=False); inner = cmd("group.create", ids=[a2])["id"]
    cmd("group.expand", id=inner, expanded=True); cmd("selection.set", ids=[a2])
    check("B a child of a group: absent", entry(a2) is None, entry(a2))

    # ── C. ⇧-click ──────────────────────────────────────────────────────────────────────────
    D = 0.4; W = 0.1 * D
    def pair(lane, n=2, open_=True):
        ids = []
        for i in range(n):
            home = 100 + 2 * i + lane * 10
            o = cmd("object.add", path=BIP, lane=lane, start=home)["id"]
            cmd("object.trim", id=o, start=home + 0.2 * D, duration=0.6 * D)
            cmd("object.move", id=o, start=1 + i * 0.6 * D); ids.append(o)
        if open_:
            for l, r in zip(ids, ids[1:]): cmd("crossfade.open", left=l, right=r, width=W)
        return ids
    def ext(a, b): cmd("selection.click", id=a, zone="body"); cmd("selection.click", id=b, zone="body", shift=True); return sel()
    def cases(tag, p, q, r):
        for name, i, others in (("left", 0, None), ("right", 2, None), ("middle", 1, None)):
            want = {p[i], q[i], r[i]}
            check("C %s: %s column, top to bottom" % (tag, name), ext(p[i], r[i]) == want, len(sel()))
            check("C %s: %s column, bottom to top" % (tag, name), ext(r[i], p[i]) == want, len(sel()))
        check("C %s: along the row, the third left out" % tag, ext(p[1], p[2]) == {p[1], p[2]}, len(sel()))
        check("C %s: corner to corner takes everything" % tag, ext(p[0], r[2]) == set(p + q + r), len(sel()))

    cmd("project.new"); p, q, r = pair(0, 3), pair(1, 3), pair(2, 3)
    check("C setup: six crossfades", cmd("crossfade.list")["count"] == 6, cmd("crossfade.list"))
    cases("top level", p, q, r)
    g = cmd("group.create", ids=p + q + r)["id"]; cmd("group.expand", id=g, expanded=True)
    cases("open group", p, q, r)
    cmd("project.new"); p, r = pair(0), pair(2); o = objs()[p[1]]["start"]
    k = clip(o - 0.1, 0.2, 1)
    check("C a clip with no crossfade straddling the edge is still taken", ext(p[1], r[1]) == {p[1], r[1], k}, len(sel()))

print("\n%s" % ("ALL PASS" if not fails else "%d FAILED: %s" % (len(fails), fails)))
sys.exit(1 if fails else 0)
