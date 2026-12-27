#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Control mappings, INCREMENT 3 of docs/plan_midi_mapping.md (2.10): the UNDO of what a controller does. A knob's
movements are one gesture (coalesced like the wheel's, 0.5 s, per source); a button press is a point of its own, its
release never; an event that changes nothing leaves no point. The mappings themselves are in the history too (M-CTL-01).

  A  a sweep of CCs is ONE undo point; ⌘Z puts the value back, ⇧⌘Z lays it again
  B  after 0.5 s of rest a new sweep is a new point; ⌘Z takes back only that one
  C  somebody else's gesture between two sweeps cuts the coalescing
  D  one event on two targets is one point; a value that changes nothing opens none
  E  a button press is a point; a momentary release is not
  F  the mappings are in the history: making, changing, removing one is one step each, and ⌘Z of anything else leaves them alone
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
    check("⌘Z passes over the press that came back to where it was (M-APP-07): it takes back the mapping made before it",
          obj(c, a)["muted"] is False and m_mom not in [m["id"] for m in c.send("mapping.list")["mappings"]])

    # ── F ---------------------------------------------------------------------------------------------------
    section("F  the mappings are in the history (M-CTL-01)")
    lst = lambda: c.send("mapping.list")["mappings"]
    for old in lst(): c.send("mapping.remove", {"id": old["id"]})
    m_a = add(c, src_cc(dev, 20), t_param(a, "volume"), takeover="jump")
    base = lst()
    m_extra = add(c, src_cc(dev, 99), t_param(b, "pan"))
    made = lst()
    c.send("edit.undo")
    check("⌘Z takes back a mapping just made", lst() == base, lst())
    c.send("edit.redo")
    check("⇧⌘Z gives it back, the same", lst() == made, lst())
    c.send("mapping.update", {"id": m_extra, "invert": True, "feedback": True})
    changed = lst()
    c.send("mapping.update", {"id": m_extra, "invert": True})                # nothing changes
    c.send("edit.undo")
    check("one ⌘Z takes back a change (and an update that changes nothing laid no step)", lst() == made, lst())
    c.send("edit.redo")
    check("⇧⌘Z lays the change again", lst() == changed, lst())
    c.send("mapping.remove", {"id": m_a})                                    # the first of the list
    check("removed", len(lst()) == len(changed) - 1)
    c.send("edit.undo")
    check("⌘Z brings a removed mapping back, at its place", lst() == changed, lst())
    cc(c, dev, 20, 0.5); time.sleep(0.6)
    # A bound being swept: one step, and what it moved goes back with it.
    reset(c); cc(c, dev, 20, 0.5); cc(c, dev, 20, 0.6)
    vol = volume(c, a)
    before = lst()
    for x in (-3.0, -4.0, -6.0, -12.0): c.send("mapping.update", {"id": m_a, "max": x})
    check("the swept travel moves the target at once", not near(volume(c, a), vol, 0.5), (volume(c, a), vol))
    c.send("edit.undo")
    check("ONE ⌘Z takes the whole sweep back, and what it moved", lst() == before and near(volume(c, a), vol, 0.05),
          (volume(c, a), vol))
    # Something else undone leaves the mappings alone.
    c.send("object.set_pan", {"ids": [b], "pan": -0.4})
    now = lst()
    c.send("edit.undo")
    check("⌘Z of another gesture does not touch the mappings", lst() == now)
    c.send("batch", {"commands": [
        {"cmd": "mapping.update", "params": {"id": m_extra, "invert": False}}, {"cmd": "mapping.remove", "params": {"id": m_a}}]})
    c.send("edit.undo")
    check("a batch of two is one step", lst() == now, lst())
    c.send("mapping.remove", {"id": m_extra})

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
