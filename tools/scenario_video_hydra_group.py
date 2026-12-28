#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""A « Hydra » card on a GROUP: the group becomes one image, even empty or holding only sound (docs/spec/modele/video.md).

    OBJEKAT_EXTENSIONS_DIR=<a folder holding a link to scripts/hydra> \
        objekat.app/Contents/MacOS/objekat --headless --api --no-audio --no-recent --socket=/tmp/h.sock
    ./scenario_video_hydra_group.py /tmp/h.sock /path/to/scratch
Exit: 0 if every assertion passes, 1 otherwise.
"""
import math, os, struct, subprocess, sys, wave
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from video_scenario_common import *  # noqa

if len(sys.argv) < 3:
    print(__doc__); sys.exit(2)
SOCK, SCRATCH = sys.argv[1], os.path.abspath(sys.argv[2])
FX, OUT = os.path.join(SCRATCH, "mosh_fx"), os.path.join(SCRATCH, "hydra_group_frames")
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


def gap(a, b):
    d = [abs(i - j) for p, q in zip(a, b) for i, j in zip(p, q)]
    return sum(d) / len(d), max(d)


with ObjekatClient(SOCK) as c:
    S = c.send

    def frame(t, name="f", w=160, h=90):
        p = os.path.join(OUT, name + ".png")
        S("video.render_frame", {"time": t, "path": p, "width": w, "height": h})
        w, h, b, rows = read_png(p)
        return [tuple(r[x * b:x * b + 3]) for r in rows for x in range(w)]

    def mid(t): return frame(t)[45 * 160 + 80]
    def near(p, q, eps=2): return all(abs(a - b) <= eps for a, b in zip(p, q))

    def sound_group(start=0.0, lane=0):
        o = S("object.add", {"path": TONE, "start": start, "lane": lane})
        ids = o.get("ids") or [o.get("id") or o["object"]["id"]]
        g = S("group.create", {"ids": ids})
        return g.get("id") or g["group"]["id"], ids

    def card(g, code): return S("video.effect.add", {"id": g, "kind": "hydra", "code": code})["effect"]
    def code(g, fx, text): S("video.effect.set", {"id": g, "effect": fx, "code": text})

    # --- a group of sound
    path = new_saved_project(c, os.path.join(SCRATCH, "hydra_group"))
    g, kids = sound_group(start=1.0)
    check("a group of sound may carry image effects", S("video.effect.list", {"id": g})["can_have"])
    check("without a card it shows nothing", S("video.layers", {"t": 1.5})["layers"] == [])
    fx = card(g, "solid(1,0,0).out()")
    ls = S("video.layers", {"t": 1.5})
    check("a source makes it an image", mid(1.5) == (255, 0, 0) and ls["pictures"] == 0 and ls["layers"][0].get("group"), str((mid(1.5), ls)))
    check("in its window only", mid(0.5) == (0, 0, 0) and mid(3.2) == (0, 0, 0))
    r = S("video.render_frame", {"time": 1.5, "path": os.path.join(OUT, "big.png")})
    check("1920 x 1080 with no video", (r["width"], r["height"]) == (1920, 1080), str(r))
    f = frame(1.5, w=160, h=160)
    check("fitted in another shape, not stretched", f[2 * 160 + 80] == (0, 0, 0) and f[80 * 160 + 80] == (255, 0, 0))
    code(g, fx, "src(s0).out()")
    check("its content is transparent", mid(1.5) == (0, 0, 0))
    code(g, fx, "src(s0).add(solid(0,1,0)).out()")
    check("... and may be drawn over", near(mid(1.5), (0, 255, 0)), str(mid(1.5)))
    code(g, fx, "solid(() => time / 2).out()")
    check("time is counted from its start", near(mid(2.0), (128, 0, 0)), str(mid(2.0)))
    S("object.set_loop", {"id": g, "enabled": True}); S("object.set_loop_range", {"id": g, "start": 0, "end": 0.8})
    check("... and starts again with its loop", near(mid(2.0), (.2 / 2 * 255, 0, 0)), str(mid(2.0)))
    S("object.set_loop", {"id": g, "enabled": False})
    code(g, fx, "solid(1,1,1).out()")
    S("object.set_fade", {"id": g, "in": 1.0})
    check("its fade is the image's", near(mid(1.5), (.5 ** .6 * 255,) * 3, 3), str(mid(1.5)))
    S("object.set_fade", {"id": g, "in": 0.0})
    S("object.set_mute", {"ids": [g], "muted": True})
    check("muted, it is hidden", mid(1.5) == (0, 0, 0))
    S("object.set_mute", {"ids": [g], "muted": False})
    S("selection.set", {"ids": kids}); S("selection.delete")
    alive = g in state_flat(c)
    if alive: check("empty, it still shows", mid(1.5) == (255, 255, 255), str(mid(1.5)))
    else: print("note  the group went with its last object")

    # --- export with no video at all
    new_saved_project(c, os.path.join(SCRATCH, "hydra_group2"))
    g, _ = sound_group()
    fx = card(g, "src(o0).rotate(.02).blend(osc(4, .3, 1).pixelate(6, 4), .15).out()")
    out = os.path.join(OUT, "made.mp4")
    if os.path.exists(out): os.remove(out)
    job = S("export.run", {"path": out, "format": "mp4", "sample_rate": 48000, "start": 0.0, "end": 1.5})
    S("job.wait", {"id": job["job_id"], "timeout_ms": 90000})
    still, other = frame(1.21, "still"), frame(0.3, "other")
    info = S("video.probe", {"path": out})
    check("exported 1920 x 1080 at 30", (info.get("width"), info.get("height"), round(info.get("fps") or 0)) == (1920, 1080, 30), str(info)[:300])
    S("object.set_infinite", {"id": g, "on": True}); code(g, fx, "solid(() => time / 10).out()")
    check("infinite, it runs past its content, from the timeline's zero", near(mid(5.0), (128, 0, 0)), str(mid(5.0)))
    new_saved_project(c, os.path.join(SCRATCH, "hydra_group3"))
    S("video.import", {"path": out, "lane": 0, "start": 0.0})
    got = frame(1.21, "exported")
    a, far = gap(still, got)[0], gap(still, other)[0]
    check("the still and the export agree (%.1f, control %.1f)" % (a, far), a < far / 3)

    # --- a group of pictures
    path = new_saved_project(c, os.path.join(SCRATCH, "hydra_group4"))
    S("video.import", {"path": SLIDE, "lane": 0, "start": 0.0}); S("video.import", {"path": SLIDE, "lane": 1, "start": 0.5})
    a, b = [p["id"] for p in pictures(state_flat(c))][:2]
    S("object.set_fade", {"id": a, "in": 1.5})
    dry = frame(1.0, "dry")
    r = S("group.create", {"ids": [a, b]}); g = r.get("id") or r["group"]["id"]
    check("grouped, the image is the same", gap(frame(1.0), dry)[1] <= 2, str(gap(frame(1.0), dry)))
    fx = card(g, "src(s0).out()")
    ls = S("video.layers", {"t": 1.0})["layers"]
    check("a card lays its pictures together", len(ls) == 1 and len(ls[0]["layers"]) == 2, str(ls)[:300])
    check("... and lets them through untouched", gap(frame(1.0, "laid"), dry)[1] <= 3, str(gap(frame(1.0), dry)))
    code(g, fx, "src(s0).invert().out()")
    neg = [tuple(255 - v for v in p) for p in dry]
    check("the chain applies once, to the whole", gap(frame(1.0), neg)[0] <= 2, str(gap(frame(1.0), neg)))
    code(g, fx, "solid(1,0,0,.5).out()")
    want = [(255, p[1] // 2, p[2] // 2) for p in dry]      # as a browser lays Hydra's canvas: premultiplied
    check("a source half transparent shows them under it", gap(frame(1.0), want)[0] <= 2, str(gap(frame(1.0), want)))
    r = S("group.create", {"ids": [g]}); outer = r.get("id") or r["group"]["id"]
    code(g, fx, "solid(1,0,0).out()"); fx2 = card(outer, "src(s0).invert().out()")
    check("a card on the group around it receives its image", mid(1.0) == (0, 255, 255), str(mid(1.0)))
    S("video.effect.set", {"id": outer, "effect": fx2, "remove": True})
    code(g, fx, "src(s0).out()")
    S("video.effect.add", {"id": g, "kind": "datamosh"})
    m = frame(1.4, "mosh")
    check("a datamosh beside it remembers, the same twice", gap(m, frame(1.4))[1] == 0 and gap(m, dry)[0] > 1)
    S("edit.undo"); S("video.effect.set", {"id": g, "effect": fx, "enabled": False})
    check("off, the pictures are on their own again", "group" not in S("video.layers", {"t": 1.0})["layers"][0] and gap(frame(1.0), dry)[1] <= 2)
    S("video.effect.set", {"id": g, "effect": fx, "enabled": True}); code(g, fx, "osc(6, .1, 1).out()")
    before = frame(1.0); S("project.save"); S("project.open", {"path": path})
    check("reopened, the same image", frame(1.0) == before)

sys.exit(K.finish())
