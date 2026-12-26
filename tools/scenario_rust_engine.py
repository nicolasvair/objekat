#!/usr/bin/env python3
"""Le moteur Rust DANS l'app (`--engine=rust`) contre le prototype, étape 10.2 : ouvrir, lire, arrêter, sauter, boucler.

    scenario_rust_engine.py --app APP --work DIR son [PROJET ...]     DIR : celui de reference.py ; le son de l'app est celui du prototype
    scenario_rust_engine.py --app APP --work DIR tete [PROJET]        la tête de lecture, à un bloc près ; saut ; arrêt ; reprise
    scenario_rust_engine.py --app APP --work DIR gestes [NOM ...]     chaque projet de reference.py CONSTRUIT par ses gestes pendant la lecture, puis comparé à son fichier
    scenario_rust_engine.py --app APP --work DIR rafale PROJET ...    vingt gestes et leurs annulations sur un vrai projet, en lecture, puis comparé à son fichier
    scenario_rust_engine.py --app APP --work DIR boucle [PROJET]      app en DEBUG seulement (debug.transport_loop)

Carte simulée, aucun son. Une instance neuve par projet, quatre à la fois. Le prototype joue le même départ, hors ligne.
"""
import argparse, json, os, subprocess, sys, tempfile, time, types
from concurrent.futures import ThreadPoolExecutor
HERE = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, HERE + "/moteur-rust-etape0")
import numpy as np
a = argparse.ArgumentParser(); a.add_argument("--app", required=True); a.add_argument("--work", required=True); a.add_argument("--block", type=int, default=256)
a.add_argument("--seconds", type=float, default=4.0); a.add_argument("--start", type=float, default=0.0); a.add_argument("--jobs", type=int, default=4); a.add_argument("part", choices=["son", "tete", "boucle", "gestes", "rafale"]); a.add_argument("names", nargs="*")
o = a.parse_args(); SR = 48000; PROTO = HERE + "/moteur-rust-proto/build/op-proto"
os.environ["OREF_AUDIO"] = "--virtual-audio=sr:%d,bs:%d" % (SR, o.block); os.environ["OREF_ARGS"] = "--engine=rust"
import reference as ref

def path(n):
    if os.path.exists(n): return n
    d = o.work + "/projects/" + n; p = d + "/" + n + ".objekat"
    return p if os.path.exists(p) else d + "/" + n + "/" + n + ".objekat"
if any(os.path.exists(n) for n in o.names): os.environ.setdefault("OREF_VENDORS", "1")      # un vrai projet : sans licences ni fichiers d'éditeurs, l'app joue d'autres plugins que le prototype
def app(n): return ref.App(types.SimpleNamespace(app=os.path.abspath(o.app), work=o.work, tag="R", jobs=1), "r" + os.path.basename(n)[:20])
def stats(c): return c.send("perf.audio_probe", {"action": "stats"})
def opened(c, n):
    was = len(stats(c)["fit_ms"])
    for _ in range(600):       # un gros projet se charge en respirant : l'app répond « loading » pendant ce temps
        try: c.send("project.open", {"path": path(n)}) if _ == 0 else None; c.send("wait_idle"); c.send("object.list"); break
        except Exception as e:
            if "loading" not in str(e): raise
            time.sleep(.1)
    for _ in range(1200):
        s = stats(c)
        if s["ready"] and len(s["fit_ms"]) > was: return s
        time.sleep(.05)
    raise RuntimeError("le document n'arrive pas au moteur")
def reach(c, k):          # `k` images enregistrées
    while stats(c)["kept"] < k: time.sleep(.05)
def dump(c, f): c.send("perf.audio_probe", {"action": "dump", "path": f}); return np.fromfile(f, "<f4").reshape(-1, 2)
def proto(n, script, frames, f):
    at = 48000; r = subprocess.run([PROTO, "session", path(n), "--device=offline", "--sr=%d" % SR, "--block=%d" % o.block, "--session-block=512", "--input=silence", "--best=0",
        "--seconds=%f" % ((at + frames) / SR + .5), "--script=" + "; ".join("%d %s" % (at, w) for w in script), "--out=" + f], capture_output=True, text=True)
    if r.returncode: raise RuntimeError(r.stderr[-300:])
    c = json.loads(r.stdout.strip().splitlines()[-1])["log"][0]["clock"]; return np.fromfile(f, "<f4").reshape(-1, 2)[c:c + frames]
def db(x): return 20 * np.log10(x) if x > 0 else -999.0

