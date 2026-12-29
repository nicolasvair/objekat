#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Preuves de « Latence complexe » et des sorties par paire, sans carte :  ./check_latences.py --work DIR PARTIE...
La référence est toujours la même session option éteinte, tout à 512 : une latence ne change ni le son, ni l'alignement. `--work` : comme check_session.py."""
import argparse, glob, json, os, random, subprocess, sys, tempfile
from concurrent.futures import ThreadPoolExecutor
import numpy as np
HERE = os.path.dirname(os.path.abspath(__file__)); BIN = os.environ.get("OP_BUILD", HERE + "/build") + "/op-proto"
a = argparse.ArgumentParser(); a.add_argument("--work", required=True); a.add_argument("parts", nargs="+"); o = a.parse_args()
bad = 0; T = tempfile.mkdtemp(prefix="oplat"); os.environ["TMPDIR"] = T; count = 0
def say(ok, *m):
    global bad; bad += not ok; print("ok " if ok else "NON", *m, flush=True)
def names(): return sorted({os.path.basename(f)[:-8] for f in glob.glob(o.work + "/projects/*/*.objekat") if os.path.basename(f)[0] != "_"})
def load(n): return json.load(open("%s/projects/%s/%s.objekat" % (o.work, n, n)))
def beside(n, p, tag):
    q = "%s/projects/%s/_lat_%d_%s.objekat" % (o.work, n, os.getpid(), tag); json.dump(p, open(q, "w")); return q
def db(x): return round(20 * np.log10(max(np.abs(x).max(initial=0), 1e-12)), 1)
def sess(f, script, pairs, seconds, *x):
    global count; count += 1; out = "%s/s%d.f32" % (T, count)
    p = subprocess.run([BIN, "session", f, "--script=" + script, "--pairs=%d" % pairs, "--seconds=%g" % seconds, "--out=" + out, "--input=silence", *map(str, x)], capture_output=True, text=True)
    assert p.returncode == 0, (f, x, p.returncode, p.stderr[-400:]); y = np.fromfile(out, "<f4").reshape(-1, 2 * pairs).T; os.remove(out); return json.loads(p.stdout[p.stdout.index('{"'):]), y
def clocks(j, name): return [e["clock"] for e in j["log"] if e.get("event") == name]
def stem(i, name, **x): return dict(colorIndex=i, format="stereo", id="5555555%d-1111-1111-1111-111111111111" % i, muted=False, name=name, plugins=[], routeToMain=True, **x)
def split(p, lat, more=()):
    """Le même projet, ses objets répartis entre le Main et trois stems : un vers le Main, deux sortis directement. `lat` = latences (Main, stem 1, stem 2)."""
    p = json.loads(json.dumps(p)); main = p["stems"][0]; main.update(outputPair=0, latency=lat[0]); s = [stem(1, "vers"), stem(2, "un", outputPair=1, latency=lat[1]), stem(3, "deux", outputPair=2, latency=lat[2])]
    for x in s[1:]: x["routeToMain"] = False
    p["stems"] += s
    for k, x in enumerate(p["items"]):
        if len(p["stems"]) == 4 and k % 4: x["stemID"] = s[k % 4 - 1]["id"]
    if len(p["items"]) == 1: p["items"][0]["stemID"] = s[1]["id"]
    for f in more: f(p)
    return p
def aligned(a, b, ja, jb, name="play"):
    """Les deux sons, calés sur l'horloge où la lecture est vraiment partie."""
    s = clocks(ja, name)[0] - clocks(jb, name)[0]; x, y = a[:, max(s, 0):], b[:, max(-s, 0):]; k = min(x.shape[1], y.shape[1]); return x[:, :k], y[:, :k]
def each(f, items, n=4):
    with ThreadPoolExecutor(n) as e: return list(e.map(f, items))
SIZES = (0, 256, 512, 1024, 2048)

