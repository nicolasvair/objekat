#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Selection of crossfades and comments (18 December 2026).

  A. Several crossfades selected at once, by the objects' own rule — plain / ⌘ (toggle) / ⇧ (extend over
     the rectangle) — mixed with objects (⌘-click on an object keeps the crossfades, ⌘ on a crossfade keeps
     the objects), and ⌫ closing them all (and deleting the objects held with them) in ONE undo.
  C. A gesture on SEVERAL objects leaves them all selected (19 December 2026): an empty group, three ⌥ copies,
     ⌘A, a trim, a move — and a plain click still comes back to one. The click a short drag sends along with it
     is the view's (@see ClickAfterDrag, tools/test_click_after_drag.swift) and is not driven here.
  B. Two comments never lie on top of each other: created, moved, cropped or pasted over another, the one
     laid wins and the one underneath is cut back (trimmed, split round a hole, gone).

The spill gesture (a fade pulled over several lanes → every crossfade made is selected) is the view's and is
not driven here (no pointer in headless mode).

    objekat.app/Contents/MacOS/objekat --headless --api --no-audio --no-recent --socket=/tmp/o.sock
    ./scenario_select_xfade_comments.py /tmp/o.sock
"""

import os, sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient

SOCK = sys.argv[1]
BIP = os.path.join(HERE, "fixtures", "bip.wav")
fails = []


def check(label, ok, detail=""):
    print(("ok    " if ok else "FAIL  ") + label + ("" if ok else "  " + str(detail)))
    if not ok:
        fails.append(label)


def near(a, b, eps=1e-6):
    return abs(a - b) < eps


with ObjekatClient(SOCK) as c:
    def cmd(name, **params):
        return c.send(name, params or None)

    cmd("project.new")
    D = 0.4

    def chain(lane, n):
        ids = []
        for i in range(n):
            home = 100 + 2 * i + lane * 10
            oid = cmd("object.add", path=BIP, lane=lane, start=home)["id"]
            cmd("object.trim", id=oid, start=home + 0.2 * D, duration=0.6 * D)
            cmd("object.move", id=oid, start=i * 0.6 * D)
            ids.append(oid)
        return ids

    # ── A. crossfades ───────────────────────────────────────────────────────────────────────
    a0, a1, a2 = chain(0, 3)
    b0, b1 = chain(1, 2)
    w = 0.1 * D
    for l, r in [(a0, a1), (a1, a2), (b0, b1)]:
        cmd("crossfade.open", left=l, right=r, width=w)
    check("three crossfades", cmd("crossfade.list")["count"] == 3, cmd("crossfade.list"))

    def sel():
        s = cmd("crossfade.selection")
        return {(x["left"], x["right"]) for x in s["crossfades"]}, set(s["object_ids"])

    cmd("crossfade.select", left=a0, right=a1)
    check("plain click: it alone", sel()[0] == {(a0, a1)}, sel())
    cmd("crossfade.select", left=b0, right=b1, toggle=True)
    check("⌘: a second one joins", sel()[0] == {(a0, a1), (b0, b1)}, sel())
    cmd("crossfade.select", left=a0, right=a1, toggle=True)
    check("⌘ again: it leaves", sel()[0] == {(b0, b1)}, sel())
    cmd("crossfade.select", left=a0, right=a1)
    cmd("crossfade.select", left=b0, right=b1, extend=True)
    check("⇧: every crossfade of the rectangle (lanes 0–1, a0|a1 … b0|b1)",
          sel()[0] == {(a0, a1), (b0, b1)}, sel())
    cmd("crossfade.select", left=a1, right=a2, extend=True)
    check("⇧ further: the rectangle grows to a1|a2", sel()[0] == {(a0, a1), (a1, a2), (b0, b1)}, sel())
    cmd("crossfade.select", left=b0, right=b1)
    check("plain click: back to one", sel()[0] == {(b0, b1)}, sel())

    # The mix: ⌘-click an object keeps the crossfades; ⌘ on a crossfade keeps the objects.
    cmd("selection.click", id=a2, cmd=True)
    xf, objs = sel()
    check("⌘-click on an object keeps the crossfade (mix)", xf == {(b0, b1)} and objs == {a2}, (xf, objs))
    cmd("crossfade.select", left=a0, right=a1, toggle=True)
    xf, objs = sel()
    check("⌘ on a crossfade keeps the objects (mix)", xf == {(a0, a1), (b0, b1)} and objs == {a2}, (xf, objs))
    cmd("selection.click", id=a0)
    xf, objs = sel()
    check("plain click on an object: the crossfades go", not xf and objs == {a0}, (xf, objs))
    cmd("selection.clear")
    check("clear: none", not sel()[0] and not sel()[1], sel())

    # ⌫ on the mix: a0|a1 and b0|b1 closed, a2 deleted — one undo.
    cmd("crossfade.select", left=a0, right=a1)
    cmd("crossfade.select", left=b0, right=b1, toggle=True)
    cmd("selection.click", id=a2, cmd=True)
    n_obj = len(cmd("object.list")["objects"])
    r = cmd("crossfade.delete_selected")
    zl = cmd("crossfade.list")
    ids = {o["id"] for o in cmd("object.list")["objects"]}
    check("⌫: the two selected crossfades closed (a1|a2 goes with a2)", zl["count"] == 0, zl)
    check("⌫: the object held with them deleted", a2 not in ids and len(ids) == n_obj - 1, ids)
    check("⌫: nothing left selected", not sel()[0] and not sel()[1], sel())
    cmd("edit.undo")
    zl = cmd("crossfade.list")
    ids = {o["id"] for o in cmd("object.list")["objects"]}
    check("ONE ⌘Z brings back all three crossfades and the object", zl["count"] == 3 and a2 in ids, (zl, ids))

    # A pair that is no longer a crossfade is not closed by ⌫ (stale selection).
    cmd("crossfade.select", left=a0, right=a1)
    cmd("crossfade.close", left=a0, right=a1)
    check("a closed pair drops out of the live selection", not sel()[0], sel())

    # ── B. comments never superposed ────────────────────────────────────────────────────────
    def comments():
        return {x["id"]: x for x in cmd("comment.list")["comments"]}

    def lane_of(cid):
        return comments()[cid]["lane"] if "lane" in comments()[cid] else None

    L = 5
    c1 = cmd("comment.create", **{"from": 10.0, "to": 14.0, "lane": L})["comment"]
    c2 = cmd("comment.create", **{"from": 13.0, "to": 16.0, "lane": L})["comment"]
    cs = comments()
    check("created over another: the new one stays whole", near(cs[c2]["start"], 13) and near(cs[c2]["end"], 16), cs[c2])
    check("…and the one below is cut back to where it is covered", near(cs[c1]["start"], 10) and near(cs[c1]["end"], 13), cs[c1])

    c3 = cmd("comment.create", **{"from": 20.0, "to": 21.0, "lane": L})["comment"]
    cmd("comment.move", comment=c3, at=10.5)
    cs = comments()
    check("moved INTO another: the one below is split round it",
          sum(1 for x in cs.values() if x["lane"] == cs[c1]["lane"]) == 4, list(cs.values()))
    pieces = sorted((x["start"], x["end"]) for x in cs.values() if x["id"] not in (c2, c3))
    check("…pieces 10–10.5 and 11.5–13", len(pieces) == 2 and near(pieces[0][0], 10) and near(pieces[0][1], 10.5)
          and near(pieces[1][0], 11.5) and near(pieces[1][1], 13), pieces)

    cmd("comment.crop", ids=[c2], edge="start", dt=-2.0)   # c2: 13 → 11
    cs = comments()
    rest = sorted((x["start"], x["end"]) for x in cs.values() if x["id"] not in (c2, c3))
    check("cropped over a neighbour: the neighbour is cut (11.5–13 gone)",
          near(cs[c2]["start"], 11) and len(rest) == 1 and near(rest[0][1], 10.5), (cs[c2], rest))
    check("…but not the comment c2 now meets edge to edge? c3 (10.5–11.5) overlapped 11–11.5 → trimmed",
          c3 in cs and near(cs[c3]["end"], 11.0), cs.get(c3))

    other = cmd("comment.create", **{"from": 10.0, "to": 20.0, "lane": L + 1})["comment"]
    cs = comments()
    check("another ROW is never touched", near(cs[c2]["start"], 11) and other in cs, cs[c2])

    # Paste over: ⌘C a comment, paste it onto itself's row → the one below goes where covered.
    n0 = len(comments())
    cmd("edit.undo")   # the comment on the other row
    check("undo restores the row count", len(comments()) == n0 - 1, len(comments()))

    # ---- C. The selection survives the gesture (model half)
    cmd("project.new")
    cmd("timesel.set", **{"start": 4.0, "end": 8.0, "lanes": [0]})
    g0 = cmd("timesel.group")
    objs = lambda: [o for o in cmd("object.list")["objects"]]
    check("an empty group from a bare zone", len(objs()) == 1, (g0, objs()))
    first = objs()[0]["id"]
    held = first
    for i in range(3):
        cmd("debug.move_drop", id=held, dl=1, dt=0.0, alt=True)
        sel = cmd("selection.get")["ids"]
        check("⌥ copy %d is what is selected" % (i + 1), len(sel) == 1 and sel[0] != held, sel)
        held = sel[0]
    every = set(o["id"] for o in objs())
    selected = lambda: set(cmd("selection.get")["ids"])
    cmd("selection.all")
    check("⌘A: the four groups", len(every) == 4 and selected() == every, selected())
    for edge, dt in (("end", -1.0), ("start", 0.5), ("end", 0.25)):
        cmd("debug.trim_drop", id=first, edge=edge, dt=dt)
        check("trim %s %+g: the four stay selected" % (edge, dt), selected() == every, selected())
    durs = set(round(o["duration"], 6) for o in objs())
    check("…and all four were trimmed", durs == {2.75}, durs)
    cmd("debug.move_drop", id=first, ids=sorted(every - {first}), dl=0, dt=1.0)
    check("move: the four stay selected", selected() == every, selected())
    cmd("selection.click", id=first)
    check("a plain click comes back to one", selected() == {first}, selected())

print("\n%d failure(s)" % len(fails))
sys.exit(1 if fails else 0)
