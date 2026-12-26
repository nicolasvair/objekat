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
    c("object.move", id=b, lane=0)
    t.check("20 ms left of a covered object stay", spans(c, a, b) == [(0.0, 1.98), (1.98, 2.98)], spans(c, a, b))
    c("edit.undo"); c("object.move", id=b, start=0.006, lane=0)
    t.check("6 ms do not", a not in rows(c), rows(c))
    g = c("group.create", ids=[b])["id"]; k = add(c, src, group=g, lane=1, start=1.0, duration=1.0)
    c("object.move", id=b, start=1.98); c("object.move", id=k, lane=rows(c)[b]["lane"])
    t.check("the same inside a group", b in rows(c) and k in rows(c), rows(c).keys())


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


if __name__ == "__main__":
    main(__doc__)