def same(what="", seed="1"):
    """Toutes les latences, au hasard, sur chaque projet : même son, paire par paire, que tout à 512 option éteinte."""
    rng = random.Random(int(seed)); script = "0 loop 24000 60000; 0 play 0"
    def one(n):
        lat = [rng.choice(SIZES) for _ in range(3)]; h = rng.choice((32, 64, 128, 256)); f = beside(n, split(load(n), lat), "s"); 
        try: ja, a = sess(f, script, 3, 4); j, b = sess(f, script, 3, 4, "--complex=1", "--block=%d" % h)
        finally: os.remove(f)
        x, y = aligned(a, b, ja, j); d = db(x - y); own = -240
        if d > -110:      # un effet Apple qui change avec la taille du bloc, ou l'instant du départ : jugé contre ce qu'il fait déjà tout seul, option éteinte
            f = beside(n, split(load(n), lat), "o")
            for h2, S in {(h, max(L, h)) for L in (*SIZES, 512)}:
                k, c = sess(f, script, 3, 4, "--block=%d" % h2, "--session-block=%d" % S); own = max(own, db(np.subtract(*aligned(a, c, ja, k))))
            os.remove(f)
        return n, lat, h, d, db(x), [db(x[2 * k:2 * k + 2]) for k in range(3)], j, own
    r = each(one, [what] if what else names()); wrong = [x for x in r if x[3] > max(-110, x[7] + 6)]
    for n, lat, h, d, l, p, j, own in r:
        if d > -110 or j["feed_missed"] or what: print("   ", n, "Main/un/deux", lat, "carte", h, ": écart", d, "dB (option éteinte, d'un bloc à l'autre :", own, "dB), son", p, "étages", j["tiers"], "manqués", j["feed_missed"])
    say(not wrong and not any(x[6]["feed_missed"] for x in r), "%d projets, latences au hasard (graine %s) : %d à -110 dB ou mieux, %d pas pires qu'eux-mêmes, %d faux ; %d paires sonnent hors du Main" % (len(r), seed, sum(x[3] <= -110 for x in r), sum(x[3] > -110 for x in r) - len(wrong), len(wrong), sum(v > -80 for x in r for v in x[5][1:])))

STABLE = ("groupes", "envois", "stems", "groupe_latence", "dense", "bacs", "rack_envois", "cle_croisee", "aux_vers_aux", "envois_fx", "muets_herites", "latence")
def listening(seed="1", entry="0"):
    """L'écoute allumée et coupée douze fois en pleine lecture, latences mélangées : le reste ne s'en aperçoit pas."""
    rng = random.Random(int(seed)); head = "0 loop 24000 60000; 0 play 0"; plan = []
    for n in STABLE: plan.append((n, [rng.choice(SIZES) for _ in range(3)], rng.choice((32, 64, 128, 256)), rng.choice((0, 0, -1))))
    def one(x):
        n, lat, h, g = x; f = beside(n, split(load(n), lat), "l"); sw = "; ".join("%d %s %d 0" % (20000 + 14000 * k + 37 * k * k, ("listen", "unlisten")[k % 2], g) for k in range(12)); q = ["--complex=1", "--block=%d" % h, "--input-latency=" + entry]
        if g == 0 and not any("children" in i["kind"] for i in load(n)["items"]): g = -1; sw = sw.replace("listen 0 0", "listen -1 0")
        try: ja, a = sess(f, head, 3, 5, *q); j, b = sess(f, head + "; " + sw, 3, 5, *q)
        finally: os.remove(f)
        return n, lat, h, g, db(a - b), db(a), sum("toggled" in e for e in j["log"]), j["feed_missed"], ja["feed_missed"]
    r = each(one, plan)
    for x in r:
        if x[4] > -120 or x[7] or x[8] or x[6] < 12: print("   ", *x)
    say(all(x[4] <= -120 and not x[7] and not x[8] and x[6] >= 12 and x[5] > -40 for x in r), "écoute allumée et coupée 12 fois, %d projets (graine %s, latence des entrées %s) : pire écart %s dB, manqués %d" % (len(r), seed, entry, max(x[4] for x in r), sum(x[7] for x in r)))
