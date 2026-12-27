#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""One clip carries a loop, a reversal and a speed curve all at once (M-GRP-10): the 8 combinations, 10 laps, then the gestures.
What the file SAYS is worked out here, from the points of the curve and the bounds of the loop, never read from the app; what the
export HOLDS is compared with it, sample by sample. The matter names its own place: its pitch climbs all along the file, so a
place wrong by one sample shows. With no speed in play the matter is a noise as well. Both engines read a clip through a filter that
rings over some thirty samples of FILE around a jump: 48 of them are left out on each side of a lap's seam (96 for a consolidated clip, read twice,
and at the file's own bare ends), nothing else.

    ./scenario_loop_reverse_speed.py /path/to/objekat.app [combos|edges|bounds|cut|...]      (ENGINE=rust for the other engine)

Exit: 0 if every assertion passes.
"""
import atexit, json, os, random, shutil, subprocess, sys, tempfile, time, wave

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient, ObjekatError

APP, WANT = sys.argv[1], sys.argv[2:]
BIN = os.path.join(APP, "Contents", "MacOS", "objekat")
SR, ko, serial = 48000, 0, 0
WORK = tempfile.mkdtemp(prefix="objlrs-")
SEC = 8
_f = np.fft.rfft(np.random.RandomState(11).uniform(-0.25, 0.25, SEC * SR))
_f[18000 * SEC:] = 0                                     # nothing above 18 kHz: the engines' own reading filter starts higher
NOISE = np.fft.irfft(_f, SEC * SR)
CURVE = [(0, 0), (2, 6), (5, -4), (9, 3)]                # semitones, seconds of the clip
S0, LEN = 1.0, 5.0                                       # the clip as laid: 5 s of file, entered 0.5 s in, at 1.0 s


def check(label, cond, detail=""):
    global ko
    print("%s %s%s" % ("ok   " if cond else "FAIL ", label, "" if cond else "   " + str(detail)[:600]), flush=True)
    ko += not cond
    return cond


def app(*more):
    global serial
    serial += 1
    sock = "/tmp/objl%d-%d.sock" % (os.getpid(), serial)
    p = subprocess.Popen([BIN, "--headless", "--api", "--no-recent", "--language=en", "--socket=" + sock,
                          "--virtual-audio=bs:256", *more] + (["--engine=rust"] if os.environ.get("ENGINE") == "rust" else []),
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, env=dict(os.environ, OBJ_SKIP_REAL_CARD="1"))
    atexit.register(p.kill)
    for _ in range(240):
        if os.path.exists(sock):
            break
        time.sleep(0.25)
    c = ObjekatClient(sock)
    c.connect()
    return lambda m, **k: c.send(m, k or None)


# ---- the matter, and what a place of the file holds -----------------------------------------------------------------------
def climb(x):
    """The value of the climbing tone at place `x` (seconds of file): 150 Hz at the start, 470 at the end. Nothing outside."""
    return np.where((x >= 0) & (x < SEC), 0.5 * np.cos(2 * np.pi * (150 * x + 20 * x * x)), 0.0)


def material(kind):
    f = os.path.join(WORK, kind + ".wav")
    if not os.path.exists(f):
        v = NOISE if kind == "noise" else np.zeros(SEC * SR) if kind == "silence" else climb(np.arange(SEC * SR) / SR)
        with wave.open(f, "wb") as w:
            w.setnchannels(1); w.setsampwidth(3); w.setframerate(SR)
            w.writeframes(np.round(v * 8388607).astype("<i4").view(np.uint8).reshape(-1, 4)[:, :3].tobytes())
    return f


class Warp:
    """File consumed after `t` seconds of clip: the speed summed by hand on a fine grid (no formula shared with the app)."""
    STEP, LO, HI = 1 / 96000, -8.0, 40.0

    def __init__(self, points, rate=1.0):
        n = int((self.HI - self.LO) / self.STEP)
        mid = self.LO + (np.arange(n) + 0.5) * self.STEP
        v = 2 ** (np.interp(mid, [p[0] for p in points], [p[1] for p in points]) / 12) if points else np.full(n, float(rate))
        self.t = self.LO + np.arange(n + 1) * self.STEP
        self.s = np.concatenate([[0], np.cumsum(v)]) * self.STEP
        self.s -= np.interp(0, self.t, self.s)

    def at(self, t): return np.interp(t, self.t, self.s)
    def when(self, s): return float(np.interp(s, self.s, self.t))


class Sound:
    """What a clip must play at a time of the timeline. A trim, a cut, a deletion change the window, never this."""
    def __init__(self, warp, entry, rev, lo=None, hi=None, start=S0):
        self.warp, self.entry, self.rev, self.lo, self.hi, self.start = warp, entry, rev, lo, hi, start
        self.slowest = np.diff(warp.s[::960]).min() / (960 * warp.STEP)

    def turned(self):
        """The laps where they are, each one the other way round."""
        return Sound(self.warp, self.lo + self.hi - self.entry, not self.rev, self.lo, self.hi, self.start)

    def place(self, t):
        w = self.warp.at(np.asarray(t, float) - self.start)
        w = np.round(w * SR * 1e4) / SR / 1e4            # (a place that is a whole sample stays one)
        if self.lo is None:
            return self.entry - w if self.rev else self.entry + w
        turn = np.mod(np.round(w * SR, 4), round((self.hi - self.lo) * SR)) / SR
        return self.hi - turn if self.rev else self.lo + turn

    def seams(self, a, b):
        if self.lo is None:                              # one more jump: from the end of the file to nothing
            return [self.start + self.warp.when(self.entry if self.rev else SEC - self.entry)]
        span = self.hi - self.lo
        k0, k1 = int(np.floor(self.warp.at(a - self.start) / span)), int(np.ceil(self.warp.at(b - self.start) / span))
        return [self.start + self.warp.when(k * span) for k in range(k0, k1 + 1)]


class Folded:
    """The same sound inside a group that loops: the group's time goes round over [`a`, `b`] of the timeline."""
    def __init__(self, sound, a, b):
        self.sound, self.a, self.b, self.warp, self.rev, self.slowest = sound, a, b, sound.warp, sound.rev, sound.slowest

    def place(self, t): return self.sound.place(self.a + np.mod(np.round((np.asarray(t, float) - self.a) * SR, 4), round((self.b - self.a) * SR)) / SR)

    def seams(self, a, b):
        inner, n = self.sound.seams(self.a, self.b) + [self.a], int((b - self.a) / (self.b - self.a)) + 1
        return [t + k * (self.b - self.a) for k in range(n + 1) for t in inner]


