#!/usr/bin/env python3
"""The rules of docs/spec about the exported file, one section per rule.

    ./scenario_spec_export.py --app=/path/to/objekat.app [--jobs=3] [SECTION ...]

  S-EXP-03  a direct export resamples as well as one on a copy
  S-EXP-04  the solo has no effect on the file, sound and picture; the mutes count; the solo is still on afterwards
  M-EXP-14  the whole project goes to the end of its last object, then until its tails have died out
"""
import json, os, threading, time
from spec_scenario_common import *
import bridge_scenario_common as B

EPS = 2e-6


@section("S-EXP-03")
def best_resampling(t):
    c = t.open()
    p = t.path("f44.wav")                                    # a file at 44.1 kHz read at 48 kHz: the resampler's work
    n = 44100 * 2
    with wave.open(p, "wb") as w:
        w.setnchannels(1); w.setsampwidth(3); w.setframerate(44100)
        w.writeframes(b"".join(int(0.25 * 8388607 * (math.sin(2 * math.pi * 997 * i / 44100) + math.sin(2 * math.pi * 17011 * i / 44100)))
                               .to_bytes(3, "little", signed=True) for i in range(n)))
    a = add(c, p); b = add(c, p, start=0.5, lane=2); c("group.create", ids=[b])
    copy = c.export(t.path("copy.wav"), end=2.5, background=True)
    direct = c.export(t.path("direct.wav"), end=2.5, background=False)
    t.check("the direct file is the one made on a copy", louder(copy, direct) < 1e-6, louder(copy, direct))
    again = c.export(t.path("direct2.wav"), end=2.5, background=False)
    t.check("…and again", louder(copy, again) < 1e-6, louder(copy, again))


@section("S-EXP-04")
def no_solo_in_file(t):
    c = t.open()
    lo, mid, hi = t.sine("lo.wav", hz=220), t.sine("mid.wav", hz=440), t.sine("hi.wav", hz=880)
    a = add(c, lo); b = add(c, mid, lane=2); d = add(c, hi, lane=4)
    g = c("group.create", ids=[b])["id"]                                    # a group whose window the solo opens
    c("object.trim", id=g, start=1.0, duration=1.0)
    aux = c("aux.create", start=0.0, end=4.0, lane=8)["id"]
    c("send.create", id=a, aux=aux, db=0)
    curve = [{"t": 0.0, "v": 0.0}, {"t": 3.0, "v": -20.0}]
    c("automation.set_points", id=d, param="volume", points=curve)
    muted = add(c, lo, lane=6, start=1.0); c("object.set_mute", ids=[muted], muted=True)
    c.idle()
    whole = c.export(t.path("whole.wav"), background=True)
    t.check("the mute counts", B.rms(whole[0], 0.2, 0.9) > 0 and louder(whole, whole) == 0)
    for name, ids in (("a clip", [a]), ("a child of a group", [b]), ("an aux", [aux]), ("a muted clip", [muted])):
        c("solo.clear"); c("solo.set", ids=ids, on=True); c.idle(0.1)
        state = c("solo.get")
        for how in (True, False):
            x = c.export(t.path("solo.wav"), background=how, overwrite=True)
            t.check("solo of %s, %s: the file is the whole mix" % (name, "on a copy" if how else "direct"), louder(whole, x) < EPS, louder(whole, x))
        t.check("…and the solo is still on", c("solo.get") == state, (state, c("solo.get")))
        c("debug.export_keeps_solo", on=True)
        heard = c.export(t.path("heard.wav"), background=True, overwrite=True)
        t.check("…in what is HEARD too", louder(whole, heard) > 0.05, louder(whole, heard))
        c("debug.export_keeps_solo", on=False)
    # Taken by the queue while it plays with a solo.
    c("solo.clear"); c("solo.set", ids=[a], on=True)
    c("transport.play", seconds=0.0); time.sleep(0.4)
    c("export.queue.add", path=t.path("queue.wav"), format="wav", sample_rate=SR, dithering=False, start=0.0, end=3.0)
    t.check("the freeze leaves the playback running", c("transport.state")["playing"], c("transport.state"))
    c("export.queue.wait"); c("transport.stop")
    t.check("from the queue, added while playing: the whole mix", louder(whole, B.read_wav(t.path("queue.wav"))) < EPS)