def delay():
    """Le retard d'une entrée : la latence choisie, les plugins traversés, rien de plus, quels que soient les stems. En échantillons après la conversion de la carte."""
    lim = None
    def find(x):
        if isinstance(x, dict):
            if x.get("name") == "AUPeakLimiter" and "stateXML" in x: return x
            x = list(x.values())
        return next((r for r in map(find, x if isinstance(x, list) else []) if r), None)
    lim = find(load("latence")); todo = []
    for h in (32, 128, 256):
        for entry in (0, 256, 512, 1024, 2048):
            for lat in ((512, 512, 512), (2048, 0, 256), (0, 2048, 1024)): todo.append((h, entry, lat))
    def one(x):
        h, entry, lat = x; p = split(load("groupes"), lat); p["items"][0]["plugins"] = p["items"][0].get("plugins", []) + [dict(lim, id="11111111-1111-1111-1111-111111111111")]
        p["stems"][0]["plugins"] = [dict(lim, id="11111112-1111-1111-1111-111111111111")]; p["items"][0]["stemID"] = p["stems"][1]["id"]; f = beside("groupes", p, "d%d_%d_%d" % (h, entry, lat[0]))
        out = []; told = []
        try:
            for g in (0, -1): q = ["--complex=1", "--block=%d" % h, "--input-latency=%d" % entry, "--listen=%d:0" % g]; j, y = sess(f, "0 stop", 3, 2.5, *q, "--input=impulse"); _, b = sess(f, "0 stop", 3, 2.5, *q); d = np.abs(y - b)[:2].max(0); i = np.flatnonzero(d > 1e-5); out.append(int(i[0]) - 48005 if len(i) else None); told.append(j["reach"][0][0])
        finally: os.remove(f)
        want = max(h, entry) - h; shown = [want + v for v in told]; return x, out, shown if shown == [want + 192, want] else ["affiché", shown]
    r = each(one, todo); wrong = [x for x in r if x[1] != x[2]]
    for x in wrong: print("   ", *x)
    say(not wrong, "retard d'une entrée, %d réglages (carte, entrées, stems), à travers un groupe, le Main et deux plugins à latence, puis après le Main : mesuré = affiché, à l'échantillon" % len(r))
    def every(n):
        p = split(load(n), (512, 0, 1024)); f = beside(n, p, "w"); G = sum("children" in i["kind"] for i in p["items"])
        try: return n, [x for g in range(-1, G) for x in sess(f, "0 stop", 3, .2, "--complex=1", "--listen=%d:0" % g)[0]["reach"]]
        finally: os.remove(f)
    r = each(every, names()); wrong = [(n, x) for n, v in r for x in v if x[0] != x[1]]
    say(not wrong, "retard affiché = avance du moteur, %d écoutes de %d projets, jusqu'à %d échantillons %s" % (sum(len(v) for _, v in r), len(r), max(x[0] for _, v in r for x in v), wrong[:5]))
def edits(seed="1", entry="0"):
    """Le projet remplacé par lui-même en pleine lecture, entrée écoutée ou non : rien ne bouge."""
    rng = random.Random(int(seed)); plan = [(n, [rng.choice(SIZES) for _ in range(3)], rng.choice((32, 128, 256)), k % 2) for k, n in enumerate(STABLE)]
    def one(x):
        n, lat, h, l = x; f = beside(n, split(load(n), lat), "e"); q = ["--complex=1", "--block=%d" % h, "--input-latency=" + entry] + ["--listen=-1:0"] * l; head = "0 loop 24000 60000; 0 play 0"
        try: ja, a = sess(f, head, 3, 5, *q); j, b = sess(f, head + "".join("; %d edit %s" % (20000 + 23017 * k, f) for k in range(8)), 3, 5, *q)
        finally: os.remove(f)
        return n, lat, h, l, db(a - b), db(a), sum("edited" in e for e in j["log"]), j["feed_missed"], j.get("resets", 0)
    r = each(one, plan)
    for x in r:
        if x[4] > -120 or x[7] or x[6] != 8 or x[8]: print("   ", *x)
    say(all(x[4] <= -120 and not x[7] and x[6] == 8 and not x[8] and x[5] > -40 for x in r), "projet remplacé par lui-même 8 fois, %d projets : pire écart %s dB, manqués %d" % (len(r), max(x[4] for x in r), sum(x[7] for x in r)))
