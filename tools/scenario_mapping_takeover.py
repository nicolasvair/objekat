#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Control mappings, INCREMENT 3 of docs/plan_midi_mapping.md: the TAKEOVER — what happens when the knob is not where the
target is. `jump` lays the knob's value at once; `scaled` (Ableton's Value Scaling, the default) brings the target across
in proportion and meets the knob at the ends of its travel. The first message of a source is absorbed. No pickup.

  A  jump: the target takes the knob's value; the first message writes nothing
  B  scaled, going up: the target catches up, reaches 0 dB when the knob reaches 1, then follows (synced)
  C  scaled, going down: the same to −96 dB
  D  scaled and inverted; scaled with the knob already on the target (it simply follows)
  E  « first » is per SOURCE and survives a change of object under the head; a mapping on a source that is not plugged in
     is inert; `mapping.state reset` makes every knob « first » again
  F  a button is never absorbed and has no takeover

    ./scenario_mapping_takeover.py /path/to/objekat.app

Headless only (`--virtual-audio --virtual-midi`). Exit: 0 if every assertion passes, 1 otherwise, 2 on bad usage.
"""
from mapping_scenario_common import *

BIN = usage(__doc__)


def db_to_p(db):
    return (db + 96.0) / 96.0


def body(c):
    dev = device(c)
    a = add_clip(c, lane=0, start=0)
    seek(c, 0.1)

    def setvol(db):
        c.send("object.set_gain", {"ids": [a], "db": db})

    # ── A ---------------------------------------------------------------------------------------------------
    section("A  jump")
    setvol(-10)
    m = add(c, src_cc(dev, 20), t_param(a, "volume"), takeover="jump")
    reset(c)
    check("the first message is absorbed", cc(c, dev, 20, 0.9) == [] and near(volume(c, a), -10, 0.05), volume(c, a))
    cc(c, dev, 20, 0.25)
    check("jump: the target takes the knob's value at once (0.25 → −72 dB)", near(volume(c, a), -72.0), volume(c, a))
    check("jump is synced by definition", mstate(c, m)["synced"] is True)
    c.send("mapping.remove", {"id": m})

    # ── B ---------------------------------------------------------------------------------------------------
    section("B  scaled, going up")
    setvol(-60)                              # p = 0.375
    m = add(c, src_cc(dev, 21), t_param(a, "volume"))      # scaled by default
    check("scaled is the default takeover", c.send("mapping.list")["mappings"][-1]["takeover"] == "scaled")
    reset(c)
    cc(c, dev, 21, 0.5)                     # the knob is at 0.5, the target at 0.375: not together
    cc(c, dev, 21, 0.75)
    # p' = p + (c1 − c0)(1 − p)/(1 − c0) = 0.375 + 0.25 · 0.625 / 0.5 = 0.6875  → −30 dB
    check("going up from 0.5 to 0.75: the target catches up in proportion (−30 dB)", near(volume(c, a), -30.0), volume(c, a))
    check("... and is NOT yet on the knob", mstate(c, m)["synced"] is False, mstate(c, m))
    cc(c, dev, 21, 1.0)
    check("the knob at the top brings the target to EXACTLY 0 dB", near(volume(c, a), 0.0, 0.01), volume(c, a))
    check("... where they are together again", mstate(c, m)["synced"] is True)
    cc(c, dev, 21, 0.9)
    check("together, the target simply follows (0.9 → −9.6 dB)", near(volume(c, a), -9.6, 0.2), volume(c, a))

    # ── C ---------------------------------------------------------------------------------------------------
    section("C  scaled, going down")
    setvol(-24)                              # p = 0.75
    reset(c)
    cc(c, dev, 21, 0.5)
    cc(c, dev, 21, 0.25)
    # p' = p − (c0 − c1) p / c0 = 0.75 − 0.25 · 0.75 / 0.5 = 0.375 → −60 dB
    check("down from 0.5 to 0.25: the target comes down in proportion (−60 dB)", near(volume(c, a), -60.0), volume(c, a))
    cc(c, dev, 21, 0.0)
    check("the knob at the bottom brings the target to EXACTLY −96 dB", near(volume(c, a), -96.0, 0.01), volume(c, a))
    check("... together again", mstate(c, m)["synced"] is True)
    check("a knob that stays where it is writes nothing",
          (lambda o: o and o[0]["reason"] == "unchanged")(cc(c, dev, 21, 0.0)))
    c.send("mapping.remove", {"id": m})

    # ── D ---------------------------------------------------------------------------------------------------
    section("D  scaled and inverted; knob already on the target")
    setvol(-48)                              # p = 0.5
    m = add(c, src_cc(dev, 22), t_param(a, "volume"), invert=True)
    reset(c)
    cc(c, dev, 22, 0.25)                    # inverted: n0 = 0.75, the target is at 0.5
    cc(c, dev, 22, 0.5)                     # n1 = 0.5: going DOWN, p' = 0.5 − 0.25 · 0.5 / 0.75 = 0.3333 → −64 dB
    check("inverted: the mirror image (−64 dB)", near(volume(c, a), -64.0, 0.2), volume(c, a))
    c.send("mapping.remove", {"id": m})
    setvol(-48)
    m = add(c, src_cc(dev, 23), t_param(a, "volume"))
    reset(c)
    cc(c, dev, 23, 0.5)                     # the knob is on the target already
    cc(c, dev, 23, 0.6)
    check("knob and target together: it follows exactly (0.6 → −38.4 dB)", near(volume(c, a), -38.4, 0.2), volume(c, a))
    check("... synced", mstate(c, m)["synced"] is True)

    # ── E ---------------------------------------------------------------------------------------------------
    section("E  « first » is per source; absent devices; reset")
    b = add_clip(c, lane=1, start=10)
    m_b = add(c, src_cc(dev, 23), t_param(b, "volume"), takeover="jump")      # the same knob, another object
    check("a second mapping on a knob that was already seen: it acts at once (no new « first »)",
          outcome_for(cc(c, dev, 23, 0.7), m) is not None and mstate(c, m_b)["active_now"] is False)
    seek(c, 10.2)
    o = cc(c, dev, 23, 0.8)
    check("the head moved to b: the same knob now drives b, at once", outcome_for(o, m_b) is not None and near(volume(c, b), -19.2, 0.2),
          (o, volume(c, b)))
    reset(c)
    check("after a reset, the knob is « first » again: absorbed", cc(c, dev, 23, 0.2) == [])
    ghost = {"type": "midiCC", "device": {"id": "no-such-device", "name": "Ghost Controller"}, "channel": 1, "number": 5}
    m_g = add(c, ghost, t_param(b, "volume"), takeover="jump")
    st = mstate(c, m_g)
    check("a mapping on a device that is not plugged in is inert (source_live false, not active)",
          st["source_live"] is False and st["active_now"] is False, st)
    code = refused(c, "mapping.inject", source=ghost, value=0.5)
    check("... injecting from it moves nothing", volume(c, b) > -96 and (code is not None or
                                                                       mstate(c, m_g)["last_controller_value"] is None), code)

    # ── F ---------------------------------------------------------------------------------------------------
    section("F  a button has no takeover and is never absorbed")
    seek(c, 0.1)
    m_mute = add(c, src_cc(dev, 70), t_mute(a))
    reset(c)
    o = cc(c, dev, 70, 1.0)
    check("the very first message of a button acts", o and o[0]["ran"] and obj(c, a)["muted"] is True, o)
    cc(c, dev, 70, 0.0)
    o = cc(c, dev, 70, 1.0)
    check("and toggles on every rising edge", o and o[0]["ran"] and obj(c, a)["muted"] is False, o)


run(BIN, "takeover", body)
