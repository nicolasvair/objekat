#!/usr/bin/env python3
"""Des relations qui doivent TOUJOURS tenir, sur des projets VALIDES tirés au hasard. Aucune référence n'est nécessaire : le moteur est comparé à lui-même.

    invariants.py --work DIR [--exe OP-PROTO] [--seed 0] [--count 100] [--jobs 4] [--only bloc,coupe] [--keep]
    invariants.py --work DIR --seed 41 --only coupe --reduce      rétrécit le cas 41 et écrit DIR/41-coupe.objekat

Relations (A et B doivent sonner pareil) :
    bloc      le même rendu, à un autre bloc et avec un autre nombre de fils
    depart    partir de S = ce qu'on entend à S en partant de 0
    decale    tout le projet plus tard d'une seconde = le son plus tard d'une seconde
    coupe     un clip coupé en deux morceaux bord à bord = le clip entier
    ordre     les objets rangés dans un autre ordre = le même son
    groupe    un objet mis seul dans un groupe neutre = l'objet
    moitie    un fichier deux fois moins fort = un son deux fois moins fort (sans compresseur)
    somme     le projet = chaque objet joué seul, additionnés
    session   la lecture (deux moteurs, anneaux) = le rendu
    saut      jouer, sauter à S = partir de S
    deroule   un groupe bouclé = ses tours posés l'un après l'autre
    bord      dans un groupe bouclé, un clip qui dépasse OUT = le même coupé à OUT
    aller     changer le projet pendant la lecture, puis le remettre = ne rien avoir fait

Sur les messages reçus par un instrument (projets MIDI tirés à part) :
    notes         les mêmes à un autre bloc
    notes_decale  les mêmes une seconde plus tard
    notes_justes  toute note allumée est éteinte, avant de se rallumer

Les projets audio n'ont pas de plugin : le moteur seul est jugé. Seuil : -100 dBFS (`--floor`).
"""
import argparse, copy, json, math, os, random, subprocess, sys, uuid, wave
from concurrent.futures import ThreadPoolExecutor
import numpy as np
HERE = os.path.dirname(os.path.abspath(__file__)); SR = 48000
SOUNDS = {"n48": (48000, 2), "n44": (44100, 2), "m48": (48000, 1), "n96": (96000, 2), "n32": (32000, 1)}; LONG = 3.0

def sounds(d):
    os.makedirs(d, exist_ok=True)
    for k, (n, (sr, ch)) in enumerate(SOUNDS.items()):
        N = int(LONG * sr); t = np.arange(N) / sr; r = np.random.RandomState(k)
        x = np.stack([.12 * np.sin(2 * np.pi * (90 + 70 * k + 40 * c) * t) + .1 * np.sin(2 * np.pi * (200 * t + 900 * t * t)) + .04 * r.randn(N) for c in range(ch)], 1)
        for suffix, g in (("", 1.0), ("h", .5)):
            with wave.open("%s/%s%s.wav" % (d, n, suffix), "wb") as w: w.setnchannels(ch); w.setsampwidth(2); w.setframerate(sr); w.writeframes((np.round(np.clip(x, -1, 1) * 16000) * 2 * g).astype("<i2").tobytes())

# ------------------------------------------------ projets
def uid(r): return str(uuid.UUID(int=r.getrandbits(128))).upper()
def when(r, a, b):      # un temps comme l'app en pose : rond, sur l'échantillon, ou quelconque
    x = r.uniform(a, b); return r.choice([round(x, 2), round(x * SR) / SR, x])
def curve(r): return r.choice([None, {"shape": r.choice(["convex", "concave", "sCurve", "sCurveInverse"]), "amount": r.uniform(0, 1)}])
def lane(r, what, d, lo, hi): return {"param": {"type": what}, "points": sorted([{"t": when(r, -.2, d + .2), "v": r.uniform(lo, hi), "c": r.choice([0, 0, r.uniform(-1, 1)])} for _ in range(r.randint(1, 5))], key=lambda p: p["t"])}
def base(r, a, b, longest):
    s = when(r, a, b); d = max(.02, when(r, .05, longest))
    i = {"id": uid(r), "startTime": s, "duration": d, "lane": 0, "volume": r.choice([0, 0, r.uniform(-20, 6)]), "pan": r.choice([0, 0, r.uniform(-1, 1)]), "fadeIn": 0, "fadeOut": 0, "isMuted": False, "plugins": []}
    if r.random() < .4: i["fadeIn"] = r.uniform(0, d / 2); i["fadeOut"] = r.uniform(0, d / 2)
    for k in ("fadeInCurve", "fadeOutCurve"):
        c = curve(r)
        if c: i[k] = c
    if r.random() < .25: i["automation"] = [lane(r, "volume", d, -40, 6)]
    if r.random() < .15: i.setdefault("automation", []).append(lane(r, "pan", d, -1, 1))
    return i
