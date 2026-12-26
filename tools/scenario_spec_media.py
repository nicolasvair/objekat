#!/usr/bin/env python3
"""The rules of docs/spec on MIDI, the audio card, plugins and links, one section per rule.

    ./scenario_spec_media.py --app=/path/to/objekat.app [--jobs=3] [SECTION ...]
"""
from spec_scenario_common import *


def dls(c): return next(p for p in c("plugin.list_available", instruments_only=True)["plugins"] if p["name"] == "DLSMusicDevice")


def get(c, i): return c("object.get", id=i)


def level(x, at, width=0.05):
    a = x[0][int(at * SR):int((at + width) * SR)]
    return 20 * math.log10(max(1e-9, math.sqrt(sum(v * v for v in a) / max(1, len(a)))))


@section("M-MID-02")
def seconds_do_not_move(t):
    def fixture(c):
        c("project.set_grid_mode", mode="time"); c("project.set_tempo", bpm=120)
        m = c("midi.create_clip", start=1.0, end=5.0, lane=0)["id"]
        for beat, pitch in ((0, 60), (4, 67)): c("midi.add_note", id=m, pitch=pitch, start_beat=beat, length_beats=1)
        d = dls(c); c("instrument.set", id=m, identifier=d["identifier"], format=d["format"]); c.idle()
        return m
    c = t.open(); m = fixture(c); c("midi.set_expression", id=m, kind="cc7", points=[[0, 100], [2, 90]])
    before = get(c, m); notes = c("midi.list_notes", id=m)["notes"]
    c("project.set_tempo", bpm=60)
    after = get(c, m); now = c("midi.list_notes", id=m)["notes"]
    t.check("the clip keeps its start and its length", (after["start"], after["duration"]) == (before["start"], before["duration"]), after)
    t.check("the notes are counted again, half as many beats", [(n["start_beat"], n["length_beats"]) for n in now] == [(0, 0.5), (2, 0.5)], now)
    e = c("midi.expressions", id=m)
    t.check("the expressions too", [p for l in e["expressions"] for p in l["points"]][1][0] == 1, e)
    c("edit.undo"); t.check("⌘Z gives the beats back", c("midi.list_notes", id=m)["notes"] == notes, notes)

    def heard(tempo):                                       # one instance per render: an instrument keeps its voices
        x = t.open(); fixture(x)
        if tempo: x("project.set_tempo", bpm=tempo)
        return x.export(t.path("t%s.wav" % tempo), 0.0, 6.0)
    ref, slow = heard(None), heard(75)
    at = [0.5, 1.1, 1.3, 2.5, 3.1, 3.3, 5.5]
    a, b = [level(ref, s) for s in at], [level(slow, s) for s in at]
    t.check("the notes are heard", a[1] > -50 and a[4] > -50 and a[0] < -80, a)
    t.check("…at the same seconds, for as long", all(abs(p - q) < 3 or max(p, q) < -60 for p, q in zip(a, b)), (a, b))


@section("M-AUD-05")
def undo_brings_the_loop_back(t):
    c = t.open(); src = t.sine(); a = add(c, src, start=2.0)
    c("project.set_grid_mode", mode="bpm"); c("project.set_tempo", bpm=120)
    c("debug.transport_loop", start=2.0, end=4.0)
    loop = lambda: c("transport.state").get("loop_region")
    c("project.set_tempo", bpm=60)
    t.check("the loop follows the tempo in bars", loop() == [4.0, 8.0] and get(c, a)["start"] == 4.0, loop())
    c("edit.undo"); t.check("⌘Z gives it back with the objects", loop() == [2.0, 4.0] and get(c, a)["start"] == 2.0, loop())
    c("edit.redo"); t.check("« redo » moves it again", loop() == [4.0, 8.0], loop()); c("edit.undo")
    c("project.set_grid_mode", mode="time"); c("project.set_tempo", bpm=60)
    t.check("in seconds it does not move", loop() == [2.0, 4.0], loop())