# ---- the app ----------------------------------------------------------------------------------------------------------------
def leaves(a):
    """The audio clips at any depth, in the order of time."""
    def walk(objs):
        for o in objs:
            if o["kind"]["type"] == "group":
                yield from walk(o["kind"]["children"])
            elif o["kind"]["type"] == "clip":
                yield {"id": o["id"], "start": o["startTime"], "duration": o["duration"]}
    return sorted(walk(a("project.get_state")["items"]), key=lambda o: o["start"])


def export(a, end, start=0):
    path = os.path.join(WORK, "e%d.wav" % random.randrange(10 ** 9))
    j = a("export.run", format="wav", sample_rate=SR, dithering=False, start=start, end=end, path=path)
    a("job.wait", id=j["job_id"], timeout_ms=60000)
    with wave.open(path) as w:
        b = np.frombuffer(w.readframes(w.getnframes()), np.uint8).reshape(-1, w.getnchannels(), w.getsampwidth())[:, 0, -3:]
    os.remove(path)
    return (b[:, 0].astype(np.int64) | b[:, 1].astype(np.int64) << 8 | b[:, 2].astype(np.int8).astype(np.int64) << 16) / 8388608


def heard(label, a, sound, kind="climb", windows=None, tol=None, end=None, pad48=48):
    """The export holds the calculation inside the clips' windows, and nothing outside them."""
    windows = windows or [(o["start"], o["start"] + o["duration"]) for o in leaves(a)]
    end = end or max(w[1] for w in windows) + 0.3
    x = export(a, end)
    n = len(x)
    t = np.arange(n) / SR
    inside = np.zeros(n, bool)
    for lo, hi in windows:
        inside[max(0, round(lo * SR)):round(hi * SR)] = True
    want = np.zeros(n)
    p = sound.place(t[inside])
    if kind == "noise":
        q = np.round(p * SR).astype(int) - (1 if sound.rev else 0)     # played backwards, the last sample comes first
        want[inside] = np.where((q >= 0) & (q < len(NOISE)), NOISE[np.clip(q, 0, len(NOISE) - 1)], 0)
    else:
        want[inside] = climb(p - (1 / SR if sound.rev else 0))
    moving = len(np.unique(np.round(np.diff(sound.warp.at(np.linspace(0, 10, 60))), 9))) > 1
    plain = not moving and abs(sound.warp.at(1) - 1) < 1e-9
    strict = np.ones(n, bool)
    for s in sound.seams(0, end) + [e for w in windows for e in w]:
        i, pad = round(s * SR), int(np.ceil(pad48 / min(1, sound.slowest)))
        strict[max(0, i - pad):max(0, i + pad)] = False
    gap = np.abs(x - want)
    tol = tol or (3e-4 if plain else 0.02 if moving else 2e-3)          # 0.02: half a sample at most, where the pitch is highest
    bad = np.nonzero(strict & (gap > tol))[0]
    loud = np.abs(x).max()
    looked = strict[inside].mean()
    return check(label, len(bad) == 0 and 0.1 < loud < 0.6 and looked > 0.8,
                 "%d %% looked at, " % (100 * looked) + "%d samples off, first at %.4f s, worst %.4f at %.4f s (heard %.4f, wanted %.4f), peak %.3f, windows %s" % (
                     len(bad), bad[0] / SR if len(bad) else -1, (gap * strict).max(), (gap * strict).argmax() / SR,
                     x[(gap * strict).argmax()], want[(gap * strict).argmax()], loud, [(round(p, 3), round(q, 3)) for p, q in windows[:5]]))


