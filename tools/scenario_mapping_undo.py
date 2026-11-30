#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Control mappings, INCREMENT 3 of docs/plan_midi_mapping.md (2.10): the UNDO of what a controller does. A knob's
movements are one gesture (coalesced like the wheel's, 0.5 s, per source); a button press is a point of its own, its
release never; an event that changes nothing leaves no point; the mappings themselves are outside the history.

  A  a sweep of CCs is ONE undo point; ⌘Z puts the value back, ⇧⌘Z lays it again
  B  after 0.5 s of rest a new sweep is a new point; ⌘Z takes back only that one
  C  somebody else's gesture between two sweeps cuts the coalescing
  D  one event on two targets is one point; a value that changes nothing opens none
  E  a button press is a point; a momentary release is not
  F  the mappings are outside the history: ⌘Z neither removes one nor brings one back
  G  after an undo the objects are the same ones (no « unrecoverable ») and the controller goes on working

    ./scenario_mapping_undo.py /path/to/objekat.app

Headless only (`--virtual-audio --virtual-midi`). Exit: 0 if every assertion passes, 1 otherwise, 2 on bad usage.
"""
import time
from mapping_scenario_common import *

BIN = usage(__doc__)


def points(c):
    return router(c)["undo_points_opened"]


def body(c):
    dev = device(c)
    a = add_clip(c, lane=0, start=0)
    b = add_clip(c, lane=1, start=0)
    seek(c, 0.1)
    c.send("object.set_gain", {"ids": [a], "db": -12})
    m_a = add(c, src_cc(dev, 20), t_param(a, "volume"), takeover="jump")

    def sweep(n, lo, hi):
        for i in range(n):
            cc(c, dev, 20, lo + (hi - lo) * i / max(1, n - 1))

    # ── A ---------------------------------------------------------------------------------------------------
    section("A  a sweep is one gesture")
    reset(c)
    cc(c, dev, 20, 0.5)                                    # first message: absorbed, no point
    check("an absorbed first message opens no point", points(c) == 0, router(c))
    sweep(12, 0.2, 0.9)
    check("12 CCs, ONE undo point", points(c) == 1, router(c))
    after = volume(c, a)
    check("the volume moved (≈ −9.6 dB)", near(after, -9.6, 0.3), after)
    c.send("edit.undo")
    check("⌘Z puts the volume back where it was before the whole gesture", near(volume(c, a), -12.0, 0.05), volume(c, a))
    c.send("edit.redo")
    check("⇧⌘Z lays the last value again", near(volume(c, a), after, 0.05), volume(c, a))

    # ── B ---------------------------------------------------------------------------------------------------
    section("B  after 0.5 s of rest, a new gesture")
    time.sleep(0.7)
    sweep(6, 0.9, 0.3)
    check("a second sweep after a pause is a second point", points(c) == 2, router(c))
    second = volume(c, a)
    c.send("edit.undo")
    check("⌘Z takes back only that one (back to the first sweep's end)", near(volume(c, a), after, 0.05), (volume(c, a), after, second))
    c.send("edit.redo")

    # ── C ---------------------------------------------------------------------------------------------------
    section("C  somebody else's gesture cuts the coalescing")
    n0 = points(c)
    sweep(3, 0.4, 0.5)
    check("the sweep right after the previous one joins it only if nothing came between (it may open one: > 0.5 s)",
          points(c) - n0 in (0, 1), points(c) - n0)
    n1 = points(c)
    c.send("object.set_pan", {"ids": [b], "pan": 0.3})       # an unrelated gesture pushes its own point
    sweep(3, 0.5, 0.6)
    check("another gesture came in between: the knob's next move opens a NEW point", points(c) - n1 == 1, (n1, points(c)))
    n2 = points(c)
    c.send("edit.undo")                                      # takes back the knob's point
    sweep(3, 0.6, 0.7)
    check("after a ⌘Z the next move is a new point too", points(c) - n2 == 1, (n2, points(c)))

    # ── D ---------------------------------------------------------------------------------------------------
    section("D  several targets, one point; nothing changed, no point")
    time.sleep(0.7)
    m_b = add(c, src_cc(dev, 20), t_param(b, "volume"), takeover="jump")
    n = points(c)
    cc(c, dev, 20, 0.30)
    cc(c, dev, 20, 0.35)
    check("one event on two targets (a and b): one point for the first move, the second joins", points(c) - n == 1, (n, points(c)))
    check("both targets moved", near(volume(c, a), volume(c, b), 0.05) and volume(c, a) < -50, (volume(c, a), volume(c, b)))
    n = points(c)
    o = cc(c, dev, 20, 0.35)
    check("the same position again: reported unchanged", all(x["reason"] == "unchanged" for x in o), o)
    time.sleep(0.7)
    check("... and opens no point even after a pause", (cc(c, dev, 20, 0.35), points(c) - n)[1] == 0, (n, points(c)))
    c.send("mapping.remove", {"id": m_b})

    # ── E ---------------------------------------------------------------------------------------------------
    section("E  buttons")
    m_mute = add(c, src_note(dev, 60), t_mute(a))
    n = points(c)
    press(c, src_note(dev, 60))
    check("a press is a point", points(c) - n == 1 and obj(c, a)["muted"] is True, (n, points(c)))
    release(c, src_note(dev, 60))
    check("a toggle's note-off pushes nothing", points(c) - n == 1)
    c.send("edit.undo")
    check("⌘Z un-mutes", obj(c, a)["muted"] is False)
    c.send("mapping.remove", {"id": m_mute})
    m_mom = add(c, src_note(dev, 61), t_mute(a), mode="momentary")
    n = points(c)
    press(c, src_note(dev, 61))
    check("momentary: the press mutes and opens a point", obj(c, a)["muted"] is True and points(c) - n == 1)
    release(c, src_note(dev, 61))
    check("momentary: the release un-mutes and pushes NOTHING", obj(c, a)["muted"] is False and points(c) - n == 1, (n, points(c)))
    c.send("edit.undo")
    check("⌘Z takes back the press (the object is un-muted, as before)", obj(c, a)["muted"] is False)
    c.send("mapping.remove", {"id": m_mom})

    # ── F ---------------------------------------------------------------------------------------------------
    section("F  the mappings are outside the history")
    count = c.send("mapping.list")["count"]
    time.sleep(0.7)
    sweep(4, 0.1, 0.2)
    m_extra = add(c, src_cc(dev, 99), t_param(a, "pan"))
    c.send("edit.undo")                                       # undoes the sweep
    check("⌘Z does not remove a mapping created after the gesture", c.send("mapping.list")["count"] == count + 1)
    c.send("mapping.remove", {"id": m_extra})
    c.send("edit.undo")
    check("⌘Z does not bring a removed mapping back", c.send("mapping.list")["count"] == count)

    # ── G ---------------------------------------------------------------------------------------------------
    section("G  nothing is left unrecoverable")
    ids = {o["id"] for o in c.send("object.list")["objects"]}
    check("both objects are still there", {a, b} <= ids, ids)
    ms = mstate(c, m_a)
    check("the mapping still finds its target and it is active", ms["target_found"] and ms["active_now"], ms)
    time.sleep(0.7)
    cc(c, dev, 20, 0.5)
    check("the controller goes on working after the undos", near(volume(c, a), -48.0, 0.3), volume(c, a))


run(BIN, "undo", body)