@section("S-EXP-04 picture and MIDI")
def no_solo_in_picture(t):
    from video_scenario_common import make_fixtures, read_png
    fx = make_fixtures(os.environ.get("OBJ_VIDEO_FX") or t.path("fx"))   # a folder of fixtures already made saves a minute
    c = t.open(); saved(c, t.path("p", "s.objekat"))
    pic = c("video.import", path=os.path.join(fx, "aac_mp4.mp4"), start=0.0, lane=0); c.idle()
    a = add(c, t.sine(), lane=6)
    def seen(name):
        r = c.job(c("export.run", path=t.path(name), format="mp4", sample_rate=48000, start=0.0, end=1.0, overwrite=True))
        t.check("%s is written" % name, r.get("state") == "done", r)
        d = t.open(); saved(d, t.path(name + "_p", "s.objekat")); d("video.import", path=t.path(name), start=0.0, lane=0); d.idle(0.6)
        d("video.render_frame", time=0.5, path=t.path(name + ".png"), width=160, height=90); t.stop(d)
        w, h, bpp, rows = read_png(t.path(name + ".png"))
        return [r[x * bpp] for r in rows for x in range(w)]
    whole = seen("whole.mp4")
    c("solo.set", ids=[a], on=True)                          # the solo of a sound hides the picture on the screen
    soloed = seen("solo.mp4")
    t.check("the picture is there in both files", max(whole) > 100 and max(abs(x - y) for x, y in zip(whole, soloed)) < 12,
            (max(whole), max(soloed)))

    # Notes played by a group's instrument: silenced by the clip's own MIDI mute.
    m = t.open()
    dls = next(p for p in m("plugin.list_available", instruments_only=True)["plugins"] if p["name"] == "DLSMusicDevice")
    ids = []
    for lane, pitch in ((0, 60), (1, 72)):
        i = m("midi.create_clip", start=0, end=3, lane=lane)["id"]; ids.append(i)
        m("midi.add_note", id=i, pitch=pitch, start_beat=1.0 + lane, length_beats=0.5, velocity=120)
    g = m("group.create", ids=ids)["id"]; m("instrument.set", id=g, identifier=dls["identifier"], format=dls["format"])
    project = t.path("midi", "s.objekat"); saved(m, project); t.stop(m)
    def tone(solo):                                          # one instance per render: an instrument keeps its voices
        m = t.open(); m("project.open", path=project); m.idle(1.0)
        if solo: m("solo.set", ids=[ids[0]], on=True)
        x = m.export(t.path("m%d.wav" % solo), background=True); t.stop(m); return x
    full, one = tone(0), tone(1)
    t.check("the notes of both clips are in the file", B.rms(full[0], 1.05, 1.6) > 1e-3 and louder(full, one) < 1e-3, louder(full, one))


@section("I-EXP-10")
def missing_sound(t):
    c = t.open(); saved(c, t.path("p", "s.objekat"))
    a = add(c, t.sine("here.wav")); gone = t.sine("gone.wav", hz=330)
    b = add(c, gone, start=4.0, lane=2)
    child = add(c, gone, start=8.0, lane=4); g = c("group.create", ids=[child])["id"]
    c("object.trim", id=g, start=8.0, duration=1.0); c.idle()
    project = t.path("p", "s.objekat"); saved(c, project); t.stop(c)
    os.remove(gone); c = t.open(); c("project.open", path=project); c.idle(0.6)
    def run(name, start, end, **more):
        return dict(path=t.path(name), format="wav", sample_rate=SR, dithering=False, start=start, end=end, **more)
    for bg in (True, False):
        t.check("a missing sound in the range: refused, nothing written (%s)" % ("copy" if bg else "direct"),
                c.fails("export.run", **run("m.wav", 3.0, 5.0, background=bg)) and not os.path.exists(t.path("m.wav")))
    t.check("…in a group too", c.fails("export.run", **run("m.wav", 8.0, 9.0)))
    t.check("…and by the queue", c.fails("export.queue.add", **run("m.wav", 3.0, 5.0))
            and c("export.queue.list")["items"] == [])
    r = c.job(c("export.run", **run("out.wav", 0.0, 2.0)))
    t.check("outside the range: no question", r.get("state") == "done", r)
    r = c.job(c("export.run", **run("hidden.wav", 9.5, 10.5)))
    t.check("hidden by the group's window: no question", r.get("state") == "done", r)
    r = c.job(c("export.run", **run("yes.wav", 3.0, 5.0, allow_missing=True)))
    t.check("allow_missing exports, that sound silent", r.get("state") == "done" and B.rms(B.read_wav(t.path("yes.wav"))[0], 1.1, 1.9) < 1e-5, r)
    c("export.queue.add", **run("yesq.wav", 3.0, 5.0, allow_missing=True)); w = c("export.queue.wait")
    t.check("the queue renders it as well", os.path.exists(t.path("yesq.wav")), w)
    # A regions export asks once, before anything.
    lane = c("marker_lane.create")["lane"]
    c("marker.add", lane=lane, at=0.0, duration=1.5, name="ok"); c("marker.add", lane=lane, at=4.0, duration=1.5, name="trou")
    os.makedirs(t.path("reg"))
    t.check("regions: refused before the first file", c.fails("export.run", range="regions", folder=t.path("reg"), format="wav")
            and os.listdir(t.path("reg")) == [])


