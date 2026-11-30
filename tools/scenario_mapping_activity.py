#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Control mappings, INCREMENT 3 of docs/plan_midi_mapping.md: WHICH targets a controller drives — the objects under
the head (the caret when stopped, the playhead when rolling), seen through every group above them and through the fold of
a looping group. An infinite bus is always active; a muted object stays active.

  A  two clips at different places: the cursor decides which one a CC moves; `mapping.activity` and `mapping.state` agree
  B  the head while rolling is the playhead, while stopped the cursor (`position_source`)
  C  a child inside a group: active only where the group AND the child are
  D  a LOOPING group: its child is active on every lap
  E  an infinite aux is active everywhere; a muted object is active (a controller can un-mute it)
  F  `t` asks the question for another instant without moving anything
  G  the index follows the model: moving an object moves its activity (no stale window)

    ./scenario_mapping_activity.py /path/to/objekat.app

Headless only (`--virtual-audio --virtual-midi`). Exit: 0 if every assertion passes, 1 otherwise, 2 on bad usage.
"""
import time
from mapping_scenario_common import *

BIN = usage(__doc__)


def active_ids(c, **kw):
    r = c.send("mapping.activity", kw or None)
    return {x["mapping_id"] for x in r["active"]}, set(r["inactive"]), set(r["orphans"]), r


def body(c):
    dev = device(c)
    a = add_clip(c, lane=0, start=0)        # 0 … 0.4 s
    b = add_clip(c, lane=1, start=10)       # 10 … 10.4 s
    m_a = add(c, src_cc(dev, 20), t_param(a, "volume"), takeover="jump")
    m_b = add(c, src_cc(dev, 21), t_param(b, "volume"), takeover="jump")

    # ── A ---------------------------------------------------------------------------------------------------
    section("A  the cursor decides")
    seek(c, 0.2)
    on, off, orph, r = active_ids(c)
    check("under the caret: a is active, b is not", m_a in on and m_b in off and not orph, r)
    check("the head is the cursor while stopped", r["position_source"] == "cursor" and abs(r["position"] - 0.2) < 0.01, r)
    reset(c)
    cc(c, dev, 20, 0.5); cc(c, dev, 21, 0.5)
    o20 = cc(c, dev, 20, 1.0)
    o21 = cc(c, dev, 21, 1.0)
    check("a CC moves the active object", outcome_for(o20, m_a) and volume(c, a) > -0.5, volume(c, a))
    check("... and not the one that is elsewhere (no outcome, no change)", o21 == [] and volume(c, b) == 0.0)
    seek(c, 10.2)
    on, off, _, _ = active_ids(c)
    check("the head moved: now b, no longer a", m_b in on and m_a in off)
    cc(c, dev, 21, 0.0)
    check("the CC that was inactive acts at once, with no new « first message »", volume(c, b) < -90, volume(c, b))
    st = state(c)
    check("`mapping.state` agrees on `active_now`", [m["active_now"] for m in st["mappings"]] == [False, True], st)
    check("an inactive knob's position is still followed",
          abs(mstate(c, m_a)["last_controller_value"] - 1.0) < 0.01)
    seek(c, 0.4)
    on, off, _, _ = active_ids(c)
    check("the end of a window is exclusive (0.4 is no longer a)", m_a in off, (on, off))

    # ── B ---------------------------------------------------------------------------------------------------
    section("B  while rolling and after the stop")
    seek(c, 0.05)
    c.send("transport.play")
    r = c.send("mapping.activity")
    check("playing: the head is the playhead", r["position_source"] == "playhead", r)
    c.send("transport.stop")
    seek(c, 0.1)
    c.send("transport.play")
    c.send("transport.stop")
    r = c.send("mapping.activity")
    check("stopped again: back to the cursor", r["position_source"] == "cursor", r)

    # ── C ---------------------------------------------------------------------------------------------------
    section("C  a child of a group")
    k1 = add_clip(c, lane=2, start=20)       # 20 … 20.4
    k2 = add_clip(c, lane=3, start=25)       # 25 … 25.4
    grp = c.send("group.create", {"ids": [k1, k2]})["id"]
    m_k1 = add(c, src_cc(dev, 22), t_param(k1, "volume"), takeover="jump")
    m_k2 = add(c, src_cc(dev, 23), t_param(k2, "volume"), takeover="jump")
    m_g = add(c, src_cc(dev, 24), t_param(grp, "volume"), takeover="jump")
    on, off, _, r = active_ids(c, t=20.2)
    check("inside the first child: the child and the group are active, the other child is not",
          m_k1 in on and m_g in on and m_k2 in off, r)
    on, off, _, _ = active_ids(c, t=22.0)
    check("inside the group between the children: only the group", m_g in on and m_k1 in off and m_k2 in off)
    on, off, _, _ = active_ids(c, t=26.0)
    check("after the group's window nothing is active", {m_k1, m_k2, m_g} <= off)

    # ── D ---------------------------------------------------------------------------------------------------
    section("D  a looping group: active on every lap")
    j1 = add_clip(c, lane=4, start=40)       # 40 … 40.4
    lg = c.send("group.create", {"ids": [j1]})["id"]
    c.send("object.set_loop", {"id": lg, "enabled": True})
    c.send("object.set_loop_range", {"id": lg, "start": 0, "end": 1.0})
    c.send("object.set_duration", {"id": lg, "duration": 5.0})
    m_j = add(c, src_cc(dev, 25), t_param(j1, "volume"), takeover="jump")
    info = obj(c, lg)
    check("the group loops over 1 s inside a 5 s window", info["loop"] is True and abs(info["duration"] - 5.0) < 0.01, info)
    on, _, _, _ = active_ids(c, t=40.2)
    check("lap 1: the child is active", m_j in on)
    on, off, _, _ = active_ids(c, t=41.2)
    check("lap 2 (41.2 folds onto 40.2): the child is active again", m_j in on, (on, off))
    on, off, _, _ = active_ids(c, t=43.2)
    check("lap 4: still", m_j in on)
    on, off, _, _ = active_ids(c, t=40.7)
    check("where the pattern has nothing (40.7) it is not", m_j in off)
    on, off, _, _ = active_ids(c, t=45.2)
    check("past the group's window it is not", m_j in off)

    # ── E ---------------------------------------------------------------------------------------------------
    section("E  an infinite bus; a muted object")
    aux = c.send("aux.create", {"start": 0, "end": 4, "lane": 6})["id"]
    c.send("object.set_infinite", {"id": aux, "on": True})
    m_x = add(c, src_cc(dev, 26), t_param(aux, "volume"), takeover="jump")
    on, _, _, _ = active_ids(c, t=9999)
    check("an infinite aux is active at 9999 s", m_x in on)
    c.send("object.set_mute", {"ids": [a], "muted": True})
    on, _, _, _ = active_ids(c, t=0.2)
    check("a muted object is still active", m_a in on)
    m_mute = add(c, src_note(dev, 60), t_mute(a))
    seek(c, 0.2)
    o = press(c, src_note(dev, 60))
    release(c, src_note(dev, 60))
    check("... which is what lets a controller un-mute it", o and o[0]["ran"] and obj(c, a)["muted"] is False, o)

    # ── F ---------------------------------------------------------------------------------------------------
    section("F  asking about another instant moves nothing")
    seek(c, 0.2)
    r = c.send("mapping.state", {"t": 10.2})
    check("`t` is « given », the cursor is untouched",
          r["position_source"] == "given" and abs(c.send("transport.state")["cursor"] - 0.2) < 0.01, r["position_source"])
    check("the answers are those of that instant",
          [m["active_now"] for m in r["mappings"] if m["id"] in (m_a, m_b)] == [False, True])

    # ── G ---------------------------------------------------------------------------------------------------
    section("G  the index follows the model")
    c.send("object.move", {"id": a, "start": 5.0, "snap": False})
    on, off, _, _ = active_ids(c, t=0.2)
    check("a moved object is not active at its old place", m_a in off)
    on, off, _, _ = active_ids(c, t=5.2)
    check("... and is at its new one", m_a in on)
    c.send("edit.undo")
    on, off, _, _ = active_ids(c, t=0.2)
    check("after an undo it is back", m_a in on, (on, off))


run(BIN, "activity", body)