def make(a, loop, rev, curve, kind="climb", laps=10, lo=0.7, hi=1.6, order="rcl", rate=None):
    """The clip of one combination, and what it must play. `lo`/`hi`: the pattern, in seconds of FILE counted from the clip's entry,
    in the direction it is played. `order`: r = reversal, c = curve, l = loop."""
    a("project.new")
    a("object.add", path=material(kind), lane=0, start=S0 - 0.5)
    oid = leaves(a)[0]["id"]
    a("object.trim", id=oid, start=S0, duration=LEN)
    if rate:
        a("object.set_speed", id=oid, ratio=rate)
    entry = 5.5 if rev else 0.5
    now, points, looping = Warp([], rate or 1), [], False
    for step in order:
        if step == "r" and rev:
            d = leaves(a)[0]["duration"]
            a("object.set_reversed", id=oid, reversed=True)
            if points and not looping:                                  # without a loop the curve turns with its matter
                points = sorted((d - t, v) for t, v in points)
                now = Warp(points)
        if step == "c" and curve:
            a("automation.set_points", id=oid, param="speed", points=[{"t": t, "v": v} for t, v in CURVE])
            points, now = CURVE, Warp(CURVE)
        if step == "l" and loop:
            looping = True
            a("object.set_loop", id=oid, enabled=True)
            a("object.set_loop_range", id=oid, start=now.when(lo), end=now.when(hi))
    if loop:
        a("object.set_duration", id=oid, duration=round(now.when(laps * (hi - lo)) + 0.1, 3))
    a("wait_idle", timeout_ms=8000)
    if not loop:
        return oid, Sound(now, entry, rev)
    return oid, Sound(now, entry, rev, entry - hi if rev else entry + lo, entry - lo if rev else entry + hi)


def attempt(label, f):
    """A refusal is a failure of the case, not the end of the run."""
    try:
        return f()
    except ObjekatError as e:
        check(label, False, e)


def name(loop, rev, curve):
    return " + ".join(n for n, on in (("loop", loop), ("reversed", rev), ("speed curve", curve)) if on) or "none of the three"


ALL = [(l, r, c) for c in (False, True) for r in (False, True) for l in (False, True)]
LOOPED = [k for k in ALL if k[0]]


def combos():
    a = app()
    for k in ALL:
        for kind in ("climb",) if k[2] else ("noise", "climb"):
            label = "%s, %s%s" % (name(*k), kind, ", 10 laps" if k[0] else "")
            attempt(label, lambda: heard(label, a, make(a, *k, kind=kind)[1], kind))
    for rate in (1.07, 0.5):
        oid, s = make(a, True, True, False, rate=rate, lo=0.75, hi=1.65)
        heard("loop + reversed at a fixed speed of %.2f" % rate, a, s)
    oid, s = make(a, True, True, True, lo=0, hi=0.9)
    heard("loop from the very edge, reversed, speed curve", a, s)


def edges():
    a = app()
    for k in LOOPED:
        for kind in ("climb",) if k[2] else ("noise",):
            oid, s = make(a, *k, kind=kind)
            d = leaves(a)[0]["duration"]
            a("object.trim", id=oid, start=2.3, duration=S0 + d - 2.3)
            heard("%s: left edge pushed in, the laps stay" % name(*k), a, s, kind)
            a("object.trim", id=oid, start=0.4, duration=S0 + d - 0.4)
            heard("%s: left edge pulled out, laps come before" % name(*k), a, s, kind)
            a("object.trim", id=oid, start=S0, duration=d)
            heard("%s: and back" % name(*k), a, s, kind)
            a("object.set_duration", id=oid, duration=3.21)
            heard("%s: right edge pushed in" % name(*k), a, s, kind)
            a("object.set_duration", id=oid, duration=d + 1.3)
            heard("%s: right edge pulled out" % name(*k), a, s, kind)


