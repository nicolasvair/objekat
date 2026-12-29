#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Preuves du transport, de l'écoute et de l'enregistrement, sans Tracktion :  ./check_session.py --work DIR PARTIE...
La timeline attendue est recalculée ICI, à partir des gestes, et comparée au rendu d'une traite du même projet.
OP_EXTRA="--complex=1" : les mêmes preuves, « Latence complexe » allumée."""
import argparse, atexit, glob, json, os, shutil, subprocess, sys, tempfile
import numpy as np
HERE = os.path.dirname(os.path.abspath(__file__)); BUILD = os.environ.get("OP_BUILD", HERE + "/build"); BIN = BUILD + "/op-proto"; EXTRA = os.environ.get("OP_EXTRA", "").split()
a = argparse.ArgumentParser(); a.add_argument("--work", required=True); a.add_argument("parts", nargs="+"); o = a.parse_args()
bad = 0; T = tempfile.mkdtemp(prefix="opsess"); os.environ["TMPDIR"] = T
def say(ok, *m):
    global bad; bad += not ok; print("ok " if ok else "NON", *m, flush=True)
made = []
def write(n, p):
    """Un projet dérivé, écrit à côté de l'original pour retrouver ses fichiers son ; effacé à la fin."""
    q = "%s/projects/%s/_%d_%d.objekat" % (o.work, n, os.getpid(), len(made)); json.dump(p, open(q, "w")); made.append(q); return q
atexit.register(lambda: [os.remove(q) for q in made])
def dry(n):
    """Le même projet, sans les effets qui ont une mémoire (les latents restent)."""
    def w(x):
        keep = lambda v: [w(y) for y in v if "AUPeakLimiter" in json.dumps(y) or y.get("rack") or "objGain" in y.get("identifier", "")]
        if isinstance(x, dict): return {k: keep(v) if k == "plugins" and isinstance(v, list) else [keep(y) for y in v] if k == "voices" else w(v) for k, v in x.items()}
        return [w(y) for y in x] if isinstance(x, list) else x
    f = proj(n); return write(os.path.basename(os.path.dirname(f)), w(json.load(open(f))))
def limiter(x):
    if isinstance(x, dict):
        if x.get("name") == "AUPeakLimiter" and "stateXML" in x: return x
        x = list(x.values())
    return next((r for r in map(limiter, x if isinstance(x, list) else []) if r), None)
def top(p): return [i for i in p["items"] if "children" in i["kind"]]
def proj(n):
    """NOM, ou NOM+groupe+main : le même avec un limiteur Apple (96 échantillons de latence) en plus, là."""
    if "/" in n: return n
    n, *more = n.split("+"); f = "%s/projects/%s/%s.objekat" % (o.work, n, n)
    if not more: return f
    p = json.load(open(f)); lim = limiter(json.load(open(proj("latence"))))
    for w in [w for w in more if w.startswith("tiers")]:      # +tiers034 : sur le groupe, ces plugins-là de WORK/tiers.json (une liste recopiée d'un vrai projet)
        t = json.load(open(o.work + "/tiers.json")); g = top(p)[0]; g["plugins"] = g.get("plugins", []) + [dict(t[int(k)], id="2222222%s-1111-1111-1111-111111111111" % k) for k in w[5:]]
    more = [w for w in more if not w.startswith("tiers")]
    for i, w in enumerate(more):
        x = top(p)[0] if w == "groupe" else next(s for s in p["stems"] if s["name"] == "Main"); x["plugins"] = x.get("plugins", []) + [dict(lim, id="1111111%d-1111-1111-1111-111111111111" % i)]
    return write(n, p)
def f32(p): return np.fromfile(p, "<f4").reshape(-1, 2).T
def run(*x):
    p = subprocess.run([BIN, *map(str, x), *(EXTRA if x[0] == "session" else [])], capture_output=True, text=True); assert p.returncode == 0, (x, p.returncode, p.stderr[-400:]); return json.loads(p.stdout[p.stdout.index('{"'):])      # certains plugins écrivent aussi là
def render(n, seconds=8, *x):
    run("render", proj(n), T + "/r.f32", "--seconds=%g" % seconds, "--block=512", *x); return f32(T + "/r.f32")
def sess(n, script, seconds, *x):
    j = run("session", proj(n), "--script=" + script, "--seconds=%g" % seconds, "--out=" + T + "/s.f32", *x); return j, f32(T + "/s.f32")
def line(n, segs):
    """segs = [(horloge, timeline, joue, in, out)] ; rend la timeline de chaque échantillon, -1 à l'arrêt."""
    t = np.full(n, -1, np.int64)
    for i, (c, at, on, a, b) in enumerate(segs):
        e = min(n, segs[i + 1][0] if i + 1 < len(segs) else n)
        if not on or e <= c: t[c:max(c, e)] = -1; continue
        p = at
        for k in range(c, e):
            t[k] = p; p += 1
            if b > a and at < b and p == b: p = a
    return t
def expect(m, t): return np.where(t >= 0, m[:, np.clip(t, 0, m.shape[1] - 1)], 0)
def db(x): return round(20 * np.log10(max(np.abs(x).max(initial=0), 1e-12)), 1)
def clocks(j, name): return [e["clock"] for e in j["log"] if e.get("event") == name]

def r0(n, sec=""):
    """Boucle, saut, arrêt, reprise, bornes changées en route."""
    if sec: n = dry(n)
    m = render(n); script = "0 loop 24000 48000; 0 play 0; 100000 loop 24000 40000; 140000 seek 70001; 160000 stop; 175000 play 12345; 200000 loop 0 0"
    j, s = sess(n, script, 5.2); N = s.shape[1]
    # `loop` prend effet à ce qui n'est pas encore calculé : l'horloge est lue, la timeline qui en découle est recalculée ici.
    p, l, k, st = clocks(j, "play"), j["maps"], clocks(j, "seek")[0], clocks(j, "stop")[0]
    segs = [(p[0], 0, 1, 24000, 48000)]
    def at(c): return int(line(c + 1, segs)[c])
    segs.append((l[2], at(l[2]), 1, 24000, 40000)); segs.append((k, 70001, 1, 24000, 40000)); segs.append((st, 0, 0, 0, 0)); segs.append((p[1], 12345, 1, 24000, 40000)); segs.append((l[-1], at(l[-1]), 1, 0, 0))
    t = line(N, segs); w = expect(m, t); d = np.abs(s - w).max(0); jumps = int((np.diff(t) != 1).sum()); far = np.ones(N, bool)
    for c in np.flatnonzero(np.diff(t) != 1): far[max(0, c - 64):c + 36000] = False
    if sec: n = os.path.basename(os.path.dirname(n)) + " (sec)"
    # Avec des automations, le gain GLISSE après un saut (50 ms, comme aujourd'hui) : on juge une fois qu'il s'est posé.
    settled = "auto" in n or "boucle_fx" in n or "envois_fx_groupe" in n; good = db(d[far]) <= -100 if settled else d.max() == 0
    say(db(s) > -60 and good and not j["feed_missed"], n, "attendu == joué, %d sauts ; écart max %s dB, hors 0,75 s après un saut %s dB, premier écart à %s, manqués %d" % (jumps, db(d), db(d[far]), next(iter(np.flatnonzero(d)), None), j["feed_missed"]))

def wav(p):
    """Lu à la main, comme le ferait un autre logiciel : l'en-tête fait foi."""
    b = open(p, "rb").read(); assert b[:4] in (b"RIFF", b"RF64") and b[8:12] == b"WAVE"; i, info = 12, {}
    while i + 8 <= len(b):
        k, n = b[i:i + 4], int.from_bytes(b[i + 4:i + 8], "little"); info[k] = (i + 8, n); i += 8 + n + n % 2
    f, d = info[b"fmt "][0], info[b"data"]; ch, sr = b[f + 2], int.from_bytes(b[f + 4:f + 8], "little"); assert b[f] == 3 and d[0] + d[1] <= len(b)
    return np.frombuffer(b[d[0]:d[0] + d[1]], "<f4").reshape(-1, ch).T, sr
def noise(c, ch):
    c = np.asarray(c, np.int64).astype(np.uint64); x = c * np.uint64(0x9E3779B97F4A7C15) + np.uint64(((ch + 1) * 0xD1B54A32D192ED03) & (2**64 - 1)); x ^= x >> np.uint64(32); x *= np.uint64(0xD6E8FEB86659FD93); x ^= x >> np.uint64(32)
    return ((x & np.uint64(0xffffff)).astype(np.int64) - 0x800000).astype(np.float32) / np.float32(8388608) * np.float32(0.25)
def takes(j): return [e for e in j["log"] if "frames" in e]
def walk(journal, c0, n):
    """La timeline de chaque image du fichier, d'après le seul journal."""
    t = np.zeros(n, np.int64)
    for i, (c, at) in enumerate(journal):
        e = journal[i + 1][0] if i + 1 < len(journal) else c0 + n; t[c - c0:e - c0] = at + np.arange(e - c)
    return t