def son(n):
    N = int(o.seconds * SR)
    with tempfile.TemporaryDirectory() as t, app(n) as c:
        fit = opened(c, n)["fit_ms"][-1]; c.send("perf.audio_probe", {"action": "reset"}); time.sleep(float(os.environ.get("REPOS", ".3"))); s0 = stats(c); c.send("transport.play", {"seconds": o.start}); reach(c, N); s = stats(c); x = dump(c, t + "/a.f32")[:N]; c.send("transport.stop")
        for k in ("missed", "late_callbacks"): s[k] -= s0[k]
        y = proto(n, ["play %d" % round(o.start * SR)], N, t + "/p.f32")
    if os.environ.get("GARDE"): np.save(os.environ["GARDE"] + "/" + os.path.basename(os.path.dirname(path(n))), np.stack([x, y])); print({k: s[k] for k in ("preroll", "serve_ms", "worst_serve_ms", "plugins", "missed")})
    e = float(np.abs(x.astype(np.float64) - y).max()); same = bool((x == y).all())
    good = (same or e < 1e-5) and s["missed"] == 0 and s["odd_blocks"] == 0 and float(np.abs(y).max()) > 0
    return good, "%-18s %s  écart %.1f dBFS  crête %.1f  anneaux vides %d  rappels en retard %d  raccord %.1f ms" % (os.path.dirname(n).split("/")[-1] or n, "identique" if same else "DIFFÈRE  ", db(e), db(float(np.abs(y).max())), s["missed"], s["late_callbacks"], fit)

def check(rows, what, good, more=""): rows.append((good, "%-44s %s" % (what, more)))
def tete(n):
    rows = []
    with app(n) as c:
        opened(c, n); B = o.block
        def head(origin, frm, what):        # la tête lue = le début du bloc en cours, à un bloc près
            worst = 0
            for _ in range(40):
                s = stats(c); lo, hi = origin + s["clock"] - frm, origin + s["clock_after"] - frm; worst = max(worst, lo - s["head"], s["head"] - hi); time.sleep(.01)
            check(rows, what, worst <= B, "écart %d échantillons" % worst)
        c.send("perf.audio_probe", {"action": "reset"}); c.send("transport.play", {"seconds": 0.5})
        check(rows, "la tête est au départ dès l'appel", abs(c.send("transport.state")["position"] - .5) < .02)
        reach(c, 4800); head(24000, stats(c)["from"], "tête pendant la lecture")
        c.send("transport.seek", {"seconds": 2.0}); p = c.send("transport.state"); check(rows, "saut en lecture : tout de suite à 2 s", p["playing"] and 0 <= p["position"] - 2 < .05, "%.3f" % p["position"])
        time.sleep(float(os.environ.get("REPOS", ".3"))); s0 = stats(c); time.sleep(.5); s1 = stats(c); d = (s1["head"] - s0["head"]) - (s1["clock"] - s0["clock"]); check(rows, "elle avance comme l'horloge", abs(d) <= B, "écart %d" % d)
        c.send("transport.stop"); time.sleep(.2); a0 = stats(c)["head"]; time.sleep(.2); check(rows, "arrêtée, elle ne bouge plus", stats(c)["head"] == a0 and not c.send("transport.state")["playing"])
        c.send("transport.seek", {"seconds": 1.25}); check(rows, "saut à l'arrêt", abs(stats(c)["head"] - 60000) <= 1)
        time.sleep(.1); check(rows, "et il tient", abs(stats(c)["head"] - 60000) <= 1)
        c.send("transport.play"); time.sleep(.4); p = c.send("transport.state")["position"]; check(rows, "reprise depuis là", 1.3 < p < 1.75, "%.3f" % p)
        s = stats(c); check(rows, "aucun anneau vide", s["missed"] == 0); rows.append((True, "pas encore branchés : %d méthodes" % len(s["missing_calls"])))
    return all(r[0] for r in rows), "\n".join("  %s %s" % ("ok   " if g else "ÉCHEC", m) for g, m in rows)