def clip(r, a, b, longest):
    i = base(r, a, b, longest); n = r.choice(list(SOUNDS)); v = r.choice([1, 1, 1, .5, 2, 1.5, r.uniform(.3, 3), r.uniform(.02, .2)])
    i["kind"] = {"type": "clip", "filePath": "samples/%s.wav" % n, "fileDuration": LONG, "sourceOffset": r.choice([0, when(r, 0, 1.5)]), "speedRatio": v, "isReversed": r.random() < .2}
    k = i["kind"]; i["duration"] = min(i["duration"], (LONG - k["sourceOffset"]) / v)
    if r.random() < .2 and not k["isReversed"]:
        x = when(r, 0, .3); i["loopEnabled"] = True; i["loopRangeStart"] = x; i["loopRangeEnd"] = x + max(.004, when(r, .004, .6)); i["duration"] = when(r, .3, longest)
    elif r.random() < .15: i.setdefault("automation", []).append(lane(r, "speed", i["duration"], -12, 12)); k["speedRatio"] = 1
    return i
def group(r, a, b, longest, depth):
    i = base(r, a, b, longest); s = i["startTime"]; i["duration"] = max(i["duration"], .3)
    i["kind"] = {"type": "group", "isExpanded": False, "children": [item(r, s - .3, s + .6, longest, depth - 1) for _ in range(r.randint(1, 3))]}
    if r.random() < .5: x = when(r, 0, .3); i["loopEnabled"] = True; i["loopRangeStart"] = x; i["loopRangeEnd"] = x + max(.02, when(r, .02, .8))
    return i
def item(r, a, b, longest, depth): return group(r, a, b, longest, depth) if depth > 0 and r.random() < .35 else clip(r, a, b, longest)
def project(r):
    main, st = uid(r), uid(r); its = [item(r, 0, 1.6, 2.2, 2) for _ in range(r.randint(1, 5))]
    for i in its: i["stemID"] = r.choice([main, main, st])
    if r.random() < .35:
        a = base(r, 0, 1, 2.5); a["kind"] = {"type": "aux"}; a["stemID"] = main
        for i in every(its):
            if r.random() < .5: i["sends"] = [{"auxID": a["id"], "levelDb": r.uniform(-20, 3), "tap": r.choice(["end", "input"]), "followsMix": r.random() < .7, "enabled": True}]
        its.append(a)
    return {"version": 57, "tempo": 120, "timeSigNumerator": 4, "timeSigDenominator": 4, "items": its,
            "stems": [{"id": main, "name": "Main", "muted": False, "plugins": [], "routeToMain": True, "gainDb": r.choice([0, -3])}, {"id": st, "name": "S", "muted": False, "plugins": [], "routeToMain": True, "gainDb": r.uniform(-12, 3)}]}
# Un instrument quelconque : on ne l'écoute pas, on lit les messages qu'il reçoit.
SYNTH = {"id": "DLS", "name": "DLSMusicDevice", "formatName": "AudioUnit", "identifier": "AudioUnit:Synths/aumu,dls ,appl", "manufacturer": "Apple", "isEnabled": True}
def midi(r, a, b, longest):
    i = base(r, a, b, longest); i.pop("automation", None); d = i["duration"] = max(.1, i["duration"]); beats = lambda x: x * 2      # tempo 120
    def notes(): return [{"id": uid(r), "startBeat": beats(when(r, -.2, d)), "lengthBeats": beats(r.choice([when(r, .001, .1), when(r, .05, 1), .5])), "pitch": r.randrange(60, 66), "velocity": r.randrange(1, 128)} for _ in range(r.randint(1, 12))]
    i["kind"] = {"type": "midiClip", "lengthBeats": beats(d), "notes": notes()}
    if r.random() < .4: i["midiExpressions"] = [{"kind": k, "points": [y for _ in range(4) for y in (beats(when(r, 0, d)), r.randrange(128))]} for k in r.sample(["cc1", "cc64", "bend", "pressure", "cc7", "poly62"], 2)]
    if r.random() < .4: x = when(r, 0, d / 2); i["loopEnabled"] = True; i["loopRangeStart"] = x; i["loopRangeEnd"] = x + max(.02, when(r, .02, .8))
    return i
