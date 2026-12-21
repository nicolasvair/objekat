#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""The « Vignette » image effect, read through `video.render_frame`.

    objekat.app/Contents/MacOS/objekat --headless --api --no-audio --no-recent --socket=/tmp/v.sock
    ./scenario_video_vignette.py /tmp/v.sock /path/to/scratch

  * neutral (light 0.5, blur 0) and size 0 = the dry frame; disabled = dry;
  * under 0.5 the corners darken, over it they whiten; the centre and the middle of the edges keep;
  * size reaches further in, softness changes the ramp; blur softens the corners only;
  * the letterbox of a square frame stays black; automation, undo, save and reopen.

Exit: 0 if every assertion passes, 1 otherwise.
"""
import json, os, struct, sys, zlib
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from video_scenario_common import *  # noqa

if len(sys.argv) < 3:
    print(__doc__); sys.exit(2)
SOCK, SCRATCH = sys.argv[1], sys.argv[2]
FX = make_fixtures(os.path.join(SCRATCH, "fx"))
K = Checker(); check = K.check
PROJ = os.path.join(SCRATCH, "vignette_proj")
OUT = os.path.join(SCRATCH, "vignette_frames")
os.makedirs(OUT, exist_ok=True)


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


with ObjekatClient(SOCK) as c:
    S = c.send

    def idle():
        S("wait_idle", {"timeout_ms": 5000})

    def frame(t, name, w=320, h=180):
        p = os.path.join(OUT, name)
        S("video.render_frame", {"time": t, "path": p, "width": w, "height": h})
        with open(p, "rb") as fh:
            return png_pixels(fh.read())

    new_saved_project(c, PROJ, "vignette")
    r = S("video.import", {"path": os.path.join(FX, "aac_mov.mov"), "start": 0.0, "lane": 0}); idle()
    pic = r["picture_id"]
    dry = frame(3.0, "dry.png")
    W, H = dry[0], dry[1]

    # The picture's own box inside the frame (a letterbox is pure black).
    lit = [(x, y) for y in range(H) for x in range(W) if max(dry[3][(y * W + x) * dry[2]:(y * W + x) * dry[2] + 3]) > 8]
    x0, x1 = min(p[0] for p in lit), max(p[0] for p in lit)
    y0, y1 = min(p[1] for p in lit), max(p[1] for p in lit)
    pw, ph = x1 - x0 + 1, y1 - y0 + 1
    BW, BH = pw // 8, ph // 8
    print("picture box", x0, y0, pw, ph)

    def box(buf, x, y, bw=BW, bh=BH):
        w, _, ch, p = buf
        return [p[((y + j) * w + x + i) * ch + k] for j in range(bh) for i in range(bw) for k in range(3)]
    CORNERS = [(x0 + 1, y0 + 1), (x1 - BW, y0 + 1), (x0 + 1, y1 - BH), (x1 - BW, y1 - BH)]

    def corners(buf):
        v = [n for x, y in CORNERS for n in box(buf, x, y)]
        return sum(v) / len(v)

    def centre(buf):
        return box(buf, x0 + pw // 2 - BW, y0 + ph // 2 - BH, 2 * BW, 2 * BH)

    def edges(buf):
        return (box(buf, x0 + pw // 2 - 2, y0 + 3, 4, 4) + box(buf, x0 + pw // 2 - 2, y1 - 6, 4, 4)
                + box(buf, x0 + 3, y0 + ph // 2 - 2, 4, 4) + box(buf, x1 - 6, y0 + ph // 2 - 2, 4, 4))

    def far(a, b):
        return max(abs(i - j) for i, j in zip(a, b))

    def whole(buf):
        return sum(box(buf, x0, y0, pw, ph))

    a = S("video.effect.add", {"id": pic, "kind": "vignette"})
    fx = a["effect"]
    e = a["effects"][0]
    check("added: four knobs", e["kind"] == "vignette" and sorted(e["values"]) == ["blur", "light", "size", "softness"], str(e))

    def set_(name, **values):
        S("video.effect.set", {"id": pic, "effect": fx, "values": values}); idle()
        return frame(3.0, name + ".png")

    dark = frame(3.0, "default.png")
    check("default: corners darker (%.1f -> %.1f)" % (corners(dry), corners(dark)), corners(dark) < corners(dry) * 0.95)
    check("default: centre untouched", far(centre(dark), centre(dry)) <= 1, str(far(centre(dark), centre(dry))))
    check("default: middle of the edges barely touched", far(edges(dark), edges(dry)) <= 6, str(far(edges(dark), edges(dry))))
    black = set_("black", light=0.0)
    check("light 0: darker still (%.1f)" % corners(black), corners(black) < corners(dark))
    white = set_("white", light=1.0)
    check("light 1: corners whiter (%.1f)" % corners(white), corners(white) > corners(dry) + 10)
    check("light 1: centre untouched", far(centre(white), centre(dry)) <= 1)
    check("neutral light, no blur = dry", set_("neutral", light=0.5, blur=0.0)[3] == dry[3])
    check("size 0 = dry", set_("size0", light=0.0, size=0.0, blur=1.0)[3] == dry[3])

    small = set_("small", size=0.3, blur=0.0)
    big = set_("big", size=0.9)
    check("size: reaches further in", whole(big) < whole(small))
    hard = set_("hard", size=0.4, softness=0.0)
    soft = set_("soft", softness=1.0)
    check("softness: changes the ramp (a hard one is darker)", whole(hard) < whole(soft))

    def detail(buf, x, y):
        v = box(buf, x, y)
        row = BW * 3
        return sum(abs(v[i] - v[i - 3]) for i in range(3, len(v)) if i % row >= 3)
    blurred = set_("blur", light=0.5, softness=0.3, size=0.6, blur=1.0)
    d0 = sum(detail(dry, x, y) for x, y in CORNERS); d1 = sum(detail(blurred, x, y) for x, y in CORNERS)
    check("blur: less detail in the corners (%d -> %d)" % (d0, d1), d1 < d0 * 0.8)
    check("blur: centre untouched", far(centre(blurred), centre(dry)) <= 1, str(far(centre(blurred), centre(dry))))

    set_("lb", light=1.0, blur=0.5, size=1.0, softness=0.0)
    sq = frame(3.0, "square.png", 320, 320)
    bars = [tuple(sq[3][(y * 320 + x) * sq[2]:(y * 320 + x) * sq[2] + 3])
            for x, y in ((0, 0), (319, 0), (0, 319), (319, 319), (160, 2), (160, 317))]
    check("letterbox stays black %s" % (bars,), all(max(b) <= 2 for b in bars))

    S("video.effect.set", {"id": pic, "effect": fx, "enabled": False}); idle()
    check("disabled = dry", frame(3.0, "off.png")[3] == dry[3])
    S("video.effect.set", {"id": pic, "effect": fx, "enabled": True}); idle()

    set_("base", light=0.0, size=0.4, softness=0.5, blur=0.0)
    ref = "video:%s:light" % fx
    S("automation.set_points", {"id": pic, "param": ref, "points": [{"t": 1.0, "v": 0.5}, {"t": 2.0, "v": 0.5}]}); idle()
    check("automation: a curve at neutral rules the knob", frame(3.0, "auto.png")[3] == dry[3])
    S("automation.set_points", {"id": pic, "param": ref, "points": []}); idle()
    check("automation removed: the knob rules again", corners(frame(3.0, "auto_off.png")) < corners(dry))

    set_("white2", light=1.0)
    S("edit.undo"); idle()
    check("undo takes the last setting back", corners(frame(3.0, "undo.png")) < corners(dry))

    before = frame(3.0, "saved.png")[3]
    path = os.path.join(PROJ, "vignette.objekat")
    S("project.save", {}); idle()
    with open(path) as fh:
        doc = json.load(fh)
    check("saved: format 55", doc.get("version") == 55, str(doc.get("version")))
    S("project.open", {"path": path}); idle()
    e = S("video.effect.list", {"id": pic})["effects"][0]
    check("reopened: the vignette is back", e["kind"] == "vignette", str(e))
    check("reopened: same picture", frame(3.0, "reopen.png")[3] == before)

sys.exit(K.finish())
