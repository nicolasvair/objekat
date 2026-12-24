#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Control mappings across project TABS (docs/plan_midi_mapping.md, 5.2): mappings belong to the document on screen.

  A  two tabs, the same CC mapped to a different object in each: only the ACTIVE tab's mapping acts; going back and
     forth swaps them, and the parked tab's object is left as it was
  B  the engine filter's snapshot follows the tab (what is consumed is what the ACTIVE tab maps)
  C  switching tabs ends mapping mode
  D  switching tabs lets go of every controller > automation hold (model and engine)
  E  a real CC through the virtual device, after the switches, drives the active tab only

    ./scenario_mapping_tabs.py /path/to/objekat.app

Headless only (`--virtual-audio --virtual-midi`, never a window). Exit: 0 if every assertion passes, 1 otherwise, 2 on bad usage.
"""
import time
from mapping_scenario_common import *

BIN = usage(__doc__)


def filt(c):
    return c.send("mapping.midi_filter")


def held(c):
    return c.send("mapping.overrides")


def mapping_ids(c):
    return [m["id"] for m in c.send("mapping.list")["mappings"]]


def tabs(c):
    return c.send("tab.list")["tabs"]


def select(c, tab_id):
    c.send("tab.select", {"id": tab_id})
    c.send("wait_idle", {"timeout_ms": 8000})


def settle(c, delivered_at_least, timeout=10):
    end = time.time() + timeout
    while time.time() < end:
        if c.send("midi.virtual.status")["pending"] == 0:
            s = filt(c)
            if s["queued"] == 0 and s["delivered"] >= delivered_at_least:
                return s
        time.sleep(0.03)
    return filt(c)


def body(c):
    dev = device(c)

    # ── tab 1: object A, CC 20 → A's volume (a curve on it, so that a hold is possible) ----------------------
    a = add_clip(c, lane=0, start=0)
    c.send("object.set_duration", {"id": a, "duration": 8.0})
    c.send("automation.set_points", {"id": a, "param": "volume",
                                     "points": [{"t": 0, "v": -24.0}, {"t": 8, "v": -24.0}]})
    c.send("wait_idle", {"timeout_ms": 8000})
    m1 = add(c, src_cc(dev, 20), t_param(a, "volume"), takeover="jump")
    seek(c, 0.1)
    tab1 = next(t["id"] for t in tabs(c) if t.get("active"))

    # ── tab 2: object B, the SAME CC 20 → B's volume, and a note 61 → B's mute ---------------------------------
    c.send("tab.new")
    c.send("wait_idle", {"timeout_ms": 8000})
    tab2 = next(t["id"] for t in tabs(c) if t.get("active"))
    b = add_clip(c, lane=0, start=0)
    c.send("object.set_duration", {"id": b, "duration": 8.0})
    m2 = add(c, src_cc(dev, 20), t_param(b, "volume"), takeover="jump")
    m3 = add(c, src_note(dev, 61), t_mute(b))
    seek(c, 0.1)

    section("A  the same CC in two tabs: only the active tab's mapping acts")
    check("two tabs, the second one active", len(tabs(c)) == 2 and tab1 != tab2, tabs(c))
    check("tab 2 lists ITS mappings only", sorted(mapping_ids(c)) == sorted([m2, m3]), mapping_ids(c))
    reset(c)
    cc(c, dev, 20, 0.5)                                    # the first message of a source is absorbed
    o = outcome_for(cc(c, dev, 20, 0.5), m2)
    check("CC 20 drives B (−48 dB) in tab 2", o and o["ran"] and near(volume(c, b), -48.0), (o, volume(c, b)))

    select(c, tab1)
    check("back in tab 1: its mapping, alone", mapping_ids(c) == [m1], mapping_ids(c))
    check("A was not touched while tab 2 was in front", near(volume(c, a), 0.0, 0.01), volume(c, a))
    reset(c)
    cc(c, dev, 20, 0.5)
    outs = cc(c, dev, 20, 0.25)
    o = outcome_for(outs, m1)
    check("CC 20 now drives A (−72 dB) and nothing else",
          o and o["ran"] and len(outs) == 1 and near(volume(c, a), -72.0), (outs, volume(c, a)))

    # ── B ---------------------------------------------------------------------------------------------------
    section("B  the filter's snapshot follows the tab")
    s = filt(c)
    check("tab 1: one CC, no note consumed", s["devices"] == [{"id": dev, "cc": 1, "notes": 0}], s["devices"])

    # ── C / D (set up in tab 1, then switch) -----------------------------------------------------------------
    section("C  a tab switch ends mapping mode;  D  it lets go of every hold")
    cc(c, dev, 20, 0.75)                                   # A's volume is automated: the controller holds it
    h = held(c)
    check("tab 1: the controller holds A's automated volume", h["count"] == 1 and h["engine_count"] == 1, h)
    c.send("mapping.learn.start")
    check("tab 1: mapping mode is on", c.send("mapping.learn.status")["active"] is True)
    check("... and the filter consumes everything", filt(c)["learning"] is True)

    select(c, tab2)
    st = c.send("mapping.learn.status")
    check("tab 2: mapping mode is OFF", st["active"] is False, st)
    check("... and the filter is back to consuming only what is mapped", filt(c)["learning"] is False, filt(c))
    h = held(c)
    check("tab 2: nothing is held, on the engine's side either", h["count"] == 0 and h["engine_count"] == 0, h)
    s = filt(c)
    check("tab 2: the filter's snapshot is tab 2's (one CC, one note)",
          s["devices"] == [{"id": dev, "cc": 1, "notes": 1}], s["devices"])
    check("B kept the value its controller left (−48 dB)", near(volume(c, b), -48.0), volume(c, b))

    select(c, tab1)
    h = held(c)
    check("tab 1 again: its hold did not come back with it", h["count"] == 0 and h["engine_count"] == 0, h)
    check("... and mapping mode is still off", c.send("mapping.learn.status")["active"] is False)
    c.send("wait_idle", {"timeout_ms": 8000})
    p = c.send("mapping.debug.param_value", {"object_id": a, "param": "volume"})
    check("... the curve rules A's volume again (not bypassed)", p["bypassed"] is False, p)

    # ── E ---------------------------------------------------------------------------------------------------
    section("E  a real CC through the device drives the active tab only")
    va = volume(c, a)
    select(c, tab2)
    reset(c)
    base = filt(c)["delivered"]
    c.send("midi.virtual.send", {"events": [{"kind": "cc", "note": 20, "velocity": 127, "delay_ms": 0, "channel": 1},
                                            {"kind": "cc", "note": 20, "velocity": 0, "delay_ms": 60, "channel": 1}]})
    settle(c, base + 2)
    check("tab 2: the device's CC drove B to the bottom (−96 dB)", near(volume(c, b), -96.0, 0.01), volume(c, b))
    select(c, tab1)
    check("tab 1: A untouched by what tab 2 heard", near(volume(c, a), va, 0.01), (va, volume(c, a)))


run(BIN, "mapping-tabs", body)
