#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Control mappings, INCREMENT 3 of docs/plan_midi_mapping.md: a controller APPLIED to its targets. A CC (or a note)
reaches the router, which writes the volume, the pan, a send, a plugin parameter or a mute of the objects under the head.

  A  volume: the first message of a knob is absorbed, then a CC lays −96…0 dB (jump)
  B  pan, send level and a plugin parameter, each in its own law; custom ends, `min > max`, `invert`
  C  one CC, two mappings: both targets move; a note on a mute toggles it (rising edge only)
  D  a value that changes nothing is reported « unchanged » and writes nothing
  E  a burst of CCs costs no O(N) walk of the tree each (the router's own writes are adopted)
  F  the real road: `midi.virtual.send` through the engine's filter ends on the target
  G  the mapping's own bookkeeping: events_routed / writes_applied grow, the outcomes name the mapping

    ./scenario_mapping_apply.py /path/to/objekat.app

Headless only (`--virtual-audio --virtual-midi`). Exit: 0 if every assertion passes, 1 otherwise, 2 on bad usage.
"""
import time
from mapping_scenario_common import *

BIN = usage(__doc__)


def settle(c, timeout=10):
    end = time.time() + timeout
    while time.time() < end:
        if c.send("midi.virtual.status")["pending"] == 0 and c.send("mapping.midi_filter")["queued"] == 0:
            return
        time.sleep(0.03)


def body(c):
    dev = device(c)
    a = add_clip(c, lane=0, start=0)
    b = add_clip(c, lane=1, start=0)
    aux = c.send("aux.create", {"start": 0, "end": 4, "lane": 3})["id"]
    c.send("send.set_level", {"id": a, "aux": aux, "db": -30})
    plug = c.send("plugin.add", {"host": a, "identifier": "lowpass"})["plugin"]["id"]
    seek(c, 0.1)                       # under the head: a and b (0…0.4 s)

    # ── A ---------------------------------------------------------------------------------------------------
    section("A  volume: absorbed first message, then the travel −96…0 dB")
    m_vol = add(c, src_cc(dev, 20), t_param(a, "volume"), takeover="jump")
    reset(c)
    check("the first message of a source writes nothing (it only says where the knob is)", cc(c, dev, 20, 0.5) == [])
    check("... and the object is untouched", near(volume(c, a), 0.0, 0.01), volume(c, a))
    check("... the router remembers the knob", near(mstate(c, m_vol)["last_controller_value"], 0.5, 0.01))
    o = outcome_for(cc(c, dev, 20, 0.5), m_vol)
    check("CC 0.5 lays −48 dB", o and o["ran"] and o["kind"] == "write" and near(o["value"], -48.0), o)
    check("the volume really is there", near(volume(c, a), -48.0), volume(c, a))
    cc(c, dev, 20, 1.0)
    check("the top of the knob is 0 dB", near(volume(c, a), 0.0, 0.01), volume(c, a))
    cc(c, dev, 20, 0.0)
    check("the bottom of the knob is −96 dB", near(volume(c, a), -96.0, 0.01), volume(c, a))
    check("the other object under the head is left alone", near(volume(c, b), 0.0, 0.01))

    # ── B ---------------------------------------------------------------------------------------------------
    section("B  pan, send, plugin parameter; custom ends, min > max, invert")
    c.send("mapping.remove", {"id": m_vol})
    m_pan = add(c, src_cc(dev, 21), t_param(a, "pan"), takeover="jump")
    m_snd = add(c, src_cc(dev, 22), t_param(a, "send:" + aux), takeover="jump")
    m_plg = add(c, src_cc(dev, 23), t_param(a, "plugin:%s:frequency" % plug), takeover="jump")
    m_rng = add(c, src_cc(dev, 24), t_param(b, "volume"), takeover="jump", min=-20, max=0)
    m_bkw = add(c, src_cc(dev, 25), t_param(b, "pan"), takeover="jump", min=1, max=-1)
    m_inv = add(c, src_cc(dev, 26), t_param(b, "volume"), takeover="jump", invert=True, min=-20, max=0)
    reset(c)
    for n in (21, 22, 23, 24, 25, 26):
        cc(c, dev, n, 0.5)             # first messages
    cc(c, dev, 21, 0.25)
    check("pan runs −1…1: CC 0.25 → −0.5", near(obj(c, a)["pan"], -0.5, 0.06), obj(c, a)["pan"])
    cc(c, dev, 22, 0.5)
    snd = obj(c, a)["sends"][0]
    check("send runs −60…0 dB: CC 0.5 → −30", near(snd.get("level_db", snd.get("db")), -30.0, 0.6), snd)
    cc(c, dev, 23, 1.0)
    params = c.send("plugin.get_params", {"plugin": plug})["params"]
    check("plugin parameter runs its own range: CC 1 → the top (22000 Hz)", near(params[0]["value"], 22000, 5), params)
    cc(c, dev, 23, 0.0)
    params = c.send("plugin.get_params", {"plugin": plug})["params"]
    check("... CC 0 → the bottom (10 Hz)", near(params[0]["value"], 10, 5), params)
    cc(c, dev, 24, 0.5)
    check("the mapping's own ends win: −20…0, the middle is −10 dB", near(volume(c, b), -10.0), volume(c, b))
    cc(c, dev, 25, 0.25)
    check("min > max runs backwards: pan 1…−1, CC 0.25 → +0.5", near(obj(c, b)["pan"], 0.5, 0.06), obj(c, b)["pan"])
    cc(c, dev, 26, 0.25)
    check("invert: CC 0.25 on −20…0 → −5 dB", near(volume(c, b), -5.0), volume(c, b))

    # ── C ---------------------------------------------------------------------------------------------------
    section("C  one CC, several mappings; a note on a mute")
    c.send("object.set_pan", {"ids": [b], "pan": 0})
    m_mv = add(c, src_cc(dev, 30), t_param(a, "volume"), takeover="jump")
    m_mp = add(c, src_cc(dev, 30), t_param(b, "pan"), takeover="jump")
    cc(c, dev, 30, 0.5)
    outs = cc(c, dev, 30, 0.75)
    check("two mappings on the same CC: two outcomes, both ran",
          len(outs) == 2 and all(o["ran"] for o in outs), outs)
    check("both targets moved", near(volume(c, a), -24.0) and near(obj(c, b)["pan"], 0.5, 0.06),
          (volume(c, a), obj(c, b)["pan"]))
    m_mute = add(c, src_note(dev, 60), t_mute(b))
    o = outcome_for(press(c, src_note(dev, 60)), m_mute)
    check("a note-on toggles the mute ON", o and o["ran"] and o["value"] == 1 and obj(c, b)["muted"] is True, o)
    check("the note-off does nothing", release(c, src_note(dev, 60)) == [] and obj(c, b)["muted"] is True)
    o = outcome_for(press(c, src_note(dev, 60)), m_mute)
    check("the next note-on toggles it OFF", o and o["ran"] and o["value"] == 0 and obj(c, b)["muted"] is False, o)
    release(c, src_note(dev, 60))
    seek(c, 30)
    o = press(c, src_note(dev, 60))
    check("an object that is not under the head is not touched (muted stays off)",
          o == [] and obj(c, b)["muted"] is False, o)
    release(c, src_note(dev, 60))
    seek(c, 0.1)

    # ── D ---------------------------------------------------------------------------------------------------
    section("D  a value that changes nothing")
    cc(c, dev, 30, 0.5)
    cc(c, dev, 30, 0.5)
    outs = cc(c, dev, 30, 0.5)
    o = outcome_for(outs, m_mv)
    check("the same position again: reported « unchanged », not applied", o and o["ran"] is False and o["reason"] == "unchanged", o)

    # ── E ---------------------------------------------------------------------------------------------------
    section("E  a burst costs no walk of the tree each")
    reset(c)
    cc(c, dev, 30, 0.0)
    before = router(c)
    for i in range(1, 41):
        cc(c, dev, 30, i / 40.0)
    after = router(c)
    check("40 CCs routed", after["events_routed"] - before["events_routed"] == 40, (before, after))
    check("... at most one rebuild of the activity index for the whole burst",
          after["activity_builds"] - before["activity_builds"] <= 1, (before, after))
    check("... the router's own writes were adopted instead", after["activity_adopted"] >= 20, after)
    check("... the volume followed (CC 1 → 0 dB)", near(volume(c, a), 0.0, 0.01), volume(c, a))

    # ── F ---------------------------------------------------------------------------------------------------
    section("F  the real road: the filter consumes, the router applies")
    c.send("mapping.midi_filter", {"reset_counters": True})
    reset(c)
    c.send("midi.virtual.send", {"events": [{"kind": "cc", "note": 30, "velocity": 0, "delay_ms": 0, "channel": 1},
                                            {"kind": "cc", "note": 30, "velocity": 64, "delay_ms": 20, "channel": 1}]})
    settle(c)
    s = c.send("mapping.midi_filter")
    check("the two CCs were consumed and delivered", s["consumed"] == 2 and s["delivered"] >= 1, s)
    check("the target followed the controller (CC 64 → about −48 dB)", near(volume(c, a), -47.6, 0.6), volume(c, a))

    # ── G ---------------------------------------------------------------------------------------------------
    section("G  bookkeeping")
    r = router(c)
    check("events_routed and writes_applied count", r["events_routed"] >= 2 and r["writes_applied"] >= 1, r)
    st = state(c)
    check("`mapping.state` answers every mapping", st["count"] == len(c.send("mapping.list")["mappings"]), st["count"])
    check("every mapping of this scenario is active under the head and its source is live",
          all(m["active_now"] and m["source_live"] and m["target_found"] for m in st["mappings"]
              if m["id"] in (m_pan, m_snd, m_plg, m_rng, m_bkw, m_inv, m_mv, m_mp, m_mute)), st["mappings"])


run(BIN, "apply", body)
