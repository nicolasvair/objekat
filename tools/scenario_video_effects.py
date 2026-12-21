#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""The image effects (the synoptic's Image mode) - the Glitch, read through `video.render_frame`.

    objekat.app/Contents/MacOS/objekat --headless --api --no-audio --no-recent --socket=/tmp/v.sock
    ./scenario_video_effects.py /tmp/v.sock /path/to/scratch

  * which objects take effects: a picture and its group yes (the group is MIXED), the audio child no;
  * a Glitch at amount 0 leaves the frame byte-identical; a strong one changes it, the same way twice
    at one instant (deterministic), differently at another step of time;
  * disabled = dry; a group's effect reaches its picture;
  * one undo per add, values saved with the project and read back after a reopen;
  * the chain is the sound's TREE: a drag reorders (one undo), ⌥ copies, a branch makes a parallel block
    whose branches mix (a weighted average), a muted branch weighs nothing, a block left with one branch
    folds back, a drag never leaves the object;
  * every kind of effect changes the picture at strong settings and leaves it alone when neutral;
  * a parameter is AUTOMATED like a plugin's (`video:<effect>:<key>`): the curve, in the object's time,
    rules the drawn picture; it is saved; removing the effect takes its curve away.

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



def off_average(out, a, b, share):
    """Mean difference (levels) between `out` and `share` of `a` + the rest of `b`, averaged in LIGHT (sRGB decoded)."""
    lin = [(v / 255 / 12.92 if v <= 10 else ((v / 255 + 0.055) / 1.055) ** 2.4) for v in range(256)]
    (w, h, bpp, ro), (_, _, _, ra), (_, _, _, rb) = (read_png(os.path.join(OUT, n)) for n in (out, a, b))
    s = n = 0
    for y in range(0, h, 3):
        for x in range(0, w * bpp, bpp):
            for k in range(3):
                m = share * lin[ra[y][x + k]] + (1 - share) * lin[rb[y][x + k]]
                e = 12.92 * m if m <= 0.0031308 else 1.055 * m ** (1 / 2.4) - 0.055
                s += abs(ro[y][x + k] - 255 * e); n += 1
    return s / n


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

    # ---- The tree: reorder, copy, parallel (the sound's gestures) ----
    for e in effects(grp):
        S("video.effect.set", {"id": grp, "effect": e["id"], "remove": True})
    a = S("video.effect.add", {"id": pic, "kind": "glitch"})["effect"]
    b = S("video.effect.add", {"id": pic, "kind": "blur", "values": {"amount": 1.0}})["effect"]
    cc = S("video.effect.add", {"id": pic, "kind": "color", "values": {"saturation": 0.0}})["effect"]
    order = lambda: [e["id"] for e in effects(pic)]
    m = S("video.effect.move", {"id": pic, "effects": [a], "index": 3})
    check("a drag to the end reorders", m["moved"] and order() == [b, cc, a], str(order()))
    S("edit.undo"); idle()
    check("one undo puts it back", order() == [a, b, cc], str(order()))
    m = S("video.effect.move", {"id": pic, "effects": [a], "index": 1})
    check("dropped where it already is: no move", not m["moved"] and order() == [a, b, cc], str(m))
    m = S("video.effect.move", {"id": pic, "effects": [a, b], "index": 3})
    check("a selection moves as one run", order() == [cc, a, b], str(order()))
    cp = S("video.effect.move", {"id": pic, "effects": [b], "index": 0, "copy": True})
    check("⌥: an independent copy, new id, same values",
          len(cp["copies"]) == 1 and cp["copies"][0] != b and effects(pic)[0]["values"]["amount"] == 1.0,
          str(effects(pic)))
    for e in effects(pic):
        S("video.effect.set", {"id": pic, "effect": e["id"], "remove": True})

    m = S("video.effect.add", {"id": pic, "kind": "mirror", "values": {"amount": 1.0, "segments": 0.0}})["effect"]
    frame(3.0, "mir.png")
    S("video.effect.set", {"id": pic, "effect": m, "values": {"amount": 0.5}})
    frame(3.0, "mir50.png")
    d = off_average("mir50.png", "mir.png", "dry.png", 0.5)
    check("an effect at half its amount: half and half, no darker (%.2f levels)" % d, d < 2)
    S("video.effect.set", {"id": pic, "effect": m, "remove": True})

    b = S("video.effect.add", {"id": pic, "kind": "blur", "values": {"amount": 1.0}})["effect"]
    blurred = frame(3.0, "blur.png")
    check("a strong blur changes the frame", blurred != dry)
    br = S("video.effect.branch", {"id": pic, "effect": b})
    blk = br["effects"][0]
    check("a branch around a card: a 2-branch block, the card and an empty branch",
          blk["kind"] == "parallel" and len(blk["voices"]) == 2
          and [e["id"] for e in blk["voices"][0]["effects"]] == [b] and blk["voices"][1]["effects"] == [], str(blk))
    mixed = frame(3.0, "mix.png")
    check("the two branches mix: neither the blur nor the dry picture", mixed not in (blurred, dry))
    d = off_average("mix.png", "blur.png", "dry.png", 0.5)
    check("two branches at 0 dB: the average of the two, no darker (%.2f levels)" % d, d < 2)
    S("video.effect.voice", {"id": pic, "block": blk["id"], "voice": 1, "gain_db": -12.0})
    frame(3.0, "mix12.png")
    d = off_average("mix12.png", "blur.png", "dry.png", 1 / (1 + 10 ** (-12 / 20)))
    check("one branch at -12 dB: its share of the average (%.2f levels)" % d, d < 2)
    S("video.effect.voice", {"id": pic, "block": blk["id"], "voice": 1, "gain_db": 0.0})
    S("video.effect.voice", {"id": pic, "block": blk["id"], "voice": 1, "muted": True})
    check("the empty (dry) branch muted: the blur alone", frame(3.0, "mute1.png") == blurred)
    S("video.effect.voice", {"id": pic, "block": blk["id"], "voice": 0, "muted": True})
    check("every branch muted: the picture untouched", frame(3.0, "mute2.png") == dry)
    S("video.effect.voice", {"id": pic, "block": blk["id"], "voice": 0, "muted": False})
    S("video.effect.voice", {"id": pic, "block": blk["id"], "voice": 1, "muted": False})
    S("video.effect.voice", {"id": pic, "block": blk["id"], "voice": 1, "gain_db": -60.0})
    g = frame(3.0, "gain.png")
    check("a branch at -60 dB weighs almost nothing", g != mixed, "same as 0 dB")
    S("video.effect.voice", {"id": pic, "block": blk["id"], "voice": 1, "gain_db": 0.0})
    gl = S("video.effect.add", {"id": pic, "kind": "glitch", "block": blk["id"], "voice": 1})["effect"]
    e = effects(pic)
    check("an effect added into a branch", [x["id"] for x in e[0]["voices"][1]["effects"]] == [gl], str(e))
    S("video.effect.move", {"id": pic, "effects": [gl], "index": 1})
    e = effects(pic)
    check("moved out of the branch: the emptied branch stays", len(e) == 2 and len(e[0]["voices"]) == 2, str(e))
    try:
        S("video.effect.move", {"id": pic, "effects": [blk["id"]], "index": 0, "block": blk["id"], "voice": 1})
        inside = order() != [blk["id"], gl]
    except ObjekatError:
        inside = False
    check("a block never goes inside itself", not inside, str(effects(pic)))
    S("video.effect.voice", {"id": pic, "block": blk["id"], "voice": 1, "remove": True})
    e = effects(pic)
    check("a branch removed: the block folds back into the series", [x["id"] for x in e] == [b, gl], str(e))
    S("edit.undo"); idle()
    check("one undo brings the block back", effects(pic)[0]["kind"] == "parallel", str(effects(pic)))
    for e in effects(pic):
        S("video.effect.set", {"id": pic, "effect": e["id"], "remove": True})

    # ---- Every kind ----
    strong = {"blur": {"amount": 1.0}, "color": {"saturation": 0.0, "exposure": 0.8},
              "pixelate": {"amount": 1.0}, "threshold": {"amount": 1.0}, "mirror": {"amount": 1.0},
              "grain": {"amount": 1.0, "size": 0.5}}
    for kind, vals in strong.items():
        k = S("video.effect.add", {"id": pic, "kind": kind})["effect"]
        neutral = frame(3.0, "n_%s.png" % kind) == dry
        if kind in ("color",):
            check("%s: neutral by default" % kind, neutral)
        S("video.effect.set", {"id": pic, "effect": k, "values": vals})
        check("%s: changes the frame" % kind, frame(3.0, "k_%s.png" % kind) != dry)
        S("video.effect.set", {"id": pic, "effect": k, "values": {"amount": 0.0} if kind != "color"
                                else {"saturation": 0.5, "exposure": 0.5}})
        check("%s: amount 0 / neutral = dry" % kind, frame(3.0, "z_%s.png" % kind) == dry)
        S("video.effect.set", {"id": pic, "effect": k, "remove": True})
    # ---- Automation of a parameter ----
    bl = S("video.effect.add", {"id": pic, "kind": "blur", "values": {"amount": 0.0}})["effect"]
    pstart = 0.0   # the import laid the movie at 0
    ref = "video:%s:amount" % bl
    # 0 until 1.5 s into the object, then a full blur from 2.5 s on.
    S("automation.set_points", {"id": pic, "param": ref,
                                "points": [{"t": 1.5, "v": 0.0}, {"t": 2.5, "v": 1.0}]})
    lst = S("automation.list", {"id": pic})
    names = [l["param"] for l in lst.get("lanes", lst.get("automation", []))]
    check("the curve is listed under its name", ref in names, str(lst))
    early = frame(pstart + 1.0, "auto_early.png")
    late = frame(pstart + 3.0, "auto_late.png")
    S("automation.set_points", {"id": pic, "param": ref, "points": []})
    dry_early = frame(pstart + 1.0, "auto_dry_early.png")
    dry_late = frame(pstart + 3.0, "auto_dry_late.png")
    check("before the rise the curve holds 0: the dry picture", early == dry_early)
    check("after it, a full blur: the picture changes though the setting says 0", late != dry_late)
    S("automation.set_points", {"id": pic, "param": ref,
                                "points": [{"t": 1.5, "v": 0.0}, {"t": 2.5, "v": 1.0}]})
    S("video.effect.set", {"id": pic, "effect": bl, "remove": True})
    lst = S("automation.list", {"id": pic})
    names = [l["param"] for l in lst.get("lanes", lst.get("automation", []))]
    check("the effect removed: its curve goes with it", ref not in names, str(lst))
    S("edit.undo"); idle()
    lst = S("automation.list", {"id": pic})
    names = [l["param"] for l in lst.get("lanes", lst.get("automation", []))]
    check("one undo brings the effect AND its curve back", ref in names and len(effects(pic)) == 1, str(lst))
    saved_auto = (pic, ref)

    S("video.effect.add", {"id": grp, "values": STRONG})

    path = os.path.join(PROJ, "fx.objekat")
    S("project.save", {}); idle()
    S("project.open", {"path": path}); idle()
    e = effects(grp)
    check("saved and reopened: the group's glitch is still there", len(e) == 1 and e[0]["values"]["slices"] == 1.0, str(e))
    check("and still drawn", frame(3.0, "reopen.png") != dry)
    lst = S("automation.list", {"id": saved_auto[0]})
    names = [l["param"] for l in lst.get("lanes", lst.get("automation", []))]
    check("an image parameter's curve is saved and read back", saved_auto[1] in names, str(lst))

sys.exit(K.finish())
