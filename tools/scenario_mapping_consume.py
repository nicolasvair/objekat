#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Control mappings, INCREMENT 2 of docs/plan_midi_mapping.md: LISTENING to MIDI. The engine's filter (patch 0052)
consumes a mapped message, even when its target is not active; the consumed message comes back as a normalised event
on the bus. Headless, `--virtual-midi` (the messages take the real road, filter included).

  A  no mapping: everything passes (consumed 0), the activity meter sees the note
  B  a note and a CC mapped: they are consumed (not played, not metered), the other note passes; the tail shows the
     three events in order, normalised (press 0…1, release, value 0…1), origin "midi", the device named
  C  a recording zone with an instrument: the take holds the unmapped note only
  D  no stuck note: a note-on let through, THEN mapped, THEN its note-off — the note-off passes, nothing is queued
  E  learning consumes everything of a device (a note nobody mapped, a CC); off again, it passes
  F  « All MIDI Ins » and a device that is not there are never a source; removing the mapping gives the note back;
     a device whose id changed is found again by its name
  G  a burst of CCs: nothing is lost silently (consumed == delivered + coalesced + dropped), the 0 / 127 of a button
     are never coalesced
  H  `mapping.inject`: the payload must fit the source; nothing is consumed; the event shows in the tail
  I  a new project forgets the mappings: the filter is told (no device mapped)

    ./scenario_mapping_consume.py /path/to/objekat.app

