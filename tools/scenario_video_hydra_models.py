#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""The Hydra models: images made and treated without a line of code (docs/spec/modele/video.md, M-HYD-10, -11, -19 to -21).

    OBJEKAT_EXTENSIONS_DIR=<a folder holding a link to scripts/hydra> \
        objekat.app/Contents/MacOS/objekat --headless --api --no-audio --no-recent --socket=/tmp/h.sock
    ./scenario_video_hydra_models.py /tmp/h.sock /path/to/scratch
Leaves one still per model in <scratch>/hydra_models. Exit: 0 if every assertion passes, 1 otherwise.
"""
import json, math, os, struct, subprocess, sys, wave
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from video_scenario_common import *  # noqa

if len(sys.argv) < 3:
    print(__doc__); sys.exit(2)
SOCK, SCRATCH = sys.argv[1], os.path.abspath(sys.argv[2])
FX, OUT = os.path.join(SCRATCH, "mosh_fx"), os.path.join(SCRATCH, "hydra_models")
os.makedirs(FX, exist_ok=True); os.makedirs(OUT, exist_ok=True)
SLIDE = os.path.join(FX, "slide.mov")
if not os.path.exists(SLIDE):
    exe = os.path.join(SCRATCH, "gen_mosh")
    subprocess.run(["swiftc", "-O", os.path.join(HERE, "make_mosh_fixtures.swift"), "-o", exe], check=True)
    subprocess.run([exe, FX], check=True)
TONE = os.path.join(OUT, "tone.wav")
with wave.open(TONE, "wb") as f:
    f.setnchannels(1); f.setsampwidth(2); f.setframerate(48000)
    f.writeframes(b"".join(struct.pack("<h", int(3000 * math.sin(i * 0.05))) for i in range(48000 * 2)))
K = Checker(); check = K.check

cat = json.load(open(os.path.join(HERE, "scripts/hydra/models.json")))
for lang in ("fr", "en", "es"):
    for part, texts in (("knob", list(cat["knobs"].values())), ("model", [m["name"] for m in cat["models"]])):
        names = [t if isinstance(t, str) else t[lang] for t in texts]
        check("%s: every %s has a name of its own" % (lang, part), len(set(names)) == len(names) and not any('"' in n for n in names))


def gap(a, b):
    return sum(abs(i - j) for p, q in zip(a, b) for i, j in zip(p, q)) / (3 * len(a))


with ObjekatClient(SOCK) as c:
    S = c.send

    def frame(t, name="f", w=160, h=90):
        p = os.path.join(OUT, name + ".png")
        S("video.render_frame", {"time": t, "path": p, "width": w, "height": h})
        w, h, b, rows = read_png(p)
        return [tuple(r[x * b:x * b + 3]) for r in rows for x in range(w)]

    path = new_saved_project(c, os.path.join(SCRATCH, "hydra_models_proj"))
    S("video.import", {"path": SLIDE, "lane": 0, "start": 0})
    pic = pictures(state_flat(c))[0]["id"]
    o = S("object.add", {"path": TONE, "start": 10.0, "lane": 0})
    ids = o.get("ids") or [o.get("id") or o["object"]["id"]]
    r = S("group.create", {"ids": ids}); grp = r.get("id") or r["group"]["id"]
    dry = frame(0.9)

    models = [m for m in S("video.hydra.models")["models"] if not m["mine"]]
    check("some fifty shipped, of both sorts", len(models) >= 50 and {m["role"] for m in models} == {"source", "effect"}, str(len(models)))
    for m in models:
        source = m["role"] == "source"
        host, t = (grp, 10.9) if source else (pic, 0.9)
        fx = S("video.effect.add", {"id": host, "model": m["id"]})["effect"]
        e = S("video.effect.list", {"id": host})["effects"][-1]
        ok = "error" not in e and e["role"] == m["role"] and e["name"] == m["name"]
        ok = ok and sorted(s["name"] for s in e["sliders"]) == sorted(m["knobs"]) and "{" not in "".join(m["knobs"])
        check("%s: works, says what it is" % m["id"], ok, str(e)[:300])
        img = frame(t, m["id"])
        lit = max(max(p) for p in img) - min(min(p) for p in img)
        if source: check("%s: makes an image" % m["id"], lit > 60 or m["id"] == "flash", str(lit))
        else:
            # A pulse is at rest just before the next beat: read right after one.
            check("%s: changes the image" % m["id"], gap(img, dry) > 1 or gap(frame(1.05), dry) > 1, str(gap(img, dry)))
        dead = []
        for s in e["sliders"]:
            at = (s["value"] - s["min"]) / (s["max"] - s["min"])
            best = 0
            for u in (t, t + .15):
                S("video.effect.set", {"id": host, "effect": fx, "values": {s["name"]: 0.1}}); a = frame(u)
                S("video.effect.set", {"id": host, "effect": fx, "values": {s["name"]: 0.9}}); b = frame(u)
                best = max(best, gap(a, b))
                if best > .5: break
            if best <= .5: dead.append((s["name"], round(best, 2)))
            S("video.effect.set", {"id": host, "effect": fx, "values": {s["name"]: at}})
        check("%s: every knob does something" % m["id"], not dead, str(dead))
        S("video.effect.set", {"id": host, "effect": fx, "remove": True})

    # --- cards one after the other = the code written in one go
    def clear():
        for e in S("video.effect.list", {"id": grp})["effects"]: S("video.effect.set", {"id": grp, "effect": e["id"], "remove": True})
    def lay(*ids): return [S("video.effect.add", {"id": grp, "model": i})["effect"] for i in ids]
    def shot(t=10.6): return frame(t, w=320, h=180)
    def code_shot(code):
        clear(); S("video.effect.add", {"id": grp, "kind": "hydra", "code": code}); img = shot(); clear(); return img
    def far(a, b): return max(abs(i - j) for p, q in zip(a, b) for i, j in zip(p, q))
    for cards_, code in (
        (("osc", "rotate"), "osc(20,.1,.8).rotate(.8)"),
        (("osc", "rotate", "kaleid", "modulateOsc", "color"), "osc(20,.1,.8).rotate(.8).kaleid(4).modulate(osc(10,.1),.1).color(1,.5,1)"),
        # Not from `noise`: below zero, posterize's pow() is undefined, in Hydra too.
        (("noise", "scale", "repeat", "invert"), "noise(5,.2).scale(1.5).repeat(3,3).invert(1)"),
        (("osc", "scale", "posterize", "shift"), "osc(20,.1,.8).scale(1.5).posterize(3,.6).shift(.5)"),
        (("voronoi", "scroll", "diffOsc", "hue"), "voronoi(6,.3,.3).scroll(.2,0).diff(osc(20,.1,.8)).hue(.4)"),
        (("osc", "rotate", "rotate"), "osc(20,.1,.8).rotate(.8).rotate(.8)")):
        want = code_shot(code + ".out()"); lay(*cards_); d = far(shot(), want)
        check(" -> ".join(cards_) + ": the same image as the code", d <= 1, str(d))
    a = shot()
    two = S("video.effect.list", {"id": grp})["effects"]
    sl = two[1]["sliders"][0]
    S("video.effect.set", {"id": grp, "effect": two[1]["id"], "values": {sl["name"]: .5}})
    d = far(shot(), code_shot("osc(20,.1,.8).rotate(0).rotate(.8).out()"))
    check("two cards with the same knob: each its own", d <= 1, str(d))
    ids = lay("osc", "rotate", "kaleid")
    S("video.effect.set", {"id": grp, "effect": ids[1], "enabled": False})
    d = far(shot(), code_shot("osc(20,.1,.8).kaleid(4).out()"))
    check("a card switched off is out of the chain", d <= 1, str(d))
    lay("osc", "rotate"); S("video.effect.add", {"id": grp, "kind": "hydra", "code": "let k = 2; src(s0).out()"}); lay("invert")
    d = far(shot(), code_shot("osc(20,.1,.8).rotate(.8).invert(1).out()"))
    check("a card that cannot be joined stands between two chains", d <= 2, str(d))
    # --- a generator mixed with what comes before it
    def two(mode, amount):
        clear(); a, b = lay("osc", "rotate", "noise")[0::2]
        S("video.effect.set", {"id": grp, "effect": b, "mix": mode, "values": {"hydra.mix": amount}}); return shot()
    clear(); lay("osc", "noise")
    d = far(shot(), code_shot("osc(20,.1,.8).blend(noise(5,.2),.5).out()"))
    check("a generator after another shows both at first", d <= 1, str(d))
    A = "osc(20,.1,.8).rotate(.8)"
    for mode, code in (("blend", ".blend(noise(5,.2),.3)"), ("add", ".add(noise(5,.2),.3)"), ("mult", ".mult(noise(5,.2),.3)"),
                       ("diff", ".diff(noise(5,.2).color(.3,.3,.3))"), ("modulate", ".modulate(noise(5,.2),.3)")):
        d = far(two(mode, .3), code_shot(A + code + ".out()"))
        check("mixed by %s: the image of the code" % mode, d <= 1, str(d))
    plain = code_shot(A + ".out()")
    check("at zero, what comes before", far(two("blend", 0), plain) <= 1)
    check("at full, the generator alone", far(two("blend", 1), code_shot("noise(5,.2).out()")) <= 1)
    S("project.save"); two("add", .3); S("project.save"); S("project.open", {"path": path})
    e = S("video.effect.list", {"id": grp})["effects"][-1]
    check("the mix is saved", (e["mix"], round(e["values"]["hydra.mix"], 3)) == ("add", .3), str(e)[:200])
    fx = S("video.effect.add", {"id": pic, "model": "noise"})["effect"]
    S("video.effect.set", {"id": pic, "effect": fx, "mix": "blend", "values": {"hydra.mix": .5}})
    half = frame(0.9); S("video.effect.set", {"id": pic, "effect": fx, "remove": True})
    check("mixed with a film", gap(half, dry) > 1 and gap(half, frame(10.9)) > 1)
    try: S("video.effect.set", {"id": grp, "effect": S("video.effect.list", {"id": grp})["effects"][1]["id"], "mix": "add"}); ok = False
    except ObjekatError: ok = True
    check("an effect has no mix", ok)
    clear()

    e = lay("shape")[0]; s = next(s for s in S("video.effect.list", {"id": grp})["effects"][0]["sliders"] if s["step"])
    S("video.effect.set", {"id": grp, "effect": e, "values": {s["name"]: 0.1}})
    v = S("video.effect.list", {"id": grp})["effects"][0]["sliders"][0]["value"]
    check("a number of sides is a whole one", v == 5, str(v))
    clear()

    # --- names, undo
    src = next(m for m in models if m["id"] == "stripes")
    n = len(S("video.effect.list", {"id": pic})["effects"])
    fx = S("video.effect.add", {"id": pic, "model": "ripple"})["effect"]
    S("edit.undo")
    check("laying a model is one undo", len(S("video.effect.list", {"id": pic})["effects"]) == n)
    fx = S("video.effect.add", {"id": grp, "model": "stripes"})["effect"]

    # --- the user's
    def cards(): return S("video.effect.list", {"id": grp})["effects"]
    knob = src["knobs"][0]
    S("video.effect.set", {"id": grp, "effect": fx, "values": {knob: .75}})
    img = frame(10.5)
    mid = S("video.hydra.save_model", {"id": grp, "effect": fx, "name": " Mes / bandes "})["model"]
    mine = [m for m in S("video.hydra.models")["models"] if m["mine"]]
    check("saved among the user's, with its role", [(m["name"], m["role"]) for m in mine] == [("Mes / bandes", "source")], str(mine)[:300])
    check("the card takes its name", cards()[0]["name"] == "Mes / bandes")
    S("edit.undo"); check("... one undo", cards()[0]["name"] == src["name"], str(cards()[0]["name"]))
    S("video.effect.set", {"id": grp, "effect": fx, "remove": True})
    fx = S("video.effect.add", {"id": grp, "model": mid})["effect"]
    check("laid again, its knobs where they were", frame(10.5) == img)
    S("video.effect.set", {"id": grp, "effect": fx, "code": "solid(1,0,0).out()"})
    check("changing the card leaves the model as it was", [m["code"] for m in S("video.hydra.models")["models"] if m["mine"]] == [src["code"]])
    S("video.effect.set", {"id": grp, "effect": fx, "name": ""})
    check("a name taken away", cards()[0]["name"] is None)
    S("video.effect.set", {"id": grp, "effect": fx, "name": "Rouge"})
    S("project.save"); S("project.open", {"path": path})
    check("the name is saved", cards()[0]["name"] == "Rouge")
    check("an unnamed group is shown under it too", S("video.effect.list", {"id": grp})["shown_name"].endswith(" · Rouge"), S("video.effect.list", {"id": grp})["shown_name"])
    S("video.hydra.delete_model", {"name": "Mes / bandes"})
    check("deleted", not any(m["mine"] for m in S("video.hydra.models")["models"]))
    for cmd, args in (("video.effect.add", {"id": grp, "model": "nothing"}), ("video.effect.add", {"id": grp, "model": "stripes", "kind": "blur"}),
                      ("video.hydra.delete_model", {"name": "x"}), ("video.hydra.save_model", {"id": grp, "effect": fx, "name": "  "})):
        try: S(cmd, args); ok = False
        except ObjekatError: ok = True
        check("refused: %s %s" % (cmd, args.get("model") or args.get("name")), ok)

sys.exit(K.finish())
