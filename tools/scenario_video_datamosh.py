#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""The « Datamosh » image effect, read through `video.render_frame`.

    objekat.app/Contents/MacOS/objekat --headless --api --no-audio --no-recent --socket=/tmp/m.sock
    ./scenario_video_datamosh.py /tmp/m.sock /path/to/scratch

The two films it builds move by a known number of pixels (@see make_mosh_fixtures.swift).
Exit: 0 if every assertion passes, 1 otherwise.
"""
import json, math, os, struct, subprocess, sys, wave
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from video_scenario_common import *  # noqa

if len(sys.argv) < 3:
    print(__doc__); sys.exit(2)
SOCK, SCRATCH = sys.argv[1], sys.argv[2]
FX = os.path.join(SCRATCH, "mosh_fx"); OUT = os.path.join(SCRATCH, "mosh_frames"); PROJ = os.path.join(SCRATCH, "mosh_proj")
os.makedirs(FX, exist_ok=True); os.makedirs(OUT, exist_ok=True)
if not os.path.exists(os.path.join(FX, "pan.mov")):
    exe = os.path.join(SCRATCH, "gen_mosh")
    subprocess.run(["swiftc", "-O", os.path.join(HERE, "make_mosh_fixtures.swift"), "-o", exe], check=True)
    subprocess.run([exe, FX], check=True)
SLIDE, PAN = os.path.join(FX, "slide.mov"), os.path.join(FX, "pan.mov")
K = Checker(); check = K.check
KEEP = dict(amount=1.0, motion=0.5, trail=0.0, blocks=0.0, noise=0.0)


class Img:
    def __init__(self, path):
        self.w, self.h, self.b, self.rows = read_png(path)

    def px(self, x, y):
        return self.rows[y][x * self.b:x * self.b + 3]

    def mean(self, step=4):
        n, t = 0, [0, 0, 0]
        for y in range(0, self.h, step):
            for x in range(0, self.w, step):
                p = self.px(x, y); n += 1
                for k in range(3): t[k] += p[k]
        return [v / n for v in t]

    def green(self, step=2):
        """Centre of the green square, and how many samples it covers."""
        xs = [x for y in range(0, self.h, step) for x in range(0, self.w, step)
              if (lambda p: p[1] > p[0] + 25 and p[1] > p[2] + 25)(self.px(x, y))]
        return (sum(xs) / len(xs) if xs else -1), len(xs)


def diff(a, b, step=3):
    """(mean, max) difference of the channels."""
    t = n = m = 0
    for y in range(0, a.h, step):
        for x in range(0, a.w, step):
            for i, j in zip(a.px(x, y), b.px(x, y)):
                d = abs(i - j); t += d; n += 1; m = max(m, d)
    return t / n, m


def coarse(a, b, side=8):
    """Mean difference of the 8 x 8 averages: what a compression leaves alone."""
    def means(im):
        return [sum(im.rows[y + j][(x + i) * im.b + k] for j in range(0, side, 2) for i in range(0, side, 2)) / 16
                for y in range(0, im.h - side + 1, side) for x in range(0, im.w - side + 1, side) for k in range(3)]
    ma, mb = means(a), means(b)
    return sum(abs(i - j) for i, j in zip(ma, mb)) / len(ma)


with ObjekatClient(SOCK) as c:
    S = c.send

    def idle():
        S("wait_idle", {"timeout_ms": 10000})

    def frame(t, name, w=640, h=360):
        p = os.path.join(OUT, name + ".png")
        S("video.render_frame", {"time": t, "path": p, "width": w, "height": h})
        return Img(p)

    def add(owner, reset=None, **values):
        p = {"id": owner, "kind": "datamosh", "values": dict(KEEP, **values)}
        if reset: p["reset"] = reset
        r = S("video.effect.add", p); idle()
        return r["effect"]

    def set_(owner, fx, reset=None, **values):
        p = {"id": owner, "effect": fx, "values": values}
        if reset: p["reset"] = reset
        S("video.effect.set", p); idle()

    def film(path, start, lane=0):
        r = S("video.import", {"path": path, "start": start, "lane": lane}); idle()
        return r["picture_id"]

    path = new_saved_project(c, PROJ, "mosh")
    a = film(SLIDE, 0.0)
    dry0, dry1, dry25 = frame(0.01, "dry0"), frame(1.01, "dry1"), frame(2.5, "dry25")

    # --- the knobs
    r = S("video.effect.add", {"id": a, "kind": "datamosh"}); fx = r["effect"]; e = r["effects"][0]
    check("added: five knobs, never", sorted(e["values"]) == ["amount", "blocks", "motion", "noise", "trail"]
          and e["reset"] == "never", str(e))
    frame(1.51, "defaults")
    set_(a, fx, **dict(KEEP, amount=0.0))
    # The stills of a datamosh are read by the export's reader, the others by the player: their colours differ a
    # little on sharp edges. The references below are read as the moshed frames are.
    d = diff(frame(1.01, "zero"), dry1)[0]
    check("mosh 0 = the dry frame, but for the decoder (%.2f)" % d, d < 2)
    dry0, dry1, dry25 = frame(0.01, "zero0"), frame(1.01, "zero1"), frame(2.5, "zero25")
    set_(a, fx, **KEEP)
    first = frame(0.01, "first")
    check("the first frame is clean", diff(first, dry0)[1] <= 2, str(diff(first, dry0)))
    set_(a, fx, motion=0.0)
    d = diff(frame(1.01, "still"), dry0)
    check("motion 0, mosh 1: the picture is frozen", d[1] <= 2, str(d))
    set_(a, fx, motion=0.5)
    x0, n0 = dry0.green(); x1, _ = dry1.green()
    moved = frame(1.01, "moved"); xm, nm = moved.green()
    check("the movement is followed: %.1f px for %.1f" % (xm - x0, x1 - x0), abs((xm - x0) - (x1 - x0)) < 10)
    check("the square holds together (%d for %d samples)" % (nm, n0), 0.7 < nm / n0 < 1.4)
    set_(a, fx, motion=0.65)
    x2, _ = frame(1.01, "stronger").green()
    check("motion above the centre: further (%.1f)" % (x2 - x0), x2 > xm + 15)
    set_(a, fx, motion=0.5)
    stop, later = frame(2.05, "stopA"), frame(2.8, "stopB")
    check("no trail: it stops with the picture", diff(stop, later)[0] < 0.5, str(diff(stop, later)))
    set_(a, fx, trail=0.8)
    stop, later = frame(2.05, "trailA"), frame(2.8, "trailB")
    check("trail: it runs on", diff(stop, later)[0] > 2, str(diff(stop, later)))
    set_(a, fx, trail=0.0, noise=1.0, blocks=0.5)
    n1, n2 = frame(1.01, "noiseA"), frame(1.01, "noiseB")
    check("noise: another picture, the same every time", diff(n1, moved)[0] > 1 and diff(n1, n2) == (0, 0), str((diff(n1, moved), diff(n1, n2))))
    set_(a, fx, noise=0.0, blocks=0.0, amount=0.3)
    d = diff(frame(1.01, "low"), dry1)[0]
    check("mosh 0.3: near the clean picture (%.2f)" % d, d < diff(moved, dry1)[0] + 1)

    # --- automation: 0, then 1
    set_(a, fx, **KEEP)
    ref = "video:%s:amount" % fx
    S("automation.set_points", {"id": a, "param": ref, "points": [
        {"t": 0.0, "v": 0.0}, {"t": 1.0, "v": 0.0}, {"t": 1.001, "v": 1.0}, {"t": 2.0, "v": 1.0}, {"t": 2.001, "v": 0.0}]}); idle()
    check("curve at 0: dry", diff(frame(0.8, "au0"), frame_dry := frame(0.8, "au0b"))[1] == 0)
    set_(a, fx, motion=0.0)
    d1, d2 = frame(1.05, "au1"), frame(1.9, "au2")
    check("curve up to 1: held from there", diff(d1, d2)[1] <= 2 and diff(d1, dry1)[0] < 3, str((diff(d1, d2), diff(d1, dry1))))
    check("curve back to 0: dry again", diff(frame(2.5, "au3"), dry25) == (0, 0))
    S("automation.set_points", {"id": a, "param": ref, "points": []}); idle()

    # --- the musical returns
    for bpm in (120, 97):
        S("project.set_tempo", {"bpm": bpm}); idle()
        for reset, beats in (("beat", 1), ("bar", 4)):
            t = beats * 60.0 / bpm
            if t > 2.6: continue
            set_(a, fx, reset=reset, motion=0.0)
            held, back = frame(t - 0.03, "r1"), frame(t + 0.004, "r2")
            set_(a, fx, amount=0.0)
            clean = frame(t + 0.004, "r3")
            set_(a, fx, amount=1.0)
            check("%s at %d bpm: clean at %.3f s, held before" % (reset, bpm, t),
                  diff(back, clean)[1] <= 2 and diff(held, clean)[0] > 0.3, str((diff(back, clean), diff(held, clean))))
    S("project.set_tempo", {"bpm": 120}); idle()

    # --- save, reopen, undo
    set_(a, fx, reset="bars4", motion=0.6, noise=0.4)
    before = frame(1.51, "saved")
    S("project.save", {}); idle()
    doc = json.load(open(path))
    check("saved: format 56", doc.get("version") == 56, str(doc.get("version")))
    S("project.open", {"path": path}); idle()
    e = S("video.effect.list", {"id": a})["effects"][0]
    check("reopened: settings and return", e["kind"] == "datamosh" and e["reset"] == "bars4" and abs(e["values"]["motion"] - 0.6) < 1e-6, str(e))
    check("reopened: same picture", diff(frame(1.51, "reopened"), before) == (0, 0))
    S("video.effect.set", {"id": a, "effect": fx, "reset": "beat"}); idle(); S("edit.undo"); idle()
    check("undo takes the return back", S("video.effect.list", {"id": a})["effects"][0]["reset"] == "bars4")
    try:
        S("video.effect.set", {"id": a, "effect": fx, "reset": "sometimes"}); bad = False
    except ObjekatError:
        bad = True
    check("an unknown return is refused", bad)

    # --- two in a row, then one in a branch
    set_(a, fx, reset="never", **KEEP)
    fx2 = add(a)
    x3, _ = frame(1.01, "two").green()
    check("two in a row: both displace (%.1f)" % (x3 - x0), abs((x3 - x0) - (x1 - x0)) < 25)
    S("video.effect.set", {"id": a, "effect": fx2, "remove": True}); idle()
    S("video.effect.branch", {"id": a, "effect": fx}); idle()
    half = frame(1.01, "branch")
    set_(a, fx, amount=0.0)
    d = diff(half, frame(1.01, "branch0"))
    check("in a parallel block: its share shows", d[0] > 0.3, str(d))

    # --- a group: one picture into the next
    new_saved_project(c, os.path.join(SCRATCH, "mosh_group"), "g")
    a, b = film(SLIDE, 0.0), film(PAN, 3.0)
    g = S("group.create", {"ids": [a, b]})["id"]; idle()
    fx = add(g, amount=0.0)
    set_(g, fx, amount=1.0)
    melt = frame(3.5, "g_never"); m = melt.mean()
    check("never: the second film moves the pixels of the first (%s)" % [round(v) for v in m], m[0] > m[2] + 20)
    check("... and they do move", diff(melt, frame(3.02, "g_never0"))[0] > 3)
    set_(g, fx, reset="cut", motion=0.0)
    d1, d2 = frame(3.004, "g_cut1"), frame(3.9, "g_cut2")
    check("cut: the second film starts clean, then holds", d1.mean()[2] > d1.mean()[0] + 50 and diff(d1, d2)[1] <= 2, str(diff(d1, d2)))
    set_(g, fx, amount=0.0)
    check("... of the second film alone", diff(d1, frame(3.004, "g_dry0"))[1] <= 2)

    # --- export: a part of it is the same as the whole
    set_(g, fx, reset="never", **dict(KEEP, amount=0.85, noise=0.3, trail=0.3, blocks=0.8))   # large blocks: H.264 keeps them
    outs = {}
    tone = os.path.join(FX, "tone.wav")
    with wave.open(tone, "wb") as f:
        f.setnchannels(1); f.setsampwidth(2); f.setframerate(48000)
        f.writeframes(b"".join(struct.pack("<h", int(3000 * math.sin(i * 0.05))) for i in range(48000 * 6)))
    S("object.add", {"path": tone, "start": 0.0, "lane": 5}); idle()
    for name, lo, hi in (("whole", 0.0, 5.0), ("part", 3.5, 5.0)):
        p = os.path.join(OUT, name + ".mp4")
        if os.path.exists(p): os.remove(p)
        job = S("export.run", {"path": p, "format": "mp4", "sample_rate": 48000, "start": lo, "end": hi})
        res = S("job.wait", {"id": job["job_id"], "timeout_ms": 60000})
        outs[name] = p
        check("export %s written" % name, os.path.exists(p), str(res))
    still = frame(4.01, "exp_ref")
    new_saved_project(c, os.path.join(SCRATCH, "mosh_check"), "c")
    film(outs["whole"], 0.0, 0); w = frame(4.01, "exp_whole")
    new_saved_project(c, os.path.join(SCRATCH, "mosh_check2"), "c")
    film(outs["part"], 0.0, 0); q = frame(0.51, "exp_part")
    other = frame(0.31, "exp_other")          # the control: the same export, 6 frames earlier
    a, b, far = coarse(still, w), coarse(w, q), coarse(w, other)
    check("the still and the export agree (%.1f, control %.1f)" % (a, far), a < far / 3)
    check("the part and the whole agree (%.1f, control %.1f)" % (b, far), b < far / 3)

sys.exit(K.finish())
