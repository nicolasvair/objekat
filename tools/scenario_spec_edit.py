#!/usr/bin/env python3
"""The rules of docs/spec on editing, groups, the timeline and curves, one section per rule.

    ./scenario_spec_edit.py --app=/path/to/objekat.app [--jobs=3] [SECTION ...]
"""
from spec_scenario_common import *

EPS = 2e-6


def rows(c):
    """Every object on screen: id -> what the API says of it."""
    return {o["id"]: o for o in c("object.list")["objects"]}


def spans(c, *ids):
    r = rows(c); return [(round(r[i]["start"], 4), round(r[i]["start"] + r[i]["duration"], 4)) for i in ids]


@section("M-EDI-26")
def nothing_changed_nothing_lost(t):
    c = t.open(); src = t.sine()
    a = add(c, src); c("object.move", id=a, start=1.0); c("edit.undo")
    c("timesel.set", start=8.0, end=9.0, lanes=[0])          # nothing there
    c.fails("timesel.ripple_delete")
    c("debug.empty_gesture")                                 # a drag that comes back where it began
    c("edit.redo")
    t.check("a gesture that changes nothing keeps « redo »", spans(c, a)[0][0] == 1.0, spans(c, a))
    c("debug.empty_gesture"); c("edit.undo")
    t.check("…and is not a step of its own", spans(c, a)[0][0] == 0.0, spans(c, a))
    c("debug.empty_gesture"); c("object.move", id=a, start=2.0); c.fails("edit.redo")
    t.check("a gesture that changes something empties « redo »", spans(c, a)[0][0] == 2.0, spans(c, a))


@section("M-EDI-10")
def shortest_remnant(t):
    c = t.open(); src = t.sine()
    a = add(c, src, duration=2.0); b = add(c, src, start=1.98, duration=1.0, lane=1)
    c("debug.move_drop", id=b, dt=0.0, dl=-1)               # by hand: a drop overwrites
    t.check("20 ms left of a covered object stay", spans(c, a, b) == [(0.0, 1.98), (1.98, 2.98)], spans(c, a, b))
    c("edit.undo"); c("debug.move_drop", id=b, dt=0.006 - 1.98, dl=-1)
    t.check("6 ms do not", a not in rows(c), rows(c))
    g = c("group.create", ids=[b])["id"]; k = add(c, src, group=g, lane=1, start=0.99, duration=1.0)
    c("group.expand", id=g, expanded=True); c("debug.move_drop", id=k, dt=0.0, dl=-1)
    t.check("the same inside a group: 984 ms left", spans(c, b) == [(0.006, 0.99)], spans(c, b))
    c("edit.undo"); c("debug.move_drop", id=k, dt=0.012 - 0.99, dl=-1)
    t.check("…and 6 ms do not stay", b not in rows(c) and k in rows(c), rows(c).keys())


@section("M-EDI-18")
def loop_follows_time(t):
    c = t.open(); src = t.sine()
    add(c, src); add(c, src, start=6.0)
    def loop():
        s = c("transport.state"); return s["loop_enabled"], s.get("loop_region")
    c("debug.transport_loop", start=5.0, end=7.0); before = loop()
    c("timesel.set", start=2.0, end=3.0, from_ruler=True); c("timesel.ripple_delete")
    t.check("a second removed before the loop slides it back", loop() == (True, [4.0, 6.0]), loop())
    c("edit.undo"); t.check("⌘Z gives it back", loop() == before, loop())
    c("edit.redo"); t.check("« redo » moves it again", loop() == (True, [4.0, 6.0]), loop()); c("edit.undo")
    c("timesel.set", start=6.0, end=8.0, from_ruler=True); c("timesel.ripple_delete")
    t.check("the part removed inside it shortens it", loop() == (True, [5.0, 6.0]), loop())
    c("edit.undo"); c("timesel.set", start=4.5, end=7.5, from_ruler=True); c("timesel.ripple_delete")
    t.check("everything it surrounds removed, it goes off", loop()[0] is False, loop())
    c("edit.undo"); t.check("⌘Z turns it on again", loop() == before, loop())
    c("timesel.set", start=2.0, end=3.0, lanes=[0]); c("timesel.ripple_delete")
    t.check("a zone traced in the timeline leaves it alone", loop() == before, loop())