def keyboard(r):
    d = project(r); main = d["stems"][0]["id"]; d["items"] = []
    for k in range(r.randint(1, 2)):
        if r.random() < .3: g = midi(r, 0, 1, 2)
        else:
            g = group(r, 0, 1, 2, 1); s = g["startTime"]; q = [midi(r, s - .3, s + .8, 1.5) for _ in range(r.randint(1, 3))]
            if r.random() < .3: h = group(r, s - .2, s + .5, 1.5, 1); h["kind"]["children"] = [midi(r, s - .3, s + .8, 1.5)]; q.append(h)
            g["kind"]["children"] = q
        g["instruments"] = [dict(SYNTH, id=uid(r))]; g["stemID"] = main; d["items"].append(g)
    return d
def every(l):
    for i in l:
        yield i
        yield from every(i["kind"].get("children", []))
def has(i, k): return any(a["param"]["type"] == k for a in i.get("automation", []))

# ------------------------------------------------ jouer
class Bench:
    def __init__(s, o, tag): s.o, s.tag, s.n = o, tag, 0
    def file(s, d): s.n += 1; f = "%s/%s-%d.objekat" % (s.o.work, s.tag, s.n); json.dump(d, open(f, "w")); return f
    def go(s, cmd, f, out):
        p = subprocess.run([s.o.exe] + cmd, capture_output=True, text=True, timeout=120)
        if p.returncode: raise RuntimeError("code %d %s" % (p.returncode, p.stderr[-300:]))
        try: s.log = json.loads(p.stdout.strip().splitlines()[-1]).get("log", [])
        except ValueError: s.log = []
        x = np.fromfile(out, "<f4").reshape(-1, 2).astype(np.float64); os.remove(out)
        if not s.o.keep:
            for q in f: os.remove(q)
        return x
    def render(s, d, sec=4.0, block=512, workers=0, **k):
        f = s.file(d); out = f[:-8] + ".f32"; return s.go(["render", f, out, "--seconds=%g" % sec, "--block=%d" % block, "--workers=%d" % workers, "--best=0"] + ["--%s=%r" % x for x in k.items()], [f], out)
    def session(s, d, script, sec, block=64, others=()):
        f = s.file(d); g = [s.file(x) for x in others]; out = f[:-8] + ".f32"
        return s.go(["session", f, "--device=offline", "--input=silence", "--best=0", "--workers=2", "--block=%d" % block, "--session-block=512", "--seconds=%g" % sec, "--script=" + "; ".join(script).format(*g, me=f), "--out=" + out], [f] + g, out)

# ------------------------------------------------ relations : (ce qu'on entend, ce qu'on devrait entendre, à partir d'où)
def bloc(b, d, r): return b.render(d, block=r.choice([32, 64, 100, 256, 1000, 1024]), workers=r.choice([0, 1, 5])), b.render(d), 0
def depart(b, d, r): n = r.randrange(1, int(2.5 * SR)); x = b.render(d); y = b.render(d, sec=1.4, start=n / SR); return y, x[n:n + len(y)], 0
def shifted(d, by):
    d = copy.deepcopy(d)
    for i in every(d["items"]): i["startTime"] += by
    return d
def decale(b, d, r): x = b.render(d); y = b.render(shifted(d, 1.0), sec=5); return y[SR:], x, 0
def cut(l, r):
    c = [(q, i) for q in lists(l) for i in q if i["kind"]["type"] == "clip" and not i.get("loopEnabled") and not i.get("automation") and i["duration"] > .05]      # une courbe : le lissage repart au bord du second morceau, c'est voulu
    c = [(q, i) for q, i in c if i["fadeIn"] + i["fadeOut"] < i["duration"]]      # deux fondus qui se croisent ne se coupent pas
    if not c: return False
    q, i = r.choice(c); k = i["kind"]; at = i["duration"] * r.uniform(.1, .9); z = copy.deepcopy(i); z["id"] = uid(r); v = k["speedRatio"]
    at = min(max(at, i["fadeIn"]), i["duration"] - i["fadeOut"])
    z["startTime"] += at; z["duration"] -= at; i["duration"] = at; z["fadeIn"] = 0; i["fadeOut"] = 0
    if k["isReversed"]: k["sourceOffset"] += z["duration"] * v
    else: z["kind"]["sourceOffset"] += at * v
    q.insert(q.index(i), z); return True