@section("I-EXP-11")
def direct_holds_the_window(t):
    c = t.open(); a = add(c, t.sine(seconds=60.0)); lane = c("marker_lane.create")["lane"]
    def launch(name, bg):
        c("export.panel", open=True)
        return c("export.run", path=t.path(name), format="wav", sample_rate=96000, dithering=False, start=0.0, end=900.0, background=bg)
    j = launch("d.wav", False)
    t.check("a direct export keeps its window open", c("export.status")["panel_open"])
    t.check("closing it is refused", c.fails("export.panel", open=False) and c("export.status")["panel_open"])
    before = c("object.list")
    t.check("the project is locked", c.fails("object.move", id=a, start=3.0) and c.fails("marker.add", lane=lane, at=1.0)
            and c("object.list") == before)
    still = c("export.status")["running"]
    c("export.cancel"); c.job(j)
    t.check("(the render was still running all along)", still)
    t.check("cancelled: the window closes and the project answers", not c("export.panel", open=False)["open"]
            and c("object.move", id=a, start=3.0) is not None and c("object.list") != before)
    j = launch("b.wav", True)
    t.check("on a copy the project stays free", c("object.move", id=a, start=5.0) is not None)
    c("export.cancel"); c.job(j)


@section("M-EXP-13")
def one_export_per_file(t):
    c = t.open(); saved(c, t.path("p", "s.objekat")); a = add(c, t.sine())
    w = dict(format="wav", sample_rate=SR, dithering=False, start=0.0, end=1.0)
    c("export.queue.pause")
    c("export.queue.add", path=t.path("Mix.wav"), **w)
    t.check("a second element for the same file is refused, case aside",
            c.fails("export.queue.add", path=t.path("mix.WAV"), **w) and len(c("export.queue.list")["items"]) == 1)
    t.check("…a direct export beside the paused queue too", c.fails("export.run", path=t.path("Mix.wav"), **w) and not os.path.exists(t.path("Mix.wav")))
    c("export.queue.add", path=t.path("Other.wav"), **w); c("export.queue.resume"); c("export.queue.wait")
    t.check("both files are written", os.path.exists(t.path("Mix.wav")) and os.path.exists(t.path("Other.wav")))
    c("export.queue.add", path=t.path("Mix.wav"), overwrite=True, **w); c("export.queue.wait")
    lane = c("marker_lane.create")["lane"]
    c("marker.add", lane=lane, at=0.0, duration=1.0, name="Verse"); v = c("marker.add", lane=lane, at=1.0, duration=1.0, name="verse")["marker"]
    os.makedirs(t.path("reg")); r = dict(range="regions", folder=t.path("reg"), format="wav")
    rows = c("export.regions", format="wav", folder=t.path("reg"))["regions"]
    t.check("both regions are flagged, no name is changed", [x["file_name"] for x in rows] == ["Verse.wav", "verse.wav"]
            and all("duplicate_name" in x["warnings"] for x in rows), rows)
    t.check("a regions export refuses two equal names", c.fails("export.run", **r) and c.fails("export.queue.add", **r)
            and os.listdir(t.path("reg")) == [])
    j = c.job(c("export.run", name_template="{n:02} {region}", **r))
    t.check("…and takes them with the number in the name", len(os.listdir(t.path("reg"))) == 2, (j, os.listdir(t.path("reg"))))


