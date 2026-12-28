#!/usr/bin/env python3
"""The rules of docs/spec on the controllers, the command API and the system, one section per rule.

    ./scenario_spec_control.py --app=/path/to/objekat.app [--jobs=3] [SECTION ...]
"""
from spec_scenario_common import *


def device(c):
    """The app's own virtual MIDI input: a mapping only serves when its source is there."""
    return {"id": c("midi.virtual.status")["device_id"], "name": "OBJ Virtual MIDI"}


def note(d, n): return {"type": "midiNote", "device": d, "channel": 1, "note": n}
def hit(c, d, n):
    c("mapping.inject", source=note(d, n), press=True); time.sleep(0.12)
    c("mapping.inject", source=note(d, n), release=True); time.sleep(0.12)


@section("M-CTL-02")
def solo_by_a_controller(t):
    c = t.open("--virtual-midi"); src = t.sine(); a, b = add(c, src), add(c, src, lane=1); far = add(c, src, start=60.0, lane=2)
    c("transport.seek", seconds=0.5); d = device(c)
    m = c("mapping.add", source=note(d, 40), target={"type": "objectSwitch", "object_id": a, "kind": "solo"})
    t.check("the solo is a target", m["mapping"]["target"]["kind"] == "solo", m)
    c("mapping.add", source=note(d, 41), target={"type": "objectSwitch", "object_id": far, "kind": "solo"})
    path = t.path("solo.objekat"); c("project.save_as", path=path)
    depth = c("perf.census")["undo_depth"]
    held = lambda i: i.lower() in json.dumps(c("solo.get")).lower()
    hit(c, d, 40); t.check("a press solos the object", held(a), c("solo.get"))
    t.check("…and it only", not held(b))
    hit(c, d, 40); t.check("a second press takes it off", not held(a))
    hit(c, d, 41); t.check("an object that is not under the head does not answer", not held(far))
    t.check("a solo is not an edit: no undo step, the project is not modified",
            c("perf.census")["undo_depth"] == depth and c("app.info")["dirty"] is False)
    c("project.open", path=path); c.idle()
    t.check("the link comes back with the file", [x["target"].get("kind") for x in c("mapping.list")["mappings"]] == ["solo", "solo"])


@section("M-APP-06")
def limits(t):
    c = t.open(); src = t.sine(); a = add(c, src, start=1.0)
    lim = lambda cmd, **p: c(cmd, **p).get("limited")
    t.check("a value taken as given: no `limited`", lim("object.set_pan", ids=[a], pan=0.33) is None)
    t.check("pan", lim("object.set_pan", ids=[a], pan=1.7) == {"pan": 1}, c("object.get", id=a))
    t.check("volume, and its tenth of a dB is not a limit",
            lim("object.set_gain", ids=[a], db=99) == {"db": 40} and lim("object.set_gain", ids=[a], db=-3.14) is None)
    t.check("tempo", lim("project.set_tempo", bpm=900) == {"bpm": 300} and lim("project.set_tempo", bpm=121.3) is None)
    t.check("fades", "in" in (lim("object.set_fade", id=a, **{"in": 500.0}) or {}) and lim("object.set_fade", id=a, **{"in": 0.1}) is None)
    t.check("speed", lim("object.set_speed", id=a, ratio=99) == {"ratio": 16}); c("edit.undo")
    r = c("object.trim", id=a, start=-3.0, duration=1.0)
    t.check("a start before 0", r.get("limited", {}).get("start") == 0, r); c("edit.undo")
    t.check("source offset", "offset" in (lim("object.set_source_offset", id=a, offset=1e6) or {}))
    x = c("aux.create", start=0.0, end=4.0, lane=3)["id"]
    t.check("send level", "db" in (lim("send.set_level", id=a, aux=x, db=80) or {}) and lim("send.set_level", id=a, aux=x, db=-7) is None)
    m = c("midi.create_clip", start=0.0, end=4.0, lane=5)["id"]
    r = c("midi.add_note", id=m, pitch=140, start_beat=0, length_beats=1, velocity=300)
    t.check("notes", r.get("limited") == {"pitch": 127, "velocity": 127}, r)
    t.check("expressions: how many", lim("midi.set_expression", id=m, kind="cc7", points=[[0, 500], [1, 20]]) == {"points": 1})
    t.check("curves: how many", lim("automation.set_points", id=a, param="pan", points=[{"t": 0, "v": -4}, {"t": 1, "v": 0.5}]) == {"points": 1})
    r = c("plugin.add_gain_stage", host=a, face="gain", gain_db=60)
    t.check("a gain stage", r.get("limited") == {"gain_db": 24}, r)
    r = c("batch", commands=[{"cmd": "object.set_pan", "params": {"ids": [a], "pan": -9}}, {"cmd": "object.set_pan", "params": {"ids": [a], "pan": 0.1}}])
    t.check("in a batch, each answer says its own", '"limited"' in json.dumps(r) and json.dumps(r).count('"limited"') == 1, r)

@section("I-SYS-27")
def waits_say_where_they_are(t):
    c = t.open()
    r = c("job.wait", id=c("plugin.scan")["job_id"], timeout_ms=170000); r = r.get("result", r)
    t.check("the scan says how many plugins there are to read", r.get("scanned", 0) > 0, r)
    t.check("…names one at a time, and never goes back", r["progress"]["told"] >= 1 and r["progress"]["ordered"] and r["progress"]["last_name"], r)
    t.check("the list is there", r["plugin_count"] >= r["scanned"], r)
    add(c, t.sine(), start=0.0); path = t.path("dropped.wav")
    j = c("export.run", format="wav", start=0.0, end=3.0, path=path); c("export.cancel"); c.idle(1.0)
    t.check("an export cancelled while it prepares is dropped", not os.path.exists(path) and c("export.status").get("phase") != "finished", c("export.status"))
    x = c.export(t.path("after.wav")); t.check("the next one goes through", max(map(abs, x[0])) > 0.01)


if __name__ == "__main__":
    main(__doc__)
