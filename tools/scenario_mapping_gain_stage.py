#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""A controller on a GAIN STAGE, and an edit of Min / Max heard at once.

  A  the stage's mute behaves like the object's: a CC button toggles it on the rising edge, a note too; a mapping made before
     (continuous, with a travel) reads the same way; momentary mutes while held; a bus's stage as well
  B  gain and pan follow the controller
  C  Min / Max edited: the target goes at once where the controller stands (object, stage), one undo point for the gesture;
     nothing for a controller that never moved, for an object that is not under the head, for a button, and for Invert alone;
     with feedback the position is known without a movement
  D  in mapping mode the edit does not designate the function

Headless. Run:

    ./scenario_mapping_gain_stage.py /path/to/objekat.app
"""
from mapping_scenario_common import *

BIN = usage(__doc__)


def add_clip(c, lane=0, start=0.0):
    return c.send("object.add", {"path": BIP, "lane": lane, "start": start})["id"]


def stage(c, plug):
    return c.send("plugin.gain_stage", {"plugin": plug})


def new_stage(c, host):
    return c.send("plugin.add_gain_stage", {"host": host, "face": "gain_pan_mute"})["plugin"]["id"]


def update(c, mid, **kw):
    return c.send("mapping.update", dict({"id": mid}, **kw))


def toggles(c, name, read, source, hit, rest):
    hit(); on = read()
    rest(); held = read()
    hit(); off = read()
    rest()
    check("%s: press mutes, release keeps, press opens" % name, (on, held, off) == (True, True, False), (on, held, off))


def body(c):
    dev = device(c)
    a = add_clip(c)
    p = new_stage(c, a)
    time.sleep(.5)
    c.send("transport.seek", {"seconds": 0.1})
    mute = t_param(a, "plugin:%s:mute" % p)
    muted = lambda: stage(c, p)["muted"]

    section("A  the mute is a switch")
    m = add(c, src_cc(dev, 20), mute); reset(c)
    toggles(c, "CC on the stage", muted, None, lambda: cc(c, dev, 20, 1.0), lambda: cc(c, dev, 20, 0.0))
    mo = add(c, src_cc(dev, 21), t_mute(a)); reset(c)
    toggles(c, "CC on the object", lambda: obj(c, a)["muted"], None, lambda: cc(c, dev, 21, 1.0), lambda: cc(c, dev, 21, 0.0))
    n = add(c, src_note(dev, 60), mute)
    toggles(c, "note on the stage", muted, None, lambda: press(c, src_note(dev, 60)), lambda: release(c, src_note(dev, 60)))
    update(c, n, mode="momentary")
    press(c, src_note(dev, 60)); on = muted(); release(c, src_note(dev, 60))
    check("momentary: muted while held", on and not muted(), (on, muted()))
    listed = [x for x in c.send("mapping.list")["mappings"] if x["id"] == m][0]
    check("the mapping is listed as a toggle", listed.get("mode") == "toggle", listed)
    main = c.send("stem.list")["main"]
    sp = new_stage(c, main); time.sleep(.5)
    add(c, src_cc(dev, 22), t_stem_plugin(main, sp, "mute")); reset(c)
    toggles(c, "CC on the Main's stage", lambda: stage(c, sp)["muted"], None,
            lambda: cc(c, dev, 22, 1.0), lambda: cc(c, dev, 22, 0.0))

    section("B  gain and pan")
    g = add(c, src_cc(dev, 30), t_param(a, "plugin:%s:gain" % p), takeover="jump")
    pn = add(c, src_cc(dev, 31), t_param(a, "plugin:%s:pan" % p), takeover="jump")
    reset(c)
    for n_ in (30, 31):
        cc(c, dev, n_, 0.5); cc(c, dev, n_, 1.0)
    v = stage(c, p)
    check("gain at its top, pan at its right", near(v["gain_db"], 24, .01) and near(v["pan"], 1, .01), v)

    section("C  Min / Max edited")
    update(c, g, max=0.5)
    check("stage: the gain goes at once to the new top", near(stage(c, p)["gain_db"], 0, .01), stage(c, p))
    vol = add(c, src_cc(dev, 32), t_param(a, "volume"), takeover="jump"); reset(c)
    before = volume(c, a)
    update(c, vol, max=-20)
    check("a controller that never moved moves nothing", volume(c, a) == before, (before, volume(c, a)))
    cc(c, dev, 32, 0.5); cc(c, dev, 32, 1.0)
    check("the new travel is played", near(volume(c, a), -20), volume(c, a))
    time.sleep(.7)                                             # the knob's own undo gesture ends
    for x in (-18, -14, -10):
        update(c, vol, max=x)
    check("object: follows the edit, live", near(volume(c, a), -10), volume(c, a))
    c.send("edit.undo")
    check("the edit is ONE undo point", near(volume(c, a), -20), volume(c, a))
    update(c, vol, max=0); check("back to 0 dB", near(volume(c, a), 0), volume(c, a))
    update(c, vol, invert=True)
    check("Invert alone waits for the controller (unchanged)", near(volume(c, a), 0), volume(c, a))
    update(c, vol, invert=False)
    c.send("transport.seek", {"seconds": 30})
    update(c, vol, max=-30)
    check("not under the head: nothing moves", near(volume(c, a), 0), volume(c, a))
    c.send("transport.seek", {"seconds": 0.1})
    pan = add(c, src_cc(dev, 33), t_param(a, "pan"), mode="toggle"); cc(c, dev, 33, 0); cc(c, dev, 33, 1); cc(c, dev, 33, 0)
    was = obj(c, a)["pan"]
    update(c, pan, max=0.3)
    check("a button moves nothing", obj(c, a)["pan"] == was, (was, obj(c, a)["pan"]))
    b = add_clip(c, lane=1)
    fb = add(c, src_cc(dev, 34), t_param(b, "volume"), takeover="jump", feedback=True)
    c.send("mapping.feedback", {"test_sink": True, "tick": True})
    pos = volume(c, b)
    update(c, fb, max=-40)
    check("with feedback the position is known: it follows", pos > -40 and volume(c, b) <= -39.9, (pos, volume(c, b)))

    section("D  in mapping mode")
    c.send("mapping.learn.start")
    update(c, vol, max=-5)
    st = c.send("mapping.learn.status")
    check("follows, and designates nothing", near(volume(c, a), -5) and st["pending"] is None, (volume(c, a), st["pending"]))
    c.send("mapping.learn.stop")


run(BIN, "mapping-gain-stage", body)