@section("I-AUD-04")
def tempo_dragged(t):
    c = t.open(); add(c, t.sine(), start=2.0); c("project.set_grid_mode", mode="bpm"); c("project.set_tempo", bpm=120)
    depth = lambda: c("perf.census")["undo_depth"]; d0 = depth()
    r = c("debug.tempo_scrub", travel=[4, 9, 17, 41])
    t.check("a drag gives whole numbers, slowly", r["tempo"] == 125, r)
    t.check("one step for the whole gesture", depth() == d0 + 1, depth())
    c("edit.undo"); t.check("⌘Z gives the first tempo back", c("project.set_tempo", bpm=120)["changed"] is False)
    r = c("debug.tempo_scrub", travel=[8, 16], shift=True); t.check("⇧ gives tenths", r["tempo"] == 120.2, r)
    d1 = depth(); c("debug.tempo_scrub", travel=[2, 0]); t.check("a gesture that changes nothing is no step", depth() == d1, depth())


@section("I-AUD-08")
def the_audio_button_says_so(t):
    c = t.open(); add(c, t.sine(seconds=20.0)); said = lambda: c("audio.status")["notices"]
    t.check("nothing to say, no dot", said() == {"badge": False, "cuts": 0, "current": []}, said())
    c("transport.play"); time.sleep(1.0)
    t.check("nor while an ordinary project plays", said()["badge"] is False, said())
    c("debug.audio_load_limit", limit=1e-9); time.sleep(0.5); c("debug.audio_load_limit", limit=0.98); time.sleep(0.3)
    n = said(); t.check("the sound cut by an overload lights it", n["badge"] and n["cuts"] > 0 and n["current"] == ["overload"], n)
    c("debug.audio_menu", open=True); t.check("the menu opened puts it out and still says it", said()["badge"] is False and said()["cuts"] > 0, said())
    c("debug.audio_menu", open=False); t.check("closed, it is told", said() == {"badge": False, "cuts": 0, "current": []}, said())
    a = c("transport.state")["position"]; time.sleep(0.5)
    t.check("the sound goes on after", c("transport.state")["position"] > a)
    t.check("an input refused lights it too", c.fails("audio.set_input_device", uid="no-such-card") and said()["current"] == ["input"] and said()["badge"], said())
    c("audio.set_input_device"); t.check("until one is accepted", said()["current"] == [], said())


@section("M-LIE-08")
def a_stereo_plugin_on_a_mono_sound(t):
    c = t.open(); a = add(c, t.sine(seconds=2.0)); path = lambda n: t.path(n + ".wav")
    dry = c.export(path("dry"), 0.0, 2.0)
    r = c("plugin.add", host=a, identifier="AudioUnit:Effects/" + APPLE_AU[0]); c.idle(1.0); p = r["plugin"]["id"]
    i, q = next((i, q) for i, q in enumerate(c("plugin.get_params", plugin=p)["params"]) if "cutoff" in q["name"].lower())
    c("plugin.set_param", plugin=p, index=i, value=q["max"]); c.idle()
    w = c("plugin.channel_layouts", host=a, plugin=p)
    t.check("the plugin is in stereo", (w["inputs"], w["outputs"]) == (2, 2), w)
    wet = c.export(path("wet"), 0.0, 2.0); d, l = level(dry, 1.0, 0.5), level(wet, 1.0, 0.5)
    t.check("the mono sound comes out of both sides alike", len(wet) == 2 and max(abs(x - y) for x, y in zip(*wet)) < 1e-4)
    t.check("…at its level", abs(d - l) < 0.5 and d > -40, (d, l))


