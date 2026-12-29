#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""The « Hydra » image effect through the API and `video.render_frame` (docs/spec/modele/video.md).

    OBJEKAT_EXTENSIONS_DIR=<a folder holding a link to scripts/hydra> \
        objekat.app/Contents/MacOS/objekat --headless --api --no-audio --no-recent --socket=/tmp/h.sock
    ./scenario_video_hydra.py /tmp/h.sock /path/to/scratch

What its pictures are worth against Hydra's own: compare_hydra_reference.py.
Exit: 0 if every assertion passes, 1 otherwise.
"""
import json, math, os, struct, subprocess, sys, time, wave
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from video_scenario_common import *  # noqa

if len(sys.argv) < 3:
    print(__doc__); sys.exit(2)
SOCK, SCRATCH = sys.argv[1], os.path.abspath(sys.argv[2])
FX, OUT = os.path.join(SCRATCH, "mosh_fx"), os.path.join(SCRATCH, "hydra_frames")
os.makedirs(FX, exist_ok=True); os.makedirs(OUT, exist_ok=True)
if not os.path.exists(os.path.join(FX, "slide.mov")):
    exe = os.path.join(SCRATCH, "gen_mosh")
    subprocess.run(["swiftc", "-O", os.path.join(HERE, "make_mosh_fixtures.swift"), "-o", exe], check=True)
    subprocess.run([exe, FX], check=True)
K = Checker(); check = K.check


def pixels(path):
    w, h, b, rows = read_png(path)
    return [tuple(r[x * b:x * b + 3]) for r in rows for x in range(w)]


def gap(a, b):
    """(mean, max) difference."""
    d = [abs(i - j) for p, q in zip(a, b) for i, j in zip(p, q)]
    return sum(d) / len(d), max(d)


with ObjekatClient(SOCK) as c:
    S = c.send
    path = new_saved_project(c, os.path.join(SCRATCH, "hydra_proj"))
    S("video.import", {"path": os.path.join(FX, "slide.mov"), "lane": 0, "start": 0})
    pic = pictures(state_flat(c))[0]["id"]

    def frame(t, name="f", w=160, h=90):
        p = os.path.join(OUT, name + ".png")
        S("video.render_frame", {"time": t, "path": p, "width": w, "height": h})
        return pixels(p)

    def card(i=0, id=None):
        return S("video.effect.list", {"id": id or pic})["effects"][i]

    def code(text, **more):
        S("video.effect.set", dict({"id": pic, "effect": fx, "code": text}, **more))
        return card()

    def grey(p):
        return p[len(p) // 2 + 80][0]

    # --- an effect, a source
    dry = frame(1.0)
    fx = S("video.effect.add", {"id": pic, "kind": "hydra"})["effect"]
    e = card()
    check("a new card is an effect that changes nothing", e["role"] == "effect" and gap(frame(1.0), dry)[1] <= 2, str((e, gap(frame(1.0), dry))))
    check("a source covers the picture", code("solid(.5,.5,.5).out()")["role"] == "source" and set(frame(1.0)) == {(128, 128, 128)}, str(list(set(frame(1.0)))[:3]))
    code("solid(1,1,1,0).luma(2).out()")
    check("a source shows the picture where it is transparent", gap(frame(1.0), dry)[1] <= 2, str(gap(frame(1.0), dry)))
    fx2 = S("video.effect.add", {"id": pic, "kind": "hydra", "code": "src(s0).invert().out()"})["effect"]
    code("solid(1,0,0).out()")
    check("the next card receives the picture of the one before", frame(1.0)[5000] == (0, 255, 255), str(frame(1.0)[5000]))
    S("video.effect.set", {"id": pic, "effect": fx2, "enabled": False})
    check("off, it does nothing", frame(1.0)[5000] == (255, 0, 0))
    S("video.effect.set", {"id": pic, "effect": fx2, "remove": True})

    # --- mistakes
    good = frame(1.0)
    for text, line, word in (("osc(10)\n  .kaleidd(5)\n  .out()", 2, "kaleidd"), ("osc(10).out(\n\n", None, "SyntaxError"),
                             ("noize().out()", 1, "noize"), ("osc(10)", None, "out()"), ("\ns0.initCam()\nsrc(s0).out()", 2, "initCam"),
                             ("solid(1).out()\nfetch('http://localhost')", 2, "fetch"), ("solid(1).out()\nrequire('fs')", 2, "require")):
        er = code(text).get("error") or {}
        check("%r: said, line %s" % (text[:26], line), word in er.get("message", "") and (line is None or er.get("line") == line), str(er))
        check("... kept as written, the last good one still drawn", card()["code"] == text and frame(1.0) == good)
    t0 = time.time()
    er = code("while(true){}").get("error")
    check("a code that never ends is stopped (%.1f s)" % (time.time() - t0), er and time.time() - t0 < 4, str(er))
    check("the application answers after it", frame(1.0) == good)
    code("osc(() => { while(true){} }).out()")
    check("... inside a function too", card().get("error") is not None and frame(1.0) == good, str(card().get("error")))
    check("a good code clears the mistake", "error" not in code("solid(0,1,0).out()") and frame(1.0)[5000] == (0, 255, 0))

    # --- knobs
    e = code('solid(slider("level", 5, 0, 10), 0, () => slider("blue: b", .2) * 2).out()')
    check("the code's knobs, functions included", [(s["name"], s["value"], s["min"], s["max"]) for s in e["sliders"]] == [("level", 5, 0, 10), ("blue: b", .2, 0, 1)], str(e["sliders"]))
    code('solid(() => slider("level", 5, 0, 10) / 10, 0, 0).out()')
    check("its own value first", abs(grey(frame(1.0)) - 128) <= 1, str(grey(frame(1.0))))
    S("video.effect.set", {"id": pic, "effect": fx, "values": {"level": 1.0}})
    check("the hand moves it", grey(frame(1.0)) == 255)
    ref = "video:%s:level" % fx
    S("automation.set_points", {"id": pic, "param": ref, "points": [{"t": 0, "v": 0}, {"t": 2, "v": 1}]})
    check("a curve moves it", abs(grey(frame(1.0)) - 128) <= 2 and grey(frame(0.02)) < 6, str((grey(frame(1.0)), grey(frame(0.02)))))
    code("solid(0,0,0).out()")
    check("out of the code, it is hidden", card()["sliders"] == [])
    code('solid(() => slider("level", 5, 0, 10) / 10, 0, 0).out()')
    check("back in the code, its curve is back", abs(grey(frame(1.0)) - 128) <= 2)
    S("automation.set_points", {"id": pic, "param": ref, "points": []})

    # --- time, tempo, chance
    code("solid(() => time / 4).out()")
    check("time is the object's", abs(grey(frame(1.0)) - 64) <= 1, str(grey(frame(1.0))))
    S("object.split_at", {"seconds": 1.5, "ids": [pic]})
    check("a cut changes nothing after it", abs(grey(frame(2.0)) - 128) <= 1, str(grey(frame(2.0))))
    S("edit.undo")
    code("solid([0, 1]).out()")
    S("project.set_tempo", {"bpm": 120}); at120 = [grey(frame(t)) for t in (.25, .75, 1.25)]
    S("project.set_tempo", {"bpm": 60}); at60 = [grey(frame(t)) for t in (.25, .75, 1.25)]
    check("a list changes on the beat", at120 == [0, 255, 0] and at60 == [0, 0, 255], str((at120, at60)))
    code("bpm = 120; solid([0, 1]).out()")
    check("the code may set its own bpm", [grey(frame(t)) for t in (.25, .75, 1.25)] == [0, 255, 0])
    S("project.set_tempo", {"bpm": 120})
    code("solid(() => Math.random()).out()")
    a = [grey(frame(t)) for t in (.5, 1, 1.5)]
    check("chance is replayed the same", a == [grey(frame(t)) for t in (.5, 1, 1.5)] and len(set(a)) == 3, str(a))

    # --- memory
    e = code("src(o0).add(solid(.01,.01,.01)).out()")
    v = [grey(frame(t)) for t in (.1, .5, 1.0)]
    check("a memory grows by one step in 60 a second", e["memory"] and v == [7 * 3, 31 * 3, 61 * 3], str(v))
    e = code("let n = 0; solid(() => { n += 1; return n / 100 }).out()")
    v = [grey(frame(t)) for t in (.5, 1.0)]
    check("a variable that moves is a memory too", e["memory"] and abs(v[0] - .31 * 255) <= 2 and abs(v[1] - .61 * 255) <= 2, str(v))
    fx2 = S("video.effect.add", {"id": pic, "kind": "hydra", "code": "let n = 50; src(s0).mult(solid(1, 0, 0)).add(solid(0, () => { n += 1; return n / 200 })).out()"})["effect"]
    p = frame(1.0)[5000]
    check("two cards share no variable", abs(p[0] - .61 * 255) <= 3 and abs(p[1] - 111 / 200 * 255) <= 2, str(p))
    S("video.effect.set", {"id": pic, "effect": fx2, "remove": True})

    # --- save, reopen, undo
    code('src(o0).scale(1.01).blend(src(s0).hue(slider("hue", .3)), .2).out()', values={"hue": .6})
    before = frame(1.0)
    code("osc(")                                            # saved with a mistake in it
    S("project.save"); doc = json.load(open(path))
    check("saved: format 59", doc.get("version") == 59, str(doc.get("version")))
    S("project.open", {"path": path})
    e = card()
    check("reopened: the text as it was, the last good one drawn", e["code"] == "osc(" and e["sliders"][0]["name"] == "hue" and frame(1.0) == before, str(e))
    code("solid(0,0,1).out()"); S("edit.undo")
    check("one undo per change of code", card()["code"] == "osc(" and frame(1.0) == before)
    for bad in ({"kind": "blur", "code": "osc().out()"},):
        n = len(S("video.effect.list", {"id": pic})["effects"])
        try: S("video.effect.add", dict({"id": pic}, **bad)); ok = False
        except ObjekatError: ok = True
        check("a code on another effect is refused, nothing added", ok and len(S("video.effect.list", {"id": pic})["effects"]) == n)

    # --- the window's typing: one session, one undo step
    def typing(*texts, **more):
        return S("debug.hydra_typing", dict({"id": pic, "effect": fx, "texts": list(texts)}, **more))["undo_depth"]

    code("solid(0,1,0).out()")
    d = typing(end=False)
    n = typing("solid(1).out(", "solid(1).out()", "solid(1,0,1).out()")
    check("a writing session is one step", n == d + 1 and frame(1.0)[5000] == (255, 0, 255), str((d, n)))
    S("edit.undo")
    check("... taken back at once", card()["code"] == "solid(0,1,0).out()" and typing(end=False) == d)
    check("a session that ends where it began leaves no step", typing("solid(1", "solid(0,1,0).out()") == d, str(d))
    typing("solid(0,0,1).out()", end=False)
    S("video.effect.set", {"id": pic, "effect": fx, "enabled": False})
    n = typing("solid(1,1,0).out()")
    check("a gesture in the middle keeps its own step", n == d + 3, str((d, n)))
    S("edit.undo")
    check("... and the text goes back to it", card()["code"] == "solid(0,0,1).out()" and not card()["enabled"])
    S("video.effect.set", {"id": pic, "effect": fx, "enabled": True})
    typing("solid(1,1,1).out()", lay=False, end=False); time.sleep(1.5)
    check("a pause of the hand is enough", card()["code"] == "solid(1,1,1).out()")
    typing("solid(0,1,1).out()", lay=False, end=False); S("project.save")
    check("a save takes the text as it stands", "solid(0,1,1).out()" in open(path).read())
    typing()

    # --- export: the still, the whole, a part of it. Large flat shapes: H.264 keeps them.
    code('src(o0).rotate(.02).blend(osc(4, .3, 1).pixelate(6, 4), .15).out()')
    tone = os.path.join(OUT, "tone.wav")
    with wave.open(tone, "wb") as f:
        f.setnchannels(1); f.setsampwidth(2); f.setframerate(48000)
        f.writeframes(b"".join(struct.pack("<h", int(3000 * math.sin(i * 0.05))) for i in range(48000 * 2)))
    S("object.add", {"path": tone, "start": 0.0, "lane": 5})
    outs = []
    for name, lo, hi in (("whole", 0.0, 1.6), ("part", 0.8, 1.6)):
        p = os.path.join(OUT, name + ".mp4")
        if os.path.exists(p): os.remove(p)
        job = S("export.run", {"path": p, "format": "mp4", "sample_rate": 48000, "start": lo, "end": hi})
        S("job.wait", {"id": job["job_id"], "timeout_ms": 60000}); outs.append(p)
    still, other = frame(1.21, "still"), frame(0.4, "other")
    got = []
    for i, (p, t) in enumerate(zip(outs, (1.21, .41))):
        new_saved_project(c, os.path.join(SCRATCH, "hydra_check%d" % i), "c")
        S("video.import", {"path": p, "lane": 0, "start": 0.0}); got.append(frame(t, "exp%d" % i))
    a, b, far = gap(still, got[0])[0], gap(got[0], got[1])[0], gap(still, other)[0]
    check("the still and the export agree (%.1f, control %.1f)" % (a, far), a < far / 3)
    check("a part and the whole agree (%.1f)" % b, b < far / 3)

sys.exit(K.finish())