def bounds():
    a = app()
    for k in LOOPED:
        oid, s = make(a, *k)
        for lo, hi in ((0.25, 1.6), (0.25, 0.75), (1.0, 2.5)):
            a("object.set_loop_range", id=oid, start=s.warp.when(lo), end=s.warp.when(hi))
            e = s.entry
            s = Sound(s.warp, e, k[1], *((e - hi, e - lo) if k[1] else (e + lo, e + hi)))
            heard("%s: IN / OUT moved to %.2f – %.2f" % (name(*k), lo, hi), a, s)


def cut():
    a = app()
    for k in LOOPED:
        for kind in ("climb",) if k[2] else ("noise",):
            oid, s = make(a, *k, kind=kind)
            for t in (3.33, 6.01, 2.2):
                a("object.split_at", ids=[o["id"] for o in leaves(a) if o["start"] < t < o["start"] + o["duration"]], seconds=t)
            check("%s: four pieces" % name(*k), len(leaves(a)) == 4, leaves(a))
            heard("%s: cut inside a lap" % name(*k), a, s, kind)
            p = leaves(a)[1]
            a("object.trim", id=p["id"], start=p["start"] + 0.1, duration=p["duration"] - 0.2)
            heard("%s: a piece trimmed on both sides" % name(*k), a, s, kind)


def holes():
    a = app()
    for k in ALL:
        for kind in ("climb",) if k[2] else ("noise",):
            if k == (False, False, False):
                continue
            oid, s = make(a, *k, kind=kind)
            a("timesel.set", start=2.5, end=3.1, lanes=[0]); a("timesel.delete")
            check("%s: two pieces" % name(*k), len(leaves(a)) == 2, leaves(a))
            heard("%s: a zone deleted" % name(*k), a, s, kind)
            a("edit.undo")
            a("timesel.set", start=0.5, end=1.7, lanes=[0]); a("timesel.delete")
            heard("%s: the head deleted" % name(*k), a, s, kind)
            a("edit.undo")
            a("timesel.set", start=3.6, end=30, lanes=[0]); a("timesel.delete")
            heard("%s: the end deleted" % name(*k), a, s, kind)
            a("edit.undo")
            a("timesel.set", start=2.5, end=3.1, lanes=[0]); a("timesel.copy")
            a("caret.set", lane=0, time=20); a("clipboard.paste")
            far = [o for o in leaves(a) if o["start"] > 19]
            if check("%s: a zone copied" % name(*k), len(far) == 1, leaves(a)):
                s.start += 17.5
                heard("%s: the copy of a zone" % name(*k), a, s, kind,
                      [(o["start"], o["start"] + o["duration"]) for o in far]) if solo(a, far[0]["id"]) else None


def solo(a, keep):
    for o in leaves(a):
        if o["id"] != keep:
            a("object.set_mute", ids=[o["id"]], muted=True)
    return True


def tree(a):
    return json.dumps(a("project.get_state")["items"], sort_keys=True)


def overwrite():
    """Another object laid over the clip takes its place; what is left of the clip has not moved."""
    a = app()
    for k in ALL:
        if not any(k):
            continue
        kind = "climb" if k[2] else "noise"
        for at, what, n in ((3.0, "in the middle", 2), (0.8, "on its head", 1)):
            oid, s = make(a, *k, kind=kind)
            new = a("object.add", path=material("silence"), lane=2, start=at)["id"]
            a("object.trim", id=new, start=at, duration=0.7)
            a("debug.move_drop", id=new, dt=0, dl=-2)
            mine = [(o["start"], o["start"] + o["duration"]) for o in leaves(a) if o["id"] != new]
            check("%s: covered %s, %d left" % (name(*k), what, n), len(mine) == n, mine)
            heard("%s: covered %s" % (name(*k), what), a, s, kind, mine)