def place(n, H=32, S=512, sr=48000):
    """E1 : ce qui a été joué revient par l'entrée ; chaque image du fichier doit être celle de la timeline que le journal annonce."""
    H, S, sr = int(H), int(S), int(sr); q = dry(n); m = render(q, 8, "--sr=%d" % sr); P = T + "/p"
    # à froid ; au vol avec sortie en route ; en boucle ; arrêt
    for name, script in (("à froid", "0 seek 30011; 20001 rec %s 0:2,2:1; 120000 stop"), ("au vol", "0 play 0; 50003 rec %s 0:2,2:1; 90017 recstop"), ("boucle", "0 loop 24000 48000; 0 play 1234; 30000 rec %s 0:2,2:1; 190000 stop")):
        j, s = sess(q, script % P, 5, "--input=loopback", "--sr=%d" % sr, "--block=%d" % H, "--session-block=%d" % S, "--inlat=71", "--outlat=203"); k = takes(j); ok = len(k) == 2
        x, r = wav(k[0]["rec"]); c0, N = k[0]["c0"], x.shape[1]; t = walk(k[0]["journal"], c0, N); y, _ = wav(k[1]["rec"])
        same = np.array_equal(x, m[:, t]) and np.array_equal(x, s[:, c0:c0 + N]) and np.array_equal(y[0], noise(np.arange(c0, c0 + N) + j["delay"], 2))
        say(ok and same and r == sr and N == k[0]["c1"] - c0 and not k[0]["lost"] and db(x) > -60, "%s %s, %d/%d à %d : %d images, %d point(s) au journal, début à %d, niveau %s dB, identique %s" % (n, name, H, S, sr, N, len(k[0]["journal"]), t[0], db(x), same))

def bounds(n):
    """E3 : 20 tours, bornes changées en route."""
    q = dry(n); m = render(q); P = T + "/p"; j, s = sess(q, "0 loop 24000 36000; 0 play 24000; 1000 rec %s 0:2; 100000 loop 24000 40000; 200000 loop 30000 40000; 290000 stop" % P, 7, "--input=loopback")
    k = takes(j)[0]; x, _ = wav(k["rec"]); t = walk(k["journal"], k["c0"], x.shape[1]); w = line(x.shape[1] + k["c0"], [(j["maps"][1], 24000, 1, 24000, 36000)])
    turns = len(k["journal"]) - 1; lens = [int(b[0] - a[0]) for a, b in zip(k["journal"], k["journal"][1:])]
    say(turns >= 20 and np.array_equal(x, m[:, t]) and np.array_equal(w[k["c0"]:k["c0"] + 90000], t[:90000]) and set(lens[1:]) >= {12000, 16000, 10000} and set(lens[1:]) <= {12000, 16000, 10000}, "%s : %d tours, durées %s, identique %s" % (n, turns, sorted(set(lens[1:])), np.array_equal(x, m[:, t])))

def noise_ok(e, j, x, i):
    return np.array_equal(x[0], noise(np.arange(e["c0"], e["c0"] + x.shape[1]) + j["delay"], i))
def eight(P): return P + " " + ",".join(str(i) for i in range(8))
SPY = dict(os.environ, DYLD_INSERT_LIBRARIES=BUILD + "/spy.dylib")
def long(n, seconds, *x):
    """E2, E5, E7 : 8 entrées, en temps réel, écoute comprise si demandée ; espion d'allocations et de verrous."""
    seconds = float(seconds); P = T + "/p"; x = [y.replace("@", ":") for y in x]; stall = any("stall" in y for y in x); b = [BIN, "session", proj(n), "--device=paced", "--seconds=%g" % seconds, "--count-allocs", *EXTRA, "--script=0 loop 4704000 5174400; 0 play 4704000; 9600 arm %s; 24000 rec; %d stop" % (eight(P), (seconds - .5) * 48000), *x]
    p = subprocess.run(b, capture_output=True, text=True, env=SPY); assert p.returncode == 0, p.stderr[-300:]; j = json.loads(p.stdout); k = takes(j); same = []
    for i, e in enumerate(k): x_, _ = wav(e["rec"]); same.append(noise_ok(e, j, x_, i) and x_.shape[1] == e["c1"] - e["c0"]); os.remove(e["rec"])
    wit = "--witness" in x; good = len(k) == 8 and all(same) and not any(e["lost"] for e in k)
    say(good and (stall or j["feed_missed"] == 0) and j["over_budget"] == 0 and (j["alloc_engine"], j["locks"], j["file_io"]) == ((2, 1, 1) if wit else (0, 0, 0)), "%s %g s : 8 fichiers de %d images identiques %s ; blocs de session manqués %d%s, blocs live hors budget %d, rappels tardifs %d, p99,9 %s %%, max %s %%, %s cœur ; allocations moteur %d (plugins %d), verrous %d, fichier %d%s" % (n, seconds, k[0]["frames"] if k else 0, "%s, trous %d" % (all(same), sum(e["lost"] for e in k)), j["feed_missed"], " (%d blocages)" % j["stalls"] if stall else "", j["over_budget"], j["late_callbacks"], j["p999"], j["max"], j["cores"], j["alloc_engine"], j["alloc_plugin"], j["locks"], j["file_io"], " (témoin attendu : 2, 1, 1)" if wit else ""))
    for q in j["slow"]: print("      à %.2f s : %.0f %% du budget, dont calcul %.0f ; entrée du banc %.0f, prise %.0f, moteur %.0f (plugins %.0f), fin du banc %.0f ; défauts de page %d" % (q[0] / 48000, *q[1:9]))

def cpu(n, where, seconds=6):
    """E10 : la session seule, contre session + écoute + 8 entrées enregistrées. En alternance, médianes."""
    r = {0: [], 1: []}; go = "0 loop 4704000 5174400; 0 play 4704000"
    for k in range(6): r[k % 2].append(run("session", proj(n), "--device=paced", "--seconds=%s" % seconds, *(["--script=%s; 9600 arm %s; 12000 rec" % (go, eight(T + "/p")), "--listen=" + where.replace("@", ":")] if k % 2 else ["--script=" + go]))["cores"])
    a, b = np.median(r[0]), np.median(r[1]); say(b - a <= .05, "%s : session seule %.3f cœur, avec écoute et 8 entrées %.3f, soit %+.3f (%s / %s)" % (n, a, b, b - a, r[0], r[1]))

def disk(n, ms):
    """E4 : l'écriture bloquée `ms`."""
    ms = int(ms); P = T + "/p"; j = run("session", proj(n), "--device=paced", "--seconds=%g" % (ms / 1000 + 7), "--script=0 play 0; 9600 arm %s; 24000 rec; 72000 diskstall %d; %d stop" % (eight(P), ms, (ms / 1000 + 6) * 48000)); k = takes(j); ok = len(k) == 8; holes = 0
    for i, e in enumerate(k):
        x, _ = wav(e["rec"]); w = noise(np.arange(e["c0"], e["c0"] + x.shape[1]) + j["delay"], i); z = x[0] != w; holes = int(z.sum()); g = np.flatnonzero(z)
        ok &= x.shape[1] == e["c1"] - e["c0"] and abs(holes - e["lost"]) <= 2 and (holes == 0 or (np.all(x[0][g] == 0) and g[-1] - g[0] + 1 - holes <= 2))
    say(ok and (holes == 0) == (ms <= 9000), "disque bloqué %g s : longueur exacte, %d image(s) perdue(s) (%.2f s), d'un seul tenant, comptées %s, le reste en place %s" % (ms / 1000, holes, holes / 48000, k[-1]["lost"], ok))

def kill(n):
    """E4 : l'app tuée net pendant la prise."""
    import time
    P = T + "/p"; p = subprocess.Popen([BIN, "session", proj(n), "--device=paced", "--seconds=30", "--script=0 play 0; 9600 arm " + eight(P) + "; 24000 rec"], stdout=subprocess.PIPE)
    while not os.path.exists(P + "_7.wav"): time.sleep(.002)
    time.sleep(.3)
    t = time.time(); time.sleep(6.3); p.kill(); t = time.time() - t; p.wait(); worst = 0; ok = True
    for i in range(8):
        x, _ = wav(P + "_%d.wav" % i); c = np.arange(x.shape[1]); s = next((s for s in range(24000, 27000) if np.array_equal(x[0][:64], noise(np.arange(64) + s, i))), None)
        ok &= s is not None and np.array_equal(x[0], noise(c + (s or 0), i)); worst = max(worst, t - x.shape[1] / 48000)
    say(ok and worst <= 1.05, "kill -9 après %.2f s : 8 fichiers relus, contenu exact %s, perdu au pire %.2f s" % (t, ok, worst))

def full(n):
    """E4 : le disque refuse (taille de fichier bornée) : la prise s'arrête, ce qui est écrit reste lisible."""
    import resource, signal
    P = T + "/p"; signal.signal(signal.SIGXFSZ, signal.SIG_IGN)
    p = subprocess.run([BIN, "session", proj(n), "--device=paced", "--seconds=5", "--script=0 play 0; 9600 arm %s; 24000 rec; 200000 stop" % eight(P)], capture_output=True, text=True, restore_signals=False, preexec_fn=lambda: resource.setrlimit(resource.RLIMIT_FSIZE, (300000, 300000)))
    j = json.loads(p.stdout); k = takes(j); ok = len(k) == 8 and all(e["status"] < 0 for e in k)
    for i, e in enumerate(k): x, _ = wav(e["rec"]); ok &= noise_ok(e, j, x, i) and x.shape[1] == e["frames"] > 60000
    say(ok, "disque plein : état %s, %d images lisibles et exactes par fichier, la lecture continue (manqués %d)" % (k[0]["status"], k[0]["frames"], j["feed_missed"]))

def space(n):
    """E4 : trop peu de place libre. Avant : rien ne s'arme. Pendant : la prise s'arrête, lisible, la lecture continue."""
    huge = 1 << 30
    j, _ = sess(n, "0 play 0; 4800 minfree %d; 9600 arm %s; 24000 rec" % (huge, eight(T + "/p")), 3, "--device=paced"); say(not takes(j) and not os.path.exists(T + "/p_0.wav"), "place insuffisante avant : aucune prise armée, aucun fichier laissé")
    j, _ = sess(n, "0 play 0; 9600 arm %s; 24000 rec; 96000 minfree %d" % (eight(T + "/p"), huge), 6, "--device=paced"); k = takes(j); ok = len(k) == 8 and all(e["status"] == -28 for e in k)
    for i, e in enumerate(k): x, _ = wav(e["rec"]); ok &= noise_ok(e, j, x, i) and x.shape[1] == e["frames"] > 60000
    say(ok, "place insuffisante pendant : état %s, %s images lisibles et exactes par fichier, manqués %d" % (k and k[0]["status"], k and k[0]["frames"], j["feed_missed"]))

