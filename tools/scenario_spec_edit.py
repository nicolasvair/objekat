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


if __name__ == "__main__":
    main(__doc__)