def turns():
    """The buttons, one after the other: each one changes its own thing, in whatever order they are pressed."""
    a = app()
    for order in ("clr", "lrc", "lcr", "crl"):
        if order.index("l") > order.index("r"):
            oid, s = make(a, True, True, True, order=order)
            heard("the three, set in the order %s" % order, a, s)
    for curve in (False, True):
        kind, what = "climb", "speed curve, " if curve else ""
        for rev in (False, True):
            oid, s = make(a, True, rev, curve, kind=kind)
            before = tree(a)
            a("object.set_reversed", id=oid, reversed=not rev)
            heard("%sloop turned %s: each lap in its place" % (what, "forwards" if rev else "backwards"), a, s.turned(), kind)
            a("object.set_reversed", id=oid, reversed=rev)
            heard("%sand back" % what, a, s, kind)
            check("%sturned twice, the clip is what it was" % what, near_tree(before, tree(a)), "")
            a("object.set_loop", id=oid, enabled=False)
            left = Sound(s.warp, s.entry, rev)
            o = leaves(a)[0]
            matter = s.warp.when(s.entry if rev else SEC - s.entry)
            check("%sloop off%s: the matter that is left" % (what, ", reversed" if rev else ""),
                  abs(o["duration"] - min(json.loads(before)[0]["duration"], matter)) < 1e-3, (o["duration"], matter))
            heard("%sloop off%s: the left edge holds" % (what, ", reversed" if rev else ""), a, left, kind, pad48=96)      # down to the file's bare end
            a("object.set_loop", id=oid, enabled=True)
            heard("%sloop on again%s: the same bounds" % (what, ", reversed" if rev else ""), a, s, kind)
            d = leaves(a)[0]["duration"]
            if not curve:
                a("object.set_speed", id=oid, ratio=1.25)
                fast = Sound(Warp([], 1.25), s.entry, rev, s.lo, s.hi)
                check("loop%s, faster: as many laps" % (", reversed" if rev else ""), abs(leaves(a)[0]["duration"] - d / 1.25) < 1e-6, leaves(a))
                heard("loop%s, faster: the same matter" % (", reversed" if rev else ""), a, fast, kind)
                a("automation.set_points", id=oid, param="speed", points=[{"t": 0, "v": 0}, {"t": 1.5, "v": 12}])
            else:
                a("automation.set_points", id=oid, param="speed", points=[{"t": 0, "v": -3}, {"t": 2.5, "v": 7}])
            lane = next(l for l in json.loads(tree(a))[0]["automation"] if l["param"]["type"] == "speed")
            now = Warp([(q["t"], q["v"]) for q in lane["points"]])
            if curve:       # (laid over speed 1.25 it carries the bounds by matter too: only the redrawn one is compared)
                heard("%sthe curve redrawn under the loop%s: the same laps" % (what, ", reversed" if rev else ""), a,
                      Sound(now, s.entry, rev, s.lo, s.hi), kind)
    for rev in (False, True):
        oid, s = make(a, True, rev, False, kind="noise")
        so = json.loads(tree(a))[0]["kind"]["sourceOffset"]
        a("object.set_source_offset", id=oid, offset=so + 0.5)
        heard("slipped by half a second%s" % (", reversed" if rev else ""), a,
              Sound(s.warp, s.entry + 0.5, rev, s.lo + 0.5, s.hi + 0.5), "noise")
        a("object.set_source_offset", id=oid, offset=so + 50)
        top = json.loads(tree(a))[0]["kind"]["sourceOffset"] - so
        check("slipped too far%s: the pattern stops at the end of the file" % (", reversed" if rev else ""),
              abs(max(s.hi, s.entry if rev else 0) + top - SEC) < 1e-6, (top, s.hi, s.entry))


def near_tree(x, y):
    """The same project, numbers to the nanosecond (a round trip through a sum and a difference); a file by its name alone: a project
    saved beside it writes its path another way."""
    def same(p, q):
        if isinstance(p, dict): return isinstance(q, dict) and p.keys() == q.keys() and all(same(p[k], q[k]) for k in p)
        if isinstance(p, list): return isinstance(q, list) and len(p) == len(q) and all(map(same, p, q))
        if isinstance(p, float) or isinstance(q, float): return abs(p - q) < 1e-9
        if isinstance(p, str) and isinstance(q, str) and p.endswith(".wav"): return os.path.basename(p) == os.path.basename(q)
        return p == q
    return same(json.loads(x), json.loads(y))