def resting(n, g):
    """À l'arrêt, la tête dans le groupe écouté : un groupe se tait hors de sa fenêtre."""
    G = top(json.load(open(n))); t = G[int(g)]["startTime"] if int(g) >= 0 and G else 0
    return "0 stop" + ("; 0 seek %d" % (48000 * (t + .1)) if t > 0 else "")
def listen(n, g=0):
    """E6 et « deux blocs = un bloc » : le contenu ne bouge pas, l'entrée n'a que la latence des plugins traversés."""
    name, n = n, proj(n); m = render(n, 5); play = "0 play 0"
    rest = resting(n, g)
    j, base = sess(n, play, 4, "--input=silence", "--listen=%s:0" % g); p = clocks(j, "play")[0]; k = base.shape[1] - p
    d = base[:, p:] - m[:, :k]; say(db(d) < -120 and not j["feed_missed"], name, "écoute du groupe %s, %d nœuds en direct : écart avec le rendu %s dB, manqués %d" % (g, j["live_nodes"], db(d), j["feed_missed"]))
    G = top(json.load(open(n))); t = G[int(g)]["startTime"] if int(g) >= 0 and G else 0; inside = "0 play %d" % (48000 * max(0, t - .9)) if t > 1 else play      # l'impulsion arrive à 1 s : le groupe doit être ouvert
    for script, what in ((inside, "en lecture"), (rest, "à l'arrêt")):
        if script == rest: _, base = sess(n, script, 4, "--input=silence", "--listen=%s:0" % g)
        for where in ([g, -1] if int(g) >= 0 else [g]):
            _, y = sess(n, script, 4, "--input=impulse", "--listen=%s:0" % where); _, b = sess(n, script, 4, "--input=silence", "--listen=%s:0" % where)
            x = np.abs(y - b).max(0); i = np.flatnonzero(x > 1e-5); want = 0 if where == -1 else latency(n, g)
            say(len(i) and i[0] - 48005 == want, "   %s, %s : retard ajouté %s, plugins traversés %s, niveau %s dB" % (what, "par le groupe et le Main" if where != -1 else "après le Main", i[0] - 48005 if len(i) else "rien entendu", want, db(x)))
def latency(n, k=0):
    """AUPeakLimiter annonce 96 échantillons à 48 kHz ; compté dans le fichier, sur le chemin groupe 0 → stem → Main."""
    p = json.load(open(proj(n))); g = top(p)[int(k)]; chain = g.get("plugins", []) + [x for s in p.get("stems", []) if s["name"] == "Main" or s["id"] == g.get("stemID") for x in s.get("plugins", [])]
    def lat(c): return sum(max(map(lat, x["rack"]["voices"])) if x.get("rack") else 96 * (x["name"] == "AUPeakLimiter") for x in c)
    return lat(chain)

def toggle(n, g=0, mode="offline", keep="", want=1):
    """E9 : l'écoute allumée et coupée sans arrêt pendant une lecture en boucle, comparée à la même session jamais basculée."""
    name, n, want = n, proj(n), int(want); extra = ["--listen=%s:1" % keep] if keep else []; head = "0 loop %d 60000; 0 play 0" % (36000 if "fx_groupe" in n else 24000); sw = "; ".join("%d %s %s 0" % (20000 + 14000 * k + 37 * k * k, ("listen", "unlisten")[k % 2], g) for k in range(12)); dev = "--device=" + mode; S = 5
    ja, a_ = sess(n, head, S, "--input=silence", dev, *extra); j, b = sess(n, head + "; " + sw, S, "--input=silence", dev, *extra); t = [e for e in j["log"] if "toggled" in e]
    if mode == "offline": d = b - a_
    else:   # en temps réel, seul le départ peut tomber sur une autre horloge
        s = clocks(j, "play")[0] - clocks(ja, "play")[0]; d = b[:, max(s, 0):b.shape[1] + min(s, 0)] - a_[:, max(-s, 0):a_.shape[1] - max(s, 0)]
    same = db(d) < -120
    if not want: say(not same and len(t) == 12, "%s, témoin : sans transmettre l'état, l'écart est de %s dB, donc le banc entend une bascule ratée" % (name, db(d))); return
    say(len(t) == 12 and j["feed_missed"] == 0 and same and db(a_) > -40, "%s groupe %s%s, %s : %d bascules, écart avec la même lecture sans bascule %s dB, manqués %d" % (name, g, " (groupe %s écouté en continu)" % keep if keep else "", mode, len(t), db(d), j["feed_missed"]))
    # l'entrée elle-même : une sinusoïde qui entre et sort sans marche
    if keep: return
    j, y = sess(n, resting(n, g) + "; " + sw, S, "--input=sine", dev, *extra); step = np.abs(np.diff(y[0])).max(); peak = np.abs(y).max(); say(peak > .01 and step < peak * 2 * np.pi * 220 / 48000 * 1.1, "   entrée sinus à l'arrêt : niveau %s dB, plus grande marche %.5f (pente d'un sinus continu %.5f)" % (db(y), step, peak * 2 * np.pi * 220 / 48000))

def tiers(k):
    """Un plugin de WORK/tiers.json, écouté et basculé. Beaucoup ne rendent pas deux fois le même son, ou changent avec la taille du bloc :
    la bascule est jugée contre ces deux écarts-là, pas contre zéro. Écarts en dB sous la crête du son."""
    n = proj("groupes+tiers" + k); name = " + ".join(json.load(open(o.work + "/tiers.json"))[int(i)]["name"] for i in k); head = "0 loop 24000 60000; 0 play 0"; S = 5
    at = [20000 + 14000 * q + 37 * q * q for q in range(12)]; sw = "; ".join("%d %s 0 0" % (c, ("listen", "unlisten")[q % 2]) for q, c in enumerate(at)); q = "--input=silence"
    ja, a = sess(n, head, S, q); _, a2 = sess(n, head, S, q); jl, l = sess(n, head, S, q, "--listen=0:0"); j, b = sess(n, head + "; " + sw, S, q)
    s = clocks(jl, "play")[0] - clocks(ja, "play")[0]; ln = l[:, max(s, 0):]; k0 = min(ln.shape[1], a.shape[1] - max(-s, 0)); ld = ln[:, :k0] - a[:, max(-s, 0):][:, :k0]      # le départ de la lecture attend la latence du chemin écouté
    rel = lambda d: round(db(d) - db(a), 1); again, block, tog = rel(a2 - a), rel(ld), rel(b - a); st = lambda y: max(np.abs(np.diff(y[:, max(c - 600, 0):c + 4800], 2)).max() for c in at); click = st(b) / max(st(a), st(l))
    say(len([e for e in j["log"] if "toggled" in e]) == 12 and tog <= max(again, block, -120) + 3 and click < 1.3, "%s : rejoué %s dB, bloc 32 au lieu de 512 %s dB, 12 bascules %s dB ; marche la plus raide × %.2f" % (name, again, block, tog, click))
    ann = sum(ja["latencies"][:len(k)]); imp = [sess(n, "0 stop", 3, "--input=" + i, "--listen=0:0")[1] for i in ("impulse", "silence")]; x = np.abs(imp[0] - imp[1]).max(0); first = np.flatnonzero(x > 1e-5)
    print("       latence annoncée %d ; l'impulsion : première trace à %s, sommet à %d ; écouté, le départ glisse de %d" % (ann, first[0] - 48005 if len(first) else "-", int(x.argmax()) - 48005, s))
    p = subprocess.run([BIN, "session", n, "--device=paced", "--seconds=10", "--count-allocs", *EXTRA, "--listen=0:0", "--script=" + head], capture_output=True, text=True, env=SPY); r = json.loads(p.stdout[p.stdout.index('{"'):])
    say(r["over_budget"] == 0 and r["alloc_engine"] == 0, "   temps réel, 10 s à 32 : 99,9 %% %s, pire %s %% du budget, hors budget %d ; allocations moteur %d, plugins %d" % (r["p999"], r["max"], r["over_budget"], r["alloc_engine"], r["alloc_plugin"]))

def piano(more=()):
    """Un groupe qui porte l'instrument, avec deux clips MIDI dedans ; dérivé du projet `midi`."""
    p = json.load(open(proj("midi"))); c = p["items"][0]; ins = c.pop("instruments"); d = json.loads(json.dumps(c)); d["id"] = "22222222-2222-2222-2222-222222222222"; d["startTime"] = 3.5
    c["instruments"] = []; d["instruments"] = []; g = {k: v for k, v in c.items() if k not in ("kind", "id")}; g.update(id="33333333-3333-3333-3333-333333333333", startTime=0, duration=6.5, instruments=ins, kind={"type": "group", "children": [c, d]}); p["items"] = [g, *more]
    return write("midi", p)
def midi_ref():
    """Pour mémoire : les trois projets MIDI du banc contre Tracktion (DLS d'Apple ; hors des seuils du plan)."""
    sys.path.insert(0, HERE + "/../moteur-rust-etape0"); from reference import read, diff
    for n in ("midi", "midi_boucle", "midi_expr"):
        r, _ = read("%s/A/%s.wav" % (o.work, n)); run("render", proj(n), T + "/m.wav", "--seconds=%g" % (r.shape[1] / 48000), "--block=512"); x, _ = read(T + "/m.wav"); k = min(r.shape[1], x.shape[1]); print("   ", n, "contre Tracktion :", diff(r[:, :k], x[:, :k]))
