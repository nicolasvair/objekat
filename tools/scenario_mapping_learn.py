#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Control mappings, INCREMENT 5 of docs/plan_midi_mapping.md: LEARNING. One points at a function (touches a fader, a
plugin parameter, a mute; or names it with `mapping.learn.pick`), then moves a controller: the first message makes the
mapping. Through the real road (`midi.virtual.send` → the engine's filter in « consume everything » → the bus → the
learning), headless, `--virtual-audio --virtual-midi`.

  A  gate: nothing to pick outside mapping mode; the filter learns; a bad `sources` is refused
  B  pick a volume, move CC 30 → one mapping (CC → continuous, scaled); the target is NOT driven while learning
  C  another controller while the function is still pending REPLACES the source; the same one changes nothing
  D  one CC, two mappings (volume and pan on CC 31); picking the pending function again forgets nothing
  E  the touches designate: a gain, a mute (swallowed: it does NOT toggle), a plugin parameter of an object, of a
     stem and of the Main; a note on a parameter makes a toggle
  F  an action is picked by name; refusals (not found, legacy trim, unknown action); `clear`
  G  with nothing pending a controller makes nothing, and what it sent is consumed all the same
  H  a pair (source, function) that already exists is not duplicated
  I  stopping gives everything back: an unmapped CC passes, a mapped one is consumed AND routed again
  J  a project load drops mapping mode

    ./scenario_mapping_learn.py /path/to/objekat.app

