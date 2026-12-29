#!/usr/bin/env python3
"""« Latence complexe » au hasard : projets, blocs, fréquences, latences et gestes tirés d'une graine, sans l'app ni la carte.

    OBJ_STRESS_WORK=DIR latences.py [GRAINE N JOBS] [son|prises|retard|coutures|direct] [--reduit]      DIR/projects : ceux de reference.py

son     la même suite de gestes, option allumée (écoutes, latences changées et projet rechangé en route) et éteinte (sans rien de tout cela) : le même son, paire par
        paire, au même endroit de la timeline. Seul trou permis : celui d'une latence changée, court.
prises  ce qui sort du Main revient dans l'entrée ; chaque prise, écoutes et boucles en route, est à sa place à l'échantillon.
coutures  les défauts déjà trouvés, un par un (la graine choisit le bloc) : un stem qui change de sortie, une écoute coupée quand une autre reste, un stem sorti qui sert de clé.
retard  une impulsion dans l'entrée ressort après le retard affiché, à l'échantillon.
direct  à l'heure : ni bloc manqué, ni en retard, ni allocation, verrou ou fichier sur le fil de la carte.
Une graine se rejoue seule : latences.py 41 1 1 son. Elle laisse alors ses projets et sa commande dans DIR/wPID. --reduit : garde les seuls gestes qu'il faut (son)."""
import copy, json, os, random, subprocess, sys
from concurrent.futures import ThreadPoolExecutor
import numpy as np
HERE = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, HERE + "/../invariants"); import invariants as inv
W = os.environ["OBJ_STRESS_WORK"]; T = W + "/w%d" % os.getpid(); os.makedirs(T, exist_ok=True); EXE = os.environ.get("OP_EXE", HERE + "/../build/op-proto")
CUT = "--reduit" in sys.argv
if __name__ == "__main__": what = [a for a in sys.argv[1:] if not a.lstrip("-").isdigit() and a != "--reduit"] or ["coutures", "son", "prises", "retard"]; s0, N, J = (int(x) for x in ([a for a in sys.argv[1:] if a.isdigit()] + ["0", "40", "4"][len([a for a in sys.argv[1:] if a.isdigit()]):]))
SIZES = (0, 0, 64, 128, 256, 512, 1024, 2048); BLOCKS = (16, 32, 32, 64, 64, 128, 256, 512, 1024, 2048, 48, 96, 100, 144, 441, 480); RATES = (48000, 48000, 48000, 44100, 88200, 96000, 192000)
PLUGGED = ("groupes", "envois", "stems", "groupe_latence", "dense", "bacs", "rack_envois", "cle_croisee", "aux_vers_aux", "envois_fx", "muets_herites", "latence", "cle_stems", "cle_stem_membre")
def db(x): return round(20 * np.log10(max(float(np.abs(x).max(initial=0)), 1e-12)), 1)
def lims(name="AUPeakLimiter", where="latence"):
    out = []
    def f(x):
        if isinstance(x, dict):
            if x.get("name") == name and (name != "AUPeakLimiter" or "stateXML" in x): out.append(x)
            x = list(x.values())
        for y in x if isinstance(x, list) else []: f(y)
    f(json.load(open(W + "/projects/%s/%s.objekat" % (where, where)))); return out[0]
def lay(d, r):
    """Des latences et des sorties au hasard, au Main et aux stems."""
    d = copy.deepcopy(d); d["stems"][0].update(outputPair=0, latency=r.choice(SIZES))
    for s in d["stems"][1:]:
        s["routeToMain"] = r.random() < .3
        if not s["routeToMain"]: s.update(outputPair=r.choice([0, 1, 1, 2, 2, 5]), latency=r.choice(SIZES))
    return d