def nest():
    a = app()
    for k in LOOPED:
        kind = "climb" if k[2] else "noise"
        oid, s = make(a, *k, kind=kind)
        g = a("group.create", ids=[oid])["id"]
        heard("%s: in a group" % name(*k), a, s, kind)
        d = leaves(a)[0]["duration"]
        a("object.trim", id=g, start=S0 + 1.37, duration=d - 1.37)
        a("object.move", id=g, start=0)
        s.start = -1.37
        heard("%s: its head below the start of the project" % name(*k), a, s, kind, [(0, d - 1.37)])
        a("edit.undo"); a("edit.undo")
        s.start = S0
        a("object.set_duration", id=g, duration=2.6)
        a("object.set_loop", id=g, enabled=True)
        a("object.set_duration", id=g, duration=8.0)
        heard("%s: in a group that loops" % name(*k), a, Folded(s, S0, S0 + 2.6), kind, [(S0, S0 + 8.0)])


def consolidated():
    a = app()
    def job(m, **q): a("job.wait", id=a(m, **q)["job_id"], timeout_ms=60000); a("wait_idle", timeout_ms=8000)
    for i, k in enumerate(ALL):
        kind = "climb" if k[2] else "noise"
        oid, s = make(a, *k, kind=kind)
        a("project.save_as", path=os.path.join(WORK, "c%d" % i, "p.objekat"))
        job("consolidate.make", id=oid)
        check("%s: it is a consolidated object" % name(*k), "consolidate" in json.loads(tree(a))[0]["kind"]["filePath"], leaves(a))
        heard("%s: consolidated, the same sound" % name(*k), a, s, kind, pad48=96)      # read twice through the filter
    # An INSTANCE that loops: its content opened, closed, trimmed.
    for rev in (False, True):
        what = "an instance that loops%s" % (", reversed" if rev else "")
        a("project.new")
        a("object.add", path=material("noise"), lane=0, start=0)
        a("project.save_as", path=os.path.join(WORK, "i%d" % rev, "p.objekat"))
        oid = leaves(a)[0]["id"]
        job("consolidate.make", id=oid)
        oid = leaves(a)[0]["id"]
        a("object.trim", id=oid, start=S0, duration=LEN)                # 5 s of the wave, entered at 1.0 s
        if rev:
            a("object.set_reversed", id=oid, reversed=True)
        a("object.set_loop", id=oid, enabled=True); a("object.set_loop_range", id=oid, start=0.7, end=1.6)
        a("object.set_duration", id=oid, duration=9.1)
        s = Sound(Warp([]), 6.0, True, 4.4, 5.3) if rev else Sound(Warp([]), 1.0, False, 1.7, 2.6)
        heard(what, a, s, "noise")
        before = tree(a)
        a("consolidate.edit_begin", placement=oid); a("wait_idle", timeout_ms=8000)
        heard(what + ": opened, its laps in their places, forwards", a, s.turned() if rev else s, "noise", [(S0, S0 + 9.1)])
        job("consolidate.edit_commit", mode="propagate", force=True)
        heard(what + ": closed, the same sound", a, s, "noise")
        check(what + ": closed, the same clip", near_tree(strip(before), strip(tree(a))), (strip(before), strip(tree(a))))
        a("consolidate.edit_begin", placement=oid); a("wait_idle", timeout_ms=8000)
        root = json.loads(tree(a))[0]["kind"]["children"][0]
        a("object.trim", id=root["id"], start=root["startTime"] + 0.5, duration=root["duration"] - 1.0)
        job("consolidate.edit_commit", mode="propagate")
        heard(what + ": its content trimmed at both ends, the same laps", a, s, "noise")


def strip(t):
    """An instance without the name of its wave, which changes at every bake."""
    o = json.loads(t)[0]
    o["kind"].pop("filePath", None); o["kind"].pop("fileDuration", None); o.pop("fileSize", None)
    return json.dumps([o], sort_keys=True)


def drawn():
    """The waveform's own model says what is heard, at rest and while the hand holds an edge."""
    a = app()
    rnd = np.random.RandomState(3)

    def same(label, oid, s, start, d, **held):
        t = np.sort(rnd.uniform(0, d, 400))
        j = a("debug.waveform_reading", id=oid, times=[float(q) for q in t], **held)
        seams = [q - start for q in s.seams(start, start + d)]
        far = np.all([np.abs(t - q) > 1e-4 for q in seams] or [np.ones(len(t), bool)], axis=0)
        gap = np.abs(np.array(j["file"]) - s.place(start + t))
        check(label, gap[far].max() < 2e-5, "%.6f s of file off" % gap[far].max())
        if s.lo is not None:
            inside = [q for q in seams if 1e-3 < q < d - 1e-3]
            got = [q for q in j["laps"] if 1e-3 < q < d - 1e-3]
            check(label + " (the marks of the laps)", len(got) == len(inside) and np.allclose(got, inside, atol=2e-5, rtol=0), (got[:4], inside[:4]))

    for k in ALL:
        oid, s = make(a, *k)
        d = leaves(a)[0]["duration"]
        same("%s: drawn" % name(*k), oid, s, S0, d)
        for trim, resize in ((0.4, 0), (1.37, 0), (0, -0.8), (0, 0.6 if k[0] else -0.3)) + (((-0.7, 0),) if k[0] else ()):
            what = "left edge held at %+.2f s" % trim if trim else "right edge held at %+.2f s" % resize
            same("%s: %s" % (name(*k), what), oid, s, S0 + trim, d - trim + resize, trim=trim, resize=resize)
            if trim:
                a("object.trim", id=oid, start=S0 + trim, duration=d - trim)
            else:
                a("object.set_duration", id=oid, duration=d + resize)
            same("%s: %s, let go" % (name(*k), what), oid, s, S0 + trim, d - trim + resize)
            a("edit.undo")