def keys(mode="paced"):
    """E8 : une touche jouée exactement avec ce qu'on entend est écrite à sa place, boucle comprise ; rien ne reste tenu."""
    n = piano(); rng = np.random.RandomState(4); at = np.sort(rng.randint(9000, 330000, 60)) if mode == "paced" else np.sort(rng.randint(9000, 330000, 200))
    j, s = sess(n, "0 loop 24000 96000; 0 play 0; 200000 listen 0 keys; 280000 unlisten 0 keys; 340000 stop", 8, "--device=" + mode, "--input=silence", "--keys=" + ",".join("%d:%d:%d" % (c, 40 + k % 40, 3000 + 700 * (k % 9)) for k, c in enumerate(at)))
    t = line(400000, [(clocks(j, "play")[0], 0, 1, 24000, 96000)]); on = [x for x in j["played"] if x[2] == 0x90]; e = np.array([x[1] for x in on]) - t[at]; dt = np.array([x[0] for x in on]) - at
    say(len(on) == len(at) and np.abs(dt).max() <= 48 and np.array_equal(t[[x[0] for x in on]], [x[1] for x in on]), "clavier, %s : %d touches, écart entre la note écrite et le son entendu : pire %.3f ms, moyenne %.3f ms (seuil 1 ms)" % (mode, len(on), np.abs(dt).max() / 48, dt.mean() / 48))
    say(j["held"] == 0 and j["held_max"] >= 3, "   notes tenues à la fin %d (au plus %d en route), manqués %d" % (j["held"], j["held_max"], j["feed_missed"]))
def stuck():
    """E8 : des touches et des notes de clip encore enfoncées à chaque geste. `never` : jamais relâchées à la main."""
    n = piano(); hold = lambda *c: "--keys=" + ",".join("%d:%d:9999999" % (x, 90 + i) for i, x in enumerate(c)); one = "0 listen 0 keys; 4000 play 0"
    for what, script, k in (("arrêt", one + "; 60000 stop", hold(20000, 50000)), ("saut", one + "; 60000 seek 200000", hold(20000)), ("sortie du groupe", one + "; 60000 seek 290000", hold(80000)), ("saut hors du groupe", one + "; 60000 seek 400000", hold(50000)),
                            ("écoute coupée", one + "; 60000 unlisten 0 keys", hold(20000, 50000)), ("bornes de boucle", one + "; 30000 loop 0 60000; 150000 loop 0 0; 160000 stop", hold(20000)), ("boucle qui coupe une note", "0 loop 0 30000; 0 play 0; 170000 stop", "--keys=")):
        j, s = sess(n, script, 6, "--input=silence", k); say(j["held"] == 0 and j["held_max"] > 0, "note tenue puis %s : %d restante(s), %d en route au plus" % (what, j["held"], j["held_max"]))
    j, s = sess(n, one + "; 30000 loop 0 60000", 4, "--input=silence", hold(20000)); say(j["held"] >= 1, "   une touche tenue survit au tour de boucle (%d tenue(s) à la fin, voulu ≥ 1)" % j["held"])
def alike():
    """Une touche et une note de clip donnent le même son ; l'écoute du clavier allumée ne change pas les clips."""
    n = piano(); a = "0 listen 0 keys; 4000 play 0"; j, x = sess(n, a, 3, "--input=silence"); p = clocks(j, "play")[0]; q = json.load(open(n)); extra = json.loads(json.dumps(q["items"][0]["kind"]["children"][0])); extra.update(id="4" * 8 + "-4444-4444-4444-444444444444"); extra["kind"]["notes"] = [dict(extra["kind"]["notes"][0], pitch=50, velocity=100, startBeat=1 + 10 / 24000, lengthBeats=.5)]
    q["items"][0]["kind"]["children"].append(extra); _, y = sess(write("midi", q), a, 3, "--input=silence"); _, z = sess(n, a, 3, "--input=silence", "--keys=%d:50:12000" % (p + 24010 - 32 - 128)); d = y - z
    say(db(y - x) > -40 and db(d) < -120, "touche = note de clip au même instant : écart %s dB (la note elle-même : %s dB) ; arrivée → son : 32 échantillons, un bloc" % (db(d), db(y - x)))
def spy(what):
    """E7, là où le fil audio fait autre chose que jouer : bascules, sauts, boucle, clavier."""
    if what == "midi": n = piano(); sw = "20000 listen 0 keys; 60000 unlisten 0 keys; 90000 listen 0 keys; 120000 seek 30000; 150000 stop; 160000 play 0"; k = "--keys=" + ",".join("%d:%d:5000" % (25000 + 1500 * i, 40 + i % 30) for i in range(90))
    else: n = proj(what); sw = "; ".join("%d %s 0 0" % (20000 + 14000 * k, ("listen", "unlisten")[k % 2]) for k in range(10)) + "; 170000 seek 5000"; k = "--keys="
    p = subprocess.run([BIN, "session", n, "--device=paced", "--seconds=5", "--count-allocs", *EXTRA, "--script=0 loop 24000 60000; 0 play 0; " + sw, k], capture_output=True, text=True, env=SPY); j = json.loads(p.stdout)
    say(j["alloc_engine"] == j["locks"] == j["file_io"] == 0 and j["over_budget"] == 0, "%s : %d bascules, %d touches ; allocations moteur %d (plugins %d), verrous %d, fichier %d ; hors budget %d, pire bloc %s %%, manqués %d" % (what, sum("toggled" in e for e in j["log"]), len(j["played"]), j["alloc_engine"], j["alloc_plugin"], j["locks"], j["file_io"], j["over_budget"], j["max"], j["feed_missed"]))
def shifted(n):
    """Début des rendus : le même projet décalé de 1,024 s donne le même son (un amorçage manqué se verrait ici)."""
    p = json.load(open(proj(n)))
    def mv(i): i["startTime"] += 1.024; [mv(c) for c in i["kind"].get("children", [])]
    for i in p["items"]: mv(i)
    a, b = render(n, 5), render(write(n.split("+")[0], p), 5); d = a[:, :150000] - b[:, 49152:49152 + 150000]; say(db(d) <= -100, n, "décalé de 1,024 s : écart %s dB" % db(d))

MIDI = "midi midi_expr midi_boucle boucle_midi midi_bords midi_latence midi_boucle_in midi_groupe midi_tour midi_presse"
def log(n, *x):
    """Chaque message donné à un instrument : [(horloge, instrument, octets)], par instrument et par instant."""
    run("render", proj(n), T + "/m.f32", "--seconds=6", "--midi-log=" + T + "/m.log", *x)
    return [(int(a), int(i), int(s, 16), int(b), int(c)) for a, i, s, b, c in map(str.split, open(T + "/m.log"))]
def size():
    """M2 : les mêmes messages, au même échantillon et dans le même ordre, quelle que soit la taille de bloc."""
    for n in MIDI.split():
        ref = {}
        for b in (512, 32, 100, 128):
            by = {}
            for m in log(n, "--block=%d" % b): by.setdefault(m[1], []).append(m)
            ref = ref or by; same = {k: [m for m in v if m[0] < 280000] for k, v in ref.items()} == {k: [m for m in v if m[0] < 280000] for k, v in by.items()}
            if b != 512: say(same and ref, "%s, bloc %d : %d messages, %s" % (n, b, sum(map(len, by.values())), "identiques" if same else "DIFFÉRENTS"))
def state(ms):
    """Les notes en cours (avec leur vélocité) et les expressions hors repos, après ces messages."""
    on, ex = {}, {}
    for _, i, s, b, c in ms:
        if s == 0x90: on[i, b] = c
        elif s == 0x80: on.pop((i, b), None)
        elif s in (0xb0, 0xa0): ex[i, s, b] = c
        else: ex[i, s, 0] = (b, c)
    return on, {k: v for k, v in ex.items() if v not in (0, (0, 0), (0, 64))}
def resume():
    """M3 : un départ n'importe où. À l'échantillon du départ, tout ce qui sonnait sonne ; ensuite, rien ne diffère de la lecture d'une traite."""
    rng = np.random.RandomState(7)
    for n in MIDI.replace("midi_latence ", "").split():
        full = log(n, "--block=512"); bad_ = held = 0; at = sorted(rng.randint(2000, 200000, 12))
        for k, c in enumerate(at):
            got = log(n, "--block=%d" % (32, 100, 512)[k % 3], "--start=%.9f" % (c / 48000)); first = [m for m in got if m[0] == 0]; end = 200000
            a, b = state([m for m in full if m[0] <= c]), state([m for m in first]); held += len(a[0])
            rest = lambda v, z: sorted((m[0] - z, *m[1:]) for m in v if z < m[0] < z + end and m[0] - z < 280000 - c)
            # ce qu'a laissé un clip déjà fini n'est pas repris (Tracktion non plus) : un contrôleur sans repos (volume…), ou n'importe lequel sur un instrument muet
            gone = {k: v for k, v in a[1].items() if k not in b[1]}
            ok = a[0] == b[0] and {**b[1], **gone} == a[1] and all(k[1:] == (0xb0, 7) or not any(i == k[0] for i, _ in a[0]) for k in gone) and rest(full, c) == rest(got, 0); bad_ += not ok
            if not ok: print("   ", n, c, a, b, [m for m in rest(full, c) if m not in rest(got, 0)][:4], [m for m in rest(got, 0) if m not in rest(full, c)][:4])
        say(bad_ == 0 and held > 0, "%s : %d départs, %d notes reprises, %d faux" % (n, len(at), held, bad_))
def late():
    """M6 : un hôte qui s'endort 20 ms de temps en temps. Des blocs se perdent, aucune note ne reste."""
    for n, k in (("midi_boucle_in", 5), ("midi_boucle_in", 9), ("midi_presse", 7), ("midi_groupe", 11)):
        j = run("live", proj(n), "--device=paced", "--hosts=2", "--block=128", "--seconds=5", "--stall=%d" % k)
        say(j["held"] == 0 and j["late_chains_blocks"] > 50, "%s, hôte endormi un bloc sur %d : %d blocs manqués, %d note(s) restée(s)" % (n, k, j["late_chains_blocks"], j["held"]))