def change(seed="1", entry="0"):
    """Une latence changée en pleine lecture : un court silence, puis le même son, au même endroit de la timeline. Les réverbérations repartent de zéro :
    l'écart doit alors s'éteindre avec elles, ou être celui que l'effet fait déjà d'une taille de bloc à l'autre."""
    rng = random.Random(int(seed)); plan = []
    for k, n in enumerate(STABLE): a = [rng.choice(SIZES[1:]) for _ in range(3)]; b = list(a); i = rng.randrange(3); b[i] = rng.choice([s for s in SIZES if s != a[i]]); plan.append((n, a, b, rng.choice((32, 128, 256)), k % 2))
    def one(x):
        n, l1, l2, h, l = x; f = beside(n, split(load(n), l1), "c1"); g = beside(n, split(load(n), l2), "c2"); q = ["--complex=1", "--block=%d" % h, "--input-latency=" + entry] + ["--listen=-1:0"] * l
        try: ja, a = sess(f, "0 play 0", 3, 5, *q); j, b = sess(f, "0 play 0; 60000 edit " + g, 3, 5, *q); jo, own = sess(g, "0 play 0", 3, 5, *q)
        finally: os.remove(f); os.remove(g)
        d = np.abs(a - b).max(0); i = np.flatnonzero(d > 1e-6); hole = (int(i[0]), int(i[-1])) if len(i) else (60000, 60000); late = db((a - b)[:, 200000:]); own = db(np.subtract(*aligned(a, own, ja, jo))[:, 60000:]); first = db((a - b)[:, 60000:75000]); step = np.abs(np.diff(b, axis=1))[:, 59000:140000].max(); steep = np.abs(np.diff(a, axis=1)).max(); quiet = np.abs(b[:, 60000:90000]).max(0) == 0; q = np.flatnonzero(np.diff(np.concatenate([[0], quiet, [0]]))); gap = max((q[1::2] - q[::2]).max(initial=0) / 48, 0)
        return n, l1, l2, h, l, hole, round(gap, 1), j["feed_missed"], j.get("resets", 0), round(step / steep, 2), late, own, first
    r = each(one, plan)
    for x in r: print("   ", *x)
    say(all(x[5][0] >= 60000 and x[6] < 700 and x[10] <= max(-60, x[11] + 6, x[12] - 20) and not x[7] and x[8] == 1 and x[9] <= 1.05 for x in r), "latence changée en lecture, %d projets : le silence le plus long %s ms, aucune marche plus raide que le son lui-même" % (len(r), max(x[6] for x in r)))

def wav(p):
    b = open(p, "rb").read(); i, d = 12, {}
    while i + 8 <= len(b): k, n = b[i:i + 4], int.from_bytes(b[i + 4:i + 8], "little"); d[k] = (i + 8, n); i += 8 + n + n % 2
    return np.frombuffer(b[d[b"data"][0]:sum(d[b"data"])], "<f4").reshape(-1, b[d[b"fmt "][0] + 2]).T
def takes(seed="1"):
    """Une prise de ce qui sort du Main, renvoyé dans l'entrée : à sa place sur la timeline, quelles que soient les latences, entrée écoutée ou non."""
    rng = random.Random(int(seed)); plan = [(n, [rng.choice(SIZES) for _ in range(3)], rng.choice((32, 64, 128, 256)), rng.choice(SIZES), k % 2) for k, n in enumerate([m for m in ("groupes", "stems", "bacs", "cle_croisee", "rack_envois", "muets_herites") for _ in range(3)])]
    def one(x):
        n, lat, h, entry, l = x; f = beside(n, split(load(n), lat), "t%d%d" % (h, id(x))); P = "%s/t%d" % (T, id(x))
        try:
            jo, ref = sess(f, "0 play 0", 3, 5); j, s = sess(f, "0 play 0; 30003 rec %s 0:2; 170000 stop" % P, 3, 5, "--complex=1", "--block=%d" % h, "--input-latency=%d" % entry, "--input=loopback", *(["--listen=0:2"] if l and n == "groupes" else []))
        finally: os.remove(f)
        e = [e for e in j["log"] if "frames" in e][0]; y = wav(e["rec"]); os.remove(e["rec"]); c, at = e["journal"][0]; p = clocks(jo, "play")[0]; w = ref[:2, p + at:p + at + y.shape[1]]
        return n, lat, h, entry, l, db(y - w), db(y), y.shape[1], j["feed_missed"], j["card_late"]
    r = each(one, plan)
    for x in r:
        if x[5] > -110 or x[8] or x[9] or x[7] < 100000: print("   ", *x)
    say(all(x[5] <= -110 and not x[8] and not x[9] and x[7] > 100000 for x in r) and max(x[6] for x in r) > -30, "prises, %d réglages au hasard : chacune à sa place à l'échantillon, pire écart %s dB" % (len(r), max(x[5] for x in r)))