Headless only, no window, `--virtual-audio --virtual-midi`. Exit: 0 if every assertion passes, 1 otherwise, 2 on bad usage.
"""

import os, subprocess, sys, tempfile, time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient, ObjekatError

if len(sys.argv) != 2:
    print(__doc__)
    sys.exit(2)

APP = sys.argv[1]
BIN = os.path.join(APP, "Contents", "MacOS", "objekat")
if not os.path.exists(BIN):
    print("not an app bundle: %s" % APP)
    sys.exit(2)

BIP = os.path.join(HERE, "fixtures", "bip.wav")
FAILS = []
TOTAL = [0]


def section(title):
    print("\n── %s " % title + "─" * max(4, 74 - len(title)))


def check(label, ok, detail=""):
    TOTAL[0] += 1
    print(("  ok   " if ok else "  FAIL ") + label + ("" if ok else "   " + str(detail)))
    if not ok:
        FAILS.append(label)


def refused(c, cmd, **params):
    try:
        c.send(cmd, params or None)
        return None
    except ObjekatError as e:
        return e.code


def status(c, **kw):
    return c.send("mapping.midi_filter", kw or None)


def settle(c, delivered_at_least=None, timeout=10):
    """Waits until the virtual device has sent everything and the main thread has drained the queue."""
    end = time.time() + timeout
    while time.time() < end:
        if c.send("midi.virtual.status")["pending"] == 0:
            s = status(c)
            if s["queued"] == 0 and (delivered_at_least is None or s["delivered"] >= delivered_at_least):
                return s
        time.sleep(0.03)
    return status(c)


def send(c, events):
    c.send("midi.virtual.send", {"events": events})


def note(kind, n, vel=100, delay=0, ch=1):
    return {"kind": kind, "note": n, "velocity": vel, "delay_ms": delay, "channel": ch}


def cc(n, v, delay=0, ch=1):
    return {"kind": "cc", "note": n, "velocity": v, "delay_ms": delay, "channel": ch}


def src_cc(dev, n, ch=1):
    return {"type": "midiCC", "device": {"id": dev, "name": "OBJ Virtual MIDI"}, "channel": ch, "number": n}


def src_note(dev, n, ch=1, name="OBJ Virtual MIDI"):
    return {"type": "midiNote", "device": {"id": dev, "name": name}, "channel": ch, "note": n}


def tail(c, **kw):
    return c.send("mapping.events.tail", dict({"n": 512}, **kw))["events"]


def midi_activity(c):
    return {a["id"]: a["velocity"] for a in c.send("input.levels.midi_activity")["activity"]}


SOCK = "/tmp/objk-consume-%d.sock" % os.getpid()
if os.path.exists(SOCK):
    os.remove(SOCK)
tmp = tempfile.mkdtemp(prefix="objk-consume-")
proc = subprocess.Popen([BIN, "--headless", "--api", "--no-recent", "--language=en", "--virtual-audio",
                         "--virtual-midi", "--socket=" + SOCK], stdout=subprocess.DEVNULL,
                        stderr=open(os.path.join(tmp, "app.err"), "w"),
                        env=dict(os.environ, OBJ_SKIP_REAL_CARD="1"))
try:
    for _ in range(160):
        if os.path.exists(SOCK):
            break
        time.sleep(0.25)
    with ObjekatClient(SOCK) as c:
        c.send("project.new")
        c.send("input.enable")
        VID = c.send("midi.virtual.status")["device_id"]
        obj = c.send("object.add", {"path": BIP, "lane": 0, "start": 0})["id"]
        vol = {"type": "param", "object_id": obj, "param": "volume"}
        mute = {"type": "objectSwitch", "object_id": obj, "kind": "mute"}

        # ── A ------------------------------------------------------------------------------------------
        section("A  no mapping: everything passes")
        s = status(c, reset_counters=True)
        check("the filter is installed, not learning, nothing mapped",
              s["installed"] is True and s["learning"] is False and s["devices"] == [], s)
        midi_activity(c)
        send(c, [note("on", 60, 120), note("off", 60, 0, 100), cc(64, 127, 120)])
        s = settle(c)
        check("nothing consumed: 3 messages passed", s["consumed"] == 0 and s["passed"] >= 3 and s["delivered"] == 0, s)
        check("the activity meter saw the note (velocity 120)", midi_activity(c).get(VID) == 120)
        check("the tail stays empty", tail(c, clear=True) == [])

        # ── B ------------------------------------------------------------------------------------------
        section("B  a note and a CC mapped: consumed, even with no active target")
        m_note = c.send("mapping.add", {"source": src_note(VID, 60), "target": mute})["mapping"]["id"]
        m_cc = c.send("mapping.add", {"source": src_cc(VID, 64), "target": vol})["mapping"]["id"]
        s = status(c, reset_counters=True)
        check("the filter was told: one device, one CC, one note",
              s["devices"] == [{"id": VID, "cc": 1, "notes": 1}], s["devices"])
        midi_activity(c)
        c.send("transport.seek", {"seconds": 40})       # nothing is under the head: the target is NOT active, still consumed
        send(c, [note("on", 60, 120, 0), note("on", 62, 70, 50), note("off", 62, 0, 100), note("off", 60, 0, 150),
                 cc(64, 127, 200)])
        s = settle(c, delivered_at_least=3)
        check("3 consumed (on 60, off 60, CC 64), 2 passed (on/off 62)", s["consumed"] == 3 and s["passed"] == 2, s)
        check("all 3 reached the bus", s["delivered"] == 3 and s["dropped"] == 0 and s["bus_published"] >= 3, s)
        check("the meter saw the unmapped note only (velocity 70, not 120)", midi_activity(c).get(VID) == 70)
        ev = tail(c)
        shape = [(e["origin"], e["source"]["type"], e["payload"]["type"]) for e in ev]
        check("the tail: press, release, value — origin midi",
              shape == [("midi", "midiNote", "press"), ("midi", "midiNote", "release"), ("midi", "midiCC", "value")], shape)
        check("press velocity 120/127, CC 127 -> 1.0, raw kept",
              abs(ev[0]["payload"]["velocity"] - 120 / 127) < 0.01 and ev[0]["raw"] == 120
              and abs(ev[2]["payload"]["value"] - 1.0) < 1e-6 and ev[2]["raw"] == 127, ev)
        check("the source carries the device id, the name, channel and number",
              ev[0]["source"]["device"]["id"] == VID and ev[0]["source"]["device"]["name"] == "OBJ Virtual MIDI"
              and ev[0]["source"]["channel"] == 1 and ev[0]["source"]["note"] == 60
              and ev[2]["source"]["number"] == 64, ev[0]["source"])
        check("time stamps grow and are those of the arrival (age is small)",
              ev[0]["timestamp"] < ev[1]["timestamp"] < ev[2]["timestamp"] and 0 <= ev[2]["age_ms"] < 5000, ev)
        check("another channel of the same note is NOT mapped: it passes",
              (send(c, [note("on", 60, 90, 0, ch=2), note("off", 60, 0, 30, ch=2)]), settle(c)["consumed"])[1] == 3)
        check("the CC's value is not looked at: another CC number passes",
              (send(c, [cc(65, 10)]), settle(c)["consumed"])[1] == 3)

        # ── C ------------------------------------------------------------------------------------------
        section("C  a recording zone: the take holds the unmapped note only")
        insts = c.send("plugin.list_available", {"instruments_only": True})["plugins"]
        dls = next(p for p in insts if p["name"] == "DLSMusicDevice")
        c.send("timesel.set", {"start": 0, "end": 8, "lanes": [3]})
        r = c.send("rec.drop", {"midi": VID, "lane": 3, "time": 4})
        c.send("timesel.clear")
        zone = r["group"]
        c.send("instrument.set", {"id": zone, "identifier": dls["identifier"], "format": dls["format"]})
        c.send("rec.arm", {"group": zone, "on": True})
        c.send("transport.seek", {"seconds": 0})
        status(c, reset_counters=True)
        c.send("rec.start")
        time.sleep(0.3)
        send(c, [note("on", 60, 100, 300), note("off", 60, 0, 600), note("on", 62, 90, 700), note("off", 62, 0, 1000),
                 cc(64, 127, 650), cc(64, 0, 1100)])
        settle(c)
        time.sleep(0.4)
        takes = c.send("rec.stop")["last_takes"]
        check("one MIDI take", len(takes) == 1 and takes[0]["source"] == "midi", takes)
        pitches = [n["pitch"] for n in takes[0]["notes"]] if takes else None
        check("the take holds 62 only (60 is a mapping's, never recorded)", pitches == [62], pitches)
        check("the mapped CC left no pedal in the take", not takes[0].get("pedal"), takes[0].get("pedal"))
        c.send("rec.arm", {"group": zone, "on": False})

        # ── D ------------------------------------------------------------------------------------------
        section("D  no stuck note")
        status(c, reset_counters=True)
        tail(c, clear=True)
        send(c, [note("on", 61, 90)])
        s = settle(c)
        check("the note-on 61 passes, and the filter remembers it", s["consumed"] == 0
              and s["held_notes"] == [{"id": VID, "held": 1}], s)
        m61 = c.send("mapping.add", {"source": src_note(VID, 61), "target": mute})["mapping"]["id"]
        send(c, [note("off", 61, 0)])
        s = settle(c)
        check("note 61 is mapped now, but its note-off PASSES (nothing consumed, nothing queued)",
              s["consumed"] == 0 and s["delivered"] == 0 and s["held_notes"] == [] and tail(c) == [], s)
        send(c, [note("on", 61, 90), note("off", 61, 0, 50)])
        s = settle(c, delivered_at_least=2)
        check("a NEW press of 61 and its release are the mapping's", s["consumed"] == 2 and s["delivered"] == 2, s)
        c.send("mapping.remove", {"id": m61})

        # ── E ------------------------------------------------------------------------------------------
        section("E  learning consumes everything of a device")
        status(c, reset_counters=True)
        tail(c, clear=True)
        midi_activity(c)
        s = status(c, learning=True)
        check("learning is on", s["learning"] is True)
        send(c, [note("on", 72, 80), note("off", 72, 0, 50), cc(7, 30, 100), cc(7, 90, 150)])
        s = settle(c, delivered_at_least=4)
        check("an unmapped note and an unmapped CC are consumed and delivered",
              s["consumed"] == 4 and s["delivered"] + s["coalesced"] == 4, s)
        check("none reached the meter", midi_activity(c).get(VID) is None)
        kinds = [e["payload"]["type"] for e in tail(c)]
        check("the bus saw the press, the release and the CC", kinds[:2] == ["press", "release"] and "value" in kinds, kinds)
        s = status(c, learning=False, reset_counters=True)
        check("learning off", s["learning"] is False)
        send(c, [note("on", 72, 80), note("off", 72, 0, 50)])
        s = settle(c)
        check("note 72 passes again", s["consumed"] == 0 and s["passed"] == 2, s)

        # ── F ------------------------------------------------------------------------------------------
        section("F  « All MIDI Ins », an absent device, removal")
        # (a device is found by id, else by its NAME when only one bears it: the names here are not the virtual device's)
        c.send("mapping.add", {"source": src_note("all_midi_in", 62, name="All MIDI Ins"), "target": mute})
        c.send("mapping.add", {"source": src_note("midiin_not_there", 62, name="Nothing Here"), "target": mute})
        s = status(c, reset_counters=True)
        check("neither is a source for the filter (only the virtual device is listed)",
              [d["id"] for d in s["devices"]] == [VID], s["devices"])
        send(c, [note("on", 62, 70), note("off", 62, 0, 50)])
        s = settle(c)
        check("note 62 passes: the mirror is never a source", s["consumed"] == 0 and s["passed"] >= 2, s)
        check("« All MIDI Ins » mirror was counted apart (ignored)", s["ignored"] >= 2, s)
        c.send("mapping.remove", {"id": m_note})
        s = status(c)
        check("removing the note's mapping tells the filter (no note left)",
              s["devices"] == [{"id": VID, "cc": 1, "notes": 0}], s["devices"])
        status(c, reset_counters=True)
        send(c, [note("on", 60, 100), note("off", 60, 0, 50)])
        s = settle(c)
        check("note 60 is the instruments' again", s["consumed"] == 0 and s["passed"] == 2, s)
        m_name = c.send("mapping.add", {"source": src_note("midiin_other_port", 66), "target": mute})["mapping"]["id"]
        s = status(c)
        check("a mapping whose device id is unknown finds the device by its name (note 66 now mapped)",
              s["devices"] == [{"id": VID, "cc": 1, "notes": 1}], s["devices"])
        c.send("mapping.remove", {"id": m_name})

        # ── G ------------------------------------------------------------------------------------------
        section("G  a burst of CCs, a button's 0 / 127")
        status(c, reset_counters=True)
        tail(c, clear=True)
        send(c, [cc(64, 1 + (i % 100), 0) for i in range(600)])
        s = settle(c)
        check("600 CCs consumed, nothing lost silently (consumed == delivered + coalesced + dropped)",
              s["consumed"] == 600 and s["consumed"] == s["delivered"] + s["coalesced"] + s["dropped"], s)
        check("the last value of the burst arrived", tail(c, n=1)[0]["raw"] == 1 + (599 % 100), tail(c, n=1))
        status(c, reset_counters=True)
        tail(c, clear=True)
        send(c, [cc(64, 127, 0), cc(64, 0, 0), cc(64, 127, 0), cc(64, 0, 0)])
        s = settle(c, delivered_at_least=4)
        check("a button's 127 / 0 run is delivered whole",
              s["delivered"] == 4 and s["coalesced"] == 0 and [e["raw"] for e in tail(c)] == [127, 0, 127, 0], s)

        # ── H ------------------------------------------------------------------------------------------
        section("H  mapping.inject")
        status(c, reset_counters=True)
        tail(c, clear=True)
        c.send("mapping.inject", {"source": src_cc(VID, 20), "value": 0.5})
        c.send("mapping.inject", {"source": src_note(VID, 40), "press": 0.5})
        c.send("mapping.inject", {"source": src_note(VID, 40), "release": True})
        c.send("mapping.inject", {"source": {"type": "key", "keyCode": 96, "modifiers": ["alt"]}, "press": True})
        ev = tail(c)
        check("four events, origin inject, in order",
              [(e["origin"], e["payload"]["type"]) for e in ev]
              == [("inject", "value"), ("inject", "press"), ("inject", "release"), ("inject", "press")], ev)
        check("value 0.5 -> raw 64; press 0.5 -> raw 64; a key press has velocity 1",
              ev[0]["raw"] == 64 and abs(ev[0]["payload"]["value"] - 0.5) < 1e-6 and ev[1]["raw"] == 64
              and ev[3]["payload"]["velocity"] == 1.0 and ev[3]["source"]["type"] == "key", ev)
        s = status(c)
        check("nothing was consumed by an injection", s["consumed"] == 0 and s["delivered"] == 0, s)
        check("a CC with a press is refused", refused(c, "mapping.inject", source=src_cc(VID, 20), press=True) == "bad_params")
        check("a note with a value is refused", refused(c, "mapping.inject", source=src_note(VID, 40), value=0.5) == "bad_params")
        check("a CC with a release is refused", refused(c, "mapping.inject", source=src_cc(VID, 20), release=True) == "bad_params")
        check("two payloads are refused",
              refused(c, "mapping.inject", source=src_note(VID, 40), press=True, release=True) == "bad_params")
        check("no payload is refused", refused(c, "mapping.inject", source=src_note(VID, 40)) == "bad_params")
        check("a value out of 0…1 is refused", refused(c, "mapping.inject", source=src_cc(VID, 20), value=1.5) == "bad_params")
        check("a bad `n` is refused", refused(c, "mapping.events.tail", n=9999) == "bad_params")
        check("`clear` empties the tail", (tail(c, clear=True), len(tail(c)))[1] == 0)

        # ── I ------------------------------------------------------------------------------------------
        section("I  a new project")
        check("before: the CC is still mapped", status(c)["devices"] != [])
        c.send("project.new")
        s = status(c)
        check("after project.new the filter is told: no device mapped, nothing consumed",
              s["devices"] == [] and s["learning"] is False, s)
        status(c, reset_counters=True)
        send(c, [cc(64, 100)])
        s = settle(c)
        check("the old CC passes", s["consumed"] == 0 and s["passed"] >= 1, s)
finally:
    proc.terminate()
    try:
        proc.wait(10)
    except Exception:
        proc.kill()
    if os.path.exists(SOCK):
        os.remove(SOCK)

print("\n%d assertions, %d failed" % (TOTAL[0], len(FAILS)))
for f in FAILS:
    print("  FAIL " + f)
print("ALL PASS" if not FAILS else "FAILED")
sys.exit(1 if FAILS else 0)
