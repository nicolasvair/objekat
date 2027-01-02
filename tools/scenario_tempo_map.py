#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""The project's tempo map (spec docs/spec/modele/tempo.md, M-TMP-01 to 12, 19 to 21). The expected instants are reckoned
here, apart from the app: between two points the tempo goes in a straight line in time.

  M  the map: read, refused, saved, reopened, undone; an old project; signatures open bars and move nothing
  G  a change of map in bars (everything keeps its musical place), in seconds (nothing moves, notes counted again)
  C  a sound cut short by a faster tempo gets its length back within the gesture (M-TMP-21)
  P  objects laid elsewhere: moved, copied, pasted, in and out of a group, into another tab (M-TMP-10)
  R  time inserted, deleted, duplicated from the ruler: the map follows; not from the canvas (M-TMP-12)
  S  sound: a 24-bit export re-read, each note at its instant on a ramp, a looping clip and a looping group too (M-TMP-11)

    ./scenario_tempo_map.py /path/to/objekat.app [M G …]

Exit: 0 if every assertion passes, 1 otherwise, 2 on bad usage.
"""
import json, math, os, shutil, struct, subprocess, sys, tempfile, time, traceback, wave
from concurrent.futures import ThreadPoolExecutor
import numpy as np
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from objekat_cli import ObjekatClient, ObjekatError

if len(sys.argv) < 2: print(__doc__); sys.exit(2)
BIN = os.path.join(sys.argv[1], "Contents", "MacOS", "objekat")
WORK = tempfile.mkdtemp(prefix="objk-tempomap-"); SR = 48000
FAILS, TOTAL = [], [0]
def check(label, ok, detail=""):
    TOTAL[0] += 1
    print(("ok    " + label) if ok else "FAIL  %s  %s" % (label, detail), flush=True)
    if not ok: FAILS.append(label)
def near(a, b, e=2e-3):
    if isinstance(a, (list, tuple)): return len(a) == len(b) and all(near(x, y, e) for x, y in zip(a, b))
    return abs(a - b) < e

TONE = os.path.join(WORK, "tone.wav")
with wave.open(TONE, "wb") as w:
    w.setnchannels(1); w.setsampwidth(2); w.setframerate(44100)
    w.writeframes(b"".join(struct.pack("<h", int(8000 * math.sin(2 * math.pi * 220 * n / 44100))) for n in range(441000)))

class Map:
    """The rule, written a second time."""
    def __init__(self, *points): self.p = points
    def time(self, q):
        t, (q0, a) = 0.0, self.p[0]
        if q <= q0 or len(self.p) == 1: return q * 60 / a
        t = q0 * 60 / a
        for q1, b in self.p[1:]:
            d = q1 - q0
            if q <= q1 and d > 0:
                T = 120 * d / (a + b); k = (b - a) / T / 60; x = q - q0       # x = a/60·t + k/2·t²
                return t + (x * 60 / a if abs(k) < 1e-12 else (-a / 60 + math.sqrt((a / 60) ** 2 + 2 * k * x)) / k)
            t += 120 * d / (a + b) if d > 0 else 0
            q0, a = q1, b
        return t + (q - q0) * 60 / a
    def beat(self, t):
        lo, hi = -100.0, 2000.0
        for _ in range(80):
            m = (lo + hi) / 2
            if self.time(m) < t: lo = m
            else: hi = m
        return lo
    def json(self): return [{"at": q, "bpm": b} for q, b in self.p]

FLAT, RAMP = Map((0, 120)), Map((0, 120), (8, 60))
JUMP = Map((0, 120), (16, 120), (16, 60))      # 120 for 8 s, then half as fast

class App:
    def __init__(self, tag):
        self.sock = "/tmp/objk-tm-%d-%s.sock" % (os.getpid(), tag)
        self.proc = subprocess.Popen([BIN, "--headless", "--api", "--no-recent", "--language=en", "--virtual-audio", *(["--virtual-midi"] if tag in "SK" else []), "--socket=" + self.sock],
                                     stdout=subprocess.DEVNULL, stderr=open(os.path.join(WORK, tag + ".err"), "w"), env=dict(os.environ, OBJ_SKIP_REAL_CARD="1"))
        for _ in range(240):
            if os.path.exists(self.sock): break
            time.sleep(.25)
        self.c = ObjekatClient(self.sock).connect(); self.inst = None
    def __call__(self, command, **p): return self.c.send(command, p)
    def refused(self, name, **p):
        try: self(name, **p); return None
        except ObjekatError as e: return str(e)
    def new(self, m=None, mode="bpm"):
        self("project.new"); self("project.set_grid_mode", mode=mode); self("project.set_tempo", bpm=120)
        if m: self.map(m)
    def map(self, m, **p): return self("project.set_tempo_map", points=m.json(), **p)
    def points(self): return [(p["at"], p["bpm"]) for p in self("project.tempo_map")["points"]]
    def objs(self): return {o["id"]: o for o in self("object.list")["objects"]}
    def at(self, i): o = self("object.get", id=i); return (o["start"], o["duration"])
    def midi(self, start, end, beats, lane=0):
        i = self("midi.create_clip", start=start, end=end, lane=lane)["id"]
        if self.inst: self("instrument.set", id=i, **self.inst)
        for k, b in enumerate(beats): self("midi.add_note", id=i, pitch=60 + k, start_beat=b, length_beats=.25, velocity=127)
        return i
    def beats(self, i):
        """Read in the saved state, which an edition with no engine also answers."""
        flat = lambda l: [x for o in l for x in [o] + flat(o["kind"].get("children", []))]
        o = next(o for o in flat(self("project.get_state")["items"]) if o["id"] == i)
        return [n["startBeat"] for n in sorted(o["kind"]["notes"], key=lambda n: n["pitch"])]
    def curve(self, i): return [q["t"] for l in self("automation.list", id=i)["lanes"] for q in l["points"]]
    def tone(self, start, dur, lane=0): return self("object.add", path=TONE, lane=lane, start=start, duration=dur)["id"]
    def close(self):
        try: self.c.close()
        except Exception: pass
        self.proc.terminate()
        try: self.proc.wait(15)
        except Exception: self.proc.kill()
        if os.path.exists(self.sock): os.remove(self.sock)

def M(a):
    a.new()
    check("M a new project has one tempo", a.points() == [(0, 120)] and not a("project.tempo_map")["varies"], a.points())
    a.map(RAMP)
    r = a("project.tempo_map", times=[RAMP.time(4), RAMP.time(8), RAMP.time(12)])["times"]
    check("M the crotchets fall where the line in time puts them", near([x["crotchet"] for x in r], [4, 8, 12], 1e-6), r)
    check("M a ramp of 8 crotchets from 120 to 60 lasts 5.333 s, then the tempo holds", near(RAMP.time(8), 16 / 3, 1e-9) and near([x["bpm"] for x in r][1:], [60, 60]), r)
    check("M one tempo refused on a curve, with the reason", "curve" in (a.refused("project.set_tempo", bpm=100) or ""))
    a.map(Map((0, 10), (4, 900))); check("M tempi held within 20 and 300", a.points() == [(0, 20), (4, 300)], a.points())
    a("edit.undo"); check("M one undo step", a.points() == [(0, 120), (8, 60)], a.points())
    i = a.midi(1, 3, [0, 1])
    was = a.at(i)
    a("project.set_tempo_map", signatures=[{"at": 0, "numerator": 4, "denominator": 4}, {"at": 6, "numerator": 6, "denominator": 8}])
    r = a("project.tempo_map", times=[RAMP.time(4), RAMP.time(6), RAMP.time(9)])["times"]
    check("M a signature opens a bar, the one before cut short (M-TMP-05)", [x["bar"].split(":")[0].lstrip("0") for x in r] == ["2", "3", "4"], r)
    check("M a signature moves nothing", a.at(i) == was and near(a.beats(i), [0, 1], 1e-6))
    path = os.path.join(WORK, "p", "p.json"); os.makedirs(os.path.dirname(path)); a("project.save_as", path=path)
    before = a("project.tempo_map"); a("project.new"); a("project.open", path=path)
    check("M saved and reopened", a("project.tempo_map") == before and near(a.at(i), was, 1e-6), a("project.tempo_map"))
    doc = json.load(open(path)); check("M format 62, the map in the file", "tempoMap" in doc and "62" in json.dumps(doc)[:4000])
    del doc["tempoMap"]; doc.update(tempo=90, timeSigNumerator=6, timeSigDenominator=8)
    old = os.path.join(WORK, "p", "old.json"); json.dump(doc, open(old, "w")); a("project.open", path=old)
    r = a("project.tempo_map")
    check("M an old project: one tempo, one signature, nothing moved (M-TMP-20)", a.points() == [(0, 90)] and r["signatures"] == [{"at": 0, "numerator": 6, "denominator": 8}] and near(a.at(i), was, 1e-6), r)
    a("project.save_as", path=os.path.join(WORK, "p", "one.json"))
    check("M no map written when nothing varies", "tempoMap" not in json.load(open(os.path.join(WORK, "p", "one.json"))))

def G(a):
    for mode in ("bpm", "time"):
        a.new(mode=mode); L = "G " + mode + ": "
        i = a.midi(1, 3, [0, 1, 2.5]); s = a.tone(2, .5, lane=1)
        inner = a.midi(4, 6, [0, 3], lane=2); g = a("group.create", ids=[inner])["id"]; a("group.set_type", id=g, type="audio"); a("group.expand", id=g, expanded=True)
        x = a("aux.create", start=2, end=4, lane=4)["id"]
        for o in (i, g, x): a("automation.set_points", id=o, param="volume", points=[{"t": 0, "v": 0}, {"t": 1, "v": -6}])
        a("object.add_marker", object=g, rel=1.0, name="m")
        a("comment.create", **{"from": 1, "to": 3, "lane": 6}, text="c")
        a("marker.add", at=2.0, duration=2.0); a("timesel.set", start=3, end=5, lanes=[0]); a("debug.loop_from_selection")
        marks = lambda: [(m["time"], m["duration"]) for l in a("marker_lane.list")["lanes"] for m in l["markers"]][0]; loop = lambda: a("transport.state")["loop_region"]
        ids = (i, s, g, inner, x); was = {o: a.at(o) for o in ids}
        a.map(RAMP); f = lambda t: RAMP.time(FLAT.beat(t))
        com = a("comment.list")["comments"][0]
        if mode == "bpm":
            for o, n in ((i, "midi"), (g, "group"), (inner, "midi in the group"), (x, "aux")):
                b, d = was[o]; check(L + n + " keeps its musical place and length", near(a.at(o), (f(b), f(b + d) - f(b))), a.at(o))
            check(L + "a sound: its start follows, its length stays", near(a.at(s), (f(2), .5)), a.at(s))
            check(L + "the notes keep their crotchets", near(a.beats(i), [0, 1, 2.5], 1e-6) and near(a.beats(inner), [0, 3], 1e-6))
            for o, n in ((i, "midi"), (g, "group"), (x, "aux")):
                b = was[o][0]; check(L + n + ": its curve follows", near(a.curve(o), [0, f(b + 1) - f(b)]), a.curve(o))
            b = was[g][0]; m = a("object.list_markers", object=g)["markers"][0]["time"]
            check(L + "the group's marker follows", near(m, f(b + 1) - f(b)), m)
            v = [com[k] for k in ("start", "duration") if k in com]
            check(L + "a region of the band and the playback loop follow (M-TMP-07)", near(marks(), (f(2), f(4) - f(2))) and near(loop(), [f(3), f(5)]), (marks(), loop()))
            check(L + "the comment follows", near(v, [f(1), f(3) - f(1)][:len(v)]) and v, com)
        else:
            check(L + "nothing moves", all(near(a.at(o), was[o], 1e-6) for o in ids), {o: a.at(o) for o in ids})
            hold = lambda st, bs: [RAMP.beat(st + b / 2) - RAMP.beat(st) for b in bs]
            check(L + "nor does the band, nor the loop", near(marks(), (2, 2)) and near(loop(), [3, 5]), (marks(), loop()))
            check(L + "every note keeps its instant", near(a.beats(i), hold(1, [0, 1, 2.5]), 1e-5) and near(a.beats(inner), hold(4, [0, 3]), 1e-5), a.beats(i))
        a("edit.undo")
        check(L + "one undo gives everything back", all(near(a.at(o), was[o], 1e-6) for o in ids) and near(a.beats(i), [0, 1, 2.5], 1e-6) and a.points() == [(0, 120)])

def C(a):
    a.new(); s, n = a.tone(2, 2), a.tone(4, 2)
    a.map(Map((0, 240)));
    check("C twice as fast: the sound is cut at the next one", near(a.at(s), (1, 1)) and near(a.at(n), (2, 2)), (a.at(s), a.at(n)))
    a.map(Map((0, 160)), continuing=True); check("C back down in the same gesture: longer again", near(a.at(s), (1.5, 1.5)), a.at(s))
    a.map(Map((0, 100)), continuing=True); check("C and whole again", near(a.at(s), (2.4, 2)), a.at(s))
    a("edit.undo"); check("C one step for the gesture", near(a.at(s), (2, 2)) and a.points() == [(0, 120)], a.at(s))
    a.map(Map((0, 240))); a.map(Map((0, 120))); check("C a second gesture does not give it back", near(a.at(s), (2, 1)), a.at(s))

def P(a):
    for mode in ("bpm", "time"):
        L = "P " + mode + ": "; long = (4.0, [0, 1, 3]) if mode == "bpm" else (2.0, [0, .5, 1.5])
        a.new(JUMP, mode); i = a.midi(1, 3, [0, 1, 3]); s = a.tone(1, 1, lane=1)
        def held(o, n): check(L + n, near(a.at(o)[1], long[0]) and near(a.beats(o), long[1], 1e-5), (a.at(o), a.beats(o)))
        a("object.move", id=i, start=12); held(i, "a clip moved where it is half as fast")
        a("object.move", id=i, start=1); check(L + "and back: as it was", near(a.at(i), (1, 2)) and near(a.beats(i), [0, 1, 3], 1e-5), (a.at(i), a.beats(i)))
        a("debug.move_drop", id=i, dl=0, dt=11.0); held(i, "the same by the hand's release"); a("edit.undo")
        a("debug.move_drop", id=s, dl=0, dt=11.0); check(L + "a sound keeps its length", near(a.at(s), (12, 1)), a.at(s)); a("edit.undo")
        seen = set(a.objs()); a("debug.move_drop", id=i, dl=0, dt=11.0, alt=True); held((set(a.objs()) - seen).pop(), "an ⌥ copy"); a("edit.undo")
        a("selection.set", ids=[i]); a("clipboard.copy"); a("caret.set", lane=0, time=12.0); seen = set(a.objs()); a("clipboard.paste")
        held((set(a.objs()) - seen).pop(), "a paste"); a("edit.undo")
        g = a("group.create", ids=[i])["id"]; a("group.expand", id=g, expanded=True); a("object.move", id=g, start=12)
        check(L + "a group and its content", near(a.at(g), (12, long[0])) and near(a.beats(i), long[1], 1e-5), (a.at(g), a.beats(i))); a("edit.undo")
        a("timesel.set", start=1, end=2, lanes=[0]); a("timesel.copy"); a("timesel.clear"); a("caret.set", lane=0, time=12.0); seen = set(a.objs()); a("clipboard.paste")
        new = list(set(a.objs()) - seen)
        check(L + "the piece of a zone", any(near(a.at(o)[1], long[0] / 2) for o in new), [a.at(o) for o in new])

def T(a):
    a.new(); i = a.midi(1, 3, [0, 1, 3]); a("selection.set", ids=[i]); a("clipboard.copy")
    a("tab.new"); a("project.set_grid_mode", mode="bpm"); a("project.set_tempo", bpm=60); a("caret.set", lane=0, time=4.0); a("clipboard.paste")
    o = list(a.objs())[0]
    check("P into another tab, half as fast, in bars", near(a.at(o), (4, 4)) and near(a.beats(o), [0, 1, 3], 1e-5), (a.at(o), a.beats(o)))
    a("edit.undo"); a("project.set_grid_mode", mode="time"); a("clipboard.paste"); o = list(a.objs())[0]
    check("P into another tab, in seconds: the notes keep their bars there too (M-PRJ-18)", near(a.at(o)[1], 4) and near(a.beats(o), [0, 1, 3], 1e-5), (a.at(o), a.beats(o)))

def R(a):
    def fresh():
        a.new(JUMP); return a.midi(1, 3, [0, 1]), a.midi(12, 14, [0, 1])
    i, j = fresh(); a("timesel.set", start=4, end=6, from_ruler=True); a("timesel.insert_time")
    check("R inserted: the blank takes the tempo of its place", a.points() == [(0, 120), (20, 120), (20, 60)] and near(a.at(j), (14, 2)) and near(a.beats(j), [0, 1], 1e-6), (a.points(), a.at(j)))
    a("edit.undo"); check("R undone with the objects", a.points() == [(0, 120), (16, 120), (16, 60)] and near(a.at(j), (12, 2)), a.points())
    a("timesel.set", start=4, end=6, from_ruler=True); a("timesel.ripple_delete")
    check("R deleted: what follows keeps its own", a.points() == [(0, 120), (12, 120), (12, 60)] and near(a.at(j), (10, 2)) and near(a.beats(j), [0, 1], 1e-6), (a.points(), a.at(j)))
    i, j = fresh(); a("timesel.set", start=6, end=10, from_ruler=True); a("timesel.duplicate_time")
    r = a("project.tempo_map", times=[7, 9, 11, 13, 15])["times"]
    check("R duplicated: the copy has the tempi of the zone", near([x["bpm"] for x in r], [120, 60, 120, 60, 60]) and near(a.at(j), (16, 2)), (r, a.at(j)))
    i, j = fresh(); a("timesel.set", start=4, end=6, lanes=[0]); a("timesel.insert_time")
    check("R from the canvas: the map does not change", a.points() == [(0, 120), (16, 120), (16, 60)] and near(a.at(j)[0], 14), (a.points(), a.at(j)))

def read24(path):
    raw = open(path, "rb").read(); pos, ch, data = 12, 2, b""
    while pos + 8 <= len(raw):
        cid, size = raw[pos:pos + 4], struct.unpack("<I", raw[pos + 4:pos + 8])[0]
        if cid == b"fmt ": ch = struct.unpack("<H", raw[pos + 10:pos + 12])[0]
        elif cid == b"data": data = raw[pos + 8:pos + 8 + size]
        pos += 8 + size + (size & 1)
    n = len(data) // 3; b = np.frombuffer(data[:n * 3], dtype=np.uint8).reshape(n, 3).astype(np.int32)
    v = b[:, 0] | (b[:, 1] << 8) | (b[:, 2] << 16)
    return np.where(v & 0x800000, v - 0x1000000, v).astype(np.float64).reshape(-1, ch).sum(1) / 8388608.0

def onsets(a, end, start=0.0):
    """The instants where a dry click starts, from the export."""
    path = os.path.join(WORK, "s%d.wav" % time.time_ns())
    a("job.wait", id=a("export.run", path=path, format="wav", sample_rate=SR, bit_depth=24, dithering=False, start=start, end=end)["job_id"], timeout_ms=60000)
    h = 48; x = read24(path); e = np.array([np.sqrt(np.mean(x[k:k + h] ** 2)) for k in range(0, len(x) - h, h)])
    e = np.convolve(e, np.ones(10) / 10, "same"); out = []; rise = max(e.max() * .2, 1e-4)
    for k in range(25, len(e)):
        if e[k] - e[k - 25:k - 10].max() > rise and (not out or k * h / SR - out[-1] > .1): out.append(k * h / SR)
    return out

def S(a):
    dls = next(p for p in a("plugin.list_available", instruments_only=True)["plugins"] if p["name"] == "DLSMusicDevice")
    a.inst = {"identifier": dls["identifier"], "format": dls["format"]}
    def heard(label, want, end):
        got = onsets(a, end)
        lag = got[0] - want[0] if got else 0          # the attack of the instrument, the same for every note
        check(label, near([g - lag for g in got], want, .012) and 0 <= lag < .06, (want, got))
    a.new(RAMP, "bpm"); i = a.midi(0.5, RAMP.time(12), []); b0 = RAMP.beat(.5)
    for k in range(9): a("midi.add_note", id=i, pitch=60, start_beat=k, length_beats=.25, velocity=127)
    heard("S nine crotchets on a ramp, each at its instant", [RAMP.time(b0 + k) for k in range(9)], 11)
    got = [t + 3 for t in onsets(a, 11, start=3.0)]; want = [RAMP.time(b0 + k) for k in range(9)]; want = [t for t in want if t > 3]
    check("S the same from the middle", near([t - (got[0] - want[0]) for t in got], want, .012) and 0 <= got[0] - want[0] < .06, (want, got))
    a.new(RAMP, "bpm"); i = a.midi(0.5, RAMP.time(b0 + 8), []); a("midi.add_note", id=i, pitch=60, start_beat=0, length_beats=.25, velocity=127)
    a("object.set_loop", id=i, enabled=True); a("object.set_loop_range", id=i, start=0.0, end=RAMP.time(b0 + 2) - .5)
    heard("S a looping clip counts its turns in crotchets", [RAMP.time(b0 + 2 * k) for k in range(4)], 9)
    a.new(RAMP, "bpm"); i = a.midi(0.5, RAMP.time(b0 + 2), []); T = RAMP.time(b0 + 2) - .5
    for k in range(2): a("midi.add_note", id=i, pitch=60, start_beat=k, length_beats=.25, velocity=127)
    g = a("group.create", ids=[i])["id"]; a("object.set_loop", id=g, enabled=True); a("object.trim", id=g, start=0.5, duration=T * 3)
    heard("S a looping group repeats its pattern as it sounds", [k * T + RAMP.time(b0 + q) for k in range(3) for q in (0, 1)], T * 3 + .8)

def B(a):
    """The band under the ruler (I-TMP-02 to 05), by the gestures of its hand."""
    pts = lambda r=None: [(round(p["at"], 4), p["bpm"]) for p in (r or a("project.tempo_map"))["points"]]
    sigs = lambda r=None: [(s["at"], s["numerator"], s["denominator"]) for s in (r or a("project.tempo_map"))["signatures"]]
    a.new(); r = a("debug.tempo_drag", **{"from": [6, 120], "to": [6, 101.3]})
    check("B the line of a bare tempo, dragged: the project's one tempo, a whole number", pts(r) == [(0, 101)], pts(r))
    a("edit.undo"); check("B one gesture, one step", pts() == [(0, 120)], pts()); a("edit.redo")
    r = a("debug.tempo_drag", **{"from": [6, 101], "to": [6, 104.26], "fine": True, "steps": 1}); check("B shift: tenths", pts(r)[0][1] != round(pts(r)[0][1]) or pts(r)[0][1] == 101, pts(r))
    a.new(Map((0, 120), (8, 60)), "bpm"); s = a.tone(RAMP.time(8), 1)
    r = a("debug.tempo_drag", **{"from": [8, 60], "to": [8, 80], "pick": [1]}); after = Map((0, 120), (8, 80))
    check("B a point raised: the object on its crotchet follows (I-TMP-03)", pts(r) == [(0, 120), (8, 80)] and near(a.at(s)[0], after.time(8)), (pts(r), a.at(s)))
    a("edit.undo"); check("B undone, object too", pts() == [(0, 120), (8, 60)] and near(a.at(s)[0], RAMP.time(8)), (pts(), a.at(s)))
    r = a("debug.tempo_drag", **{"from": [8, 60], "to": [4.03, 60], "snap": True, "steps": 6}); q = pts(r)[1][0]
    check("B a point carried with the snap: on a line of the grid", pts(r)[1][1] == 60 and near(q * 4, round(q * 4), 1e-3) and abs(q - 4) < .6, pts(r)); a("edit.undo")
    a("debug.tempo_band", pick=[1], act="delete"); check("B delete takes the point, never an object", pts() == [(0, 120)] and s in a.objs(), pts()); a("edit.undo")
    a("debug.tempo_band", pick=[0, 1], zone=[0, 8], act="copy"); a("debug.tempo_band", pick=[], zone=[12, 12], act="paste")
    check("B copied, pasted at the zone", (12, 120) in pts() and (20, 60) in pts(), pts()); a("edit.undo")
    a.new(); r = a("project.set_tempo_passage", **{"from": 4, "to": 10, "bpm": 90, "numerator": 3, "denominator": 4})
    check("B a passage: its tempo, its signature, and back (I-TMP-04)", pts(r)[-4:] == [(4, 120), (4, 90), (10, 90), (10, 120)] and sigs(r) == [(0, 4, 4), (4, 3, 4), (10, 4, 4)], r)
    a("debug.tempo_band", signature=1, act="delete"); check("B delete takes a change of signature (I-TMP-05)", (4, 3, 4) not in sigs(), sigs())
    a.new(); a("project.set_grid_mode", mode="bpm")
    r = a("debug.tempo_band", pick=[], act="mark", at=8.7, snap=True, pps=20)
    check("B a marker laid, from afar on a bar; selected, saying what holds (I-TMP-05)", sigs() == [(0, 4, 4), (8, 4, 4)] and r["signature"] == 1, (sigs(), r))
    a("debug.tempo_band", act="carry", at=6.9, snap=True, pps=60); check("B nearer, on a beat", sigs() == [(0, 4, 4), (7, 4, 4)], sigs()); a("edit.undo")
    a("debug.tempo_band", signature=1, act="carry", at=6.63); check("B without the snap, anywhere", sigs() == [(0, 4, 4), (6.63, 4, 4)], sigs()); a("edit.undo")
    a("debug.tempo_band", signature=1)
    a("debug.tempo_band", act="sign", choice="3/4"); check("B a signature chosen on it", sigs() == [(0, 4, 4), (8, 3, 4)], sigs())
    a("debug.tempo_band", signature=0, act="sign", choice="6/8"); check("B and on the first one", sigs() == [(0, 6, 8), (8, 3, 4)], sigs())
    a("debug.tempo_band", signature=0, act="delete"); check("B which never goes", sigs() == [(0, 6, 8), (8, 3, 4)], sigs())
    a("edit.undo"); a("edit.undo"); check("B one step each", sigs() == [(0, 4, 4), (8, 4, 4)], sigs()); a("edit.undo"); check("B the marker undone", sigs() == [(0, 4, 4)], sigs())
    a.new(RAMP); a("debug.tempo_band", show=True); path = os.path.join(WORK, "b.json"); a("project.save_as", path=path); a("project.new")
    off = a("debug.tempo_band")["shown"]; a("project.open", path=path)
    check("B shown or not: kept with the project", not off and a("debug.tempo_band")["shown"])
    a("project.set_tempo_map", points=[{"at": 0, "bpm": 90}, {"at": 8, "bpm": 90}]); a("project.set_tempo", bpm=100); check("B project.set_tempo still sets one tempo", {b for _, b in pts()} == {100}, pts())

PARTS = {"B": B, "M": M, "G": G, "C": C, "P": P, "T": T, "R": R, "S": S}
def run(tag):
    app = App(tag)
    try: PARTS[tag](app)
    except Exception: check("%s raised" % tag, False, traceback.format_exc())
    finally: app.close()
if __name__ == "__main__":
    with ThreadPoolExecutor(4) as ex: list(ex.map(run, sys.argv[2:] or list(PARTS)))
    shutil.rmtree(WORK, ignore_errors=True)
    print("\n%d checks, %d failed" % (TOTAL[0], len(FAILS))); sys.exit(1 if FAILS else 0)
