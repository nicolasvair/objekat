#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Control mappings, INCREMENT 3 of docs/plan_midi_mapping.md: the targets that belong to NO window — a plugin of a stem
and a plugin of the Main bus (`stem_id: "main"`). They are always active, wherever the head is.

  A  a CC on a parameter of a plugin of the Main bus: applied with the head anywhere (0, far past every object)
  B  the same on a plugin of a named stem
  C  the two at once, from two knobs; the plugin's own range (0…1 over 10…22000 Hz) is the law
  D  a plugin removed: the mapping is an orphan, the controller does nothing and nothing breaks; a plugin added back
     under a new key is another target
  E  a stem plugin write is NOT an O(N) walk of the tree, and is outside the objects' undo (no object is « unrecoverable »)

    ./scenario_mapping_stems.py /path/to/objekat.app

Headless only (`--virtual-audio --virtual-midi`). Exit: 0 if every assertion passes, 1 otherwise, 2 on bad usage.
"""
from mapping_scenario_common import *

BIN = usage(__doc__)


def freq(c, plug):
    return c.send("plugin.get_params", {"plugin": plug})["params"][0]["value"]


def body(c):
    dev = device(c)
    a = add_clip(c, lane=0, start=0)
    main = c.send("stem.list")["main"]
    stem = c.send("stem.add", {"name": "Drums"})["id"]
    p_main = c.send("plugin.add", {"host": main, "identifier": "lowpass"})["plugin"]["id"]
    p_stem = c.send("plugin.add", {"host": stem, "identifier": "lowpass"})["plugin"]["id"]

    # ── A ---------------------------------------------------------------------------------------------------
    section("A  a plugin of the Main bus, the head anywhere")
    m_main = add(c, src_cc(dev, 40), t_stem_plugin("main", p_main, "frequency"), takeover="jump")
    reset(c)
    seek(c, 500)                       # nothing of the project is anywhere near
    check("the mapping is active whatever the head does (a bus has no window)",
          mstate(c, m_main)["active_now"] is True and mstate(c, m_main)["target_found"] is True, mstate(c, m_main))
    check("the first message is absorbed", cc(c, dev, 40, 0.5) == [])
    o = outcome_for(cc(c, dev, 40, 1.0), m_main)
    check("CC 1 → the top of the plugin's range", o and o["ran"] and abs(o["value"] - 1.0) < 1e-3, o)
    check("... the engine really holds 22000 Hz", abs(freq(c, p_main) - 22000) < 5, freq(c, p_main))
    cc(c, dev, 40, 0.0)
    check("CC 0 → 10 Hz", abs(freq(c, p_main) - 10) < 5, freq(c, p_main))
    seek(c, 0)
    cc(c, dev, 40, 0.5)
    check("and the same with the head at 0 (CC 0.5 → mid range)", abs(freq(c, p_main) - 11005) < 20, freq(c, p_main))

    # ── B ---------------------------------------------------------------------------------------------------
    section("B  a plugin of a named stem")
    m_stem = add(c, src_cc(dev, 41), t_stem_plugin(stem, p_stem, "frequency"), takeover="jump")
    cc(c, dev, 41, 0.0)
    cc(c, dev, 41, 0.25)
    check("CC 0.25 → a quarter of the range (about 5507 Hz)", abs(freq(c, p_stem) - 5507.5) < 30, freq(c, p_stem))
    check("the Main's plugin is not touched by that knob", abs(freq(c, p_main) - 11005) < 20, freq(c, p_main))

    # ── C ---------------------------------------------------------------------------------------------------
    section("C  the plugin's own ends")
    m_rng = add(c, src_cc(dev, 42), t_stem_plugin(stem, p_stem, "frequency"), takeover="jump", min=0.5, max=1.0)
    cc(c, dev, 42, 0.0)
    cc(c, dev, 42, 0.0)
    check("ends 0.5…1: CC 0 → half range", abs(freq(c, p_stem) - 11005) < 30, freq(c, p_stem))
    r = c.send("mapping.add", {"source": src_cc(dev, 43), "target": t_stem_plugin(stem, p_stem, "frequency"), "max": 2})
    check("a range outside 0…1 is brought back to it, and said so (M-APP-06)", r.get("limited") == {"max": 1}, r)
    c.send("mapping.remove", {"id": r["mapping"]["id"]})

    # ── D ---------------------------------------------------------------------------------------------------
    section("D  a plugin that has gone: an orphan, inert")
    c.send("plugin.remove", {"host": stem, "plugin": p_stem})
    ms = mstate(c, m_stem)
    check("its mapping is an orphan (target_found false, not active)", ms["target_found"] is False and ms["active_now"] is False, ms)
    check("the controller moves nothing and raises nothing", cc(c, dev, 41, 0.9) == [] and cc(c, dev, 41, 0.1) == [])
    check("the other mappings go on working", outcome_for(cc(c, dev, 40, 0.75), m_main) is not None)
    act = c.send("mapping.activity")
    check("`mapping.activity` lists the orphan", m_stem in act["orphans"] and m_main in [x["mapping_id"] for x in act["active"]], act)

    # ── E ---------------------------------------------------------------------------------------------------
    section("E  cost and undo")
    r0 = router(c)
    for i in range(30):
        cc(c, dev, 40, (i % 10) / 10.0)
    r1 = router(c)
    check("30 CCs on a bus plugin: no walk of the tree", r1["activity_builds"] - r0["activity_builds"] <= 1, (r0, r1))
    vol0 = obj(c, a)["volume_db"]
    c.send("edit.undo")
    check("an undo after a controller's plugin moves does not damage the objects",
          obj(c, a)["volume_db"] == vol0 and c.send("mapping.list")["count"] == 3, c.send("mapping.list")["mappings"])


run(BIN, "stems", body)