# ---------------- étape 8 : modifier pendant la lecture
import copy, random, uuid
def fresh(x):
    """Une copie aux identifiants neufs, plugins compris."""
    x = copy.deepcopy(x)
    def w(v):
        if isinstance(v, dict):
            if isinstance(v.get("id"), str): v["id"] = str(uuid.uuid4()).upper()
            for y in v.values(): w(y)
        elif isinstance(v, list): [w(y) for y in v]
    w(x); return x
def shift(i, d):
    i["startTime"] += d; [shift(c, d) for c in i["kind"].get("children", [])]
def every(items):
    for i in items: yield i; yield from every(i["kind"].get("children", []))
def crop(i, a, b):
    """Rogner à [a, b] : la source suit le bord gauche."""
    s = i["startTime"]; i["startTime"] = a; i["duration"] = b - a; k = i["kind"]
    if k["type"] == "clip": k["sourceOffset"] = k.get("sourceOffset", 0) + (a - s) * k.get("speedRatio", 1)
def plug(n="lowpass"):
    q = {"latence": lambda: limiter(json.load(open(proj("latence"))))}.get(n)
    return fresh(q() if q else next(x for x in json.load(open(proj("chaine")))["items"][0]["plugins"] if x["formatName"] == "AudioUnit"))
def geste(p, name, at=1.5):
    """Un geste de l'app, sur le projet p, l'instant `at` étant sous la tête."""
    p = copy.deepcopy(p); L = p["items"]; under = [i for i in L if i["startTime"] < at < i["startTime"] + i["duration"]] or L[:]; i = under[0] if under else {}; main = next(s for s in p["stems"] if s["name"] == "Main")
    if name == "ajouter": c = fresh(i); shift(c, -.137); c["lane"] = 9; L.append(c)
    elif name == "supprimer": L.remove(i)
    elif name == "deplacer": shift(i, .0713)
    elif name == "couper":
        a, b, m = i["startTime"], i["startTime"] + i["duration"], at + .11; c = fresh(i); crop(i, a, m); crop(c, m, b); L.insert(L.index(i) + 1, c)
    elif name == "rogner": crop(i, i["startTime"], at + .02)
    elif name == "muet": i["isMuted"] = not i.get("isMuted", False)
    elif name == "muet-groupe": g = next((i for i in under if i in top(p)), i); g["isMuted"] = not g.get("isMuted", False)
    elif name == "loin-groupe": shift(next((i for i in under if i in top(p)), i), 500)
    elif name == "gain": i["volume"] = i.get("volume", 0) - 6
    elif name == "grouper":
        a = min(x["startTime"] for x in under); b = max(x["startTime"] + x["duration"] for x in under); g = fresh(top(json.load(open(proj("groupes"))))[0])
        for x in under: L.remove(x)
        g.update(startTime=a, duration=b - a, plugins=[], sends=[], automation=[], volume=0, pan=0, fadeIn=0, fadeOut=0, loopEnabled=False, isMuted=False, stemID=i.get("stemID")); g["kind"]["children"] = under; L.append(g)
    elif name.startswith("plugin"):      # plugin[-latence][-main|-groupe]
        x = main if "main" in name else i; x["plugins"] = x.get("plugins", []) + [plug("latence" if "latence" in name else "lowpass")]
    elif name.startswith("retirer"): x = main if "main" in name else i; x["plugins"] = x["plugins"][:-1]
    elif name.startswith("neutre"):      # un étage à 0 dB au milieu de la chaîne : rien ne doit bouger, ni maintenant ni un écho plus tard
        x = main if "main" in name else next((i for i in L if i in top(p)), i) if "groupe" in name else i; v = x.get("plugins", []); x["plugins"] = v[:len(v) // 2] + [dict(id=str(uuid.uuid4()).upper(), name="Gain", identifier="objGainStage", formatName="TracktionInternal", isEnabled=True)] + v[len(v) // 2:]
    elif name == "inverser": i["plugins"] = i["plugins"][::-1]
    elif name == "rien": pass
    else: raise KeyError(name)
    return p
def edits(j): return [e["edited"] for e in j["log"] if "edited" in e]

def same(n, *x):
    """G1 : remplacer le projet par lui-même, huit fois, en lecture : identique."""
    x = [y.replace("@", ":") for y in x]; f = write(n, json.load(open(proj(n)))); base = "0 loop 0 100000; 0 play 0"; _, a = sess(n, base, 5, *x)
    j, b = sess(n, base + "".join("; %d edit %s" % (20000 + 23017 * k, f) for k in range(8)), 5, *x); d = a - b
    say(len(edits(j)) == 8 and db(a) > -60 and not d.any() and not j["feed_missed"], "%s %s : 8 remplacements par le même, écart %s dB, %d nœud(s) touché(s), %d instances, 1er %s" % (n, " ".join(x), db(d), j["touched"], j["instances"], next(iter(np.flatnonzero(np.abs(d).max(0))), None)))

def joint(n, kinds="ajouter,supprimer,deplacer,couper,rogner,muet,grouper"):
    """G2, G3, G5 : sans effets, le son est le fondu des deux projets joués d'une traite, et rien d'autre. Un muet, lui, coupe en 5 ms (S-MIX-08)."""
    q = dry(n); p = json.load(open(q)); play = "0 play 0"; _, a = sess(q, play, 5)
    for g in kinds.split(","):
        f = write(n, geste(p, g)); _, b = sess(f, play, 5); j, x = sess(q, play + "; 72000 edit " + f, 5); W = edits(j)[0]; k = np.clip((np.arange(x.shape[1]) - W + .5) / (240 if g[:4] == "muet" else 512), 0, 1); d = np.abs(x - (a * (1 - k) + b * k)).max(0)
        say(db(d) <= -100, "%s, %s : écart au fondu attendu %s dB, avant et 2 s après %s dB, l'autre version différait de %s dB, touchés %d" % (n, g, db(d), db(np.r_[d[:W], d[W + 96000:]]), db((a - b)[:, W:]), j["touched"]))

def ouvre():
    """S-MIX-08 : la lecture démarre à la bonne valeur. Un aux et un groupe veillent avant qu'un son leur arrive : si leur volume bouge pendant ce temps, ils ouvrent
    quand même droit au nouveau ; et leur courbe, après un saut en lecture, se lit d'emblée là où l'on est."""
    e = json.load(open(proj("envois"))); aux = dict(next(x for x in e["items"] if x["kind"]["type"] == "aux"), plugins=[]); clip = dict(next(x for x in e["items"] if x["kind"]["type"] == "clip"), plugins=[], startTime=1.0013)
    grp = top(json.load(open(proj("groupes"))))[0]; k = fresh(clip); k["sends"] = []; grp = dict(fresh(grp), startTime=0, duration=4, plugins=[], automation=[]); grp["kind"]["children"] = [k]
    for name, items in (("aux", [aux, clip]), ("groupe", [grp])):
        q = dict(e, items=copy.deepcopy(items)); q["items"][0]["volume"] = -30; a = copy.deepcopy(q); a["items"][0]["volume"] = 0; a, q = write("envois", a), write("envois", q)
        for at in (4000, 30000): j, y = sess(a, "0 play 0; %d edit %s" % (at, q), 2.5); _, b = sess(q, "0 play 0", 2.5); d = db(y[:, 48000:] - b[:, 48000:]); say(len(edits(j)) == 1 and db(b) > -60 and d <= -120, "%s qui attend, volume baissé à %d : écart %s dB (son %s dB)" % (name, at, d, db(b)))
        c = dict(e, items=copy.deepcopy(items)); c["items"][0]["automation"] = [{"param": {"type": "volume"}, "points": [{"t": 0, "v": 0, "c": 0}, {"t": 1.2, "v": 0, "c": 0}, {"t": 1.4, "v": -40, "c": 0}]}]; f = write("envois", c)
        for to in (52800, 72000):
            _, b = sess(f, "0 play %d" % to, 3); z = clocks(_, "play")[0]; r = []
            for at in range(90000, 91100, 157): j, y = sess(f, "0 play 0; %d seek %d" % (at, to), 3); k = clocks(j, "seek")[0]; r.append(db(y[:, k:k + 24000] - b[:, z:z + 24000]))
            say(max(r) <= -100, "%s automatisé, sauts en lecture vers %d : écart au même départ %s dB (son %s dB)" % (name, to, max(r), db(b)))

def neutral(*names):
    """Un geste qui ne change pas le son, là où il y a des délais, des réverbes, des racks : identique jusqu'au bout. Un plugin qui verrait
    un bloc deux fois, ou en manquerait un, s'entendrait un écho plus tard."""
    for n in names or "chaine latence envois_fx envois_fx_groupe rack_imbrique parallele cle_rack midi midi_latence groupe_latence boucle_fx".split():
        play = "0 play 0"; _, a = sess(n, play, 5); p = json.load(open(proj(n)))
        for g in "neutre,neutre-main,neutre-groupe,grouper".split(","):
            f = write(n, geste(p, g)); _, b = sess(f, play, 5); own = db(a - b); j, y = sess(n, play + "; 60011 edit %s; 110000 edit %s" % (f, proj(n)), 5); d = np.abs(y - a).max(0)
            say(len(edits(j)) == 2 and db(d) <= max(-110, own + 6), "%s, %s puis retour : écart %s dB (les deux projets joués d'une traite : %s), 1er %s, touchés %d, à deux passages %d" % (n, g, db(d), own, next(iter(np.flatnonzero(d > 3e-6)), None), j["touched"], j["twice"]))
def step(y, at): return np.abs(np.diff(y[:, max(at - 600, 0):at + 6000], 2)).max()
def level(y, at): return np.sqrt((y[:, at - 960:at + 5760] ** 2).reshape(2, -1, 96).mean((0, 2)) + 1e-12)
def seam(n, kinds="plugin,plugin-latence,plugin-main,plugin-latence-main,ajouter,deplacer,supprimer", *x):
    """G4, à cinq instants : ni marche plus grande que celle des sons purs, ni creux sous le plus faible des deux, sauf celui du fondu lui-même
    (deux sons en opposition de phase s'annulent en se croisant, quel que soit le moteur ; une latence qui arrive croise un son avec lui-même :
    ce qui la précède prend 96 échantillons d'avance, puis le plugin les rend). Un plugin qui reste ne peut pas
    rattraper ces 96 échantillons sans les entendre : 7 dB au plus, le temps du fondu. Un objet déplacé sous un délai garde les échos d'avant : pas de creux à juger. `trou` : durée passée 6 dB sous tout ça."""
    x = [y.replace("@", ":") for y in x]; f0 = proj(n); p0 = json.load(open(f0)); play = "0 play 0"
    for g in kinds.split(","):      # `<geste` : dans l'autre sens, du projet changé vers l'original
        p = p0; back = g[0] == "<"; f0, f = proj(n), write(n, geste(p, g.lstrip("<")))
        if back: f0, f = f, f0
        _, a = sess(f0, play, 5, *x)
        worst, dip, raw, late, lost, hole = 0, 0, 0, -240, 0, 0; _, b = sess(f, play, 5, *([] if g == "supprimer" else x))
        for at in (48000, 60011, 72222, 83333, 96001):
            j, y = sess(f0, play + "; %d edit %s" % (at, f), 5, *x); W = edits(j)[-1]; lost += j["feed_missed"]; k = np.clip((np.arange(y.shape[1]) - W + .5) / 512, 0, 1)
            k2 = np.roll(k, 96); k2[:96] = 0; early = a * (1 - k) + np.roll(a, -96, 1) * k
            worst = max(worst, step(y, W) / max(step(a, W), step(b, W), 1e-4)); low = lambda *v: (lambda m: np.minimum(m, np.minimum(np.roll(m, 1), np.roll(m, -1)))[1:-1])(np.minimum.reduce([level(z, W) for z in v])); q = np.maximum(level(y, W)[1:-1], 1e-3)
            miss = lambda *v: 20 * np.log10(np.maximum(low(*v), 1e-3) / q); m = miss(*([a, b, a * (1 - k) + b * k] + ([early * (1 - k2) + np.roll(early, 96, 1) * k2] if "latence" in g else [])))
            raw = max(raw, miss(a, b).max()); dip = max(dip, m.max()); hole = max(hole, (m > 6).sum() * 2); late = max(late, db((y - b)[:, W + 96000:]))
        say(worst < 1.3 and (dip < (7 if "latence" in g else 1) or (n, g) == ("chaine", "deplacer")) and lost == 0, "%s %s, %s : plus grande marche ×%.2f, creux %.1f dB (%.1f avec celui du fondu), trou %d ms, 2 s après %s dB, manqués %d, touchés %d" % (n, " ".join(x), g, worst, dip, raw, hole, late, lost, j["touched"]))

def voices():
    """Des gestes DANS un rack : les autres voix, et ce qui suit, n'y voient rien. Une voix neutre muette ajoutée ou retirée, un étage à 0 dB
    glissé dans une voix : identique jusqu'au bout. Un passe-bas dans une voix : ni marche ni creux."""
    gain = lambda **k: dict(id=str(uuid.uuid4()).upper(), name="Gain", identifier="objGainStage", formatName="TracktionInternal", isEnabled=True, **k)
    for n in ("parallele", "rack_imbrique", "cle_rack", "rack_envois"):
        p = json.load(open(proj(n))); play = "0 play 0"; _, a = sess(n, play, 5)
        def racks(x):
            if isinstance(x, dict):
                if isinstance(x.get("rack"), dict) and x["rack"].get("voices"): yield x["rack"]
                x = list(x.values())
            if isinstance(x, list):
                for y in x: yield from racks(y)
        def go(what):
            q = copy.deepcopy(p); r = list(racks(q))[-1 if "fond" in what else 0]; v = r["voices"]
            if "etage" in what: v[0].append(gain())
            elif "voix" in what: r["voiceMutes"] = (r.get("voiceMutes") or [False] * len(v)) + [True]; v.append([plug()])
            else: v[0].append(plug())
            return write(n, q)
        for what in ("etage", "etage-fond", "voix", "passe-bas"):
            f = go(what); _, b = sess(f, play, 5); own = db(a - b); j, y = sess(n, play + "; 60011 edit %s; 110000 edit %s" % (f, proj(n)), 5); W = edits(j)
            if what != "passe-bas": d = np.abs(y - a).max(0); say(db(d) <= max(-110, own + 6), "%s, %s : écart %s dB (d'une traite %s), touchés %d, à deux passages %d" % (n, what, db(d), own, j["touched"], j["twice"]))
            else: r = max(step(y, w) / max(step(a, w), step(b, w), 1e-4) for w in W); say(r < 1.3 and db(a - b) > -100, "%s, %s : plus grande marche ×%.2f, fin %s dB, touchés %d, à deux passages %d" % (n, what, r, db((y - a)[:, W[1] + 96000:]), j["touched"], j["twice"]))

def notes():
    """G6 : gestes sur des objets MIDI pendant que des notes sonnent ; à la fin, aucune ne reste. Un clip inchangé ne rejoue pas les siennes."""
    for n in ("midi", "midi_groupe", "midi_expr", "midi_boucle"):
        p = json.load(open(proj(n)))
        for g in "supprimer,deplacer,couper,rogner,muet,plugin,plugin-latence,plugin-main,ajouter".split(","):
            f = write(n, geste(p, g, .9)); j, _ = sess(n, "0 play 0; " + "; ".join("%d edit %s" % (30011 + 7013 * k, f if k % 2 == 0 else proj(n)) for k in range(9)) + "; 200000 stop", 5)
            say(j["held"] == 0 and len(edits(j)) == 9, "%s, %s puis retour, 9 fois : %d note(s) restée(s), %d au plus, %d instances" % (n, g, j["held"], j["held_max"], j["instances"]))
        f = write(n, geste(p, "plugin-latence", .9)); logs = []
        for s in ("0 play 0", "0 play 0; 40000 edit %s" % f): sess(n, s, 4, "--midi-log=" + T + "/m.log"); logs.append(open(T + "/m.log").read().split("\n"))
        on = [sum(" 90 " in l and not l.endswith(" 0") for l in x) for x in logs]; say(on[1] - on[0] <= 1, "%s, un limiteur ajouté après le synthé : %d notes jouées, %d sans le geste" % (n, on[1], on[0]))
def beside(f, p):
    """Écrit à côté d'un vrai projet (une copie) pour retrouver ses sons ; effacé à la fin."""
    q = os.path.join(os.path.dirname(f), "_%d_%d.objekat" % (os.getpid(), len(made))); json.dump(p, open(q, "w")); made.append(q); return q
KINDS = "ajouter supprimer deplacer couper rogner muet gain grouper plugin plugin-latence plugin-main plugin-latence-main neutre-main retirer retirer-main inverser".split()
def gust(p, rng, t, kinds):
    """Un geste tiré au sort, sur l'un des objets sous la tête, à toute profondeur."""
    for _ in range(20):
        g = kinds[rng.randint(len(kinds))]; q = copy.deepcopy(p)
        if g == "supprimer" and sum(not i.get("isMuted") for i in q["items"]) < 3: continue
        if rng.randint(2) and top(q) and "main" not in g:      # dans un groupe : ses enfants sont une liste comme une autre
            h = [x for x in top(q) if x["startTime"] < t < x["startTime"] + x["duration"] and not x.get("loopEnabled") and x["kind"]["children"]]
            if not h: continue
            h = h[rng.randint(len(h))]; r = dict(q, items=h["kind"]["children"]); r = geste(r, g, t); h["kind"]["children"] = r["items"]; q["stems"] = r["stems"]
        elif not any(x["startTime"] < t < x["startTime"] + x["duration"] for x in q["items"]) and "main" not in g: continue
        else: q["items"] = [q["items"][k] for k in rng.permutation(len(q["items"]))]; q = geste(q, g, t)
        return g, q
    return "rien", p
def busiest(p, span):
    """L'instant d'où l'on entend le plus d'objets pendant `span` secondes."""
    v = [(i["startTime"], i["startTime"] + i["duration"]) for i in every(p["items"]) if not i.get("isMuted") and i["duration"] < 1e5]; return max(range(0, int(max(b for _, b in v)) + 1), key=lambda t: sum(max(0, min(b, t + span) - max(a, t)) for a, b in v))
def burst(f, t="", mode="paced", seconds="10", listen="", seed="1", kinds=""):
    """G5 à G9 : un geste tous les quarts de seconde, sur un vrai projet, la tête partant de `t`. offline : les effets à mémoire ôtés, et
    2 s après le dernier geste, le son est celui du projet final."""
    seconds, rng = float(seconds), np.random.RandomState(int(seed)); p = json.load(open(f)); t = float(t) if t else busiest(p, seconds); kinds = kinds.split(",") if kinds else KINDS
    if mode == "offline": kinds = [k for k in kinds if "plugin" not in k and "retirer" not in k and k != "inverser"] + ["plugin-latence", "plugin-latence-main"]
    if mode == "offline":
        def w(x):
            keep = lambda v: [w(y) for y in v if "AUPeakLimiter" in json.dumps(y) or y.get("rack") or "objGain" in y.get("identifier", "")]
            if isinstance(x, dict): return {k: keep(v) if k == "plugins" and isinstance(v, list) else [keep(y) for y in v] if k == "voices" else w(v) for k, v in x.items()}
            return [w(y) for y in x] if isinstance(x, list) else x
        p = w(p)
    first = beside(f, p); names, last, script, at = [], first, "0 play %d" % (t * 48000), 24000
    while at < (seconds - 3.5) * 48000:
        g, p = gust(p, rng, t + at / 48000 + .15, kinds); last = beside(f, p); names.append(g); script += "; %d edit %s" % (at, last); at += int(rng.randint(4000, 20000))
    if mode == "offline":
        x = ["--listen=" + listen.replace("@", ":"), "--input=silence"] if listen else []; j, y = sess(first, script, seconds, *x); _, b = sess(last, "0 play %d" % (t * 48000), seconds); W = edits(j)[-1]; d = (y - b)[:, W + 96000:]
        say(db(d) <= -100 and j["feed_missed"] == 0, "%s : %d gestes, %d raccords, manqués %d, 2 s après le dernier : écart %s dB (son %s dB), à deux passages %d, %d touchés [%s]" % (os.path.basename(f), len(names), len(edits(j)), j["feed_missed"], db(d), db(b[:, W + 96000:]), j["twice"], j["touched"], " ".join(names))); return
    p = subprocess.run([BIN, "session", first, "--device=paced", "--seconds=%g" % seconds, "--count-allocs", *EXTRA, "--script=" + script] + (["--listen=" + listen.replace("@", ":")] if listen else []), capture_output=True, text=True, env=SPY); assert p.returncode == 0, p.stderr[-500:]; open(T + "/../op_spy.txt", "w").write(p.stderr); j = json.loads(p.stdout[p.stdout.index('{"'):])
    say(j["over_budget"] == j["feed_missed"] == j["alloc_engine"] == j["locks"] == j["file_io"] == 0 and len(edits(j)) > 5, "%s%s : %d gestes, %d raccords ; hors budget %d, pire bloc %s %%, manqués %d ; allocations moteur %d (plugins %d), verrous %d, fichier %d ; ouverture la plus longue %s ms, instances %d, notes tenues %d, à deux passages %d" % (os.path.basename(f), " écoute" if listen else "", len(names), len(edits(j)), j["over_budget"], j["max"], j["feed_missed"], j["alloc_engine"], j["alloc_plugin"], j["locks"], j["file_io"], j["open_ms"], j["instances"], j.get("held", 0), j["twice"]))
def clicks(f, seed="1", seconds="7", listen=""):
    """G4 sur une rafale : autour de chaque raccord, la marche la plus raide, comparée à celles que le projet d'avant et celui d'après ont
    au même endroit, chacun joué seul. Un clic serait plus raide que les deux. Témoin : le même passage sans fondu, coupé net."""
    from concurrent.futures import ThreadPoolExecutor
    seconds, rng = float(seconds), np.random.RandomState(int(seed)); p = json.load(open(f)); t = busiest(p, seconds); go = "0 play %d" % (t * 48000); files, names, script, at = [beside(f, p)], [], go, 24000
    x = ["--listen=" + listen.replace("@", ":"), "--input=silence"] if listen else []
    while at < (seconds - 1) * 48000: g, p = gust(p, rng, t + at / 48000 + .15, KINDS); files.append(beside(f, p)); names.append(g); script += "; %d edit %s" % (at, files[-1]); at += int(rng.randint(9000, 20000))
    j, y = sess(files[0], script, seconds, *x); W = edits(j)
    def alone(k):
        q = T + "/c%d.f32" % k; run("session", files[k], "--script=" + go, "--seconds=%g" % seconds, "--out=" + q, *x); r = f32(q); os.remove(q); return r
    with ThreadPoolExecutor(4) as e: R = list(e.map(alone, range(len(files))))
    def rough(v, a, b, wide=0):      # la raideur par tranches de 64 échantillons ; `wide` : la plus forte à ± 256 près, une attaque voisine ne masque pas un clic
        m = np.abs(np.diff(v[:, a - 600:b], 2)).max(0); m = m[:len(m) // 64 * 64].reshape(-1, 64).max(1); return np.maximum.reduce([np.roll(m, q) for q in range(-wide, wide + 1)])[wide:len(m) - wide]
    r, cut = [], []
    for k, w in enumerate(W):
        e = min(w + 6000, (W[k + 1] if k + 1 < len(W) else y.shape[1]) - 600); quiet = np.maximum(np.maximum(rough(R[k], w, e, 4), rough(R[k + 1], w, e, 4)), 3e-4)
        r.append(((rough(y, w, e)[4:-4] / quiet).max(), names[k])); cut.append((rough(np.hstack([R[k][:, :w], R[k + 1][:, w:]]), w, e)[4:-4] / quiet).max())
    say(len(W) == len(names) and max(r)[0] <= 1.3 and j["feed_missed"] == 0, "%s%s, tirage %s : %d raccords, marche la plus raide × %.2f (%s), manqués %d ; au-delà de 1,3 : %s ; témoin coupé net : × %.2f, %d au-delà" % (os.path.basename(f), " écoute" if listen else "", seed, len(W), *max(r), j["feed_missed"], [(round(a, 2), n) for a, n in r if a > 1.3], max(cut), sum(c > 1.3 for c in cut)))
def leak(n="envois_fx"):
    """G9 : quatre fois plus de gestes ne coûtent pas plus de mémoire, et il ne reste que les plugins du projet."""
    p = json.load(open(proj(n))); f = [write(n, geste(p, g)) for g in ("plugin-latence", "ajouter", "grouper")] + [proj(n)]; peak = []
    for k in (60, 240):
        q = subprocess.run(["/usr/bin/time", "-l", BIN, "session", proj(n), "--seconds=50", "--script=0 loop 0 100000; 0 play 0; " + "; ".join("%d edit %s" % (5000 + i * 9000, f[i % 4]) for i in range(k))], capture_output=True, text=True)
        j = json.loads(q.stdout[q.stdout.index('{"'):]); peak.append(int(next(l for l in q.stderr.split("\n") if "peak memory" in l).split()[0]) / 1e6); used = j["instances"], j["docs"], len(edits(j))
    k0, _ = sess(n, "0 play 0", 1); say(peak[1] < peak[0] * 1.1 and used[0] == k0["instances"], "%s : pic %.0f Mo après 60 gestes, %.0f après %d ; %d instances pour %d dans le projet, %d état(s) gardé(s)" % (n, *peak, used[2], used[0], k0["instances"], used[1]))
def mixed(n="groupes", seed="1", *x):
    """G8 : gestes, sauts, arrêts, boucles et écoute mêlés, pendant une prise. La prise est celle qu'on ferait sans les gestes ; 2 s après le
    dernier, le son aussi est celui du projet final suivi avec le même transport (un synthé, lui, garde la mémoire de ce
    qu'il a joué : là, seules les notes tenues se jugent)."""
    rng = np.random.RandomState(int(seed)); x = [y.replace("@", ":") for y in x]; p = json.load(open(dry(n))); first = write(n, p); P = [T + "/a", T + "/b"]
    tr, ed, at, last = ["0 play 0", "9600 arm " + "%s 0,1", "12000 rec"], [], 16000, first
    while at < 240000:
        k = rng.randint(8); at += int(rng.randint(500, 9000))
        if k < 5: g, p = gust(p, rng, float(rng.randint(0, 25)) / 10, [k for k in KINDS if "plugin" not in k and "retirer" not in k and k not in ("inverser", "muet")] + ["plugin-latence-main", "ajouter"]); last = write(n, p); ed.append((at, "%d edit %s" % (at, last)))
        else: tr.append("%d %s" % (at, ("stop", "play %d" % rng.randint(0, 90000), "loop %d %d" % (rng.randint(0, 20000), rng.randint(40000, 90000)), "seek %d" % rng.randint(0, 90000))[rng.randint(4)]))
    tr += ["250000 loop 0 0", "345600 play 4800"]; key = lambda v: int(v.split()[0])
    j, y = sess(first, "; ".join(sorted([v % P[0] if "%s" in v else v for v in tr] + [e[1] for e in ed], key=key)) + "; 420000 stop", 9, *x); k, b = sess(last, "; ".join([v % P[1] if "%s" in v else v for v in tr]) + "; 420000 stop", 9, *x)
    c = [[open(q, "rb").read()[4096:] for q in sorted(glob.glob(v + "_*.wav"))] for v in P]; m = min(map(len, c[0] + c[1])); c = [[z[:m] for z in v] for v in c]      # un arrêt attend la fin d'un raccord : la prise peut être plus longue
    at = edits(j)[-1] + 96000; same = [e for e in j["log"] if "edited" not in e] == [e for e in k["log"] if "edited" not in e]
    say(len(c[0]) > 0 and c[0] == c[1] and (n.startswith("midi") or db((y - b)[:, 360000:415000]) <= -100) and j["feed_missed"] == 0 and j.get("held", 0) == 0, "%s %s, tirage %s : %d gestes, %d ordres de transport ; %d prise(s) de %.1f s identiques %s, fin %s dB (son %s dB), manqués %d, à deux passages %d, mêmes horloges %s" % (n, " ".join(x), seed, len(ed), len(tr), len(c[0]), m / 144000, c[0] == c[1], db((y - b)[:, 360000:415000]), db(b[:, 360000:415000]), j["feed_missed"], j["twice"], same))
def isole(*names):
    """Étape 9 : la session, plugins dans deux hôtes ou ici : même son, au saut et au geste près."""
    for n in names or ("chaine", "latence"):
        f = write(n.split("+")[0], geste(json.load(open(proj(n))), "plugin")); c = "0 play 0; 60000 seek 30000; 110000 edit %s; 160000 stop; 170000 play 12345" % f
        _, a = sess(n, c, 5); j, b = sess(n, c, 5, "--isole=2"); d = a - b
        say(db(a) > -60 and db(d) <= -140 and j["feed_missed"] == 0 and not any(j["silent_calls"]), "%s : isolé contre non isolé %s dB, %d plugins, latence %s" % (n, db(d), j["plugins"], j["latencies"]))
def duo():
    """Deux objets longs, chacun son plugin (deux sortes, donc deux hôtes) : le projet entier, sans le premier objet, et le rang du plugin du premier."""
    p = json.load(open(proj("clip_brut"))); i = max(p["items"], key=lambda x: x["duration"]); lim = limiter(json.load(open(proj("latence")))); u = lambda: str(uuid.uuid4()).upper()
    x, y = copy.deepcopy(i), copy.deepcopy(i); x["id"], y["id"] = u(), u(); x["plugins"] = [plug()]; y["plugins"] = [dict(copy.deepcopy(lim), id=u())]; y["startTime"] = x["startTime"] = 0; y["volumeDb"] = -6
    return write("clip_brut", dict(p, items=[x, y])), write("clip_brut", dict(p, items=[dict(x, isMuted=True), y])), i["duration"]
def panne(kind="crash", back="20"):
    """Étape 9, hors ligne : l'hôte du premier objet meurt en lecture. Pendant la panne, le son est EXACTEMENT celui du projet sans cet objet ; après, celui du projet entier."""
    f, sans, long = duo(); play, s = "0 play 0", min(long, 5); _, a = sess(f, play, s, "--isole=2"); _, b = sess(sans, play, s, "--isole=2"); j0, _ = sess(f, play, .2, "--isole=2"); k = next(i for i, n in enumerate(j0["names"]) if "imiter" not in n)
    j, y = sess(f, play + "; 48000 %s %d" % (kind, k), s, "--isole=2", "--back=" + back, "--hang-ms=300"); e, g = np.abs(y - a).max(0), np.abs(y - b).max(0); w = np.flatnonzero(e > 1e-5); N = 512 * int(back)
    if not len(w): return say(False, kind, "aucune panne vue", j["hosts"])
    c = int(w[0]); mid = slice((c // 512 + 1) * 512 + 512, c + N - 1024); died = [h for h in j["hosts"] if "died" in h]
    say(db(a[:, mid] - b[:, mid]) > -60 and db(y[:, mid] - b[:, mid]) <= -120 and db((y - a)[:, c + N + 4800:]) <= -100 and len(died) == 1 and (kind == "kill" or died[0]["culprit"] == j0["names"][k]), "%s : panne à %d ; pendant, écart au projet sans l'objet %s dB (l'objet pèse %s dB) ; 0,1 s après le retour, écart au projet entier %s dB ; appels muets %s ; %s" % (kind, c, db(y[:, mid] - b[:, mid]), db(a[:, mid] - b[:, mid]), db((y - a)[:, c + N + 4800:]), j["silent_calls"], j["hosts"]))
def panne3():
    """Trois plantages du même plugin : il reste muet, nommé, et le reste joue."""
    f, sans, long = duo(); play, s = "0 play 0", min(long, 5); j0, _ = sess(f, play, .2, "--isole=2"); k = next(i for i, n in enumerate(j0["names"]) if "imiter" not in n); _, b = sess(sans, play, s, "--isole=2")
    j, y = sess(f, play + "".join("; %d crash %d" % (24000 + 36000 * q, k) for q in range(3)), s, "--isole=2", "--back=10"); d = (y - b)[:, 24000 + 72000 + 4800:]
    say(any("given_up" in h for h in j["hosts"]) and db(d) <= -120, "trois plantages : abandonné %s, écart ensuite au projet sans l'objet %s dB, %d hôtes morts" % ([h["given_up"] for h in j["hosts"] if "given_up" in h], db(d), sum("died" in h for h in j["hosts"])))
B64 = ".ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+"      # celui de juce::MemoryBlock : six bits à la fois, poids faible d'abord
def unb64(s): n, d = s.split(".", 1); v = sum(B64.index(c) << 6 * i for i, c in enumerate(d)); return (v & ((1 << 8 * int(n)) - 1)).to_bytes(int(n), "little")
def tob64(b): v = int.from_bytes(b, "little"); return "%d." % len(b) + "".join(B64[v >> 6 * i & 63] for i in range((8 * len(b) + 5) // 6))
def reglage(q, **k):
    """Le même effet d'Apple, ces réglages-là changés dans son état enregistré (paires numéro, valeur)."""
    import plistlib, re, struct
    q = copy.deepcopy(q); m = re.search(r'state="([^"]*)"', q["stateXML"]); d = plistlib.loads(unb64(m[1])); x = bytearray(d["data"])
    for at in range(12, len(x), 8):
        i = "p%d" % struct.unpack(">I", x[at:at + 4]); x[at + 4:at + 8] = struct.pack(">f", k.pop(i)) if i in k else x[at + 4:at + 8]
    assert not k, k; d["data"] = bytes(x); q["stateXML"] = q["stateXML"].replace(m[1], tob64(plistlib.dumps(d, fmt=plistlib.FMT_BINARY if unb64(m[1])[:6] == b"bplist" else plistlib.FMT_XML))); return q
def etat(*x):
    """Étape 9 : un délai change d'état en lecture. Même instance ; ses échos restent (témoin : instance neuve) ; une fois posé, le son de l'état ouvert à neuf."""
    x = [y.replace("@", ":") for y in x]; p = json.load(open(proj("clip_brut"))); i = max(p["items"], key=lambda v: v["duration"]); found = []
    def look(v):
        if isinstance(v, dict): found.extend([v] if v.get("name") == "AUDelay" else []); v = list(v.values())
        for y in v if isinstance(v, list) else []: look(y)
    look(json.load(open(proj("chaine")))); q = fresh(found[0]); f = []
    for back in (10.0, 11.0): f.append(write("clip_brut", dict(p, items=[dict(i, startTime=0, plugins=[reglage(q, p1=.2, p2=back)])])))
    play, s = "0 play 0", min(i["duration"], 5); _, a = sess(f[0], play, s, *x); _, b = sess(f[1], play, s, *x); c = play + "; 72000 edit " + f[1]; j, y = sess(f[0], c, s, *x); k, z = sess(f[0], c, s, "--restate=0", *x)
    w = edits(j)[0]; near = slice(w + 1024, w + 9000); keep, new = db((y - b)[:, near]), db((z - b)[:, near]); own = db((a - b)[:, near])
    say(j["restated"] == 1 and k["restated"] == 0 and j["instances"] == 1 and keep <= new - 20 and db((y - b)[:, w + 96000:]) <= -100 and db(a[:, w:]) > -60 and not j["feed_missed"], "état changé en lecture %s : même instance (%d) ; 0,2 s après, écart au nouvel état %s dB (instance neuve : %s dB ; les deux états entre eux : %s dB) ; 2 s après %s dB" % (" ".join(x), j["instances"], keep, new, own, db((y - b)[:, w + 96000:])))
def touche():
    """Étape 9, cadencé : un réglage bougé dans la fenêtre du plugin remonte à l'app, et survit à la mort de l'hôte."""
    f, _, _ = duo(); j0, _ = sess(f, "0 play 0", .2, "--isole=2"); k = next(i for i, n in enumerate(j0["names"]) if "imiter" not in n); x = ("--isole=2", "--device=paced"); c = "0 play 0; 24000 touch %d 0 0.3" % k
    _, a = sess(f, "0 play 0", 4, *x); _, b = sess(f, c, 4, *x); j, y = sess(f, c + "; 72000 kill 0", 4, *x); ms = [h["ms"] for h in j["hosts"] if "touched" in h]; end = slice(130000, 190000)
    say(ms and max(ms) <= 50 and any("died" in h for h in j["hosts"]) and sum(j["silent_calls"]) > 0 and db((y - b)[:, end]) <= -100 and db((a - b)[:, end]) > -60, "réglage touché : remonté en %s ms ; hôte tué ensuite (%d appels muets), 1,2 s après écart au même réglage sans panne %s dB (le réglage pèse %s dB) ; %s" % ([round(m, 1) for m in ms], sum(j["silent_calls"]), db((y - b)[:, end]), db((a - b)[:, end]), j["hosts"]))
def direct(n="groupes", seconds="5", *x):
    """Étape 9, cadencé au bloc 32 : tout le trajet écouté passe par des plugins isolés ; un hôte meurt au milieu. Le fil audio n'alloue ni ne verrouille, et ne dépasse jamais."""
    p = subprocess.run([BIN, "session", proj(n), "--device=paced", "--seconds=" + seconds, "--count-allocs", *EXTRA, "--isole=2", "--listen=0:0", "--script=0 loop 24000 60000; 0 play 0; 120000 kill 0; 170000 seek 5000"] + [y.replace("@", ":") for y in x], capture_output=True, text=True, env=SPY); assert p.returncode == 0, p.stderr[-400:]; j = json.loads(p.stdout[p.stdout.index('{"live'):])
    say(j["alloc_engine"] == j["locks"] == j["file_io"] == 0 and j["over_budget"] == 0 and any("died" in h for h in j["hosts"]), "%s : %d nœuds en direct, %d plugins isolés ; allocations moteur %d, verrous %d, fichier %d ; bloc p99 %s %%, pire %s %%, hors budget %d ; hôte tué puis revenu %s ; appels muets %s" % (n, j["live_nodes"], j["plugins"], j["alloc_engine"], j["locks"], j["file_io"], j["p99"], j["max"], j["over_budget"], [h for h in j["hosts"] if "died" in h], j["silent_calls"]))
for part in o.parts:
    f, *x = part.split(":"); globals()[f](*x)
shutil.rmtree(T); print("%d problème(s)" % bad); sys.exit(bad > 0)