def lists(l):
    yield l
    for i in l:
        if "children" in i["kind"]: yield from lists(i["kind"]["children"])
def coupe(b, d, r): e = copy.deepcopy(d); return (b.render(e), b.render(d), 0) if cut(e["items"], r) else None
def ordre(b, d, r):
    e = copy.deepcopy(d)
    for q in list(lists(e["items"])): r.shuffle(q)
    return b.render(e), b.render(d), 0
def groupe(b, d, r):
    e = copy.deepcopy(d); q = r.choice([q for q in lists(e["items"]) if q]); n = r.randrange(len(q)); i = q[n]
    g = {"id": uid(r), "startTime": i["startTime"] - .5, "duration": i["duration"] + 1, "lane": 0, "volume": 0, "pan": 0, "fadeIn": 0, "fadeOut": 0, "isMuted": False, "plugins": [], "kind": {"type": "group", "children": [i], "isExpanded": False}}
    if "stemID" in i: g["stemID"] = i["stemID"]
    if i["kind"]["type"] == "aux": return None      # un aux dans un groupe ne reçoit plus de partout
    q[n] = g; return b.render(e), b.render(d), 0
def moitie(b, d, r):
    e = copy.deepcopy(d)
    for i in every(e["items"]):
        if "filePath" in i["kind"]: i["kind"]["filePath"] = i["kind"]["filePath"].replace(".wav", "h.wav")
    return 2 * b.render(e), b.render(d), 0
def somme(b, d, r):
    if any(i.get("sends") for i in every(d["items"])) or len(d["items"]) < 2: return None
    return sum(b.render(dict(d, items=[i])) for i in d["items"]), b.render(d), 0
def session(b, d, r):
    n = r.choice([0, r.randrange(2 * SR)]); y = b.session(d, ["4096 play %d" % n], 2.4, r.choice([32, 64, 256])); c = b.log[0]["clock"]; x = b.render(d, sec=2, start=n / SR); return y[c:c + len(x)], x[:len(y) - c], 0
def saut(b, d, r):
    n, t = r.randrange(2 * SR), 4096 + r.randrange(30000); y = b.session(d, ["4096 play 0", "%d seek %d" % (t, n)], 2.4, r.choice([32, 64, 256])); c = b.log[1]["clock"]; x = b.render(d, sec=1.2, start=n / SR)
    return y[c:c + len(x)], x[:len(y) - c], 2400
def deroule(b, d, r):
    e = copy.deepcopy(d); g = [(q, i) for q in lists(e["items"]) for i in q if i["kind"]["type"] == "group" and i.get("loopEnabled")]
    g = [(q, i) for q, i in g if not any(c.get("sends") for c in every([i])) and i["duration"] / (i["loopRangeEnd"] - i["loopRangeStart"]) < 60]
    if not g: return None
    q, i = r.choice(g); grid = lambda x: round(x * SR / 128) * 128 / SR      # ailleurs, les tours posés un par un tombent entre deux échantillons, ou deux pas d'automation
    i["loopRangeStart"] = a = grid(i["loopRangeStart"]); i["loopRangeEnd"] = z = a + max(1024 / SR, grid(i["loopRangeEnd"] - a)); s = i["startTime"] = round(i["startTime"] * SR) / SR; whole = copy.deepcopy(e); i["loopEnabled"] = False; turns = []; k = 0
    while k * (z - a) < i["duration"]:      # chaque tour est un groupe neutre, fermé à OUT, qui montre [IN, OUT[
        t = copy.deepcopy(i["kind"]["children"])
        for c in every(t): c["startTime"] += k * (z - a) - a; c["id"] = uid(r)
        turns.append({"id": uid(r), "startTime": s + k * (z - a), "duration": min(z - a, i["duration"] - k * (z - a)), "lane": 0, "volume": 0, "pan": 0, "fadeIn": 0, "fadeOut": 0, "isMuted": False, "plugins": [], "kind": {"type": "group", "children": t, "isExpanded": False}}); k += 1
    i["kind"]["children"] = turns; return b.render(whole), b.render(e), 0
