#!/usr/bin/env python3
"""The rules of docs/spec about the exported file, one section per rule.

    ./scenario_spec_export.py --app=/path/to/objekat.app [--jobs=3] [SECTION ...]

  S-EXP-03  a direct export resamples as well as one on a copy
  S-EXP-04  the solo has no effect on the file, sound and picture; the mutes count; the solo is still on afterwards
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
    fx = make_fixtures(os.environ.get("OBJ_VIDEO_FX") or t.path("fx"))   # a folder of fixtures already made saves a minute; c = t.open(); saved(c, t.path("p", "s.objekat"))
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


if __name__ == "__main__":
    main(__doc__)