def boucle(n):
    rows = []; N = int(3.2 * SR); A, Z = .5, 1.25
    with tempfile.TemporaryDirectory() as t, app(n) as c:
        opened(c, n); c.send("debug.transport_loop", {"start": A, "end": Z, "enabled": True}); c.send("perf.audio_probe", {"action": "reset"}); c.send("transport.play", {"seconds": 0.0}); reach(c, N); x = dump(c, t + "/a.f32")[:N]
        y = proto(n, ["play 0", "loop %d %d" % (A * SR, Z * SR)], N, t + "/p.f32"); e = float(np.abs(x - y).max()); check(rows, "le son de la boucle est celui du prototype", e < 1e-5, "écart %.1f dBFS" % db(e))
        s = stats(c); k = s["clock"] - s["from"]; L = int((Z - A) * SR); want = k if k < Z * SR else int(A * SR) + (k - int(A * SR)) % L; d = abs(s["head"] - want); check(rows, "la tête tourne", min(d, L - d) <= o.block, "écart %d" % d)
        c.send("debug.transport_loop", {"enabled": False}); p0 = stats(c)["head"]; time.sleep(1.2); p1 = stats(c)["head"]; check(rows, "boucle coupée : tout droit", p1 > Z * SR and p1 > p0, "%.2f s" % (p1 / SR))
        c.send("debug.transport_loop", {"start": A, "end": Z, "enabled": True}); time.sleep(.8); p2 = stats(c)["head"]; check(rows, "remise derrière la tête : elle ne saute pas", p2 > p1, "%.2f s" % (p2 / SR))
        c.send("transport.seek", {"seconds": 0.2}); time.sleep(1.4); p3 = stats(c)["head"] / SR; check(rows, "un saut avant la boucle y entre", A <= p3 <= Z, "%.2f s" % p3)
        check(rows, "aucun anneau vide", stats(c)["missed"] == 0)
    return all(r[0] for r in rows), "\n".join("  %s %s" % ("ok   " if g else "ÉCHEC", m) for g, m in rows)

AGED = {"midi_bords"}      # le synthé d'Apple garde de ses notes une mémoire qu'aucune remise à zéro n'efface : ce qu'il joue se vérifie sur le fichier rouvert
def gestes(n):
    f = getattr(ref, n); N = int(3 * SR)
    with tempfile.TemporaryDirectory() as t, app(n) as c:
        ref.sources(t + "/p/samples"); c.send("project.new"); c.send("project.save_as", {"path": t + "/p/" + n + ".objekat"})
        for _ in range(200):
            if stats(c)["ready"]: break
            time.sleep(.05)
        c.send("transport.play", {"seconds": 0.0}); time.sleep(.2); s0 = stats(c); why = ""
        try: f(ref.B(c, t + "/p"))
        except Exception as e: why = "geste refusé : " + repr(e)[:110]
        c.send("wait_idle"); last = -1
        for _ in range(100):         # plus rien n'arrive au moteur
            s1 = stats(c)
            if s1["edits"] == last and len(s1["fit_ms"]) == k: break
            last, k = s1["edits"], len(s1["fit_ms"]); time.sleep(.4)
        c.send("transport.stop"); c.send("project.save"); time.sleep(.3)
        src = next(os.path.join(a, x) for a, _, l in os.walk(t + "/p") for x in l if x.endswith(".objekat"))
        # Un plugin que rien ne joue garde sa mémoire, sous les deux moteurs : la dernière écoute part d'un moteur neuf, avec les MÊMES instances,
        # tête au départ : arrêté, il prépare déjà ce qui suit la tête, et les instances en gardent la trace.
        c.send("transport.seek", {"seconds": 0.0}); time.sleep(.2); was = len(stats(c)["fit_ms"]); c.send("perf.audio_probe", {"action": "mark", "label": "fresh"})
        while len(stats(c)["fit_ms"]) <= was or not stats(c)["ready"]: time.sleep(.05)
        time.sleep(.3)
        c.send("perf.audio_probe", {"action": "reset"}); c.send("transport.play", {"seconds": 0.0}); reach(c, N); x = dump(c, t + "/a.f32")[:N]; y = proto(src, ["play 0"], N, t + "/p.f32")
        if n in AGED:
            with app(n + "2") as d: opened(d, src); d.send("perf.audio_probe", {"action": "reset"}); time.sleep(.3); d.send("transport.play", {"seconds": 0.0}); reach(d, N); x = dump(d, t + "/a.f32")[:N]; d.send("transport.stop")
    info = ""
    if os.environ.get("GARDE"): np.save(os.environ["GARDE"] + "/g_" + n, np.stack([x, y])); d = np.abs(x.astype(np.float64) - y).max(1); w = np.flatnonzero(d > 1e-5); info = " diffère de %s à %s, %d éch., x %.1f y %.1f" % (w[:1], w[-1:], len(w), db(np.abs(x).max()), db(np.abs(y).max()))
    e = float(np.abs(x.astype(np.float64) - y).max()); missed = s1["missed"] - s0["missed"]; fit = s1["fit_ms"][len(s0["fit_ms"]):] or [0]
    good = e < 1e-5 and missed == 0 and not why
    return good, "%-18s écart %.1f dBFS  crête %.1f  %d états, raccord %.1f ms au pire, anneaux vides %d  %s" % (n, db(e), db(float(np.abs(y).max())), len(fit), max(fit), missed, why + info)

