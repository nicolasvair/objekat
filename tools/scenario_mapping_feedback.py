#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""MIDI mapping, step 2: the values SENT BACK to the controller (the LED rings of a Midi Fighter Twister).

  A  a CC with feedback sends its target's value as the same CC (0 dB on −96…0 → 127); the virtual device has no
     output of its name: logged, not delivered; nothing is sent again while nothing changes
  B  the value follows every door: a hand (object.set_gain), the curve under the head, the controller itself
  C  one knob, two objects: the ACTIVE one speaks; none active → 0
  D  buttons: a mute on a note (note-on 127 / 0), play/stop on a note (127 while playing)
  E  invert and own ends go through the inverse law
  F  a key never sends; a mapping without feedback never sends
  G  a knob TOLD where to stand: the router moves on from there (no absorbed first message, no lurch in « scaled »)
  H  a load sends everything again

    ./scenario_mapping_feedback.py /path/to/objekat.app

Headless only (`--virtual-audio --virtual-midi`, never a window). Exit: 0 if every assertion passes, 1 otherwise, 2 on bad usage.
"""
import time
from mapping_scenario_common import *

BIN = usage(__doc__)


def fb(c, **kw):
    return c.send("mapping.feedback", kw or None)


def tick(c):
    """One pass now; answers every message sent since the last call (the 20 Hz tick may have sent some already)."""
    return fb(c, tick=True, take=True)["log"]


def fresh(c):
    """Forget what was sent and empty the log: the next pass sends everything."""
    fb(c, reset=True, take=True)


def cc_msgs(msgs, n, ch=1):
    return [m for m in msgs if m["status"] == 0xB0 | (ch - 1) and m["data1"] == n]


def note_msgs(msgs, n, ch=1):
    return [m for m in msgs if m["status"] == 0x90 | (ch - 1) and m["data1"] == n]


def body(c):
    dev = device(c)
    a = add_clip(c, lane=0, start=0)
    b = add_clip(c, lane=1, start=6)
    seek(c, 0.1)

    # ── A ---------------------------------------------------------------------------------------------------
    section("A  a CC with feedback sends its target's value")
    m_a = add(c, src_cc(dev, 20), t_param(a, "volume"), takeover="jump", feedback=True)
    fresh(c)
    msgs = tick(c)
    st = fb(c)
    check("one mapping with feedback", st["mappings"] == 1, st)
    check("the virtual device has no output of its name", st["pairs"] == [{"device": "OBJ Virtual MIDI", "output": None}],
          st["pairs"])
    s = cc_msgs(msgs, 20)
    check("CC 20 on channel 1 carries A's 0 dB → 127", len(s) == 1 and s[0]["data2"] == 127 and s[0]["mapping_id"] == m_a, msgs)
    check("... logged as not delivered (no output)", s and s[0]["delivered"] is False and s[0]["output"] is None, s)
    check("nothing changed: the next pass sends nothing", tick(c) == [])

    # ── B ---------------------------------------------------------------------------------------------------
    section("B  the value follows every door")
    c.send("object.set_gain", {"ids": [a], "db": -48.0})
    s = cc_msgs(tick(c), 20)
    check("a hand sets −48 dB → 64", len(s) == 1 and s[0]["data2"] in (63, 64), s)
    c.send("automation.set_points", {"id": a, "param": "volume", "points": [{"t": 0, "v": -24.0}, {"t": 0.4, "v": -24.0}]})
    c.send("wait_idle", {"timeout_ms": 8000})
    s = cc_msgs(tick(c), 20)
    check("a curve at −24 dB under the head → 95", len(s) == 1 and s[0]["data2"] == 95, s)
    reset(c)
    cc(c, dev, 20, 0.5)
    cc(c, dev, 20, 0.25)                                   # the controller holds the volume at −72 dB
    s = cc_msgs(tick(c), 20)
    check("the controller's hold wins over the curve → 32", len(s) == 1 and s[0]["data2"] == 32, s)
    c.send("mapping.overrides", {"clear": True})
    s = cc_msgs(tick(c), 20)
    check("the hold let go: the curve again → 95", len(s) == 1 and s[0]["data2"] == 95, s)
    c.send("automation.set_points", {"id": a, "param": "volume", "points": []})
    c.send("object.set_gain", {"ids": [a], "db": 0.0})
    c.send("wait_idle", {"timeout_ms": 8000})

    # ── C ---------------------------------------------------------------------------------------------------
    section("C  one knob, two objects: the active one speaks")
    m_b = add(c, src_cc(dev, 20), t_param(b, "volume"), takeover="jump", feedback=True)
    c.send("object.set_gain", {"ids": [b], "db": -48.0})
    fresh(c)
    s = cc_msgs(tick(c), 20)
    check("head on A (0 dB): one message, 127, from A's mapping",
          len(s) == 1 and s[0]["data2"] == 127 and s[0]["mapping_id"] == m_a, s)
    seek(c, 6.1)
    s = cc_msgs(tick(c), 20)
    check("head on B (−48 dB): 64, from B's mapping", len(s) == 1 and s[0]["data2"] in (63, 64) and s[0]["mapping_id"] == m_b, s)
    seek(c, 30)
    s = cc_msgs(tick(c), 20)
    check("nothing under the head: the ring goes to 0", len(s) == 1 and s[0]["data2"] == 0 and s[0]["mapping_id"] is None, s)
    seek(c, 0.1)
    c.send("mapping.remove", {"id": m_b})

    # ── D ---------------------------------------------------------------------------------------------------
    section("D  buttons")
    m_mute = add(c, src_note(dev, 60), t_mute(a), feedback=True)
    m_play = add(c, src_note(dev, 61), t_action("transport.playStop"), feedback=True)
    fresh(c)
    msgs = tick(c)
    check("a mute off → note-on 60, velocity 0", [m["data2"] for m in note_msgs(msgs, 60)] == [0], msgs)
    check("stopped → note-on 61, velocity 0", [m["data2"] for m in note_msgs(msgs, 61)] == [0], msgs)
    c.send("object.set_mute", {"ids": [a], "muted": True})
    check("A muted → note 60 at 127", [m["data2"] for m in note_msgs(tick(c), 60)] == [127])
    c.send("object.set_mute", {"ids": [a], "muted": False})
    tick(c)
    c.send("transport.play")
    time.sleep(0.2)
    check("playing → note 61 at 127", [m["data2"] for m in note_msgs(tick(c), 61)] == [127])
    c.send("transport.stop")
    seek(c, 0.1)
    check("stopped again → note 61 at 0", [m["data2"] for m in note_msgs(tick(c), 61)] == [0])
    c.send("mapping.remove", {"id": m_mute})
    c.send("mapping.remove", {"id": m_play})

    # ── E ---------------------------------------------------------------------------------------------------
    section("E  invert and own ends")
    c.send("object.set_gain", {"ids": [a], "db": -12.0})
    c.send("mapping.update", {"id": m_a, "invert": True})
    s = cc_msgs(tick(c), 20)
    check("inverted: −12 dB on −96…0 → 127 − 111 = 16", len(s) == 1 and s[0]["data2"] == 16, s)
    c.send("mapping.update", {"id": m_a, "invert": False, "min": -24, "max": 0})
    c.send("object.set_gain", {"ids": [a], "db": -12.0})      # the edit of the travel moved the volume (@see gain_stage)
    s = cc_msgs(tick(c), 20)
    check("own ends −24…0: −12 dB → 64", len(s) == 1 and s[0]["data2"] in (63, 64), s)
    c.send("mapping.update", {"id": m_a, "min": None, "max": None})
    c.send("object.set_gain", {"ids": [a], "db": 0.0})
    tick(c)

    # ── F ---------------------------------------------------------------------------------------------------
    section("F  a key never sends; no feedback, no message")
    m_key = add(c, src_key(111), t_mute(a), feedback=True)            # F12
    m_nofb = add(c, src_cc(dev, 21), t_param(a, "pan"), takeover="jump")
    fresh(c)
    msgs = tick(c)
    check("only CC 20 is sent (the key and the CC without feedback are silent)",
          [(m["status"], m["data1"]) for m in msgs] == [(0xB0, 20)], msgs)
    c.send("mapping.remove", {"id": m_key})
    c.send("mapping.remove", {"id": m_nofb})

    # ── G ---------------------------------------------------------------------------------------------------
    section("G  a knob told where to stand")
    fb(c, test_sink=True)
    c.send("mapping.update", {"id": m_a, "takeover": "scaled"})
    c.send("object.set_gain", {"ids": [a], "db": -48.0})
    reset(c)                                               # the router no longer knows where the knob is
    fresh(c)
    s = cc_msgs(tick(c), 20)
    check("delivered to the test sink: 64", len(s) == 1 and s[0]["delivered"] is True and s[0]["data2"] in (63, 64), s)
    o = outcome_for(cc(c, dev, 20, 70 / 127.0), m_a)
    check("the FIRST message after it already writes (the knob's place is known)", o and o["ran"], o)
    check("... and moves on from the target's place, no lurch: 70/127 → −43.1 dB",
          near(volume(c, a), -96 + 96 * 70 / 127.0, 0.3), volume(c, a))
    fb(c, test_sink=False)

    # ── H ---------------------------------------------------------------------------------------------------
    section("H  a load sends everything again")
    tick(c)
    check("settled: nothing to send", tick(c) == [])
    c.send("tab.new")
    c.send("wait_idle", {"timeout_ms": 8000})
    check("a new project without mappings sends nothing", tick(c) == [] and fb(c)["mappings"] == 0)
    tabs = c.send("tab.list")["tabs"]
    c.send("tab.select", {"id": tabs[0]["id"]})
    c.send("wait_idle", {"timeout_ms": 8000})
    s = cc_msgs(tick(c), 20)
    check("back on the first tab: CC 20 is sent again", len(s) == 1, s)


run(BIN, "mapping-feedback", body)