@section("M-EXP-09")
def no_region_on_an_object(t):
    c = t.open(); a = add(c, t.sine()); m = c("object.add_marker", object=a, rel=0.5, name="couplet")["marker"]
    b = add(c, t.sine("b.wav"), lane=2); g = c("group.create", ids=[b])["id"]; c("object.add_marker", object=b, rel=1.0)
    lane = c("marker_lane.create")["lane"]; r = c("marker.add", lane=lane, at=0.0, duration=2.0, name="region")["marker"]
    t.check("adding or moving one with a duration is refused", c.fails("object.add_marker", object=a, rel=1.0, duration=2.0)
            and c.fails("object.move_marker", object=a, marker=m, rel=1.0, duration=2.0))
    p = t.path("p", "old.objekat"); saved(c, p); t.stop(c)
    n = [0]
    def old(doc):                                            # what an older version wrote
        def walk(x):
            if isinstance(x, dict):
                if x.get("kind") and x.get("markers"):
                    for k in x["markers"]: k["duration"] = 1.5; n[0] += 1
                for v in x.values(): walk(v)
            elif isinstance(x, list):
                for v in x: walk(v)
        walk(doc)
    rewrite(p, old)
    c = t.open(); c("project.open", path=p); c.idle()
    ks = c("object.list_markers", object=a)["markers"] + c("object.list_markers", object=b)["markers"]
    t.check("an old file's object regions come back as markers, where they began", n[0] == 2
            and [(k["time"], k["duration"], k["name"]) for k in ks] == [(0.5, 0, "couplet"), (1.0, 0, "")], (n, ks))
    t.check("…the band's region keeps its length", [k["duration"] for l in c("marker_lane.list")["lanes"] for k in l["markers"]] == [2.0], c("marker_lane.list"))


@section("M-EXP-14")
def whole_project_lets_tails_finish(t):
    c = t.open(); main = c("stem.list")["main"]
    def whole(name, **more):
        p = t.path(name + ".wav")
        c.job(c("export.run", **dict({"range": "project", "format": "wav", "sample_rate": SR, "dithering": False, "path": p}, **more)))
        x = B.read_wav(p); return x, len(x[0]) / SR
    add(c, t.sine(seconds=2.0))
    x, n = whole("dry")
    t.check("no tail: the file stops with the last object", n == 2.0, n)
    x, n = whole("dither16", dithering=True, bit_depth=16)
    t.check("…a 16-bit dither is not a tail", n == 2.0, n)
    aux = c("aux.create", start=1.0, end=7.0, lane=4)["id"]; c("object.set_infinite", id=aux, on=True); c.idle()
    x, n = whole("infinite")
    t.check("the window an infinite bus keeps does not count", n == 2.0, n)
    d = c("plugin.add", host=main, identifier="delay")["plugin"]["id"]; c.idle()
    copy, n = whole("copy", background=True)
    last = max(i for i, v in enumerate(copy[0]) if abs(v) >= 3.17e-5) / SR
    t.check("a delay on the Main: the file holds its echoes", 2.3 < n < 12 and B.rms(copy[0], 2.0, 2.3) > 1e-3, n)
    t.check("…and stops where they fall under -90 dBFS", abs(n - last) < 0.002, (n, last))
    direct, m = whole("direct", background=False)
    t.check("the same file from a direct export", m == n and louder(copy, direct) < 1e-6, (m, n))
    span = c.export(t.path("span.wav"), end=2.0)
    t.check("a span asked for keeps its length", len(span[0]) == 2 * SR, len(span[0]))
    c("export.queue.add", path=t.path("queue.wav"), range="project", format="wav", sample_rate=SR, dithering=False)
    c("export.queue.wait"); q = B.read_wav(t.path("queue.wav"))
    t.check("…and from the queue", len(q[0]) == len(copy[0]) and louder(copy, q) < 1e-6, (len(q[0]), len(copy[0])))
    c.job(c("export.run", range="project", format="flac", path=t.path("a.flac"), sample_rate=SR))
    wf = c("export.preview")
    t.check("the status tells the file's length", abs(wf["rendered_duration"] - n) < 0.01, wf)
    ks = c("plugin.get_params", plugin=d)["params"]
    fb = [k for k in ks if "feedback" in (k.get("name", "") + str(k.get("param_id", ""))).lower()]
    c("plugin.set_param", plugin=d, index=fb[0]["index"], value=1.0); c.idle()
    x, n = whole("endless")
    t.check("a tail that never dies is cut after 10 s", n == 12.0, (n, fb))


if __name__ == "__main__":
    main(__doc__)
