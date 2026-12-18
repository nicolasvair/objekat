#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""The « Curves » and « LUT » image effects, read through `video.render_frame`.

    objekat.app/Contents/MacOS/objekat --headless --api --no-audio --no-recent --socket=/tmp/v.sock
    ./scenario_video_grading.py /tmp/v.sock /path/to/scratch

  * Curves: new = straight lines = the dry frame; a bent master changes it; amount 0 / disabled = dry;
    the points come back through `video.effect.list`; a bad channel is refused; one undo per set;
  * Curves only touch the picture: inverted, the letterbox of a square frame stays black;
  * the histogram (`video.effect.histogram`) is the picture ENTERING the effect: its own curve and the
    effects after it leave it, an effect before it changes it, a group's curves see the picture's effects;
  * LUT: a new one opens on a look and changes the frame; every built-in look changes it, and differently;
    amount 0 = dry; an identity .cube stays (almost) dry, an inverting one does not; a 1D .cube is read;
    a broken .cube is refused; an imported file is COPIED into luts/ and saved RELATIVE, read back after a
    reopen; the amount is automated like any knob.

Exit: 0 if every assertion passes, 1 otherwise.
"""
import json, shutil, os, struct, sys, zlib
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from video_scenario_common import *  # noqa

if len(sys.argv) < 3:
    print(__doc__); sys.exit(2)
SOCK, SCRATCH = sys.argv[1], sys.argv[2]
FX = make_fixtures(os.path.join(SCRATCH, "fx"))
K = Checker(); check = K.check
PROJ = os.path.join(SCRATCH, "grading_proj")
OUT = os.path.join(SCRATCH, "grading_frames")
CUBES = os.path.join(SCRATCH, "cubes")
os.makedirs(OUT, exist_ok=True); os.makedirs(CUBES, exist_ok=True)


def write_cube(name, n, f, one_d=False):
    p = os.path.join(CUBES, name)
    with open(p, "w") as fh:
        fh.write("# test\nTITLE \"%s\"\n" % name)
        if one_d:
            fh.write("LUT_1D_SIZE %d\n" % n)
            for i in range(n):
                x = i / (n - 1); r, g, b = f(x, x, x)
                fh.write("%.6f %.6f %.6f\n" % (r, g, b))
        else:
            fh.write("LUT_3D_SIZE %d\n" % n)
            for bi in range(n):
                for gi in range(n):
                    for ri in range(n):
                        r, g, b = f(ri / (n - 1), gi / (n - 1), bi / (n - 1))
                        fh.write("%.6f %.6f %.6f\n" % (r, g, b))
    return p


def png_pixels(data):
    """RGB(A) 8-bit non-interlaced PNG → (width, height, channels, bytes) — enough for our own frames."""
    pos, w, h, ct, idat = 8, 0, 0, 0, b""
    while pos < len(data):
        ln = struct.unpack(">I", data[pos:pos + 4])[0]; typ = data[pos + 4:pos + 8]
        body = data[pos + 8:pos + 8 + ln]; pos += 12 + ln
        if typ == b"IHDR": w, h, _, ct = struct.unpack(">IIBB", body[:10])
        elif typ == b"IDAT": idat += body
    ch = 4 if ct == 6 else 3
    raw = zlib.decompress(idat); stride = w * ch; out = bytearray(); prev = bytearray(stride); i = 0
    for _ in range(h):
        ft = raw[i]; i += 1; line = bytearray(raw[i:i + stride]); i += stride
        for x in range(stride):
            a = line[x - ch] if x >= ch else 0; b = prev[x]; c = prev[x - ch] if x >= ch else 0
            if ft == 1: line[x] = (line[x] + a) & 255
            elif ft == 2: line[x] = (line[x] + b) & 255
            elif ft == 3: line[x] = (line[x] + (a + b) // 2) & 255
            elif ft == 4:
                pa, pb, pc = abs(b - c), abs(a - c), abs(a + b - 2 * c)
                line[x] = (line[x] + (a if pa <= pb and pa <= pc else b if pb <= pc else c)) & 255
        out += line; prev = line
    return w, h, ch, bytes(out)


def mean_abs_diff(a, b):
    _, _, ch, pa = png_pixels(a); _, _, _, pb = png_pixels(b)
    n = 0; s = 0
    for i in range(0, min(len(pa), len(pb)), ch):
        for k in range(3):
            s += abs(pa[i + k] - pb[i + k]); n += 1
    return s / max(1, n)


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

    def refused(cmd, params):
        try:
            S(cmd, params); return False
        except ObjekatError:
            return True

    new_saved_project(c, PROJ, "grading")
    r = S("video.import", {"path": os.path.join(FX, "aac_mov.mov"), "start": 0.0, "lane": 0}); idle()
    grp, pic = r["id"], r["picture_id"]
    dry = frame(3.0, "dry.png")
    dry1 = frame(1.0, "dry1.png")

    # ---- Curves ----
    a = S("video.effect.add", {"id": pic, "kind": "curves"})
    cv = a["effect"]
    e = a["effects"][0]
    check("curves: added, the knob is the amount", e["kind"] == "curves" and list(e["values"]) == ["amount"], str(e))
    check("curves: four straight lines listed", sorted(e["curves"]) == ["blue", "green", "master", "red"]
          and e["curves"]["master"] == [[0.0, 0.0], [1.0, 1.0]], str(e))
    check("curves: straight lines = the dry frame", frame(3.0, "c_new.png") == dry)
    S("video.effect.set", {"id": pic, "effect": cv, "curves": {"master": [[0, 0], [0.25, 0.1], [0.75, 0.9], [1, 1]]}})
    bent = frame(3.0, "c_s.png")
    check("curves: an S on the master changes the frame", bent != dry)
    e = effects(pic)[0]
    check("curves: the points come back", e["curves"]["master"][1] == [0.25, 0.1], str(e["curves"]))
    S("video.effect.set", {"id": pic, "effect": cv, "curves": {"red": [{"x": 0, "y": 0.3}, {"x": 1, "y": 1}]}})
    redder = frame(3.0, "c_red.png")
    check("curves: a channel curve adds to the master", redder not in (bent, dry))
    S("edit.undo"); idle()
    check("curves: one undo takes the red curve back", frame(3.0, "c_undo.png") == bent)
    check("curves: a bad channel is refused", refused("video.effect.set", {"id": pic, "effect": cv, "curves": {"alpha": [[0, 0]]}}))
    S("video.effect.set", {"id": pic, "effect": cv, "values": {"amount": 0.0}})
    check("curves: amount 0 = dry", frame(3.0, "c_zero.png") == dry)
    S("video.effect.set", {"id": pic, "effect": cv, "values": {"amount": 1.0}, "enabled": False})
    check("curves: disabled = dry", frame(3.0, "c_off.png") == dry)
    S("video.effect.set", {"id": pic, "effect": cv, "remove": True})

    # ---- Curves: only the picture, never the black around it (retours 2026-12-12) ----
    def square(name):
        p = os.path.join(OUT, name)
        S("video.render_frame", {"time": 3.0, "path": p, "width": 320, "height": 320})
        with open(p, "rb") as fh:
            return png_pixels(fh.read())
    w, h, ch, sq_dry = square("sq_dry.png")
    a = S("video.effect.add", {"id": pic, "kind": "curves", "curves": {"master": [[0, 1], [1, 0]]}})
    inv_fx = a["effect"]
    _, _, _, sq_inv = square("sq_inv.png")
    def px(buf, x, y):
        i = (y * w + x) * ch
        return tuple(buf[i:i + 3])
    corners = [px(sq_inv, x, y) for x, y in ((0, 0), (w - 1, 0), (0, h - 1), (w - 1, h - 1), (w // 2, 2), (w // 2, h - 3))]
    check("curves inverted: the letterbox stays black %s" % (corners,), all(max(c) <= 2 for c in corners))
    check("curves inverted: the picture itself is inverted",
          abs(sum(px(sq_inv, w // 2, h // 2)) - (765 - sum(px(sq_dry, w // 2, h // 2)))) <= 30,
          "%s vs %s" % (px(sq_inv, w // 2, h // 2), px(sq_dry, w // 2, h // 2)))
    S("video.effect.set", {"id": pic, "effect": inv_fx, "values": {"amount": 0.5}})
    _, _, _, sq_half = square("sq_half.png")
    check("curves half mix: the letterbox stays black", max(px(sq_half, 0, 0)) <= 2, str(px(sq_half, 0, 0)))
    S("video.effect.set", {"id": pic, "effect": inv_fx, "values": {"amount": 1.0}})

    # ---- Histogram: the picture ENTERING the effect ----
    def histo(fx, oid=None, t=3.0):
        return S("video.effect.histogram", {"id": oid or pic, "effect": fx, "time": t})
    hi = histo(inv_fx)
    bins = hi.get("bins") or []
    check("histogram: 256 bins summing to 1", len(bins) == 256 and abs(sum(bins) - 1) < 1e-6, str(hi)[:200])
    S("video.effect.set", {"id": pic, "effect": inv_fx, "curves": {"master": [[0, 0], [1, 1]]}})
    check("histogram: the effect's own curve does not change it", histo(inv_fx)["bins"] == bins)
    S("video.effect.set", {"id": pic, "effect": inv_fx, "curves": {"master": [[0, 1], [1, 0]]}})
    after = S("video.effect.add", {"id": pic, "kind": "lut"})["effect"]
    S("video.effect.set", {"id": pic, "effect": after, "lut": "blackWhite"})
    check("histogram: an effect AFTER it does not change it", histo(inv_fx)["bins"] == bins)
    before = S("video.effect.add", {"id": pic, "kind": "lut", "index": 0})["effect"]
    S("video.effect.set", {"id": pic, "effect": before, "lut": "contrast"})
    hb = histo(inv_fx)["bins"]
    check("histogram: an effect BEFORE it changes it", hb != bins)
    mean = lambda b: sum(i * v for i, v in enumerate(b))
    S("video.effect.set", {"id": pic, "effect": before, "remove": True})
    S("video.effect.set", {"id": pic, "effect": after, "remove": True})
    check("histogram: back as it was", histo(inv_fx)["bins"] == bins)
    gfx = S("video.effect.add", {"id": grp, "kind": "curves"})["effect"]
    check("histogram: a group's curves see the picture after ITS effects (the inverted one)",
          abs(mean(histo(gfx, grp)["bins"]) - (255 - mean(bins))) < 3,
          "%.1f vs %.1f" % (mean(histo(gfx, grp)["bins"]), 255 - mean(bins)))
    S("video.effect.set", {"id": grp, "effect": gfx, "remove": True})
    check("histogram: nothing at that instant → no bins", histo(inv_fx, t=500.0)["layers"] == 0)
    check("histogram: an unknown effect is refused",
          refused("video.effect.histogram", {"id": pic, "effect": "00000000-0000-0000-0000-000000000000"}))
    S("video.effect.set", {"id": pic, "effect": inv_fx, "remove": True})

    # ---- LUT: the looks ----
    looks = S("video.effect.luts")["looks"]
    check("luts: eight looks offered", len(looks) == 8 and "tealOrange" in looks and "blackWhite" in looks, str(looks))
    a = S("video.effect.add", {"id": pic, "kind": "lut"})
    lu = a["effect"]
    e = a["effects"][0]
    check("lut: opens on a look", e["lut"]["builtin"] == looks[0] and e["lut"]["path"] is None, str(e))
    frames = {}
    for look in looks:
        S("video.effect.set", {"id": pic, "effect": lu, "lut": look})
        frames[look] = frame(3.0, "l_%s.png" % look)
        check("lut %s: changes the frame" % look, frames[look] != dry)
    check("lut: every look draws differently", len(set(frames.values())) == len(looks))
    S("edit.undo"); idle()
    check("lut: one undo goes back to the previous look",
          effects(pic)[0]["lut"]["builtin"] == looks[-2], str(effects(pic)[0]))
    S("video.effect.set", {"id": pic, "effect": lu, "values": {"amount": 0.0}})
    check("lut: amount 0 = dry", frame(3.0, "l_zero.png") == dry)
    S("video.effect.set", {"id": pic, "effect": lu, "values": {"amount": 0.5}, "lut": "blackWhite"})
    half = frame(3.0, "l_half.png")
    check("lut: half amount, between the dry and the look", half not in (dry, frames["blackWhite"]))
    check("lut: an unknown name is refused", refused("video.effect.set", {"id": pic, "effect": lu, "lut": "nope"}))

    # ---- LUT: .cube files ----
    S("video.effect.set", {"id": pic, "effect": lu, "values": {"amount": 1.0}})
    ident = write_cube("identity.cube", 17, lambda r, g, b: (r, g, b))
    S("video.effect.set", {"id": pic, "effect": lu, "lut": ident})
    e = effects(pic)[0]
    copied = os.path.join(PROJ, "luts", "identity.cube")
    check("cube: copied into the project's luts/", os.path.isfile(copied)
          and os.path.realpath(e["lut"]["path"]) == os.path.realpath(copied), str(e["lut"]))
    d = mean_abs_diff(frame(3.0, "cube_id.png"), dry)
    check("cube: an identity table leaves the frame (almost) dry (mean diff %.2f/255)" % d, d < 1.5)
    inv = write_cube("invert.cube", 9, lambda r, g, b: (1 - r, 1 - g, 1 - b))
    S("video.effect.set", {"id": pic, "effect": lu, "lut": inv})
    d = mean_abs_diff(frame(3.0, "cube_inv.png"), dry)
    check("cube: an inverting table changes it a lot (mean diff %.1f/255)" % d, d > 20)
    one = write_cube("dark1d.cube", 16, lambda r, g, b: (r * 0.5, g * 0.5, b * 0.5), one_d=True)
    S("video.effect.set", {"id": pic, "effect": lu, "lut": one})
    d = mean_abs_diff(frame(3.0, "cube_1d.png"), dry)
    check("cube: a 1D table is read (mean diff %.1f/255)" % d, d > 5)
    bad = os.path.join(CUBES, "broken.cube")
    with open(bad, "w") as fh:
        fh.write("LUT_3D_SIZE 4\n0 0 0\n")
    check("cube: a broken file is refused", refused("video.effect.set", {"id": pic, "effect": lu, "lut": bad}))
    check("cube: and not copied", not os.path.exists(os.path.join(PROJ, "luts", "broken.cube")))
    # Same name, other content: a numbered copy, the first one untouched.
    other = os.path.join(SCRATCH, "other"); os.makedirs(other, exist_ok=True)
    clash = os.path.join(other, "identity.cube")
    with open(inv) as src, open(clash, "w") as dst:
        dst.write(src.read())
    S("video.effect.set", {"id": pic, "effect": lu, "lut": clash})
    e = effects(pic)[0]
    check("cube: a name clash gets a numbered copy",
          os.path.realpath(e["lut"]["path"]) == os.path.realpath(os.path.join(PROJ, "luts", "identity 2.cube")), str(e["lut"]))
    S("video.effect.set", {"id": pic, "effect": lu, "lut": inv})
    inverted = frame(3.0, "cube_inv2.png")
    _, _, _, sq_lut = square("sq_lut_inv.png")
    check("cube inverting: the letterbox stays black", max(px(sq_lut, 0, 0)) <= 2 and max(px(sq_lut, w // 2, 2)) <= 2,
          str(px(sq_lut, 0, 0)))

    # ---- Automation of the amount ----
    ref = "video:%s:amount" % lu
    S("automation.set_points", {"id": pic, "param": ref, "points": [{"t": 1.5, "v": 0.0}, {"t": 2.5, "v": 1.0}]})
    check("automation: before the rise the LUT is not there", frame(1.0, "a_early.png") == dry1)
    check("automation: after it, the LUT is full", frame(3.0, "a_late.png") == inverted)
    S("automation.set_points", {"id": pic, "param": ref, "points": [{"t": 1.5, "v": 0.0}, {"t": 2.0, "v": 0.0}]})
    flat0 = frame(3.0, "a_flat0.png")
    check("automation: a curve at 0 rules the knob (dry though the knob says 1)", flat0 == dry)
    S("automation.set_points", {"id": pic, "param": ref, "points": []})

    # ---- Saved, relative, read back ----
    S("video.effect.add", {"id": grp, "kind": "curves", "curves": {"blue": [[0, 0.2], [1, 1]]}})
    path = os.path.join(PROJ, "grading.objekat")
    S("project.save", {}); idle()
    with open(path) as fh:
        doc = json.load(fh)
    def find_lut(items):
        for it in items:
            for fx in it.get("videoEffects", []):
                if fx.get("kind") == "lut":
                    return fx.get("lut")
            k = it.get("kind", {})
            got = find_lut(k.get("children", []) if isinstance(k, dict) else [])
            if got: return got
        return None
    saved = find_lut(doc.get("items", []))
    check("saved: the .cube path is RELATIVE to the project", saved == {"path": "luts/invert.cube"}, str(saved))
    check("saved: format 53", doc.get("version") == 53, str(doc.get("version")))
    S("project.open", {"path": path}); idle()
    e = effects(pic)[0]
    check("reopened: the path is absolute again",
          os.path.realpath(e["lut"]["path"] or "") == os.path.realpath(os.path.join(PROJ, "luts", "invert.cube")), str(e["lut"]))
    g = effects(grp)[0]
    check("reopened: the group's curves are back", g["curves"]["blue"] == [[0.0, 0.2], [1.0, 1.0]], str(g))
    S("video.effect.set", {"id": grp, "effect": g["id"], "remove": True})
    check("reopened: the LUT still draws", frame(3.0, "reopen.png") == inverted)

    # ---- Save a copy with its files: the video and the .cube travel ----
    COPY = os.path.join(SCRATCH, "grading_copy")
    shutil.rmtree(COPY, ignore_errors=True)
    rep = S("project.save_copy", {"path": COPY}); idle()
    check("copy: no error", not rep.get("errors"), str(rep))
    check("copy: the .cube is in luts/", os.path.isfile(os.path.join(COPY, "luts", "invert.cube")),
          str(os.listdir(COPY)))
    src = os.listdir(os.path.join(COPY, "samples", "sources"))
    check("copy: the video is in samples/sources/", "aac_mov.mov" in src, str(src))
    with open(os.path.join(COPY, "grading_copy.objekat")) as fh:
        cdoc = json.load(fh)
    check("copy: its .cube path is relative", find_lut(cdoc.get("items", [])) == {"path": "luts/invert.cube"},
          str(find_lut(cdoc.get("items", []))))

sys.exit(K.finish())
