#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""What a plugin is told of the tempo (spec docs/spec/moteur/tempo.md, S-TMP-03 to 06): a probe writes it into the sound, a
24-bit export is read back, and each block is compared with the map reckoned by scenario_tempo_map.py, apart from the app.

  P  the project: a ramp and a jump, block by block; bars and signatures; the Main; one plain tempo
  G  a group's own tempo: its plugins, its content, a group inside, its sends; the Main and what is beside follow the project
  L  a looping group: with its own tempo the position comes back at each turn, without it goes on
  K  consolidated: the same as before, a group that starts before zero too
  I  the same in another process (isolated plugins)
  A  Melodyne, when it is there: the map its object follows, told again when it changes; its sound and its notes do not change
  V  the same while playing, captured from a virtual card

    ./scenario_tempo_plugins.py /path/to/objekat.app [P G …]

Exit: 0 if every assertion passes, 1 otherwise, 2 on bad usage.
"""
import os, sys, time, wave
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import numpy as np
import scenario_tempo_map as M
from scenario_tempo_map import Map, RAMP, JUMP, FLAT, SR, check

HUSH = os.path.join(M.WORK, "hush.wav")
with wave.open(HUSH, "wb") as w: w.setnchannels(2); w.setsampwidth(2); w.setframerate(SR); w.writeframes(b"\0" * SR * 4 * 60)

def hush(a, start, dur, lane=0): return a("object.add", path=HUSH, lane=lane, start=start, duration=dur)["id"]
def probe(a, host, what=0): return a("debug.add_test_plugin", host=host, type="beatProbe", what=what)["plugin"]
def bpm_at(m, t):
    """The tempo on the map, `t` seconds after its bar 1: a line in time between two points."""
    for (q0, x), (q1, y) in zip(m.p, m.p[1:]):
        if q1 > q0 and m.time(q0) <= t < m.time(q1): return x + (y - x) * (t - m.time(q0)) / (m.time(q1) - m.time(q0))
    return [x for q, x in m.p if q <= m.beat(t + 1e-7) + 1e-6][-1] if t >= 0 else m.p[0][1]
def stereo24(path):
    b = open(path, "rb").read(); k = b.index(b"data") + 8; x = np.frombuffer(b[k:k + (len(b) - k) // 6 * 6], np.uint8).reshape(-1, 3).astype(np.int32)
    return (((x[:, 0] << 8 | x[:, 1] << 16 | x[:, 2] << 24) >> 8) / 8388608.0).reshape(-1, 2) * 1000
def export(a, end, start=0.0):
    path = os.path.join(M.WORK, "p%d.wav" % time.time_ns())
    r = a("job.wait", id=a("export.run", path=path, format="wav", sample_rate=SR, bit_depth=24, dithering=False, start=start, end=end)["job_id"], timeout_ms=60000)
    return stereo24(path)
def blocks(x, lo, hi):
    """[(instant, left, right)] at the first sample of each block between two instants."""
    s = x[int(lo * SR):int(hi * SR)]; at = np.flatnonzero(np.abs(np.diff(s[:, 1])) > 2e-4) + 1
    return [((int(lo * SR) + k) / SR, s[k, 0], s[k, 1]) for k in at]
def follows(label, x, lo, hi, m, origin=0.0, fold=None):
    """Every block between `lo` and `hi` says the tempo and the position of `m` at its own start. `fold`: the instant the group sees."""
    b = [q for q in blocks(x, lo + .02, hi - .02)]; seen = fold or (lambda t: t); worst = max([(abs(p - m.beat(seen(t) - origin)), t, p, m.beat(seen(t) - origin)) for t, _, p in b] or [(9, 0, 0, 0)])
    tempo = max([(abs(v - bpm_at(m, seen(t) - origin)), t, v) for t, v, _ in b] or [(9, 0, 0)])
    check(label, len(b) > (hi - lo) * 40 and worst[0] < 1e-3 and tempo[0] < 2e-2, (len(b), "position", worst, "tempo", tempo))

def follows_loosely(label, x, lo, hi, m, origin=0.0, fold=None):
    """The same from a wave made at another rate: at any instant, the position of a block that began at most one block before."""
    seen = fold or (lambda t: t); bad = []; one = 512 / 44100 + 2e-3; ts = [lo + .05 + (hi - lo - .1) * k / 400 for k in range(401)]
    for t in ts:
        v, p = x[int(t * SR)]; a, b = m.beat(seen(t) - one - origin), m.beat(seen(t) + 1e-3 - origin)
        if not (a - 2e-3 <= p <= b + 2e-3 or seen(t) - one < seen(lo + 1e-6)) or min(abs(v - bpm_at(m, seen(t) - origin - d)) for d in (0, one / 2, one)) > .3: bad.append((t, v, p, a, b))
    check(label, not bad, (len(bad), bad[:3]))

def P(a):
    a.new(RAMP); i = hush(a, 0, 9); probe(a, i); follows("P a ramp: the tempo of the start of each block, the exact position", export(a, 9), 0, 9, RAMP)
    a.map(JUMP); follows("P a jump", export(a, 9), 0, 9, JUMP)
    a.new(); i = hush(a, 0, 4); probe(a, i); follows("P one plain tempo", export(a, 4), 0, 4, FLAT)
    a.new(); a("project.set_tempo_map", points=FLAT.json(), signatures=[{"at": 0, "numerator": 4, "denominator": 4}, {"at": 6, "numerator": 3, "denominator": 4}, {"at": 12, "numerator": 7, "denominator": 8}])
    i = hush(a, 0, 10); probe(a, i, 1); x = export(a, 10); got = [(round(x[int(t * SR), 0], 2), round(x[int(t * SR), 1] * 10)) for t in (.5, 2.5, 3.2, 4.8, 6.2, 8)]
    check("P the bar and its signature, one bar cut short", got == [(0, 404), (4, 404), (6, 304), (9, 304), (12, 708), (15.5, 708)], got)
    a.new(RAMP); hush(a, 0, 6); main = next(s["id"] for s in a("stem.list")["stems"] if s.get("is_main") or s["name"] == "Main"); probe(a, main); follows("P the Main follows the project", export(a, 6), 0, 6, RAMP)

OWN = Map((0, 90), (4, 90), (4, 150), (10, 75))
def owned(a, ids, m=OWN):
    g = a("group.create", ids=ids)["id"]; a("group.expand", id=g, expanded=True)
    a("project.set_grid_mode", mode="time"); a("group.set_own_tempo", id=g, on=True); a("group.set_tempo_map", id=g, points=m.json()); a("project.set_grid_mode", mode="bpm")
    return g
def G(a):
    a.new(RAMP); c = hush(a, 1, 4); g = owned(a, [c]); probe(a, c); f = a("group.tempo", id=g)["origin"]
    check("G its bar 1 is its start", abs(f - 1) < 1e-6, f)
    follows("G what it contains follows the group", export(a, 6), 1, 5, OWN, 1)
    a.new(RAMP); c = hush(a, 1, 4); g = owned(a, [c]); probe(a, g); follows("G its own plugins too", export(a, 6), 1, 5, OWN, 1)
    a.new(RAMP); c = hush(a, 1, 4); n = a("group.create", ids=[c])["id"]; a("group.expand", id=n, expanded=True); g = owned(a, [n]); probe(a, n)
    b = hush(a, 6, 3); probe(a, b); x = export(a, 9)
    follows("G a group inside, with no tempo of its own", x, 1, 5, OWN, 1); follows("G what is beside follows the project", x, 6, 9, RAMP)
    a.new(RAMP); c = hush(a, 1, 4); g = owned(a, [c]); u = a("aux.create", name="U", start=0.0, end=9.0, lane=6)["id"]; a("send.create", id=g, aux=u, follows_mix=False); a("send.set_level", id=g, aux=u, db=0)
    s = next(s for s in a("send.list", id=g)["sends"] if s["aux"] == u); probe(a, s["chain_host"]); follows("G the plugins of its sends", export(a, 6), 1, 5, OWN, 1)
    a.new(RAMP); c = hush(a, 1, 4); g = owned(a, [c]); main = next(s["id"] for s in a("stem.list")["stems"] if s.get("is_main") or s["name"] == "Main"); probe(a, main); follows("G the Main keeps the project's", export(a, 6), 1, 5, RAMP)

def looped(a, own, lo=.5, hi=2.0):
    a.new(RAMP); c = hush(a, 1, 8); g = owned(a, [c]) if own else a("group.create", ids=[c])["id"]
    a("group.expand", id=g, expanded=True); a("object.set_loop", id=g, enabled=True); a("object.set_loop_range", id=g, start=lo, end=hi); return g, c
def fold(t, s=1.0, lo=.5, hi=2.0): return s + lo + (t - s) % (hi - lo)
def turns(label, x, m, origin, f, how=follows):
    for k in range(3): how("%s, turn %d" % (label, k + 1), x, 1 + 1.5 * k, 2.5 + 1.5 * k, m, origin, f)
def L(a):
    g, c = looped(a, True); probe(a, g); turns("L its own tempo: its plugins' position comes back", export(a, 7), OWN, 1, fold)
    g, c = looped(a, True); probe(a, c); turns("L and that of its content's", export(a, 7), OWN, 1, fold)
    g, c = looped(a, False); probe(a, g); follows("L no tempo of its own: it goes on with the project", export(a, 7), 1, 7, RAMP)
    g, c = looped(a, False); probe(a, c); follows("L its content's too", export(a, 7), 1, 7, RAMP)

def done(a, r): a("job.wait", id=r["job_id"], timeout_ms=60000) if "job_id" in r else a("wait_idle", timeout_ms=60000)
def K(a):
    def make(label, g, end):
        d = os.path.join(M.WORK, label.replace(" ", "")); os.makedirs(d); a("project.save_as", path=os.path.join(d, "k.json")); done(a, a("consolidate.make", id=g)); check(label + ": it is one", a("object.get", id=g)["kind"] != "group"); return export(a, end)
    a.new(RAMP); c = hush(a, 1, 4); probe(a, c); follows_loosely("K a lone object on the ramp", make("K lone", c, 6), 1, 5, RAMP)
    a.new(RAMP); c = hush(a, 1, 4); g = owned(a, [c]); probe(a, g); follows_loosely("K a group with its own tempo", make("K own", g, 6), 1, 5, OWN, 1)
    g, c = looped(a, True); probe(a, g); turns("K a loop with its own tempo", make("K loop", g, 7), OWN, 1, fold, follows_loosely)
    a.new(RAMP); c = hush(a, 1, 4); g = owned(a, [c]); probe(a, c); a("object.move", id=g, start=-1.0); o = a("group.tempo", id=g)["origin"]
    follows_loosely("K one that starts before zero", make("K before zero", g, 4), 0, 3, OWN, o)

def I(a):
    a("audio.set_plugin_isolation", mode="all", plugins=[])
    try:
        a.new(RAMP); c = hush(a, 1, 4); g = owned(a, [c]); probe(a, c); b = hush(a, 6, 3); probe(a, b); x = export(a, 9)
        follows("I in another process: the group's", x, 1, 5, OWN, 1); follows("I the project's", x, 6, 9, RAMP)
        check("I it did go through a host", os.path.exists(FAR), "no mark left by the render")
    finally: a("audio.set_plugin_isolation", mode="off", plugins=[])

def V(a):
    a.new(RAMP); c = hush(a, 1, 3); g = owned(a, [c]); probe(a, c); b = hush(a, 4.5, 2); probe(a, b); a("wait_idle", timeout_ms=60000)
    path = os.path.join(M.WORK, "live.wav"); a("transport.seek", seconds=0.0); a("audio.virtual.capture", on=True, seconds=20); a("transport.play"); time.sleep(7); a("transport.stop"); a("audio.virtual.capture", on=False, path=path)
    x = LIVE(path); s = np.flatnonzero(np.abs(x[:, 0]) > 1); lag = s[0] / SR - 1 if len(s) else 0
    def line(label, lo, hi, m, origin):
        b = blocks(x, lo + lag + .05, hi + lag - .05); d = [p - m.beat(t - lag - origin) for t, _, p in b]
        check(label, len(b) > 50 and max(map(abs, d)) < .02 and max(abs(v - bpm_at(m, t - lag - origin)) for t, v, _ in b) < .5, (len(b), lag, d[:4]))
    line("V while playing: the group's", 1, 4, OWN, 1); line("V the project's", 4.5, 6.5, RAMP, 0)
def LIVE(path):
    b = open(path, "rb").read(); f = b.index(b"fmt ") + 8; ch, bits = int.from_bytes(b[f + 2:f + 4], "little"), int.from_bytes(b[f + 14:f + 16], "little"); k = b.index(b"data") + 8
    if bits != 32: raise RuntimeError("a capture of %d bits" % bits)
    return np.frombuffer(b[k:k + (len(b) - k) // (4 * ch) * 4 * ch], "<f4").reshape(-1, ch)[:, :2].astype(float) * 1000

def A(a):
    a("plugin.scan"); ok = None
    for _ in range(120):
        r = a("plugin.list_available", filter="melodyne")
        if not r["scanning"]: break
        time.sleep(.5)
    ok = next((p["identifier"] for p in r["plugins"] if p["format"] == "VST3"), None)
    if not ok: print("skip  A no Melodyne on this computer"); return
    def told(i): a("wait_idle", timeout_ms=60000); time.sleep(.5); return a("debug.ara_tempo", id=i)["told"]
    def worst(t, m, origin, lo, hi): ts = np.linspace(lo, hi, 200); return max(abs(np.interp(x, *zip(*t["tempo"])) - m.beat(x - origin)) for x in ts)
    def notes(i): return [(n["pitch"], round(n["start"], 3)) for n in a("object.ara.notes", id=i)["notes"]]
    def sound(): x = export(a, 7); return x
    a.new(); i = a("object.add", path=M.TONE, lane=0, start=1.0, duration=4.0)["id"]; b = a("object.add", path=M.TONE, lane=2, start=1.0, duration=4.0)["id"]
    for o in (i, b): a("plugin.add", host=o, identifier=ok, format="VST3"); a("object.ara.wait_analysis", id=o, timeout_ms=60000)
    t = told(i); had, was = notes(i), sound(); check("A one tempo: the project's", worst(t, FLAT, 0, 0, 9) < 1e-6 and t["reads"] > 0, t)
    a("project.set_grid_mode", mode="time"); a.map(RAMP); t = told(i); n = t["reads"]
    check("A a ramp: the project's map, and Melodyne asked for it", worst(t, RAMP, 0, 0, 9) < 5e-3 and n > 0, (worst(t, RAMP, 0, 0, 9), n)); check("A both objects follow the same one", told(b)["context"] == t["context"])
    a.map(JUMP); t2 = told(i); check("A changed: told again", worst(t2, JUMP, 0, 0, 12) < 1e-3 and t2["reads"] > (n if t2["context"] == t["context"] else 0), (worst(t2, JUMP, 0, 0, 12), t2["reads"]))
    a.map(RAMP, signatures=[{"at": 0, "numerator": 4, "denominator": 4}, {"at": 8, "numerator": 3, "denominator": 4}]); check("A its bars too", told(i)["bars"] == [[0, 4, 4], [8, 3, 4]], told(i)["bars"])
    g = owned(a, [i]); a("project.set_grid_mode", mode="time"); t = told(i); check("A in a group with its own tempo: the group's, from its bar 1", worst(t, OWN, 1, 1, 7) < 5e-3, worst(t, OWN, 1, 1, 7))
    check("A the other one keeps the project's", worst(told(b), RAMP, 0, 0, 9) < 5e-3 and told(b)["context"] != t["context"])
    now = sound(); check("A same notes, same sound", had == notes(i) and len(was) == len(now) and np.abs(was - now).max() < 1e-1, (had[:3], notes(i)[:3], np.abs(was - now).max()))
    a("edit.undo"); a("group.set_own_tempo", id=g, on=False) if a("group.tempo", id=g)["own"] else None; check("A its tempo removed: the project's again", worst(told(i), RAMP, 0, 0, 9) < 5e-3)

FAR = os.path.join(M.WORK, "far")
if __name__ == "__main__":
    os.environ["OP_FAR_PROBE"] = FAR
    M.PARTS.clear(); M.PARTS.update({"P": P, "G": G, "L": L, "K": K, "I": I, "A": A, "V": V})
    with M.ThreadPoolExecutor(4) as ex: list(ex.map(M.run, sys.argv[2:] or list(M.PARTS)))
    M.shutil.rmtree(M.WORK, ignore_errors=True)
    print("\n%d checks, %d failed" % (M.TOTAL[0], len(M.FAILS))); sys.exit(1 if M.FAILS else 0)