@section("I-EDI-09")
def duplicate_pushing(t):
    c = t.open(); src = t.sine()
    a = add(c, src, duration=1.0); b = add(c, src, start=1.0, duration=1.0); d = add(c, src, lane=1, start=0.5, duration=3.0)
    n = c("timesel.duplicate_time", ids=[a])["ids"][0]
    t.check("the copy follows its object, the next one is pushed", spans(c, a, n, b) == [(0, 1), (1, 2), (2, 3)], spans(c, a, n, b))
    t.check("the other rows do not move", spans(c, d) == [(0.5, 3.5)], spans(c, d))
    c("edit.undo")
    t.check("one step", n not in rows(c) and spans(c, a, b) == [(0, 1), (1, 2)], rows(c).keys())
    g = c("group.create", ids=[a, b])["id"]; c("group.expand", id=g, expanded=True)
    n = c("timesel.duplicate_time", ids=[b])["ids"][0]
    t.check("the last of a group: the group grows", spans(c, n, g) == [(2, 3), (0, 3)], spans(c, n, g))
    e = add(c, src, start=3.0, duration=1.0, lane=rows(c)[g]["lane"])
    n = c("timesel.duplicate_time", ids=[g])["ids"]
    t.check("a whole group", len(n) == 1 and spans(c, g, n[0], e) == [(0, 3), (3, 6), (6, 7)], spans(c, g, n[0], e))


@section("I-GRP-01")
def a_group_covers_nothing(t):
    c = t.open(); src = t.sine()
    a, b, d = (add(c, src, start=2.0 * i, duration=1.0) for i in range(3))
    e = add(c, src, lane=1, start=0.0, duration=1.0)
    g = c("group.create", ids=[a, d])["id"]
    r = rows(c)
    t.check("an object between the two keeps its row, the group takes the nearest free one",
            r[b]["lane"] == 0 and r[g]["lane"] == 2 and spans(c, g) == [(0, 5)], [(r[x]["lane"]) for x in (b, e, g)])
    c("edit.undo")
    p = c("group.create", ids=[a, b, d])["id"]; c("group.expand", id=p, expanded=True)
    g = c("group.create", ids=[a, d])["id"]; r = rows(c)
    t.check("the same inside a group", r[g]["parent"] == p and r[g]["lane"] == r[b]["lane"] + 1, (r[b], r[g]))

    out = add(c, src, lane=9); n = len(rows(c))
    e = c.fails("group.create", ids=[b, out])
    t.check("a child and an object outside: refused, and said", e and "same group" in str(e) and len(rows(c)) == n, e)
    e = c.fails("group.create", ids=[b, a])
    t.check("two children of two groups: refused too", e and "same group" in str(e) and len(rows(c)) == n, e)


@section("I-GRP-03")
def dissolving_keeps_what_was_heard(t):
    c = t.open(); src = t.sine(seconds=6.0)
    a = add(c, src, duration=3.0); b = add(c, src, start=3.0, duration=3.0); k = add(c, src, start=0.0, duration=0.5, lane=1)
    g = c("group.create", ids=[a, b, k])["id"]
    c("object.trim", id=g, start=1.0, duration=3.5); c.idle()
    before = c.export(t.path("in.wav"), 0.0, 6.0)
    n = c("group.disband", id=g)["released"]; c.idle()
    t.check("children are cropped to the frame, the one outside is gone",
            n == 2 and k not in rows(c) and spans(c, a, b) == [(1, 3), (3, 4.5)], (n, spans(c, a, b)))
    after = c.export(t.path("out.wav"), 0.0, 6.0)
    edges = [int(x * SR) for x in (1.0, 3.0, 4.5)]
    worst = max(abs(x - y) for p, q in zip(before, after) for i, (x, y) in enumerate(zip(p, q)) if all(abs(i - e) > 300 for e in edges))
    t.check("the file sounds the same", worst < 1e-4, worst)
    c("edit.undo"); c.idle(); c("group.expand", id=g, expanded=True)
    t.check("⌘Z gives everything back", k in rows(c) and spans(c, a, b) == [(0, 3), (3, 6)], rows(c))