def live(n="dense", block="64", entry="0", seconds="6"):
    """Temps réel : tous les gestes à la file ; ni bloc manqué, ni allocation, ni verrou sur le fil de la carte."""
    rng = random.Random(n + block + entry); lat = [rng.choice(SIZES) for _ in range(3)]; f = beside(n, split(load(n), lat), "v1"); g = beside(n, split(load(n), [lat[0], lat[1], 1024 if lat[2] != 1024 else 512]), "v2"); spy = dict(os.environ, DYLD_INSERT_LIBRARIES=os.path.dirname(BIN) + "/spy.dylib")
    sc = "0 loop 24000 96000; 0 play 0; 30000 listen -1 0; 70000 edit %s; 100000 edit %s; 130000 unlisten -1 0; 160000 listen -1 0; 190000 seek 5000; 220000 unlisten -1 0; 240000 stop; 250000 play 100" % (f, g)
    try: p = subprocess.run([BIN, "session", f, "--script=" + sc, "--pairs=3", "--seconds=" + seconds, "--complex=1", "--block=" + block, "--input-latency=" + entry, "--device=paced", "--count-allocs"], capture_output=True, text=True, env=spy)
    finally: os.remove(f); os.remove(g)
    j = json.loads(p.stdout[p.stdout.index('{"'):]); k = ("feed_missed", "over_budget", "alloc_engine", "locks", "file_io", "card_late"); say(not any(j[x] for x in k) and sum("toggled" in e for e in j["log"]) >= 4, "%s, carte %s, entrées %s, stems %s, temps réel : %s, pire bloc %s %% du budget, %d redémarrage" % (n, block, entry, lat, " ".join("%s %d" % (x, j[x]) for x in k), j["max"], j.get("resets", 0)))
def pairs():
    """Une paire que la carte n'a pas : le Main sort sur la première, les autres stems se taisent. Deux stems sur une même paire s'ajoutent."""
    p = split(load("envois"), (512, 256, 1024)); f = beside("envois", p, "p1"); h = "0 play 0"; ja, a = sess(f, h, 3, 3, "--complex=1"); j1, b = sess(f, h, 1, 3, "--complex=1")
    say(db(a[:2] - b) == -240 and db(a[2:4]) > -60 and db(a[4:]) > -60, "carte réduite à une paire : le Main inchangé, les stems des paires absentes muets"); os.remove(f)
    p["stems"][0]["outputPair"] = 7; p["stems"][3]["outputPair"] = 1; f = beside("envois", p, "p2"); _, c = sess(f, h, 3, 3, "--complex=1"); os.remove(f)
    say(db(c[:2] - a[:2]) == -240 and db(c[2:4] - a[2:4] - a[4:]) < -120 and not c[4:].any(), "Main sur une paire absente : sur la première ; deux stems sur la même paire : leur somme (écart %s dB)" % db(c[2:4] - a[2:4] - a[4:]))
    p["stems"][3].pop("outputPair"); p["stems"][3].pop("latency"); f = beside("envois", p, "p3"); jc, c = sess(f, h, 3, 3, "--complex=1"); os.remove(f); x, y = aligned(a, c, ja, jc)
    say(not c[4:].any() and db(x[:4] - y[:4]) < -120, "ancien stem sorti du Main, sans paire : aucune sortie, le reste inchangé")

for w in o.parts:
    n, *x = w.split(":"); globals()[n](*x)
print("TOUT EST VRAI" if not bad else "%d FAUX" % bad); sys.exit(bad > 0)