def saved():
    a = app()
    # A clip that goes away while its reversed file is being made (a group, another project) must leave no half-made file behind:
    # the next clip that reads it backwards would play it forwards.
    for i in range(4):
        a("project.new")
        path = os.path.join(WORK, "gone%d.wav" % i)
        shutil.copy(material("climb"), path)
        oid = a("object.add", path=path, lane=0, start=S0)["id"]
        a("object.set_reversed", id=oid, reversed=True)
        a("group.create", ids=[oid])
        heard("reversed then grouped at once, %d" % i, a, Sound(Warp([]), SEC, True), pad48=96)     # the file's own two ends, bare
    for i, k in enumerate(LOOPED):
        oid, s = make(a, *k)
        a("object.split_at", ids=[oid], seconds=3.33)
        path, before = os.path.join(WORK, "s%d" % i, "p.objekat"), tree(a)
        a("project.save_as", path=path); a("project.new"); a("project.open", path=path); a("wait_idle", timeout_ms=8000)
        check("%s: reopened as it was saved" % name(*k), near_tree(before, tree(a)))
        heard("%s: reopened, the same sound" % name(*k), a, s)


def live():
    """What comes out of the card is what the file holds, from the start and from the middle of a lap."""
    from scenario_live_cut import read32
    a = app()
    for k in ALL:
        if not (k[0] or k[2]):
            continue
        oid, s = make(a, *k, laps=5)
        end = S0 + leaves(a)[0]["duration"]
        ref = np.zeros(int(end * SR) + SR)
        n = np.arange(round(S0 * SR), int(end * SR))
        ref[n] = climb(s.place(n / SR) - (1 / SR if s.rev else 0))
        for start in (0.6, 2.77):
            a("transport.seek", seconds=start)
            a("audio.virtual.capture", on=True, seconds=10)
            a("transport.play"); time.sleep(2.4)
            out = os.path.join(WORK, "live.wav")
            a("audio.virtual.capture", on=False, path=out); a("transport.stop")
            x = read32(out)
            at = max(start, S0)
            first = np.nonzero(np.abs(x) > 0.02)[0][0]
            best = None
            for lag in range(-3000, 3000):                      # the first sample heard is the clip's, to within the opening of the card
                i = round(at * SR) + lag
                m = np.abs(x[first + 4800:first + 9600] - ref[i + 4800:i + 9600]).max()
                if best is None or m < best[0]: best = (m, i)
            i, n = best[1], min(len(x) - first, SR * 2) - 4800
            gap = np.abs(x[first + 4800:first + 4800 + n] - ref[i + 4800:i + 4800 + n])
            for q in s.seams(start, end):
                j, pad = round(q * SR) - i - 4800, int(48 / min(1, s.slowest)) + 1
                gap[max(0, j - pad):max(0, j + pad)] = 0
            check("%s: played from %.2f s" % (name(*k), start), gap.max() < 0.03 and n > SR,
                  "worst %.4f at %.4f s, %d samples" % (gap.max(), (i + 4800 + gap.argmax()) / SR, n))