@section("M-GRP-14")
def an_infinite_has_its_row(t):
    c = t.open(); src = t.sine()
    k = add(c, src, start=1.0); x = c("aux.create", start=0.0, end=2.0, lane=1)["id"]; y = c("aux.create", start=0.0, end=2.0, lane=3)["id"]
    for i in (x, y): c("object.set_infinite", id=i, on=True)
    before = {i: (o["lane"], o["start"]) for i, o in rows(c).items()}
    def refused(name, cmd, **kw):
        e = c.fails(cmd, **kw); now = {i: (o["lane"], o["start"]) for i, o in rows(c).items()}
        t.check(name + ": refused, nothing moved", e and "infinite" in str(e) and now == before, (e, now))
    refused("an infinite onto another", "object.move", id=x, lane=3)
    refused("an infinite onto a clip", "object.move", id=x, lane=0)
    refused("a clip onto an infinite", "object.move", id=k, lane=1)
    refused("a drop", "debug.move_drop", id=k, dt=0.0, dl=1)
    refused("an ⌥ copy", "debug.move_drop", id=k, dt=0.0, dl=1, alt=True)
    refused("a new file", "object.add", path=src, lane=1, start=5.0)
    refused("a new aux", "aux.create", start=5.0, end=6.0, lane=3)
    refused("a new MIDI clip", "midi.create_clip", start=5.0, end=6.0, lane=1)
    c("selection.set", ids=[k]); c("clipboard.copy"); c("caret.set", lane=1, time=6.0)
    refused("a paste", "clipboard.paste")
    c("object.move", id=x, lane=5)
    t.check("an empty row takes it", rows(c)[x]["lane"] == 5, rows(c)[x])
    c("object.move", id=k, lane=1); t.check("…and the one it left is free again", rows(c)[k]["lane"] == 1, rows(c)[k])


@section("M-GRP-27")
def speed_carries_the_matter(t):
    c = t.open(); src = t.sine(seconds=8.0); path = t.path("held.objekat.json")
    a = add(c, src, duration=4.0); n = add(c, src, start=5.0, duration=1.0)
    c("object.set_fade", id=a, **{"in": 0.5, "out": 1.0})
    def state(cl=c):
        o = cl("object.get", id=a); return tuple(round(o[k], 4) for k in ("duration", "fade_in", "fade_out"))
    c("object.set_speed", id=a, ratio=2.0); t.check("faster: the fades shorten as much", state() == (2, 0.25, 0.5), state())
    c("object.set_speed", id=a, ratio=1.0); t.check("back: as before", state() == (4, 0.5, 1), state())
    c("object.set_speed", id=a, ratio=0.5)
    t.check("slower: it stops at the next one, which is whole", state() == (5, 1, 2) and spans(c, n) == [(5, 6)], state())
    c("object.set_speed", id=a, ratio=0.1); t.check("much slower: the fades still fit", state() == (5, 5, 0), state())
    c("project.save_as", path=path); c("project.open", path=path); c.idle()
    c("object.set_speed", id=a, ratio=1.0); t.check("the former speed gives the length back, even reopened", state() == (4, 0.5, 1), state())
    c("object.set_reversed", id=a, reversed=True)
    c("object.set_speed", id=a, ratio=0.5); c("object.set_speed", id=a, ratio=1.0)
    t.check("the same in reverse", state() == (4, 0.5, 1), state())
    c("object.set_reversed", id=a, reversed=False)
    c("object.set_speed", id=a, ratio=0.5); c("object.set_duration", id=a, duration=3.0); c("object.set_speed", id=a, ratio=1.0)
    t.check("a crop in between is what counts", state()[0] == 1.5, state())


@section("I-TIM-05")
def refusals_speak(t):
    c = t.open(); src = t.sine()
    a = add(c, src, duration=2.0); b = add(c, src, start=5.0, duration=2.0)
    said = lambda e: e and e.code == "invalid_state"
    c("selection.set", ids=[a]); c("caret.set", lane=0, time=3.0)
    t.check("C + ⏎ in the void refuses", said(c.fails("object.split_at_caret")) and len(rows(c)) == 2, rows(c).keys())
    c("caret.set", lane=0, time=1.0); c("selection.set", ids=[a]); c("object.split_at_caret")
    t.check("…on an object it cuts", len(rows(c)) == 3, rows(c).keys()); c("edit.undo")
    c("timesel.set", start=3.0, end=4.0, lanes=[0])
    t.check("…at the edges of an empty zone it refuses", said(c.fails("object.split_at_caret")) and len(rows(c)) == 2)