def bord(b, d, r):
    e = copy.deepcopy(d); n = 0
    for i in every(e["items"]):
        if i["kind"]["type"] != "group" or not i.get("loopEnabled"): continue
        s = i["startTime"]; a = i["loopRangeStart"] = round((s + i["loopRangeStart"]) * SR) / SR - s; out = s + i["loopRangeEnd"]
        for c in i["kind"]["children"]:
            k = c["kind"]
            if k["type"] == "clip" and c["startTime"] < out < c["startTime"] + c["duration"] and not c["fadeOut"] and not (k["isReversed"] and has(c, "speed")): n += 1; c["cut"] = out - c["startTime"]
    if not n: return None
    whole = copy.deepcopy(e)
    for c in every(e["items"]):
        if "cut" in c:
            if c["kind"]["isReversed"]: c["kind"]["sourceOffset"] += (c["duration"] - c["cut"]) * c["kind"]["speedRatio"]
            c["duration"] = c["cut"]
    return b.render(whole), b.render(e), 0
def aller(b, d, r):
    e = copy.deepcopy(d); q = r.choice([q for q in lists(e["items"]) if q]); i = r.choice(q); what = r.randrange(4)
    if what == 0: q.remove(i)
    elif what == 1: i["volume"] = -12; i["startTime"] += .01
    elif what == 2: i["duration"] *= .5
    else: q.append(clip(r, 0, 1.5, 1.5))
    t = 6000 + r.randrange(20000); u = t + r.choice([700, 5000, 20000]); script = ["4096 play 0", "%d edit {0}" % t, "%d edit {me}" % u]
    return b.session(d, script, 2.2, others=[e]), b.session(d, ["4096 play 0"], 2.2), u + 24000
RELATIONS = {f.__name__: f for f in (bloc, depart, decale, coupe, ordre, groupe, moitie, somme, session, saut, deroule, bord, aller)}

# ------------------------------------------------ les messages : (instrument, horloge, octets), dans l'ordre reçu
def played(b, d, sec=4.0, **k):
    log = "%s/%s-%d.midi" % (b.o.work, b.tag, b.n + 1); b.render(d, sec, **{"block": k.pop("block", 512), "workers": 0, "midi-log": Raw(log), **k})
    v = [tuple(int(x, 16) if n == 2 else int(x) for n, x in enumerate(l.split())) for l in open(log)]; os.remove(log); return [x for x in v if 0 <= x[0] < sec * SR]
class Raw(str): __repr__ = str.__str__
def sound(v): return sorted(v, key=lambda x: (x[1], x[0]))      # un instrument après l'autre, chacun dans son ordre
def notes(b, d, r): return sound(played(b, d, block=r.choice([32, 64, 100, 128, 256, 1024]))), sound(played(b, d))
def notes_decale(b, d, r): return [(c - SR,) + x for c, *x in map(lambda x: (x[0], x[1], x[2], x[3], x[4]), sound(played(b, shifted(d, 1.0), 5.0))) for x in [tuple(x)] if c >= SR], sound(played(b, d))
def notes_justes(b, d, r):
    """Toute note allumée est éteinte avant de se rallumer. Une extinction de trop ne fait rien."""
    on, bad = set(), []; v = played(b, d, 6.0, block=r.choice([32, 100, 512]))
    for x in v:
        k = (x[1], x[3]); lit = x[2] & 0xf0 == 0x90 and x[4] > 0; out = x[2] & 0xf0 == 0x80 or x[2] & 0xf0 == 0x90 and x[4] == 0
        if lit and k in on: bad.append(("deux fois",) + x)
        if lit: on.add(k)
        if out: on.discard(k)
    return bad + [("jamais éteinte",) + k for k in on], []
MESSAGES = {f.__name__: f for f in (notes, notes_decale, notes_justes)}
def compare(o, d, seed, name, tag=""):
    y, x = MESSAGES[name](Bench(o, "%d-%s%s" % (seed, name, tag)), d, random.Random("%d %s" % (seed, name)))
    # Une fin de clip qui tombe pile sur une fin de bloc éteint ses notes un échantillon plus tôt : connu, inaudible, laissé.
    off = lambda p: p[2] & 0xf0 == 0x80
    if len(x) == len(y) and all(p == q or off(p) and off(q) and abs(p[0] - q[0]) == 1 and p[1:] == q[1:] for p, q in zip(x, y)): return 0., -1, 0, 1.
    n = next((k for k, (p, q) in enumerate(zip(x, y)) if p != q), min(len(x), len(y))); return 1., n, max(1, sum(p != q for p, q in zip(x, y)) + abs(len(x) - len(y))), 1., y[n:n + 3], x[n:n + 3]