@section("M-LIE-04")
def link_copy_or_nothing(t):
    c = t.open(); src = t.sine(seconds=4.0); LP = "AudioUnit:Effects/" + APPLE_AU[0]

    def fresh(at):
        a = add(c, src, start=at); c("plugin.add", host=a, identifier=LP); c.idle(0.5); return a
    doc = lambda n: saved(c, t.path("p", n, n + ".objekat.json"))
    def of(d, i): return next(o for o in objects(d) if o["id"].lower() == i.lower())
    kinds = lambda o: ["link" if p.get("fxBlock") else "plugin" for p in o.get("plugins", [])]

    def outcome(name, gesture, start):
        """`gesture(a, params)` answers the copy's id."""
        for k, (choice, want) in enumerate((("link", (["link"], ["link"])), (None, (["link"], ["link"])),
                                            ("copy", (["plugin"], ["plugin"])), ("none", (["plugin"], [])))):
            a = fresh(start + 20 * k); copy = gesture(a, {"copied_plugins": choice} if choice else {}, start + 20 * k); c.idle()
            d = doc("%s%d" % (name, k)); got = (kinds(of(d, a)), kinds(of(d, copy)))
            t.check("%s, %s" % (name, choice or "no answer: it links"), got == want, got)
            if choice == "copy":
                ids = [p["id"] for i in (a, copy) for p in of(d, i)["plugins"]]
                t.check("…two plugins of their own, same settings", len(set(ids)) == 2
                        and of(d, a)["plugins"][0].get("stateXML") and of(d, copy)["plugins"][0].get("stateXML"), ids)
            c("edit.undo"); t.check("…⌘Z takes it back", kinds(of(doc("%s%du" % (name, k)), a)) == ["plugin"])

    def cut(a, p, at):
        return next(i for i in c("object.split_at", ids=[a], seconds=at + 2, **p)["ids"] if i != a)
    def dup(a, p, at): return c("object.duplicate", ids=[a], **p)["ids"][0]
    def paste(a, p, at):
        c("selection.set", ids=[a]); c("clipboard.copy"); c("caret.set", lane=0, time=at + 8); return c("clipboard.paste", **p)["ids"][0]
    def zone(a, p, at):
        lane = next(o for o in c("object.list")["objects"] if o["id"] == a)["lane"]
        c("timesel.set", start=at + 1, end=at + 3, lanes=[lane]); c("timesel.copy"); c("timesel.clear")
        c("caret.set", lane=0, time=at + 8); r = c("clipboard.paste", **p)["ids"][0]; c("timesel.clear"); return r
    def drag(a, p, at): c("debug.move_drop", id=a, dt=8.0, dl=0, alt=True, **p); return c("selection.get")["ids"][0]
    outcome("cut", cut, 0); outcome("duplicate", dup, 100); outcome("paste", paste, 200)
    outcome("zone", zone, 300); outcome("drag", drag, 400)

    t.check("another word is refused", c.fails("object.duplicate", ids=[fresh(500)], copied_plugins="maybe") is not None)
    a = fresh(520); b = c("object.duplicate", ids=[a])["ids"][0]; c.idle()
    keep = c("object.duplicate", ids=[b], copied_plugins="copy")["ids"][0]; c.idle(); d = doc("shared")
    links = {(p.get("fxBlock") or {}).get("linkID") for i in (a, b, keep) for p in of(d, i)["plugins"]}
    t.check("« copy » leaves an FX link shared", len(links) == 1 and None not in links, links)
    bare = c("object.duplicate", ids=[b], copied_plugins="none")["ids"][0]; c.idle()
    t.check("« nothing » drops the FX link too", kinds(of(doc("bare"), bare)) == [])
    g = fresh(560); s = c("plugin.add_gain_stage", host=g, face="gain")["plugin"]["id"]
    n = c("object.duplicate", ids=[g], copied_plugins="none")["ids"][0]; c.idle(); left = of(doc("stage"), n)["plugins"]
    t.check("« nothing » keeps the gain stages", len(left) == 1 and left[0]["id"].lower() != s.lower(), left)


if __name__ == "__main__":
    main(__doc__)
