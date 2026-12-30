#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""The side of the synoptic (Image / Sound) is kept per object, with the project (I-PLG-06).

    objekat.app/Contents/MacOS/objekat --headless --api --no-audio --no-recent --socket=/tmp/v.sock
    ./scenario_synoptic_side.py /tmp/v.sock /path/to/scratch

A group opens on Sound, a picture alone on Image and has no switch; the choice of one object is not another's; it is no
edit (project still saved, nothing to undo); it survives save + open and a trip to another tab; an object gone leaves
nothing in the file; back on Sound, the key leaves the file; a new project starts with none.

Exit: 0 if every assertion passes, 1 otherwise.
"""
import json, os, sys
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from video_scenario_common import *  # noqa

if len(sys.argv) < 3:
    print(__doc__); sys.exit(2)
SOCK, SCRATCH = sys.argv[1], sys.argv[2]
FX = make_fixtures(os.path.join(SCRATCH, "fx"))
K = Checker(); check = K.check

with ObjekatClient(SOCK) as c:
    S = c.send

    def idle():
        S("wait_idle", {"timeout_ms": 10000})

    def side(oid, to=None):
        return S("debug.synoptic_side", {"id": oid, **({"side": to} if to else {})})["side"]

    def refused(m, p):
        try:
            S(m, p)
            return False
        except ObjekatError:
            return True

    def in_file():
        with open(path, encoding="utf-8") as f:
            return json.load(f).get("imageSynoptics")

    path = new_saved_project(c, os.path.join(SCRATCH, "side_proj"), "side")
    r = S("video.import", {"path": os.path.join(FX, "aac_mov.mov"), "start": 0.0, "lane": 0}); idle()
    grp, pic, aud = r["id"], r["picture_id"], r["audio_ids"][0]
    grp2 = S("video.import", {"path": os.path.join(FX, "aac_mp4.mp4"), "start": 8.0, "lane": 4})["id"]; idle()
    check("a group opens on Sound", side(grp) == "sound" and side(grp2) == "sound")
    check("a picture alone is on Image", side(pic) == "image")
    check("... and has no switch, nor has a sound", refused("debug.synoptic_side", {"id": pic, "side": "sound"})
          and refused("debug.synoptic_side", {"id": aud, "side": "image"}))
    S("project.save"); idle()
    check("nobody touched the switch: no key in the file", in_file() is None, str(in_file()))

    dirty = lambda: next(t for t in S("tab.list")["tabs"] if t["active"])["dirty"]
    check("saved: not modified", dirty() is False)
    side(grp, "image")
    check("the choice is that object's alone", side(grp) == "image" and side(grp2) == "sound")
    check("... and is no modification", dirty() is False)
    S("object.set_mute", {"ids": [grp2], "muted": True}); idle()
    S("edit.undo"); idle()
    check("an undo leaves it alone", side(grp) == "image")

    S("project.save"); idle()
    check("written with the project", [x.upper() for x in in_file() or []] == [grp.upper()], str(in_file()))
    S("project.new"); idle()
    S("project.open", {"path": path}); idle()
    check("save + open: each on its side", side(grp) == "image" and side(grp2) == "sound")

    first = next(t for t in S("tab.list")["tabs"] if t["active"])["id"]
    S("tab.new"); idle()
    check("a new document has none", "imageSynoptics" not in S("project.get_state"))
    S("tab.select", {"id": first}); idle()
    check("another tab and back: still there", side(grp) == "image" and side(grp2) == "sound")

    side(grp, "sound"); side(grp2, "image")
    S("object.remove", {"ids": [grp2]}); idle()
    S("project.save"); idle()
    check("back on Sound, and an object gone: the key leaves the file", in_file() is None, str(in_file()))
    S("edit.undo"); idle()
    check("the object back by an undo is on the side it was left on", side(grp2) == "image")

sys.exit(K.finish())