def anyhow():
    """Gestures at random. First those that move nothing of the sound, compared with the calculation; then all of them, undone one
    by one down to the project before, and redone to the project after, its export included."""
    a = app()
    for seed in range(6):
        rnd = random.Random(seed)
        k = (True, *ALL[2 + seed][1:])
        oid, s = make(a, *k)
        zero, said, reach = tree(a), [], {oid: (0, 40)}

        def cut_edges(pieces):
            """How far each edge may be pulled: a cut shares a CURVE between the pieces, and no piece knows the other's."""
            for o in leaves(a):
                parent = next((p for p in pieces if p["start"] - 1e-9 <= o["start"] and o["start"] + o["duration"] <= p["start"] + p["duration"] + 1e-9), None)
                if not k[2] or not parent:
                    reach.setdefault(o["id"], (0, 40))
                    continue
                lo, hi = reach[parent["id"]]
                e, pe = o["start"] + o["duration"], parent["start"] + parent["duration"]
                pieces_reach[o["id"]] = (o["start"] if o["start"] > parent["start"] + 1e-9 else lo, e if e < pe - 1e-9 else hi)
            reach.update(pieces_reach); pieces_reach.clear()
        pieces_reach = {}

        def gesture(kind):
            o = rnd.choice(leaves(a))
            e = o["start"] + o["duration"]
            all, limits = leaves(a), reach.get(o["id"], (0, 40))
            before = max([p["start"] + p["duration"] for p in all if p["start"] < o["start"]] + [limits[0]])      # two at once would add up
            after = min([p["start"] for p in all if p["start"] > o["start"]] + [limits[1]])
            if kind == "cut":
                t = o["start"] + rnd.uniform(0.05, 0.95) * o["duration"]
                a("object.split_at", ids=[o["id"]], seconds=t)
                cut_edges(all)
            elif kind == "left":
                t = max(before, o["start"] + rnd.uniform(-1, 0.8) * min(2, o["duration"]))
                a("object.trim", id=o["id"], start=t, duration=e - t)
            elif kind == "right":
                a("object.set_duration", id=o["id"], duration=min(after - o["start"], max(0.1, o["duration"] + rnd.uniform(-1, 1) * min(2, o["duration"]))))
            elif kind == "hole":
                t = rnd.uniform(0, e)
                a("timesel.set", start=t, end=t + rnd.uniform(0.1, 1), lanes=[0]); a("timesel.delete")
                cut_edges(all)
            elif kind == "bounds":
                x = rnd.uniform(-1, 1)
                a("object.set_loop_range", id=o["id"], start=x, end=x + rnd.uniform(0.2, 1.5))
            elif kind == "loop":
                a("object.set_loop", id=o["id"])
            elif kind == "turn":
                a("object.set_reversed", id=o["id"], reversed=rnd.random() < 0.5)
            elif kind == "speed":
                a("object.set_speed", id=o["id"], ratio=rnd.uniform(0.6, 1.6))
            elif kind == "curve":
                a("automation.set_points", id=o["id"], param="speed",
                  points=[{"t": t, "v": rnd.uniform(-6, 6), "c": rnd.uniform(-0.8, 0.8)} for t in sorted(rnd.uniform(0, o["duration"]) for _ in range(3))])
            elif kind == "slip":
                a("object.set_source_offset", id=o["id"], offset=rnd.uniform(-3, 6))

        for _ in range(12):
            kind = rnd.choice(["cut", "left", "right", "hole"])
            if leaves(a):
                gesture(kind); said.append(kind)
        if leaves(a):
            heard("seed %d, %s: %s" % (seed, name(*k), " ".join(said)), a, s)
        for _ in range(18):
            kind = rnd.choice(["cut", "left", "right", "hole", "bounds", "loop", "turn", "speed", "curve", "slip"])
            if not leaves(a):
                break
            try:
                gesture(kind); said.append(kind)
            except ObjekatError as e:
                said.append("(%s refused)" % kind)
        final, steps = tree(a), 0
        sound = export(a, 16)
        while a("edit.undo")["can_undo"] and tree(a) != zero:
            steps += 1
        check("seed %d: undone, the project before (%d steps: %s)" % (seed, steps, " ".join(said[12:])), tree(a) == zero)
        while True:
            try:
                if not a("edit.redo")["can_redo"]:
                    break
            except ObjekatError:
                break
        check("seed %d: redone, the project after" % seed, tree(a) == final)
        gap = np.abs(export(a, 16) - sound)
        check("seed %d: redone, the same sound" % seed, gap.max() < 1e-5, "%.5f at %.3f s" % (gap.max(), gap.argmax() / SR))


if __name__ == "__main__":
    todo = {"combos": combos, "edges": edges, "bounds": bounds, "cut": cut, "holes": holes, "overwrite": overwrite, "turns": turns,
            "nest": nest, "consolidated": consolidated, "drawn": drawn, "saved": saved, "live": live, "anyhow": anyhow}
    for k, f in todo.items():
        if not WANT or k in WANT:
            print("— " + k); f()
    shutil.rmtree(WORK, ignore_errors=True)
    print("\n" + ("ALL PASS" if not ko else "%d FAILED" % ko))
    sys.exit(1 if ko else 0)
