#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""The Transform image effect (M-VID-09): zoom, position and angle of a picture or a group, in real pixels.

    objekat.app/Contents/MacOS/objekat --headless --api --no-audio --no-recent --socket=/tmp/v.sock
    ./scenario_video_transform.py /tmp/v.sock /path/to/scratch

  * at rest it is the dry frame; a zoom at 50 % leaves the middle and black around, an offset moves it, a
    quarter turn stands it up; it goes OUT of its own frame;
  * an effect after it does not paint what is around it;
  * the padlock: the height follows, opening it changes nothing;
  * on a GROUP it moves the whole, about the group's centre;
  * it is automated like any image parameter, undone, saved, copied; a value beyond is brought back and said.

Exit: 0 if every assertion passes, 1 otherwise.
"""
import os, sys
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from video_scenario_common import *  # noqa

if len(sys.argv) < 3:
    print(__doc__); sys.exit(2)
SOCK, SCRATCH = sys.argv[1], sys.argv[2]
FX = make_fixtures(os.path.join(SCRATCH, "fx"))
K = Checker(); check = K.check
PROJ = os.path.join(SCRATCH, "transform_proj")
OUT = os.path.join(SCRATCH, "transform_frames")
os.makedirs(OUT, exist_ok=True)
W, H = 320, 180

with ObjekatClient(SOCK) as c:
    S = c.send

    def idle():
        S("wait_idle", {"timeout_ms": 5000})

    def frame(t=3.0, name="f.png", w=W, h=H):
        """The mean of the three colours of every pixel, by rows."""
        p = os.path.join(OUT, name)
        S("video.render_frame", {"time": t, "path": p, "width": w, "height": h})
        _, _, bpp, rows = read_png(p)
        return [[sum(r[x * bpp:x * bpp + 3]) / 3 for x in range(w)] for r in rows]

    def box(g, floor=12):
        """The rectangle holding everything brighter than black: x0, y0, x1, y1."""
        xs = [x for r in g for x, v in enumerate(r) if v > floor]
        ys = [y for y, r in enumerate(g) if max(r) > floor]
        return (min(xs), min(ys), max(xs) + 1, max(ys) + 1) if xs else None

    def like(a, b, slack=2):
        return a is not None and all(abs(x - y) <= slack for x, y in zip(a, b))

    def diff(a, b):
        return sum(abs(x - y) for p, q in zip(a, b) for x, y in zip(p, q)) / (len(a) * len(a[0]))

    def setT(fx, **t):
        return S("video.effect.set", {"id": owner, "effect": fx, "transform": t})

    def shown(oid, fx):
        return next(e for e in S("video.effect.list", {"id": oid})["effects"] if e["id"] == fx)

    path = new_saved_project(c, PROJ, "tr")
    r = S("video.import", {"path": os.path.join(FX, "aac_mov.mov"), "start": 0.0, "lane": 0}); idle()
    grp, pic = r["id"], r["picture_id"]
    owner = pic
    # An even white picture: its edges are then those of the frame.
    S("video.effect.add", {"id": pic, "kind": "color", "values": {"exposure": 1.0}})
    S("video.effect.add", {"id": pic, "kind": "threshold", "values": {"amount": 1.0, "level": 0.0}})
    dry = frame()
    full = box(dry)
    check("the test picture fills the frame, white", full == (0, 0, W, H) and min(map(min, dry)) > 200, "%s %s" % (full, min(map(min, dry))))

    fx = S("video.effect.add", {"id": pic, "kind": "transform"})["effect"]
    check("at rest: the dry frame", diff(frame(), dry) < 0.01)
    check("born locked, at rest", shown(pic, fx)["transform"] == {"width": 1, "height": 1, "x": 0, "y": 0, "angle": 0, "locked": True}, str(shown(pic, fx)))
    setT(fx, zoom=0.5)
    b = box(frame())
    check("50 %: half the size, in the middle", like(b, (80, 45, 240, 135)), str(b))
    setT(fx, x=0.25, y=0.25)
    b = box(frame())
    check("moved right and up by a quarter of the picture", like(b, (160, 0, 320, 90)), str(b))
    setT(fx, x=0.5, y=0)
    b = box(frame())
    check("it goes out of the frame", like(b, (240, 45, 320, 135)), str(b))
    setT(fx, x=0, angle=90)
    b = box(frame())
    check("a quarter turn stands it up", like(b, (115, 10, 205, 170)), str(b))
    setT(fx, angle=0, width=0.25)
    b = box(frame())
    check("locked: the height follows the width", like(b, (120, 68, 200, 112)), str(b))
    setT(fx, locked=False)
    check("opening the padlock moves nothing", like(box(frame()), b))
    setT(fx, height=1.0)
    b = box(frame())
    check("each its own", like(b, (120, 0, 200, 180)), str(b))
    setT(fx, locked=True, width=0.125)
    b = box(frame())
    check("locked again: those proportions are kept", like(b, (140, 45, 180, 135)), str(b))
    setT(fx, zoom=0)
    check("at 0 % nothing shows", box(frame()) is None)
    r = setT(fx, zoom=20)
    check("beyond 800 %: brought back, and said", shown(pic, fx)["transform"]["width"] == 8 and "width" in str(r.get("limited", "")), str(r)[:300])
    try:
        setT(fx, tilt=1); refused = False
    except ObjekatError:
        refused = True
    check("an unknown setting is refused", refused)

    # What follows works around the picture without painting it.
    setT(fx, zoom=0.5)
    inv = S("video.effect.add", {"id": pic, "kind": "threshold", "values": {"amount": 1.0, "level": 0.5, "invert": 1.0}})["effect"]
    check("an inversion after it leaves what is around as it was", box(frame()) is None, str(box(frame())))
    S("video.effect.set", {"id": pic, "effect": inv, "remove": True})
    bl = S("video.effect.add", {"id": pic, "kind": "blur", "values": {"amount": 1.0}})["effect"]
    b = box(frame())
    check("a blur after it spreads past its edge", b is not None and b[0] < 78 and b[2] > 242, str(b))
    S("video.effect.set", {"id": pic, "effect": bl, "remove": True})

    # Undo, copy, save.
    depth_before = frame()
    setT(fx, zoom=1.0)
    S("edit.undo"); idle()
    check("one undo", diff(frame(), depth_before) < 0.01)
    cp = S("video.effect.move", {"id": pic, "effects": [fx], "index": 0, "copy": True})["copies"][0]
    check("a copy carries its settings and its padlock", shown(pic, cp)["transform"] == shown(pic, fx)["transform"])
    S("video.effect.set", {"id": pic, "effect": cp, "remove": True})

    # On the group.
    gfx = S("video.effect.add", {"id": grp, "kind": "transform", "transform": {"zoom": 0.5, "x": -0.25}})["effect"]
    b = box(frame())
    check("a group's on top of its picture's: a quarter, moved left", like(b, (40, 68, 120, 112)), str(b))
    S("video.effect.set", {"id": pic, "effect": fx, "enabled": False})
    b = box(frame())
    check("the group's alone", like(b, (0, 45, 160, 135)), str(b))
    S("video.effect.set", {"id": grp, "effect": gfx, "remove": True})
    S("video.effect.set", {"id": pic, "effect": fx, "enabled": True})

    # Fitted in a square: the picture's own frame rules, the whole canvas shows it.
    setT(fx, zoom=1.0, y=0.5)
    b = box(frame(name="sq.png", w=180, h=180))
    check("in another shape it moves by its OWN height, over the black band", like(b, (0, 0, 180, 90)), str(b))
    setT(fx, y=0)

    # Automated.
    ref = "video:%s:width" % fx
    S("automation.set_points", {"id": pic, "param": ref, "points": [{"t": 0, "v": 0.25}, {"t": 4, "v": 0.5}]})
    b0, b2 = box(frame(0.0)), box(frame(2.0))
    check("the curve rules, height included", like(b0, (80, 45, 240, 135)) and b2 is not None and like(b2, (40, 23, 280, 158), 3), "%s %s" % (b0, b2))

    S("project.save"); idle()
    before = frame(2.0)
    S("project.open", {"path": path}); idle()
    check("saved and reopened", diff(frame(2.0), before) < 0.01)


sys.exit(K.finish())