@section("I-CRB-16")
def crossfade_says_why(t):
    c = t.open(); src = t.sine(seconds=4.0)
    reach = lambda i, side="out": c("debug.fade_edge_reach", ids=[i], side=side)
    whole = add(c, src, duration=4.0); far = add(c, src, start=4.0, duration=4.0)
    r = reach(whole); t.check("two whole files: nothing hidden on either side", r["room"] < 1e-6 and r["stop"] == "noMaterial", r)
    a = add(c, src, lane=2, duration=1.0); b = add(c, src, lane=2, start=1.0, duration=1.0)
    r = reach(a); t.check("two short objects: too wide", 0.9 < r["room"] < 1.0 and r["stop"] == "tooWide", r)
    c("crossfade.open", left=a, right=b, width=0.5)
    pull = lambda dx, part="sideEnd": c("debug.crossfade_drag", lefts=[a], rights=[b], part=part, dx=dx)["refusal"]
    t.check("a zone that widens says nothing", pull([0.05]) is None); c("edit.undo")
    t.check("a zone at its widest says why", pull([0.1, 3.0]) == "tooWide"); c("edit.undo")
    t.check("…and falls silent when the hand comes back", pull([3.0, 0.05]) is None); c("edit.undo")
    c("object.set_loop", id=add(c, src, lane=4, duration=1.0), enabled=False)
    k = add(c, src, lane=4, start=1.0, duration=1.0); g = c("group.create", ids=[k])["id"]
    c("object.set_loop", id=g, enabled=True)
    n = [i for i, o in rows(c).items() if o["lane"] == 4 and i != g][0]
    r = reach(n); t.check("a looping object is a wall, and says so", r["room"] < 1e-6 and r["stop"] == "porthole", r)
    lone = add(c, src, lane=6, duration=1.0); r = reach(lone)
    t.check("an edge with no neighbour is no crossfade", r["stop"] is None and abs(r["room"] - 3.0) < 1e-3, r)


@section("I-TIM-26")
def what_attracts(t):
    c = t.open(); src = t.sine(); c("project.set_snap", enabled=True)
    land = lambda i, dt: c("debug.move_snap", id=i, raw_dt=dt)["start"]
    near = lambda x, y: abs(x - y) < 1e-6
    a = add(c, src, duration=1.0); k = add(c, src, lane=2, start=5.04, duration=1.23)
    t.check("a neighbour's edge comes before a nearer grid line", near(land(a, 5.01), 5.04), land(a, 5.01))
    t.check("…at less than 5 pixels", near(land(a, 5.1), 5.0), land(a, 5.1))
    g = c("group.create", ids=[k, add(c, src, lane=2, start=6.9, duration=1.1)])["id"]
    c("group.expand", id=g, expanded=False); t.check("the children of a folded group do not attract", near(land(a, 6.24), 6.0), land(a, 6.24))
    c("group.expand", id=g, expanded=True); t.check("those of an open one do", near(land(a, 6.24), 6.27), land(a, 6.24))
    c("object.trim", id=g, start=5.04, duration=1.0)
    t.check("…but not what its window hides", near(land(a, 6.24), 6.0), land(a, 6.24))
    t.check("a group carried away is not pulled by its own children", near(land(g, 0.17), 5.0), land(g, 0.17))


@section("I-CRB-01")
def automation_rows_are_named(t):
    import json, os, re
    root = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "objekat")
    code = open(os.path.join(root, "EditViewModel", "EditViewModel+Automation.swift"), encoding="utf-8").read()
    body = code[code.index("func automationLabel("):]; body = body[:body.index("func automationReadout")]
    strings = json.load(open(os.path.join(root, "Resources", "Localizable.xcstrings"), encoding="utf-8"))["strings"]
    keys = re.findall(r'L\("([^"]+)"', body)
    t.check("every row's name is in the three languages",
            len(keys) >= 7 and all({"fr", "en", "es"} <= set(strings[k]["localizations"]) for k in keys), keys)
    said = [strings["automation.label.speed"]["localizations"][l]["stringUnit"]["value"] for l in ("fr", "en", "es")]
    t.check("the speed row changes with the language", len(set(said)) == 3, said)


if __name__ == "__main__":
    main(__doc__)
