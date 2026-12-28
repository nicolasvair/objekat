#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""A coded image effect whose extension goes away, and comes back (docs/spec/modele/video.md, M-HYD-26 ; I-HYD-15, -16).

    ./scenario_shader_absent.py /path/to/objekat.app /path/to/scratch
Launches its own instance, with a folder of extensions of its own. Exit: 0 if every assertion passes, 1 otherwise.
"""
import json, os, shutil, subprocess, sys, time
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from video_scenario_common import *  # noqa

if len(sys.argv) < 3:
    print(__doc__); sys.exit(2)
APP, SCRATCH = os.path.abspath(sys.argv[1]), os.path.abspath(sys.argv[2])
WORK = os.path.join(SCRATCH, "shader_absent")
shutil.rmtree(WORK, ignore_errors=True)
EXT, FX, SOCK = os.path.join(WORK, "ext"), os.path.join(SCRATCH, "mosh_fx"), "/tmp/objk-absent-%d.sock" % os.getpid()
os.makedirs(EXT)
SLIDE = os.path.join(FX, "slide.mov")
if not os.path.exists(SLIDE):
    exe = os.path.join(SCRATCH, "gen_mosh")
    subprocess.run(["swiftc", "-O", os.path.join(HERE, "make_mosh_fixtures.swift"), "-o", exe], check=True)
    os.makedirs(FX, exist_ok=True); subprocess.run([exe, FX], check=True)
K = Checker(); check = K.check
LINK = os.path.join(EXT, "hydra")


def write(name, manifest, **files):
    d = os.path.join(EXT, name); os.makedirs(d)
    json.dump(manifest, open(os.path.join(d, "manifest.json"), "w"))
    for f, text in files.items(): open(os.path.join(d, f + ".js"), "w").write(text)


def refused(command, params, code="invalid_state"):
    try: S(command, params)
    except ObjekatError as e: return code in str(e) + str(getattr(e, "code", "")) and str(e)
    return False


app = subprocess.Popen([APP + "/Contents/MacOS/objekat", "--headless", "--api", "--no-audio", "--no-recent", "--engine=rust",
                        "--diag-dir=" + os.path.join(WORK, "diag"), "--socket=" + SOCK],
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                       env=dict(os.environ, OBJ_SKIP_REAL_CARD="1", OBJEKAT_EXTENSIONS_DIR=EXT))
try:
    for _ in range(300):
        if os.path.exists(SOCK): break
        time.sleep(.1)
    c = ObjekatClient(SOCK).connect(); S = c.send

    def shot(t=0.9):
        w, h, b, rows = read_png(still_at(t)); return [bytes(r) for r in rows]

    def still_at(t):
        p = os.path.join(WORK, "f.png"); S("video.render_frame", {"time": t, "path": p, "width": 160, "height": 90}); return p

    def cards(i): return S("video.effect.list", {"id": i})["effects"]
    def job(r): return S("job.wait", {"id": r["job_id"], "timeout_ms": 120000})
    def reload(): S("extension.reload"); return {s["display_name"]: s for s in S("extension.list")["scripts"]}

    path = new_saved_project(c, os.path.join(WORK, "proj"))
    S("video.import", {"path": SLIDE, "lane": 0, "start": 0})
    pic = pictures(state_flat(c))[0]["id"]
    dry = shot()
    check("not there: adding a card is refused, with its name", "hydra" in str(refused("video.effect.add", {"id": pic, "kind": "hydra"})))
    check("... and no model is offered", S("video.hydra.models")["models"] == [])

    os.symlink(os.path.join(HERE, "scripts/hydra"), LINK)
    e = reload()["Hydra"]
    check("put in the folder and read again: available", e["available"] and e["image_effect"]["language"] == "hydra", str(e))
    check("it adds no menu entry", not e.get("entries"), str(e.get("entries")))
    fx = S("video.effect.add", {"id": pic, "kind": "hydra", "code": 'osc(slider("Tours", 9, 1, 30), .1, 1).out()'})["effect"]
    S("video.effect.set", {"id": pic, "effect": fx, "name": "Vagues", "mix": "add", "values": {"Tours": .7, "hydra.mix": .4}})
    S("automation.set_points", {"id": pic, "param": "video:%s:Tours" % fx, "points": [{"t": 0, "v": .2}, {"t": 2, "v": .9}]})
    wet, before = shot(), cards(pic)
    check("the card draws", wet != dry)
    S("project.save"); saved = json.load(open(path))["items"]

    os.remove(LINK)
    check("taken away: no longer listed", "Hydra" not in reload())
    check("the picture goes through untouched, at once", shot() == dry)
    gone = cards(pic)[0]
    check("the card says so, and keeps its code, name, knobs", gone["available"] is False and
          all(gone[k] == before[0][k] for k in ("code", "name", "values", "mix")), str(gone)[:300])
    check("its code cannot be changed", refused("video.effect.set", {"id": pic, "effect": fx, "code": "solid(1).out()"}))
    S("video.effect.set", {"id": pic, "effect": fx, "enabled": False}); S("video.effect.set", {"id": pic, "effect": fx, "enabled": True})
    S("project.save"); S("project.open", {"path": path}); time.sleep(.6)
    check("saved without it, opened again: nothing lost", json.load(open(path))["items"] == saved)
    told = S("app.dialogs"); check("told at the opening", "Hydra" in json.dumps(told), str(told)[:300])

    out = os.path.join(WORK, "x.mp4")
    video = {"path": out, "format": "mp4", "start": 0, "end": 1}
    try: r = S("export.run", video); check("a video export says it before writing anything", False, str(r))
    except ObjekatError as e: check("a video export says it before writing anything", "allow_missing" in str(e) and not os.path.exists(out), str(e))
    job(S("export.run", dict(video, allow_missing=True))); check("... and goes on when told to", os.path.exists(out))
    snd = os.path.join(WORK, "x.wav"); job(S("export.run", {"path": snd, "format": "wav", "start": 0, "end": 1}))
    check("a sound export asks nothing", os.path.exists(snd))
    late = dict(video, path=os.path.join(WORK, "y.mp4"), start=7, end=8)
    try: job(S("export.run", late)); ok = True
    except ObjekatError as e: ok = "allow_missing" not in str(e)
    check("nor does a video of a passage without the card", ok)
    check("a consolidation says it too", "Hydra" in str(refused("consolidate.make", {"id": pic})))

    os.symlink(os.path.join(HERE, "scripts/hydra"), LINK); reload()
    check("back: the same picture as before", shot() == wet)
    check("... and the same card", cards(pic) == before)

    # Extensions that cannot be used.
    write("nothing", {"name": "Nothing"})
    write("twin", {"name": "Twin", "image_effect": {"language": "hydra", "compiler": "a.js"}}, a="var __objekat = {}")
    write("broken", {"name": "Broken", "image_effect": {"language": "b", "compiler": "a.js"}}, a="var = 3")
    write("outside", {"name": "Outside", "image_effect": {"language": "c", "compiler": "../twin/a.js"}})
    write("hollow", {"name": "Hollow", "image_effect": {"language": "d", "compiler": "a.js"}}, a="1 + 1")
    all_ = reload()
    for n in ("Nothing", "Twin", "Broken", "Outside", "Hollow"):
        check("%s: refused, with a reason" % n, not all_[n]["available"] and all_[n]["unavailable_reason"], str(all_.get(n))[:250])
    check("... at no cost for the good one", all_["Hydra"]["available"] and shot() == wet)
finally:
    app.terminate(); app.wait(20)
    if os.path.exists(SOCK): os.remove(SOCK)
sys.exit(K.finish())