def project(r):
    """Un projet valide sans plugin (invariants.py), ou un de ceux de reference.py ; trois stems de plus ; parfois un limiteur à latence quelque part."""
    if r.random() < .6:
        d = inv.project(r)
        for i in inv.every(d["items"]):
            if "filePath" in i["kind"]: i["kind"]["filePath"] = W + "/" + i["kind"]["filePath"]
        name = "tiré"
    else:
        name = r.choice(PLUGGED); f = W + "/projects/%s/%s.objekat" % (name, name); d = json.load(open(f))
        for i in inv.every(d["items"]):
            if i["kind"].get("filePath", "/")[0] != "/": i["kind"]["filePath"] = os.path.dirname(f) + "/" + i["kind"]["filePath"]
    if len(d["stems"]) < 4: d["stems"] += [{"id": inv.uid(r), "name": "s%d" % k, "muted": False, "plugins": [], "routeToMain": True, "format": "stereo", "colorIndex": k} for k in range(3)]
    if name == "tiré" or len(d["stems"]) == 4:
        for i in d["items"]:
            if i["kind"]["type"] != "aux" and r.random() < .6: i["stemID"] = r.choice(d["stems"])["id"]
    if r.random() < .5:
        for h in r.sample(d["items"] + d["stems"], min(2, len(d["items"]))): h["plugins"] = h.get("plugins", []) + [dict(lims(), id=inv.uid(r))]; name += "+lim"
    if name[:4] == "tiré" and r.random() < .5:      # des clés : un effet plus loin dans la liste écoute un objet, un stem en écoute un autre
        l = [i for i in inv.every(d["items"]) if i["kind"]["type"] != "aux"]; name += "+clé"
        for a, b in [(r.randrange(len(l)), r.randrange(len(l))) for _ in range(3)] + [(None, None)]:
            if a is None: x, y = d["stems"][1]["id"], d["stems"][2]
            elif a < b and l[a] not in list(inv.every([l[b]])) and l[b] not in list(inv.every([l[a]])): x, y = l[a]["id"], l[b]
            else: continue
            y["plugins"] = [dict(lims("Compressor", "cle_croisee"), id=inv.uid(r), sidechain={"sourceID": x})] + y.get("plugins", [])
            if r.random() < .6: y["plugins"] = y["plugins"] + [dict(lims(), id=inv.uid(r))]
    return name, d
def put(tag, d): f = "%s/%s.objekat" % (T, tag); json.dump(d, open(f, "w")); return f
def go(f, script, secs, tag, x, limit=120):
    out = "%s/%s.f32" % (T, tag); cmd = [EXE, "session", f, "--script=" + "; ".join(script), "--pairs=3", "--seconds=%g" % secs, "--out=" + out, "--best=0", "--workers=2"] + x; json.dump(cmd, open("%s/%s.cmd" % (T, tag), "w"))
    try: p = subprocess.run(cmd, capture_output=True, text=True, timeout=limit)
    except subprocess.TimeoutExpired: raise RuntimeError("GEL")
    if p.returncode: raise RuntimeError("CODE %d %s" % (p.returncode, p.stderr[-300:]))
    y = np.fromfile(out, "<f4").reshape(-1, 6).T; os.remove(out)
    if not np.isfinite(y).all(): raise RuntimeError("NaN")
    return json.loads(p.stdout[p.stdout.index('{"'):]), y
def card(r, sr=None): h = r.choice(BLOCKS); e = r.choice(SIZES); return h, e, ["--complex=1", "--block=%d" % h, "--input-latency=%d" % e, "--sr=%d" % (sr or 48000)]
def late(h, e):      # ce que la carte ajoute à la sortie quand les entrées ont une latence plus grande que la sienne
    k = h
    while k < e and 2 * k <= 2048: k *= 2
    return k - h
def groups(d):      # le rang des groupes qu'on peut écouter : ni bouclés, ni infinis, ni dedans
    out, k = [], -1
    def f(l, ok):
        nonlocal k
        for i in l:
            if i["kind"]["type"] == "group": k += 1; good = ok and not i.get("loopEnabled") and i["duration"] < 1e5; out.extend([k] if good else []); f(i["kind"]["children"], good)
    f(d["items"], True); return out
def clocks(j): return [(e["event"], e["clock"]) for e in j["log"] if e.get("event") in ("play", "seek", "stop")]

