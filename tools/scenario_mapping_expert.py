#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Control mappings, INCREMENT 7 of docs/plan_midi_mapping.md: the EXPERT settings of a mapping — invert, min / max in the
target's own units, the three modes — written through `mapping.add` / `mapping.update`, applied by the router, saved with the
project, and kept outside the undo. (The window's columns themselves are the user's to look at; what they write is asserted
here through the same model, and `ControlExpert`'s own arithmetic in `test_control_router.swift`.)

  A  the window's Expert switch is a setting like `active_only` (readable and writable with no window: never one in headless)
  B  invert: a knob at full gives the low end; `display` says so
  C  min / max in dB (−24…0), on a pan (−0.5…0.5); an end outside the target's limits is refused; a switch has none
  D  `min > max` is the same travel as a ticked invert: driven alike, and shown normalised (`display`)
  E  CC buttons (the Twister's push-buttons on another channel): toggle and momentary, on a parameter (max / min of the travel)
     and on a mute; `continuous` is not a mode of a mute (`modes`, refused by `update`)
  F  a note: `continuous` refused (add and update), toggle by default, momentary, and invert swaps the ends a press goes to
  G  a key (the same options, through `mapping.inject`)
  H  `feedback` is stored, written to the file and read back, with the rest of the expert fields; the defaults stay out
  I  the settings are OUTSIDE the undo: ⌘Z neither takes them back nor brings them back, the project is marked modified

    ./scenario_mapping_expert.py /path/to/objekat.app

Headless only (`--virtual-audio --virtual-midi`). Exit: 0 if every assertion passes, 1 otherwise, 2 on bad usage.
"""
import json
import os
import shutil
import tempfile
from mapping_scenario_common import *

BIN = usage(__doc__)
WORK = tempfile.mkdtemp(prefix="objk-expert-")


def listing(c):
    return c.send("mapping.list")["mappings"]


def entry(c, mid):
    return next(m for m in listing(c) if m["id"] == mid)


def update(c, mid, **kw):
    return c.send("mapping.update", dict({"id": mid}, **kw))["mapping"]


def pan(c, oid):
    return obj(c, oid)["pan"]


def muted(c, oid):
    return obj(c, oid)["muted"]


def body(c):
    dev = device(c)
    a = add_clip(c, lane=0, start=0)
    b = add_clip(c, lane=1, start=0)
    m = add_clip(c, lane=2, start=0)
    seek(c, 0.1)                                   # under the head: a, b, m

    # ── A ---------------------------------------------------------------------------------------------------
    section("A  the Expert switch, with no window")
    st = c.send("mapping.window.status", {"expert": True})
    check("A1 the switch is read back (and set) through the window status", st["expert"] is True, st)
    check("A2 setting it opened no window (headless never has one)", st["has_interface"] is False and st["open"] is False, st)
    check("A3 it can be switched off again", c.send("mapping.window.status", {"expert": False})["expert"] is False)

    # ── B ---------------------------------------------------------------------------------------------------
    section("B  invert")
    mv = add(c, src_cc(dev, 20), t_param(a, "volume"), takeover="jump")
    e = entry(c, mv)
    check("B1 a new volume mapping is straight: display −96…0, not inverted",
          e["display"] == {"min": -96, "max": 0, "invert": False} and e["modes"] == ["continuous", "toggle", "momentary"], e)
    update(c, mv, invert=True)
    reset(c)
    cc(c, dev, 20, 0.5)                            # absorbed (the knob's position)
    cc(c, dev, 20, 0.0)
    check("B2 inverted, the knob at 0 gives the TOP (0 dB)", near(volume(c, a), 0.0, 0.1), volume(c, a))
    cc(c, dev, 20, 1.0)
    check("B3 … and at full the bottom (−96 dB)", near(volume(c, a), -96.0, 0.1), volume(c, a))
    cc(c, dev, 20, 0.25)
    check("B4 … 0.25 lays −24 dB (the mirror of 0.75)", near(volume(c, a), -24.0, 0.2), volume(c, a))
    check("B5 `display` carries the flag", entry(c, mv)["display"]["invert"] is True)

    # ── C ---------------------------------------------------------------------------------------------------
    section("C  min / max in the target's own units")
    update(c, mv, invert=False, min=-24, max=0)
    e = entry(c, mv)
    check("C1 the file's ends are the ones asked for; `range` too",
          e["min"] == -24 and e["max"] == 0 and e["range"] == {"min": -24, "max": 0}, e)
    cc(c, dev, 20, 0.5)
    check("C2 the middle of −24…0 is −12 dB", near(volume(c, a), -12.0, 0.2), volume(c, a))
    cc(c, dev, 20, 0.0)
    check("C3 the knob at 0 is −24 dB", near(volume(c, a), -24.0, 0.1), volume(c, a))
    cc(c, dev, 20, 1.0)
    check("C4 … and at full 0 dB", near(volume(c, a), 0.0, 0.1), volume(c, a))
    update(c, mv, min=None, max=None)
    e = entry(c, mv)
    check("C5 null puts an end back on the law's default (−96…0), and the file says nothing",
          e["min"] is None and e["max"] is None and e["range"] == {"min": -96, "max": 0}, e)
    code = refused(c, "mapping.update", id=mv, min=-100)
    check("C6 a low end under the volume's limit (−96) is refused", code == "bad_params", code)
    code = refused(c, "mapping.update", id=mv, max=41)
    check("C7 … and a high end over +40 dB", code == "bad_params", code)
    update(c, mv, max=40)
    check("C8 +40 dB is a legal high end (the volume's own ceiling)", entry(c, mv)["max"] == 40)
    update(c, mv, max=None)

    mp = add(c, src_cc(dev, 21), t_param(b, "pan"), takeover="jump", min=-0.5, max=0.5)
    reset(c)
    cc(c, dev, 21, 0.5)
    cc(c, dev, 21, 0.0)
    check("C9 a pan runs its own −0.5…0.5: the knob at 0 is −0.5", near(pan(c, b), -0.5, 0.06), pan(c, b))
    cc(c, dev, 21, 1.0)
    check("C10 … and at full +0.5", near(pan(c, b), 0.5, 0.06), pan(c, b))
    mm = add(c, src_cc(dev, 22), t_mute(m))
    code = refused(c, "mapping.update", id=mm, min=0)
    check("C11 a switch has no travel to bound", code == "bad_params", code)
    check("C12 and its `display` is null", entry(c, mm)["display"] is None)

    # ── D ---------------------------------------------------------------------------------------------------
    section("D  min > max is a ticked invert")
    mb = add(c, src_cc(dev, 23), t_param(a, "volume"), takeover="jump", min=0, max=-24)
    e = entry(c, mb)
    check("D1 stored min > max is accepted", e["min"] == 0 and e["max"] == -24, e)
    check("D2 … and displayed normalised: −24…0 with invert ticked",
          e["display"] == {"min": -24, "max": 0, "invert": True}, e["display"])
    mi = add(c, src_cc(dev, 24), t_param(b, "volume"), takeover="jump", invert=True, min=-24, max=0)
    check("D3 « −24…0 + invert » displays the same", entry(c, mi)["display"] == e["display"])
    reset(c)
    cc(c, dev, 23, 0.5)
    cc(c, dev, 24, 0.5)
    cc(c, dev, 23, 0.25)
    cc(c, dev, 24, 0.25)
    check("D4 both drive the travel the same way (0.25 → −6 dB)",
          near(volume(c, a), -6.0, 0.3) and near(volume(c, b), -6.0, 0.3), (volume(c, a), volume(c, b)))
    mc = add(c, src_cc(dev, 25), t_param(b, "pan"), takeover="jump", invert=True, min=1, max=-1)
    check("D5 invert on a backwards travel: the two cancel, displayed straight (−1…1, not inverted)",
          entry(c, mc)["display"] == {"min": -1, "max": 1, "invert": False}, entry(c, mc)["display"])
    c.send("mapping.remove", {"id": mb})
    c.send("mapping.remove", {"id": mi})
    c.send("mapping.remove", {"id": mc})

    # ── E ---------------------------------------------------------------------------------------------------
    section("E  CC buttons: toggle and momentary")
    t_cc = src_cc(dev, 40, ch=2)
    mt = add(c, t_cc, t_param(a, "volume"), mode="toggle", min=-24, max=0)
    check("E1 a CC set to toggle is a button: no absorbed first message — the first press acts",
          entry(c, mt)["effective_mode"] == "toggle")
    c.send("object.set_gain", {"ids": [a], "db": -24})
    reset(c)
    o = outcome_for(cc(c, dev, 40, 1.0, ch=2), mt)
    check("E2 press from the low end → max (0 dB)", o and o["ran"] and near(volume(c, a), 0.0, 0.1), (o, volume(c, a)))
    check("E3 held / released: nothing", cc(c, dev, 40, 1.0, ch=2) == [] and cc(c, dev, 40, 0.0, ch=2) == [])
    cc(c, dev, 40, 1.0, ch=2)
    check("E4 the next press → min (−24 dB)", near(volume(c, a), -24.0, 0.1), volume(c, a))
    cc(c, dev, 40, 0.0, ch=2)
    cc(c, dev, 40, 0.4, ch=2)
    check("E5 under 64/127 is not a press", near(volume(c, a), -24.0, 0.1), volume(c, a))
    update(c, mt, mode="momentary")
    cc(c, dev, 40, 0.0, ch=2)
    cc(c, dev, 40, 1.0, ch=2)
    check("E6 momentary: pressed = max", near(volume(c, a), 0.0, 0.1), volume(c, a))
    cc(c, dev, 40, 0.0, ch=2)
    check("E7 … released = min", near(volume(c, a), -24.0, 0.1), volume(c, a))
    update(c, mt, mode="continuous")
    check("E8 back to continuous: a CC on a parameter may be", entry(c, mt)["effective_mode"] == "continuous")
    c.send("mapping.remove", {"id": mt})

    mu = add(c, src_cc(dev, 41, ch=2), t_mute(m))
    e = entry(c, mu)
    check("E9 a CC on a mute is a toggle by default, and offers no `continuous`",
          e["mode"] == "toggle" and e["modes"] == ["toggle", "momentary"], e)
    code = refused(c, "mapping.update", id=mu, mode="continuous")
    check("E10 `continuous` on a mute is refused", code == "bad_params", code)
    cc(c, dev, 41, 1.0, ch=2)
    check("E11 press → muted", muted(c, m) is True)
    cc(c, dev, 41, 0.0, ch=2)
    check("E12 release (toggle) → still muted", muted(c, m) is True)
    cc(c, dev, 41, 1.0, ch=2)
    check("E13 next press → unmuted", muted(c, m) is False)
    cc(c, dev, 41, 0.0, ch=2)
    update(c, mu, mode="momentary")
    cc(c, dev, 41, 1.0, ch=2)
    check("E14 momentary: held = muted", muted(c, m) is True)
    cc(c, dev, 41, 0.0, ch=2)
    check("E15 … released = unmuted", muted(c, m) is False)
    ma = add(c, src_cc(dev, 42, ch=2), t_action("transport.playStop"))
    check("E16 an action offers no mode to choose", entry(c, ma)["modes"] == [], entry(c, ma)["modes"])
    c.send("mapping.remove", {"id": ma})
    c.send("mapping.remove", {"id": mu})

    # ── F ---------------------------------------------------------------------------------------------------
    section("F  a note")
    n60 = src_note(dev, 60)
    code = refused(c, "mapping.add", source=n60, target=t_param(a, "volume"), mode="continuous")
    check("F1 `continuous` is refused for a note (add)", code == "bad_params", code)
    mn = add(c, n60, t_param(a, "volume"), min=-24, max=0)
    e = entry(c, mn)
    check("F2 a note on a parameter is a toggle by default; its modes leave out `continuous`",
          e["mode"] == "toggle" and e["modes"] == ["toggle", "momentary"], e)
    code = refused(c, "mapping.update", id=mn, mode="continuous")
    check("F3 … and update refuses it too", code == "bad_params", code)
    c.send("object.set_gain", {"ids": [a], "db": -24})
    press(c, n60)
    check("F4 note-on from the low end → max (0 dB)", near(volume(c, a), 0.0, 0.1), volume(c, a))
    release(c, n60)
    press(c, n60)
    check("F5 the next note-on → min (−24 dB); note-offs did nothing", near(volume(c, a), -24.0, 0.1), volume(c, a))
    release(c, n60)
    update(c, mn, mode="momentary")
    press(c, n60)
    check("F6 momentary: note-on = max", near(volume(c, a), 0.0, 0.1), volume(c, a))
    release(c, n60)
    check("F7 … note-off = min", near(volume(c, a), -24.0, 0.1), volume(c, a))
    update(c, mn, invert=True)
    check("F8 invert swaps the ends a press goes to — note-on = min", (press(c, n60), near(volume(c, a), -24.0, 0.1))[1], volume(c, a))
    release(c, n60)
    check("F9 … note-off = max", near(volume(c, a), 0.0, 0.1), volume(c, a))
    check("F10 the display of a travel with invert", entry(c, mn)["display"] == {"min": -24, "max": 0, "invert": True})
    c.send("mapping.remove", {"id": mn})

    # ── G ---------------------------------------------------------------------------------------------------
    section("G  a key")
    k = src_key(96, ["alt"])
    mk = add(c, k, t_param(b, "pan"), min=-1, max=0.5)
    e = entry(c, mk)
    check("G1 a key on a parameter is a toggle by default", e["mode"] == "toggle" and e["modes"] == ["toggle", "momentary"], e)
    code = refused(c, "mapping.update", id=mk, mode="continuous")
    check("G2 `continuous` is refused for a key", code == "bad_params", code)
    c.send("object.set_pan", {"ids": [b], "pan": -1})
    press(c, k)
    check("G3 key down from the low end → max (0.5)", near(pan(c, b), 0.5, 0.06), pan(c, b))
    release(c, k)
    press(c, k)
    check("G4 next key down → min (−1)", near(pan(c, b), -1.0, 0.06), pan(c, b))
    release(c, k)
    update(c, mk, mode="momentary", invert=True)
    press(c, k)
    check("G5 momentary + invert: down = min", near(pan(c, b), -1.0, 0.06), pan(c, b))
    release(c, k)
    check("G6 … up = max", near(pan(c, b), 0.5, 0.06), pan(c, b))
    c.send("mapping.remove", {"id": mk})

    # ── H ---------------------------------------------------------------------------------------------------
    section("H  feedback and the file")
    plain = add(c, src_cc(dev, 50), t_param(a, "pan"))
    full = add(c, src_cc(dev, 51), t_param(a, "volume"), mode="toggle", takeover="jump", invert=True,
               min=-30, max=-6, feedback=True)
    check("H1 `feedback` is stored", entry(c, full)["feedback"] is True and entry(c, plain)["feedback"] is False)
    path = os.path.join(WORK, "p1", "p1.objekat.json")
    c.send("project.save_as", {"path": path})
    with open(path, encoding="utf-8") as f:
        doc = json.load(f)
    by_id = {x["id"]: x for x in doc.get("controlMappings", [])}
    f_ = by_id.get(full, {})
    check("H2 the file holds every expert field",
          f_.get("mode") == "toggle" and f_.get("takeover") == "jump" and f_.get("invert") is True
          and f_.get("min") == -30 and f_.get("max") == -6 and f_.get("feedback") is True, f_)
    p_ = by_id.get(plain, {})
    check("H3 a mapping nobody made expert carries NONE of them (defaults are left out)",
          not any(k_ in p_ for k_ in ("mode", "takeover", "invert", "min", "max", "feedback")), p_)
    c.send("project.open", {"path": path})
    c.send("wait_idle", {"timeout_ms": 20000})
    e = entry(c, full)
    check("H4 reopened: the same settings",
          e["mode"] == "toggle" and e["takeover"] == "jump" and e["invert"] is True and e["min"] == -30
          and e["max"] == -6 and e["feedback"] is True, e)
    check("H5 … and the display (−30…−6, inverted)", e["display"] == {"min": -30, "max": -6, "invert": True}, e["display"])
    check("H6 the plain one is still plain", entry(c, plain)["min"] is None and entry(c, plain)["invert"] is False)

    # ── I ---------------------------------------------------------------------------------------------------
    section("I  outside the undo")
    c.send("project.save")
    check("I0 saved: clean", c.send("app.info").get("dirty") is False)
    update(c, full, invert=False)
    check("I1 changing a setting marks the project modified", c.send("app.info").get("dirty") is True)
    c.send("project.save")
    before = router(c).get("undo_points_opened", 0)
    was = volume(c, b)
    c.send("object.set_gain", {"ids": [b], "db": -10})
    update(c, full, min=-20, max=-4, mode="momentary")
    update(c, full, min=-20, max=-4, mode="momentary")             # the same again: nothing changes
    check("I2 no undo point is opened by a setting", router(c).get("undo_points_opened", 0) == before, router(c))
    c.send("edit.undo")                                            # takes back the object's volume, not the mapping
    e = entry(c, full)
    check("I3 ⌘Z took back the object's change …", near(volume(c, b), was, 0.1), (volume(c, b), was))
    check("I4 … and left the settings alone", e["min"] == -20 and e["max"] == -4 and e["mode"] == "momentary", e)
    c.send("edit.redo")
    check("I5 ⇧⌘Z does not touch them either", entry(c, full)["min"] == -20 and entry(c, full)["mode"] == "momentary")


try:
    run(BIN, "expert", body)
finally:
    shutil.rmtree(WORK, ignore_errors=True)
