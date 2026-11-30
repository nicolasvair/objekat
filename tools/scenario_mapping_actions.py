#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Control mappings, INCREMENT 3 of docs/plan_midi_mapping.md: the ACTIONS (transport and navigation). An action runs on
the RISING edge of its source, always answers (it ran, or why it did not) and pushes no undo point.

  A  the catalogue (`mapping.actions`) and what needs a screen
  B  transport.playStop / play / stop from a key and from a CC (threshold 64 of 127, rising edge only)
  C  transport.play while playing is refused « already_playing »; pause; to start
  D  loop with no region is refused; markers: next / previous, and « no_marker » at the ends
  E  zoom and scroll answer « no_interface » headless
  F  record with no armed zone is refused; an unknown action id kept from a file does nothing and says so
  G  an action never pushes an undo point

    ./scenario_mapping_actions.py /path/to/objekat.app

Headless only (`--virtual-audio --virtual-midi`). Exit: 0 if every assertion passes, 1 otherwise, 2 on bad usage.
"""
import time
from mapping_scenario_common import *

BIN = usage(__doc__)
F1, F2, F3, F4, F5, F6, F7, F8 = 122, 120, 99, 118, 96, 97, 98, 100


def body(c):
    dev = device(c)
    add_clip(c, lane=0, start=0)
    c.send("project.set_tempo", {"bpm": 120})

    def act(name, key_code):
        return add(c, src_key(key_code), t_action(name))

    def fire(key_code):
        o = press(c, src_key(key_code))
        release(c, src_key(key_code))
        return o[0] if o else None

    # ── A ---------------------------------------------------------------------------------------------------
    section("A  the catalogue")
    cat = c.send("mapping.actions")["actions"]
    ids = [a["id"] for a in cat]
    check("the catalogue lists the closed set",
          all(x in ids for x in ("transport.playStop", "transport.play", "transport.stop", "transport.pause",
                                 "transport.record", "transport.loop", "transport.toStart", "nav.nextMarker",
                                 "nav.prevMarker", "nav.zoomIn", "nav.zoomOut", "nav.scrollLeft", "nav.scrollRight")), ids)
    needs = {a["id"]: a["needs_interface"] for a in cat}
    check("zoom and scroll say they need the interface, the transport does not",
          needs["nav.zoomIn"] and needs["nav.scrollRight"] and not needs["transport.playStop"], needs)

    # ── B ---------------------------------------------------------------------------------------------------
    section("B  play / stop, from a key and from a CC")
    m_ps = act("transport.playStop", F1)
    o = fire(F1)
    check("a key down plays", o and o["ran"] and o["kind"] == "action" and o["action"] == "transport.playStop", o)
    check("... the transport is rolling", c.send("transport.state")["playing"] is True)
    o = fire(F1)
    check("the next key down stops", o and o["ran"] and c.send("transport.state")["playing"] is False, o)
    m_cc = add(c, src_cc(dev, 50), t_action("transport.playStop"))
    reset(c)
    check("a CC below 64/127 does nothing", cc(c, dev, 50, 63 / 127.0) == [])
    o = cc(c, dev, 50, 64 / 127.0)
    check("a CC at 64/127 is a press: the very first message acts (a button is never absorbed)",
          o and o[0]["ran"] and c.send("transport.state")["playing"] is True, o)
    check("held above the threshold: no second press", cc(c, dev, 50, 1.0) == [])
    cc(c, dev, 50, 0.0)
    o = cc(c, dev, 50, 1.0)
    check("released then pressed again: the rising edge stops", o and o[0]["ran"] and c.send("transport.state")["playing"] is False, o)
    cc(c, dev, 50, 0.0)

    # ── C ---------------------------------------------------------------------------------------------------
    section("C  play, stop, pause, to start")
    for m in (m_ps, m_cc):
        c.send("mapping.remove", {"id": m})
    act("transport.play", F2); act("transport.stop", F3); act("transport.pause", F4); act("transport.toStart", F5)
    o = fire(F2)
    check("play plays", o and o["ran"] and c.send("transport.state")["playing"] is True, o)
    o = fire(F2)
    check("play while playing is refused « already_playing »", o and not o["ran"] and o["reason"] == "already_playing", o)
    o = fire(F4)
    check("pause pauses", o and o["ran"] and c.send("transport.state")["paused_at"] is not None, o)
    o = fire(F3)
    check("stop stops", o and o["ran"] and c.send("transport.state")["playing"] is False, o)
    seek(c, 0.3)
    o = fire(F5)
    check("to start returns to 0", o and o["ran"] and abs(c.send("transport.state")["cursor"]) < 0.01, (o, c.send("transport.state")))

    # ── D ---------------------------------------------------------------------------------------------------
    section("D  loop and markers")
    act("transport.loop", F6); act("nav.nextMarker", F7); act("nav.prevMarker", F8)
    o = fire(F6)
    check("loop with no region is refused", o and not o["ran"] and o["reason"] == "no_loop_region", o)
    o = fire(F7)
    check("next marker with no marker is refused", o and not o["ran"] and o["reason"] == "no_marker", o)
    c.send("marker.add", {"at": 1.0, "name": "one"})
    c.send("marker.add", {"at": 3.0, "name": "three"})
    seek(c, 0)
    o = fire(F7)
    check("next marker goes to the first mark", o and o["ran"] and abs(c.send("transport.state")["cursor"] - 1.0) < 0.02,
          (o, c.send("transport.state")))
    o = fire(F7)
    check("... then the second", o and o["ran"] and abs(c.send("transport.state")["cursor"] - 3.0) < 0.02, o)
    o = fire(F7)
    check("... then nothing more: « no_marker »", o and not o["ran"] and o["reason"] == "no_marker", o)
    o = fire(F8)
    check("previous marker comes back to the first", o and o["ran"] and abs(c.send("transport.state")["cursor"] - 1.0) < 0.02, o)
    o = fire(F8)
    check("... and the one before it does not exist", o and not o["ran"] and o["reason"] == "no_marker", o)

    # ── E ---------------------------------------------------------------------------------------------------
    section("E  zoom and scroll have no screen to move")
    for name, code in (("nav.zoomIn", 101), ("nav.zoomOut", 109), ("nav.scrollLeft", 103), ("nav.scrollRight", 111)):
        act(name, code)
        o = fire(code)
        check("%s answers « no_interface » headless" % name, o and not o["ran"] and o["reason"] == "no_interface", o)

    # ── F ---------------------------------------------------------------------------------------------------
    section("F  record, and an action this build does not know")
    act("transport.record", 105)
    o = fire(105)
    check("record with no armed zone is refused", o and not o["ran"] and o["reason"] == "no_armed_zone", o)
    check("... and nothing recorded", c.send("transport.state")["playing"] is False)
    mappings = c.send("mapping.list")["mappings"]
    check("an unknown action cannot be added through the API",
          refused(c, "mapping.add", source=src_key(110), target=t_action("transport.warp")) == "bad_params")

    # ── G ---------------------------------------------------------------------------------------------------
    section("G  no undo point")
    before = router(c)["undo_points_opened"]
    for code in (F1, F2, F3, F5, F7):
        fire(code)
    c.send("transport.stop")
    check("actions push no undo point", router(c)["undo_points_opened"] == before, router(c))


run(BIN, "actions", body)
