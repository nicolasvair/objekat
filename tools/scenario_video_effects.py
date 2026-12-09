#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""The image effects (the synoptic's Image mode) - the Glitch, read through `video.render_frame`.

    objekat.app/Contents/MacOS/objekat --headless --api --no-audio --no-recent --socket=/tmp/v.sock
    ./scenario_video_effects.py /tmp/v.sock /path/to/scratch

  * which objects take effects: a picture and its group yes (the group is MIXED), the audio child no;
  * a Glitch at amount 0 leaves the frame byte-identical; a strong one changes it, the same way twice
    at one instant (deterministic), differently at another step of time;
  * disabled = dry; a group's effect reaches its picture;
  * one undo per add, values saved with the project and read back after a reopen.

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
PROJ = os.path.join(SCRATCH, "effects_proj")
OUT = os.path.join(SCRATCH, "effects_frames")
os.makedirs(OUT, exist_ok=True)
STRONG = {"amount": 1.0, "rgbSplit": 1.0, "slices": 1.0, "scanlines": 1.0, "rate": 0.5}

with ObjekatClient(SOCK) as c:
    S = c.send

    def idle():
        S("wait_idle", {"timeout_ms": 5000})

    def frame(t, name):
        p = os.path.join(OUT, name)
        S("video.render_frame", {"time": t, "path": p, "width": 320, "height": 180})
        with open(p, "rb") as fh:
            return fh.read()

    def effects(oid):
        return S("video.effect.list", {"id": oid})["effects"]

    new_saved_project(c, PROJ, "fx")
    r = S("video.import", {"path": os.path.join(FX, "aac_mov.mov"), "start": 0.0, "lane": 0}); idle()
    grp, pic, aud = r["id"], r["picture_id"], r["audio_ids"][0]

    lp, lg, la = (S("video.effect.list", {"id": x}) for x in (pic, grp, aud))
    check("a picture can carry effects, alone (not mixed)", lp["can_have"] and not lp["mixed"], str(lp))
    check("its group can, and is MIXED (the synoptic shows the switch)", lg["can_have"] and lg["mixed"], str(lg))
    check("the audio child cannot", not la["can_have"], str(la))
    try:
        S("video.effect.add", {"id": aud}); refused = False
    except ObjekatError:
        refused = True
    check("adding an effect to the audio child is refused", refused)

    dry = frame(3.0, "dry.png")
    a0 = S("video.effect.add", {"id": pic, "values": {"amount": 0.0}})
    fx = a0["effect"]
    check("added with its values (amount 0)", a0["effects"][0]["values"]["amount"] == 0.0, str(a0["effects"]))
    check("amount 0 = the dry frame, byte for byte", frame(3.0, "zero.png") == dry)

    S("video.effect.set", {"id": pic, "effect": fx, "values": STRONG})
    g1 = frame(3.0, "g1.png"); g2 = frame(3.0, "g2.png")
    check("a strong glitch changes the frame", g1 != dry)
    check("the same instant gives the same glitch (deterministic)", g1 == g2)
    others = [frame(t, "g_%s.png" % t) for t in (3.05, 3.1, 3.15, 3.2)]
    check("another step of time gives another glitch", any(o != g1 for o in others))

    S("video.effect.set", {"id": pic, "effect": fx, "enabled": False})
    check("disabled = dry", frame(3.0, "off.png") == dry)
    S("video.effect.set", {"id": pic, "effect": fx, "remove": True})
    check("removed: no effect left", effects(pic) == [], str(effects(pic)))

    S("video.effect.add", {"id": grp, "values": STRONG})
    check("a group's effect reaches its picture", frame(3.0, "grp.png") != dry)
    S("edit.undo"); idle()
    check("one undo takes the group's effect away", effects(grp) == [] and frame(3.0, "undo.png") == dry,
          str(effects(grp)))
    S("edit.redo"); idle()
    check("redo brings it back, values included", len(effects(grp)) == 1 and effects(grp)[0]["values"]["amount"] == 1.0,
          str(effects(grp)))

    path = os.path.join(PROJ, "fx.objekat")
    S("project.save", {}); idle()
    S("project.open", {"path": path}); idle()
    e = effects(grp)
    check("saved and reopened: the group's glitch is still there", len(e) == 1 and e[0]["values"]["slices"] == 1.0, str(e))
    check("and still drawn", frame(3.0, "reopen.png") != dry)

sys.exit(K.finish())