def rafale(n):
    N = int(o.seconds * SR); rnd = np.random.RandomState(7); why = []
    with tempfile.TemporaryDirectory() as t, app(n) as c:
        t0 = time.time(); s = opened(c, n); wait = time.time() - t0; time.sleep(1); c.send("transport.play", {"seconds": o.start}); time.sleep(1); s0 = stats(c); done = 0
        for g in range(20):
            l = c.send("object.list"); l = l.get("objects", l.get("items")); x = l[rnd.randint(len(l))]; i = x["id"]; a = x.get("start", x.get("start_time", 0)); d = x.get("duration", 1)
            w = [("object.set_gain", {"ids": [i], "db": -3.0 - g % 5}), ("object.move", {"id": i, "start": a + .25}), ("object.set_mute", {"ids": [i], "muted": g % 2 == 0}), ("object.split_at", {"ids": [i], "seconds": a + d / 2}), ("object.duplicate", {"ids": [i]}), ("edit.undo", None), ("object.set_pan", {"ids": [i], "pan": .4})][g % 7]
            try: c.send(*[z for z in w if z is not None]); done += 1
            except Exception as e: why.append(w[0] + " " + repr(e)[:90])
            time.sleep(.12)
        last = k = -1
        for _ in range(150):
            s1 = stats(c)
            if s1["edits"] == last and len(s1["fit_ms"]) == k: break
            last, k = s1["edits"], len(s1["fit_ms"]); time.sleep(.5)
        c.send("transport.stop"); c.send("project.save_copy", {"path": t + "/copie.objekat"}); src = next(os.path.join(a, x) for a, _, l in os.walk(t) for x in l if x.endswith(".objekat"))
        time.sleep(1); c.send("perf.audio_probe", {"action": "reset"}); c.send("transport.play", {"seconds": o.start}); reach(c, N); x = dump(c, t + "/a.f32")[:N]
        # Le témoin : une instance NEUVE ouvre l'état enregistré, joue autant, puis la même chose. Les plugins gardent la mémoire de ce qu'ils ont joué.
        with ref.App(types.SimpleNamespace(app=os.path.abspath(o.app), work=o.work, tag="R", jobs=1), "t" + os.path.basename(n)[:20]) as q:
            opened(q, src); q.send("transport.play", {"seconds": o.start}); time.sleep(5); q.send("transport.stop"); time.sleep(1); y = []
            for _ in range(2): q.send("perf.audio_probe", {"action": "reset"}); q.send("transport.play", {"seconds": o.start}); reach(q, N); y.append(dump(q, t + "/b.f32")[:N]); q.send("transport.stop"); time.sleep(1)
    gap = lambda u, v: float(np.abs(u.astype(np.float64) - v).max()); own = gap(*y); e = min(gap(x, y[0]), gap(x, y[1])); missed = s1["missed"] - s0["missed"]; m = lambda k: "%.1f/%.1f" % (np.median(s1[k][len(s0["fit_ms"]):]), max(s1[k][len(s0["fit_ms"]):]))
    return e < max(1e-3, 1.5 * own) and missed == 0 and not why, "%-12s ouverture %.1f s, plugin le plus long %.0f ms ; %d gestes, %d états ; ms médiane/pire : raccord %s, fermeture %.1f au pire, JSON relu %s, traduit %s ; anneaux vides %d, plugins rouverts %d ; écart final %.1f dBFS (le projet avec lui-même %.1f) %s" % (
        os.path.dirname(n).split("/")[-1], wait, s["worst_open_ms"], done, s1["edits"] - s0["edits"], m("fit_ms"), s1["worst_close_ms"], m("parse_ms"), m("read_ms"), missed, s1["fresh_plugins"], db(e), db(own), why)

def safe(n):
    try: return globals()[o.part](n)
    except Exception as e: return False, "%s : %s" % (n, repr(e)[:300])
names = o.names or (sorted(d for d in os.listdir(o.work + "/projects") if os.path.exists(path(d))) if o.part in ("son", "gestes") else ["clip_brut"])
with ThreadPoolExecutor(o.jobs) as ex: out = list(ex.map(safe, names))
bad = 0
for g, m in out: bad += not g; print(("ok    " if g else "ÉCHEC ") + m if o.part in ("son", "gestes") else m, flush=True)
print("%d sur %d" % (len(out) - bad, len(out))); sys.exit(bad > 0)