def son(s, cut=False):
    r = random.Random("son %d" % s); name, d = project(r); told = json.dumps(d); sr = r.choice(RATES); fs = [put("%d-%d" % (s, k), x) for k, x in enumerate([lay(d, r), lay(d, r), lay(d, r)])]; same = r.random() < .5; h, e, x = card(r, sr); G = groups(d); secs = 6
    if r.random() < .5: x += ["--listen=%d:0" % r.choice([-1] + G)]
    t = r.randrange(3000); ev = [(1, "%d play %d" % (t, r.randrange(sr)))]      # (1 : le même geste option éteinte ; 2 : gardé avec le suivant)
    while t < 4.5 * sr:
        t += r.choice([1, 300, 5000, 20000, 60000]) + r.randrange(200); q = r.random()
        if q < .10: ev.append((1, "%d seek %d" % (t, r.randrange(2 * sr))))
        elif q < .14: ev.append((1, "%d stop" % t)); t += 9000; ev.append((1, "%d play %d" % (t, r.randrange(sr))))
        elif q < .20:
            i = r.randrange(sr); ev.append((2, "%d loop %d %d" % (t, i, i + r.choice([sr // 200, sr // 50, sr // 10, sr])) if r.random() < .7 else "%d loop 0 0" % t)); ev.append((1, "%d seek %d" % (t + 1, i if r.random() < .5 else r.randrange(sr))))
        elif q < .75: ev.append((0, "%d %s %d %s" % (t, r.choice(["listen", "unlisten"]), r.choice([-1, -1] + G), r.choice(["0", "0 2", "2 1", "3 2"]))))
        else: ev.append((0, "%d edit %s" % (t, fs[0] if same else r.choice(fs))))
    def against(ja, A, j, B, lag, pairs):      # un départ après l'autre : le même endroit de la timeline, jusqu'au geste suivant (un étage à plugins se tait un peu avant lui)
        ca, cb = clocks(ja), clocks(j); worst = after = -240; slow = int(sr * (.4 if "AUPeakLimiter" in str(d) or any(i.get("automation") for i in inv.every(d["items"])) else .05))      # après un saut, un limiteur se souvient, un volume automatisé glisse
        for k, (w, c) in enumerate(cb[:len(ca)]):
            if w == "stop": continue
            p = ca[k][1]; z = min(ca[k + 1][1] - p if k + 1 < len(ca) else A.shape[1] - p, cb[k + 1][1] - c if k + 1 < len(cb) else B.shape[1] - c); skip = slow if k else 0; p += skip; c += skip + lag; z = min(z - skip - (4096 if k + 1 < len(cb) else 0), A.shape[1] - p, B.shape[1] - c)
            for q in pairs if z > 0 else ():
                v = db(A[2 * q:2 * q + 2, p:p + z] - B[2 * q:2 * q + 2, c:c + z])
                if k and '"automation": [{' in told: continue      # un volume ou un pan automatisé glisse après un saut depuis là où il était, option éteinte aussi
                if k and '"plugins": [{' in told: after = max(after, v)      # un plugin se souvient de ce qui jouait avant le saut, et la carte n'en a pas joué autant
                else: worst = max(worst, v)
        return max(worst, after if after > -40 else -240)
    def judge(ev, x=x):
        plain = [c for k, c in ev if k]; off = ["--sr=%d" % sr, "--input=silence"]; ja, A = go(fs[0], plain, secs, "%d-a" % s, ["--block=64", "--session-block=512"] + off); j, B = go(fs[0], [c for _, c in ev], secs, "%d-b" % s, x + ["--input=silence"])
        why = [] if [c[0] for c in clocks(ja)] == [c[0] for c in clocks(j)] else [] if h >= 1024 else ["gestes perdus %d/%d" % (len(clocks(j)), len(clocks(ja)))]; pairs = range(3) if same or not any("edit" in c for _, c in ev) else ()      # une latence ou une sortie qui change remet tout en place : ce trou ne se compare pas
        worst = against(ja, A, j, B, late(h, e), pairs); own = -240; most = 0
        if j["feed_missed"] or worst > -100:      # ce que le projet fait déjà tout seul, option éteinte, d'une taille de bloc à l'autre (la queue d'un limiteur après un saut)
            for S in (512, 2048):
                H = h
                while H < S: H *= 2
                if H <= 4096: k, C = go(fs[0], plain, secs, "%d-c" % s, ["--block=%d" % h, "--session-block=%d" % H] + off); own = max(own, against(ja, A, k, C, 0, pairs)); most = max(most, k["feed_missed"])
        if j["feed_missed"] and not most: why.append("manqués %d" % j["feed_missed"])      # (un stem muet sorti sur la carte ne remplit jamais son anneau, option éteinte aussi)
        if worst > max(-100, own + 6): why.append("écart %s dB (tout seul %s)" % (worst, own))
        return why, "%s sr %d carte %d entrées %d étages %s, %d bascules, %d états, %d silences" % (name, sr, h, e, j["tiers"], sum("toggled" in e for e in j["log"]), sum("edited" in e for e in j["log"]), j.get("resets", 0)), worst if own < -100 else -240
    v = judge(ev)
    if cut and v[0]:
        kind = v[0][0].split()[0]; again = True
        while again:
            again = False
            for k in range(len(ev) - 1, 0, -1):
                f = ev[:k] + ev[k + 1:]; u = judge(f)
                if any(w.startswith(kind) for w in u[0]): ev, v, again = f, u, True
            if any(q.startswith("--listen") for q in x):
                u = judge(ev, [q for q in x if not q.startswith("--listen")])
                if any(w.startswith(kind) for w in u[0]): x = [q for q in x if not q.startswith("--listen")]; v = u; again = True; judge.__defaults__ = (x,)
        judge(ev); print("   réduit :", "; ".join(c for _, c in ev), " ".join(x[1:]), "\n   ", ["Main/stems %s" % [(z.get("outputPair"), z.get("latency"), z["routeToMain"]) for z in json.load(open(f))["stems"]] for f in fs])
    return v

def wav(p):
    b = open(p, "rb").read(); i, d = 12, {}
    while i + 8 <= len(b): k, n = b[i:i + 4], int.from_bytes(b[i + 4:i + 8], "little"); d[k] = (i + 8, n); i += 8 + n + n % 2
    return np.frombuffer(b[d[b"data"][0]:sum(d[b"data"])], "<f4").reshape(-1, b[d[b"fmt "][0] + 2]).T
def prises(s):
    r = random.Random("prises %d" % s); name, d = project(r); d1 = lay(d, r); f = put("%d-0" % s, d1); h, e, x = card(r); G = groups(d); P = "%s/%d-prise" % (T, s)
    ev = ["0 play %d" % r.randrange(9000)]; t = 3000 + r.randrange(30000)
    if r.random() < .5: i = r.randrange(48000); ev.insert(0, "0 loop %d %d" % (i, i + r.choice([9600, 24000, 48000])))
    ja, A = go(f, ev, 5, "%d-a" % s, ["--block=64", "--session-block=512", "--input=silence"]); _, C = go(f, ev, 5, "%d-c" % s, ["--block=64", "--session-block=2048", "--input=silence"]); own = db(A[:2, clocks(ja)[0][1]:][:, :200000] - C[:2, clocks(_)[0][1]:][:, :200000]); ev.append("%d rec %s 0:2" % (t, P))      # la même lecture, option éteinte, sans prise ni écoute
    while t < 150000: t += r.choice([1, 500, 4000, 30000]); ev.append("%d %s" % (t, r.choice(["listen", "unlisten"]) + " %d %s" % (r.choice([-1] + G), r.choice(["20 1", "20 2", "24"])) if r.random() < .75 else "edit " + f))
    ev.append("%d stop" % 180000); j, B = go(f, ev, 5, "%d-b" % s, x + ["--input=loopback"]); q = [e for e in j["log"] if "frames" in e]
    if not q: return ["pas de prise"], name, 0
    q = q[0]; y = wav(q["rec"]); os.remove(q["rec"]); why = []; p = q["c0"] - clocks(j)[0][1] + clocks(ja)[0][1]; n = min(y.shape[1], A.shape[1] - p, 179000 - q["c0"]); worst = db(y[:, :n] - A[:2, p:p + n])
    if q["lost"] or q["status"] not in (0, 1): why.append("perdus %s état %s" % (q["lost"], q["status"]))
    if j["feed_missed"] or j["card_late"]: why.append("manqués %d %d" % (j["feed_missed"], j["card_late"]))
    if worst > max(-100, own + 12): why.append("prise écartée de %s dB" % worst)
    if own > -100: worst = -240
    return why, "%s carte %d entrées %d, %d tours, %d bascules, prise %d" % (name, h, e, len(q["journal"]), sum("toggled" in e for e in j["log"]), y.shape[1]), worst

def retard(s):
    r = random.Random("retard %d" % s); name, d = project(r); d["stems"][0]["outputPair"] = 0; d1 = lay(d, r); h, e, x = card(r); G = groups(d); g = r.choice([-1] + G)
    f = put("%d-0" % s, d1); L = x + ["--listen=%d:0" % g]; j, y = go(f, ["0 stop"], 2.5, "%d-a" % s, L + ["--input=impulse"]); _, z = go(f, ["0 stop"], 2.5, "%d-b" % s, L + ["--input=silence"])
    k = np.flatnonzero(np.abs(y - z).max(0) > 1e-5); told = j["reach"][0]; want = max(0, (lambda q: q)(told[0]))
    B = h
    while B < e and 2 * B <= 2048: B *= 2
    want += B - h; why = [] if told[0] == told[1] else ["affiché %d, moteur %d" % (told[0], told[1])]
    if len(k) and abs(int(k[0]) - 48005 - want) > 0: why.append("mesuré %d, affiché %d" % (int(k[0]) - 48005, want))
    return why, "%s carte %d entrées %d groupe %d : %s" % (name, h, e, g, "%d échantillons" % want if len(k) else "muet"), -240

def coutures(s):
    r = random.Random("coutures %d" % s); h = r.choice(BLOCKS[:-2]); X = ["--complex=1", "--block=%d" % h] if s % 2 else ["--block=%d" % h, "--session-block=%d" % (-(-512 // h) * h)]; X += ["--input=silence"]; t = np.arange(6 * 48000) / 48000; why = []; note = []; m, a, b, g, c = (inv.uid(r) for _ in range(5)); lat = r.choice(SIZES)
    f = "%s/%d-sinus.wav" % (T, s); q = (np.sin(2 * np.pi * 200 * t) * .3 * 32767).astype("<i2"); w = inv.wave.open(f, "wb"); w.setnchannels(2); w.setsampwidth(2); w.setframerate(48000); w.writeframes(np.stack([q, q], 1).tobytes()); w.close()
    def item(i, stem=None, plugins=(), kids=None): return dict({"id": i, "startTime": 0, "duration": 5, "lane": 0, "volume": 0, "pan": 0, "fadeIn": 0, "fadeOut": 0, "isMuted": False, "plugins": list(plugins), "kind": {"type": "group", "isExpanded": False, "children": kids} if kids else {"type": "clip", "filePath": f, "fileDuration": 6, "sourceOffset": 0, "speedRatio": 1, "isReversed": False}}, **({"stemID": stem} if stem else {}))
    def stem(i, name, to=None, plugins=()): return dict({"id": i, "name": name, "muted": False, "plugins": list(plugins), "routeToMain": to is None or i == m, "gainDb": 0, "latency": lat}, **({} if to is None else {"outputPair": to}))
    def doc(items, *stems): return {"version": 57, "tempo": 120, "timeSigNumerator": 4, "timeSigDenominator": 4, "items": items, "stems": list(stems)}
    def jump(y, w): return float(np.abs(np.diff(y[:, w - 4000:w + 4000])).max())      # le pas d'un sinus à -10 dB : 0,008
    # Un stem quitte sa sortie, ou en change : il s'éteint, il ne se coupe pas.
    for x, y in ((1, None), (None, 1), (1, 2)):
        A, B = (put("%d-%s" % (s, k), doc([item(c, a)], stem(m, "Main", 0), stem(a, "S", z))) for k, z in (("0", x), ("1", y))); j, o = go(A, ["2000 play 0", "60000 edit " + B], 3, "%d-b" % s, X); w = next(e.get("edited", e.get("reset")) for e in j["log"] if "edited" in e or "reset" in e); k = jump(o, w); note.append("%.3f" % k)
        if k > .03 or j["feed_missed"]: why.append("sortie %s→%s : saut %.2f, manqués %d" % (x, y, k, j["feed_missed"]))
    # Deux écoutes, un limiteur en aval ; on en coupe une. Et le même projet reposé en lecture, un stem sorti servant de clé à un autre, plus en retard.
    lim = lambda: dict(lims(), id=inv.uid(r)); key = lambda i: dict(lims("Compressor", "cle_croisee"), id=inv.uid(r), sidechain={"sourceID": i})
    two = put("%d-2" % s, doc([item(g, m, kids=[item(c)]), item(b, m, kids=[item(a)])], stem(m, "Main", 0, [lim()]))); keyed = put("%d-3" % s, doc([item(c, a), item(g, b, [lim()], [item(inv.uid(r))])], stem(m, "Main", 0), stem(a, "S", 1), stem(b, "K", None, [key(a), lim()])))
    for nm, f0, more in (("écoute coupée", two, ["40000 listen 1 2 1", "60000 listen 0 2 1", "100000 unlisten 0 2 1"]), ("écoute du Main", two, ["40000 listen 0 2 1", "100000 unlisten 0 2 1"]), ("même projet, clé", keyed, ["50500 edit " + keyed]), ("clé, écoute", keyed, ["50500 listen 0 2 1", "100000 unlisten 0 2 1"])):
        _, A = go(f0, ["0 play 0"], 4, "%d-a" % s, X); j, B = go(f0, ["0 play 0"] + more, 4, "%d-b" % s, X); v = db(A - B); note.append("%s" % v)
        if v > -90 or j["feed_missed"]: why.append("%s : écart %s dB, manqués %d" % (nm, v, j["feed_missed"]))
    # Une modification du projet à l'instant d'un saut : le petit étage, en avance sur le grand, attendait pour toujours une horloge déjà passée. Aucun montage
    # simple ne le refait : c'est cette graine-là. Si le tirage des projets change, la vérifier sur un moteur sans `overtaken` (session.h), ou en chercher une autre.
    if s == 0: why += son(8089)[0]
    return why, "carte %d, option %s, latence %d : %s" % (h, "allumée" if s % 2 else "éteinte", lat, " ".join(note)), -240

def direct(s):
    r = random.Random("direct %d" % s); name, d = project(r); fs = [put("%d-%d" % (s, k), lay(d, r)) for k in range(2)]; h = r.choice((32, 64, 128, 256, 512, 96, 480)); e = r.choice(SIZES); G = groups(d); t = 0; ev = ["0 play 0"]
    while t < 250000:
        t += r.choice([100, 3000, 9000, 20000]); q = r.random()
        ev.append("%d %s" % (t, "seek %d" % r.randrange(96000) if q < .15 else "loop %d %d" % ((lambda a: (a, a + r.randrange(300, 40000)))(r.randrange(48000))) if q < .22 else "loop 0 0" if q < .25 else "stop" if q < .28 else "play 0" if q < .33 else "edit " + r.choice(fs) if q < .55 else "%s %d %s" % (r.choice(["listen", "unlisten"]), r.choice([-1] + G), r.choice(["0", "3 2", "keys"]))))
    env = dict(os.environ, DYLD_INSERT_LIBRARIES=os.path.dirname(EXE) + "/spy.dylib"); p = subprocess.run([EXE, "session", fs[0], "--script=" + "; ".join(ev), "--pairs=3", "--seconds=6", "--device=paced", "--count-allocs", "--complex=1", "--block=%d" % h, "--input-latency=%d" % e], capture_output=True, text=True, env=env, timeout=120)
    if p.returncode: return ["CODE %d %s" % (p.returncode, p.stderr[-200:])], name, 0
    j = json.loads(p.stdout[p.stdout.index('{"'):]); why = ["%s %d" % (k, j[k]) for k in ("feed_missed", "over_budget", "alloc_engine", "locks", "file_io", "card_late") if j[k]]
    return why, "%s carte %d entrées %d, %d bascules, %d états, %d silences, pire bloc %s %%, %d plugins" % (name, h, e, sum("toggled" in x for x in j["log"]), sum("edited" in x for x in j["log"]), j.get("resets", 0), j["max"], j["plugins"]), -240

if __name__ == "__main__":
    inv.sounds(W + "/samples"); bad = 0
    for w in what:
        f = globals()[w]; no = 0; worst = -240
        def one(s):
            try: return (s,) + (f(s, True) if CUT and w == "son" else f(s))
            except Exception as e: return s, [str(e)[:300]], "", 0
        with ThreadPoolExecutor(1 if w == "direct" else J) as ex:
            for s, why, info, v in ex.map(one, range(s0, s0 + N)):
                worst = max(worst, v) if not why else worst
                if why or N == 1: print("%s %s graine %d : %s | %s" % ("NON" if why else "ok ", w, s, ", ".join(why) or "écart %s dB" % v, info), flush=True)
                no += bool(why)
                if not why and N > 1:
                    for q in os.listdir(T):
                        if q.startswith("%d-" % s): os.remove(T + "/" + q)
        bad += no; print("%s : %d graines (%d…%d), %d fausses, pire écart des autres %s dB" % (w, N, s0, s0 + N - 1, no, worst), flush=True)
    sys.exit(bad > 0)