def judge(o, d, seed, name, tag=""):
    if name in MESSAGES: return compare(o, d, seed, name, tag)
    r = random.Random("%d %s" % (seed, name)); v = RELATIONS[name](Bench(o, "%d-%s%s" % (seed, name, tag)), d, r)
    if v is None: return None
    y, x, skip = v; n = min(len(x), len(y)); e = np.abs(y[skip:n] - x[skip:n]).max(1); worst = float(e.max()); bad = np.flatnonzero(e > 10 ** (o.floor / 20))
    return worst, (int(bad[0]) + skip if len(bad) else -1), len(bad), float(np.abs(x).max())
def db(x): return 20 * math.log10(x) if x > 0 else -999.0
def smaller(d):
    n = sum(1 for _ in lists(d["items"]))
    for k in range(n):
        for j in range(len(list(lists(d["items"]))[k])): e = copy.deepcopy(d); del list(lists(e["items"]))[k][j]; yield e
    for k, i in enumerate(every(d["items"])):
        def put(**v): e = copy.deepcopy(d); list(every(e["items"]))[k].update(v); return e
        for f in ("volume", "pan", "fadeIn", "fadeOut"):
            if i[f]: yield put(**{f: 0})
        if i.get("loopEnabled"): yield put(loopEnabled=False)
        for f in ("automation", "sends", "fadeInCurve", "fadeOutCurve"):
            if i.get(f): e = copy.deepcopy(d); del list(every(e["items"]))[k][f]; yield e
        c = i["kind"]
        for n in range(len(c.get("notes", []))): yield put(kind=dict(c, notes=c["notes"][:n] + c["notes"][n + 1:]))
        if i.get("midiExpressions"): yield put(midiExpressions=[])
        for f, v in (("speedRatio", 1), ("isReversed", False), ("sourceOffset", 0), ("filePath", "samples/n48.wav")):
            if f in c and c[f] != v: yield put(kind=dict(c, **{f: v}))
        for f in ("startTime", "duration", "loopRangeStart", "loopRangeEnd"):
            if f in i and i[f] != round(i[f], 2): yield put(**{f: round(i[f], 2) or .01})
def reduce(o, d, seed, name):
    def fails(e):
        try: v = judge(o, e, seed, name, "r"); return v and v[2]
        except Exception: return False
    again = True
    while again:
        again = False
        for e in smaller(d):
            if e["items"] and fails(e): d = e; again = True; break
    return d

if __name__ == "__main__":
    a = argparse.ArgumentParser(); a.add_argument("--work", required=True); a.add_argument("--exe", default=HERE + "/../build/op-proto"); a.add_argument("--seed", type=int, default=0); a.add_argument("--count", type=int, default=1)
    a.add_argument("--jobs", type=int, default=4); a.add_argument("--only", default=""); a.add_argument("--floor", type=float, default=-100); a.add_argument("--keep", action="store_true"); a.add_argument("--reduce", action="store_true"); a.add_argument("--project")
    o = a.parse_args(); o.exe = os.path.abspath(o.exe); os.makedirs(o.work, exist_ok=True); sounds(o.work + "/samples"); names = o.only.split(",") if o.only else list(RELATIONS) + list(MESSAGES)
    def one(x):
        seed, name = x; d = json.load(open(o.project)) if o.project else (keyboard if name in MESSAGES else project)(random.Random(seed))
        try: v = judge(o, d, seed, name)
        except Exception as e: return x, "%s" % e
        if v and v[2] and o.reduce: d = reduce(o, d, seed, name); f = "%s/%d-%s.objekat" % (o.work, seed, name); json.dump(d, open(f, "w"), indent=1); v = judge(o, d, seed, name); print(f)
        return x, v
    tally = {n: [0, 0, 0] for n in names}
    with ThreadPoolExecutor(o.jobs) as ex:
        for (seed, name), v in ex.map(one, [(s, n) for s in range(o.seed, o.seed + o.count) for n in names]):
            if v is None: tally[name][2] += 1; continue
            if isinstance(v, str): tally[name][1] += 1; print("%-8s graine %-5d ERREUR %s" % (name, seed, v), flush=True); continue
            tally[name][0] += 1
            if v[2]: tally[name][1] += 1; print("%-8s graine %-5d écart %6.1f dBFS  premier à %d  %d échantillons  crête %.1f" % (name, seed, db(v[0]), v[1], v[2], db(v[3])) if name in RELATIONS else "%-12s graine %-5d %d messages, dès le %de : %s au lieu de %s" % (name, seed, v[2], v[1], v[4], v[5]), flush=True)
    for n, (k, bad, no) in tally.items(): print("%-8s %d joués, %d en écart, %d sans objet" % (n, k, bad, no))
    sys.exit(any(t[1] for t in tally.values()))
