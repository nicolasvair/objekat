#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Control mappings, INCREMENT 3 of docs/plan_midi_mapping.md (2.8, 2.15): ORPHANS. A mapping whose target has gone stays
in the project, inert, and works again when the target comes back. Nothing raises.

  A  an object removed: `target_found` false, the controller does nothing and says nothing; ⌘Z brings it back and the
     mapping works again
  B  an object inside a group that is removed with it; a send whose aux is removed; a plugin removed
  C  a source whose device is not plugged in: kept, inert (`source_live` false); a note or CC from another device does not
     reach it
  D  a mapping to a mute of an object that is gone; an action is never an orphan
  E  the project keeps the orphans: save, reopen, they are still there, still inert, and the live ones still work
  F  the router's memory does not keep what a removed mapping left (its knob, its toggle)

    ./scenario_mapping_orphan.py /path/to/objekat.app

Headless only (`--virtual-audio --virtual-midi`). Exit: 0 if every assertion passes, 1 otherwise, 2 on bad usage.
"""
import os, tempfile
from mapping_scenario_common import *

BIN = usage(__doc__)


def body(c):
    dev = device(c)
    a = add_clip(c, lane=0, start=0)
    b = add_clip(c, lane=1, start=0)
    aux = c.send("aux.create", {"start": 0, "end": 4, "lane": 3})["id"]
    c.send("send.set_level", {"id": b, "aux": aux, "db": -20})
    plug = c.send("plugin.add", {"host": b, "identifier": "lowpass"})["plugin"]["id"]
    seek(c, 0.1)
    m_a = add(c, src_cc(dev, 20), t_param(a, "volume"), takeover="jump")
    m_mute = add(c, src_note(dev, 60), t_mute(a))
    m_snd = add(c, src_cc(dev, 21), t_param(b, "send:" + aux), takeover="jump")
    m_plg = add(c, src_cc(dev, 22), t_param(b, "plugin:%s:frequency" % plug), takeover="jump")
    m_act = add(c, src_key(111), t_action("transport.playStop"))
    reset(c)
    for n in (20, 21, 22):
        cc(c, dev, n, 0.5)

    # ── A ---------------------------------------------------------------------------------------------------
    section("A  an object that is removed")
    c.send("object.remove", {"ids": [a]})
    ms = mstate(c, m_a)
    check("the mapping stays, target_found is false, it is not active", ms["target_found"] is False and ms["active_now"] is False, ms)
    check("the mapping is still in the list", m_a in [m["id"] for m in c.send("mapping.list")["mappings"]])
    check("the controller does nothing and raises nothing", cc(c, dev, 20, 0.9) == [] and press(c, src_note(dev, 60)) == [])
    release(c, src_note(dev, 60))
    on, off, orph = [set(x) for x in (
        {y["mapping_id"] for y in c.send("mapping.activity")["active"]},
        c.send("mapping.activity")["inactive"], c.send("mapping.activity")["orphans"])]
    check("`mapping.activity` calls both orphans by name", {m_a, m_mute} <= orph and not ({m_a, m_mute} & on), orph)
    c.send("edit.undo")
    ms = mstate(c, m_a)
    check("⌘Z brings the object back: the mapping finds it again", ms["target_found"] is True and ms["active_now"] is True, ms)
    cc(c, dev, 20, 0.25)
    check("and works again (CC 0.25 → −72 dB)", near(volume(c, a), -72.0), volume(c, a))

    # ── B ---------------------------------------------------------------------------------------------------
    section("B  a group removed with its child; a send; a plugin")
    k = add_clip(c, lane=5, start=0)
    g = c.send("group.create", {"ids": [k]})["id"]
    m_k = add(c, src_cc(dev, 23), t_param(k, "volume"), takeover="jump")
    check("a child in a group is found and active under the head", mstate(c, m_k)["target_found"] and mstate(c, m_k)["active_now"])
    c.send("object.remove", {"ids": [g]})
    check("removing the group orphans the child's mapping", mstate(c, m_k)["target_found"] is False)
    check("... silently", cc(c, dev, 23, 0.3) == [] and cc(c, dev, 23, 0.8) == [])
    c.send("send.remove", {"id": b, "aux": aux})
    check("a send that is removed: its mapping is an orphan", mstate(c, m_snd)["target_found"] is False)
    check("... silently", cc(c, dev, 21, 0.9) == [])
    c.send("plugin.remove", {"host": b, "plugin": plug})
    check("a plugin that is removed: its mapping is an orphan", mstate(c, m_plg)["target_found"] is False)
    check("... silently", cc(c, dev, 22, 0.9) == [])

    # ── C ---------------------------------------------------------------------------------------------------
    section("C  a device that is not there")
    ghost = {"type": "midiCC", "device": {"id": "unplugged-1", "name": "Unplugged Controller"}, "channel": 1, "number": 20}
    m_ghost = add(c, ghost, t_param(a, "volume"), takeover="jump")
    ms = mstate(c, m_ghost)
    check("kept, target found, but the source is not live: not active", ms["target_found"] and ms["source_live"] is False and ms["active_now"] is False, ms)
    before = volume(c, a)
    cc(c, dev, 20, 0.0)
    cc(c, dev, 20, 0.5)
    check("a CC 20 of ANOTHER device never reaches it (only the live mapping moved the volume)",
          near(volume(c, a), -48.0, 0.3) and mstate(c, m_ghost)["last_controller_value"] is None, (before, volume(c, a)))

    # ── D ---------------------------------------------------------------------------------------------------
    section("D  actions are never orphans")
    ms = mstate(c, m_act)
    check("an action is found and active", ms["target_found"] is True and ms["active_now"] is True, ms)

    # ── E ---------------------------------------------------------------------------------------------------
    section("E  the project keeps its orphans")
    d = tempfile.mkdtemp(prefix="objk-orphan-")
    path = os.path.join(d, "orphans.objekat")
    c.send("project.save_as", {"path": path})
    n_before = c.send("mapping.list")["count"]
    c.send("project.open", {"path": path})
    c.send("wait_idle", {"timeout_ms": 20000})
    lst = c.send("mapping.list")
    check("every mapping came back with the project", lst["count"] == n_before, (lst["count"], n_before))
    found = {m["id"]: m["target_found"] for m in lst["mappings"]}
    check("the orphans are still orphans, the live ones still live",
          found[m_k] is False and found[m_snd] is False and found[m_plg] is False
          and found[m_a] is True and found[m_act] is True, found)
    seek(c, 0.1)
    reset(c)
    cc(c, dev, 20, 0.5)
    o = cc(c, dev, 20, 0.5)
    check("a live mapping works after the reload", outcome_for(o, m_a) is not None and near(volume(c, a), -48.0, 0.3), (o, volume(c, a)))
    check("the orphans stay silent after the reload", cc(c, dev, 23, 0.7) == [] and cc(c, dev, 21, 0.7) == [])

    # ── F ---------------------------------------------------------------------------------------------------
    section("F  the router forgets a removed mapping")
    m_t = add(c, src_note(dev, 62), t_mute(a))
    press(c, src_note(dev, 62))
    release(c, src_note(dev, 62))
    c.send("mapping.remove", {"id": m_t})
    st = state(c)
    check("a removed mapping leaves no state behind (not in `mapping.state`)", m_t not in [m["id"] for m in st["mappings"]])
    o = press(c, src_note(dev, 62))
    release(c, src_note(dev, 62))
    check("its note now passes to nobody: no outcome", o == [], o)


run(BIN, "orphan", body)