Headless only (never a window). Exit: 0 if every assertion passes, 1 otherwise, 2 on bad usage.
"""
import time
from mapping_scenario_common import *

BIN = usage(__doc__)


def settle(c, delivered_at_least=None, timeout=10):
    end = time.time() + timeout
    while time.time() < end:
        if c.send("midi.virtual.status")["pending"] == 0:
            s = c.send("mapping.midi_filter")
            if s["queued"] == 0 and (delivered_at_least is None or s["delivered"] >= delivered_at_least):
                return s
        time.sleep(0.03)
    return c.send("mapping.midi_filter")


def vsend(c, events):
    """Sends through the real road and waits until the main thread has drained what the filter consumed."""
    before = c.send("mapping.midi_filter")["delivered"]
    c.send("midi.virtual.send", {"events": events})
    settle(c)
    # the coalescing may merge a run of CCs: at least one event must have been delivered
    end = time.time() + 5
    while time.time() < end and c.send("mapping.midi_filter")["delivered"] <= before:
        time.sleep(0.03)
    return settle(c)


def vcc(n, v, ch=1, delay=0):
    return {"kind": "cc", "note": n, "velocity": v, "delay_ms": delay, "channel": ch}


def vnote(kind, n, vel=100, ch=1, delay=0):
    return {"kind": kind, "note": n, "velocity": vel, "delay_ms": delay, "channel": ch}


def mappings(c):
    return c.send("mapping.list")["mappings"]


def learn(c):
    return c.send("mapping.learn.status")


def by_id(c, mid):
    return next((m for m in mappings(c) if m["id"] == mid), None)


def body(c):
    dev = device(c)
    a = add_clip(c, lane=0, start=0)
    b = add_clip(c, lane=1, start=0)
    seek(c, 0.1)
    plug = c.send("plugin.add", {"host": a, "identifier": "lowpass"})["plugin"]["id"]
    main = c.send("stem.list")["main"]
    stem = c.send("stem.add", {"name": "Drums"})["id"]
    p_main = c.send("plugin.add", {"host": main, "identifier": "lowpass"})["plugin"]["id"]
    p_stem = c.send("plugin.add", {"host": stem, "identifier": "lowpass"})["plugin"]["id"]

    # ── A ---------------------------------------------------------------------------------------------------
    section("A  the gate")
    st = learn(c)
    check("mapping mode is off at the start", st["active"] is False and st["pending"] is None, st)
    check("nothing can be picked outside mapping mode",
          refused(c, "mapping.learn.pick", target=t_param(a, "volume")) == "invalid_state")
    check("a bad `sources` is refused", refused(c, "mapping.learn.start", sources="serial") == "bad_params")
    st = c.send("mapping.learn.start")
    check("start: active, every source, nothing pending", st["active"] is True and st["source_filter"] == "all"
          and st["pending"] is None and st["bound_mapping"] is None, st)
    check("... the engine's filter consumes everything", c.send("mapping.midi_filter")["learning"] is True)
    check("starting twice is harmless", c.send("mapping.learn.start")["active"] is True)

    # ── B ---------------------------------------------------------------------------------------------------
    section("B  pick a volume, move CC 30")
    reset(c)
    st = c.send("mapping.learn.pick", {"target": t_param(a, "volume")})
    check("the volume of A is pending", st["pending"]["type"] == "param" and st["pending"]["object_id"] == a
          and st["pending"]["param"] == "volume", st)
    check("... named for the window", isinstance(st["pending_label"], str) and "Volume" in st["pending_label"], st)
    routed0 = router(c)["events_routed"]
    vsend(c, [vcc(30, 0), vcc(30, 64, delay=30)])
    ms = mappings(c)
    check("exactly one mapping was made", len(ms) == 1, ms)
    m = ms[0] if ms else {}
    check("... CC 30 on channel 1 of the virtual device", m.get("source", {}).get("type") == "midiCC"
          and m["source"]["number"] == 30 and m["source"]["channel"] == 1 and m["source"]["device"]["id"] == dev, m)
    check("... on the volume of A", m.get("target", {}).get("object_id") == a and m["target"]["param"] == "volume", m)
    check("... scaled takeover, continuous", m.get("takeover") == "scaled" and m.get("mode") == "continuous", m)
    st = learn(c)
    check("the status says: created, bound", st["last"] and st["last"]["kind"] == "created"
          and st["bound_mapping"] == m.get("id") and st["bindings"] == 1, st)
    check("the target was NOT driven (the router is not fed while one learns)", near(volume(c, a), 0.0, 0.01),
          volume(c, a))
    check("... no event was routed", router(c)["events_routed"] == routed0, router(c))
    mid_vol = m.get("id")

    # ── C ---------------------------------------------------------------------------------------------------
    section("C  another controller replaces the source")
    vsend(c, [vcc(31, 10)])
    ms = mappings(c)
    check("still one mapping, same id, now CC 31", len(ms) == 1 and ms[0]["id"] == mid_vol
          and ms[0]["source"]["number"] == 31, ms)
    st = learn(c)
    check("the status says: replaced", st["last"]["kind"] == "replaced" and st["bindings"] == 2, st)
    vsend(c, [vcc(31, 90), vcc(31, 100, delay=20)])
    check("the same controller going on changes nothing", len(mappings(c)) == 1 and learn(c)["bindings"] == 2,
          learn(c))

    # ── D ---------------------------------------------------------------------------------------------------
    section("D  one CC, two mappings; picking the pending function again forgets nothing")
    c.send("mapping.learn.pick", {"target": t_param(a, "pan")})
    check("a new function: the previous binding is closed", learn(c)["bound_mapping"] is None, learn(c))
    vsend(c, [vcc(31, 50)])
    ms = mappings(c)
    check("CC 31 now drives two mappings (volume and pan)", len(ms) == 2
          and sorted(x["target"]["param"] for x in ms) == ["pan", "volume"]
          and all(x["source"]["number"] == 31 for x in ms), ms)
    mid_pan = learn(c)["bound_mapping"]
    picks = learn(c)["picks"]
    c.send("mapping.learn.pick", {"target": t_param(a, "pan")})
    check("picking the pending function again changes nothing (a dragged fader says its name every frame)",
          learn(c)["bound_mapping"] == mid_pan and learn(c)["picks"] == picks, learn(c))
    vsend(c, [vcc(32, 20)])
    ms = {x["id"]: x for x in mappings(c)}
    check("a controller moved now replaces the PAN's source only", ms[mid_pan]["source"]["number"] == 32
          and ms[mid_vol]["source"]["number"] == 31 and len(ms) == 2, ms)

    # ── E ---------------------------------------------------------------------------------------------------
    section("E  the touches designate")
    c.send("object.set_gain", {"ids": [b], "db": -12})
    st = learn(c)
    check("a fader touched (object.set_gain) is pending, and it MOVED", st["pending"]["object_id"] == b
          and st["pending"]["param"] == "volume" and near(volume(c, b), -12.0, 0.05), st)
    vsend(c, [vnote("on", 60), vnote("off", 60, 0, delay=40)])
    ms = mappings(c)
    note_map = next((x for x in ms if x["source"]["type"] == "midiNote"), None)
    check("a note on a parameter makes a toggle", note_map is not None and note_map["mode"] == "toggle"
          and note_map["effective_mode"] == "toggle" and note_map["source"]["note"] == 60, ms)
    check("... and the note-off made nothing", len(ms) == 3, ms)

    c.send("object.set_mute", {"ids": [a], "muted": True})
    st = learn(c)
    check("a mute is designated and SWALLOWED (it does not toggle)", st["pending"]["type"] == "objectSwitch"
          and st["pending"]["object_id"] == a and obj(c, a).get("muted") in (False, None), (st, obj(c, a)))
    vsend(c, [vnote("on", 61), vnote("off", 61, 0, delay=40)])
    mute_map = next((x for x in mappings(c) if x["target"]["type"] == "objectSwitch"), None)
    check("... then a note makes the mute's mapping", mute_map is not None and mute_map["source"]["note"] == 61,
          mappings(c))

    c.send("plugin.set_param", {"plugin": plug, "index": 0, "value": 5000})
    st = learn(c)
    check("a plugin parameter of an object is designated", st["pending"]["type"] == "param"
          and st["pending"]["object_id"] == a and st["pending"]["param"].startswith("plugin:" + plug), st)
    c.send("plugin.set_param", {"plugin": p_stem, "index": 0, "value": 5000})
    st = learn(c)
    check("a plugin parameter of a STEM is designated", st["pending"]["type"] == "stemPlugin"
          and st["pending"]["stem_id"] == stem and st["pending"]["plugin_key"] == p_stem, st)
    vsend(c, [vcc(33, 70)])
    check("... and made a mapping", any(x["target"]["type"] == "stemPlugin" and x["target"]["stem_id"] == stem
                                       and x["source"]["number"] == 33 for x in mappings(c)), mappings(c))
    c.send("plugin.set_param", {"plugin": p_main, "index": 0, "value": 5000})
    st = learn(c)
    check("a plugin parameter of the MAIN is designated", st["pending"]["type"] == "stemPlugin"
          and st["pending"]["stem_id"] == main and st["pending"]["plugin_key"] == p_main, st)

    # ── F ---------------------------------------------------------------------------------------------------
    section("F  actions, refusals, clear")
    st = c.send("mapping.learn.pick", {"target": t_action("transport.playStop")})
    check("an action is picked by name, and labelled", st["pending"]["action"] == "transport.playStop"
          and st["pending_label"] == "Play / stop", st)
    vsend(c, [vnote("on", 62), vnote("off", 62, 0, delay=40)])
    act = next((x for x in mappings(c) if x["target"]["type"] == "action"), None)
    check("a note on an action makes a toggle (a button)", act is not None and act["effective_mode"] == "toggle"
          and act["source"]["note"] == 62, mappings(c))
    ghost = "00000000-0000-4000-8000-000000000000"
    check("an object that is not there is not_found", refused(c, "mapping.learn.pick",
                                                              target=t_param(ghost, "volume")) == "not_found")
    check("a legacy trim is refused", refused(c, "mapping.learn.pick",
                                              target=t_param(a, "chainInGain")) == "bad_params")
    check("an action outside the catalogue is refused", refused(c, "mapping.learn.pick",
                                                                target=t_action("edit.cut")) == "bad_params")
    c.send("mapping.learn.pick", {"target": t_param(a, "volume")})
    st = c.send("mapping.learn.pick", {"clear": True})
    check("`clear` forgets the pending function", st["pending"] is None and st["bound_mapping"] is None, st)

    # ── G ---------------------------------------------------------------------------------------------------
    section("G  nothing pending: a controller makes nothing, and is consumed")
    n = len(mappings(c))
    f0 = c.send("mapping.midi_filter")
    vsend(c, [vcc(40, 64), vnote("on", 70), vnote("off", 70, 0, delay=40)])
    f1 = c.send("mapping.midi_filter")
    check("no mapping was made", len(mappings(c)) == n, mappings(c))
    check("everything the device sent was consumed (an unmapped note too)", f1["consumed"] - f0["consumed"] >= 3
          and f1["passed"] == f0["passed"], (f0, f1))

    # ── H ---------------------------------------------------------------------------------------------------
    section("H  an existing pair is not duplicated")
    n = len(mappings(c))
    c.send("mapping.learn.pick", {"target": t_param(a, "volume")})       # volume of A is on CC 31 already
    vsend(c, [vcc(31, 33)])
    st = learn(c)
    check("the status says: existing", st["last"]["kind"] == "existing" and st["last"]["mapping_id"] == mid_vol, st)
    check("... and the count did not move", len(mappings(c)) == n, (n, len(mappings(c))))

    # ── I ---------------------------------------------------------------------------------------------------
    section("I  stopping gives everything back")
    n = len(mappings(c))
    st = c.send("mapping.learn.stop")
    check("stop: inactive, nothing pending", st["active"] is False and st["pending"] is None, st)
    check("... the engine's filter consumes only what is mapped", c.send("mapping.midi_filter")["learning"] is False)
    check("... the mappings made stay", len(mappings(c)) == n, (n, len(mappings(c))))
    check("... nothing can be picked any more", refused(c, "mapping.learn.pick",
                                                       target=t_param(a, "volume")) == "invalid_state")
    reset(c)
    f0 = c.send("mapping.midi_filter", {"reset_counters": True})
    vsend(c, [vcc(99, 64)])
    f1 = c.send("mapping.midi_filter")
    check("an unmapped CC reaches the instruments again", f1["consumed"] == 0 and f1["passed"] >= 1, f1)
    r0 = router(c)["events_routed"]
    vsend(c, [vcc(31, 10), vcc(31, 100, delay=30)])
    check("a mapped CC is consumed and ROUTED again", c.send("mapping.midi_filter")["consumed"] >= 1
          and router(c)["events_routed"] > r0, (c.send("mapping.midi_filter"), router(c)))

    # ── J ---------------------------------------------------------------------------------------------------
    section("J  a project load drops mapping mode")
    c.send("mapping.learn.start")
    c.send("mapping.learn.pick", {"target": t_param(a, "volume")})
    c.send("project.new")
    st = learn(c)
    check("mapping mode is off after a new project", st["active"] is False and st["pending"] is None, st)
    check("... and so is the filter's consume-everything state",
          c.send("mapping.midi_filter")["learning"] is False)
    check("... the new project holds no mapping", mappings(c) == [], mappings(c))
    c.send("mapping.learn.start", {"sources": "midi"})
    check("the source filter is remembered: midi", learn(c)["source_filter"] == "midi", learn(c))
    c.send("mapping.learn.stop")


run(BIN, "learn", body)
