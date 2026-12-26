#!/usr/bin/env python3
"""Les vu-mètres du moteur Rust contre ceux de Tracktion, sur les mêmes projets (docs/branchement_moteur_rust.md, étape 11).

    compare_meters.py --app APP --work DIR [--seconds 5] [--block 512] [--jobs 3] PROJET ...     PROJET : un nom de DIR/projects, ou le chemin d'un .objekat

Chaque projet est joué une fois par moteur (carte simulée, aucun son) pendant qu'on lit, comme le fait l'interface, le niveau du Main, de chaque
stem et de la sortie de chaque plugin. Les deux lectures ne tombent jamais au même instant : on compare la plus forte de chaque demi-seconde de
timeline à ce que l'autre moteur a lu de plus fort dans la même, à `--slack` secondes près sur ses bords (une fin de son lue juste avant ou juste
après la limite n'est pas un écart de niveau). Écarts en dB ; un niveau sous -50 dB aux deux n'est pas compté.
"""
import argparse, json, os, shutil, subprocess, sys, time
from concurrent.futures import ThreadPoolExecutor
HERE = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient
a = argparse.ArgumentParser(); a.add_argument("--app", required=True); a.add_argument("--work", required=True); a.add_argument("--seconds", type=float, default=5); a.add_argument("--start", type=float)
a.add_argument("--block", type=int, default=512); a.add_argument("--jobs", type=int, default=3); a.add_argument("--bucket", type=float, default=.5); a.add_argument("--slack", type=float, default=.06); a.add_argument("--show", type=float, default=1.0); a.add_argument("names", nargs="+")
o = a.parse_args(); SR = 48000
def source(n): return n if os.path.exists(n) else next(p for p in ("%s/projects/%s/%s.objekat" % (o.work, n, n), "%s/projects/%s/%s/%s.objekat" % (o.work, n, n, n)) if os.path.exists(p))

def play(n, engine):
    sock = "/tmp/cm%d.%s.%s.sock" % (os.getpid(), engine[:1], abs(hash(n)) % 99999); src = source(n)
    p = subprocess.Popen([os.path.abspath(o.app) + "/Contents/MacOS/objekat"] + (["--engine=rust"] if engine == "rust" else []) + ["--headless", "--api", "--no-recent", "--language=en", "--virtual-audio=sr:%d,bs:%d" % (SR, o.block), "--socket=" + sock],
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, env=dict(os.environ, OBJ_SKIP_REAL_CARD="1"))
    try:
        while not os.path.exists(sock): time.sleep(.05)
        with ObjekatClient(sock) as c:
            c.send("app.set_dialog_policy", {"policy": "assume_yes"}); c.send("project.open", {"path": src})
            for _ in range(1200):
                try: c.send("wait_idle", {"timeout_ms": 60000}); c.send("object.list"); break
                except Exception as e:
                    if "loading" not in str(e): raise
                    time.sleep(.1)
            doc = json.load(open(src)); hosts = {}
            def walk(host, chain):
                for q in chain or []:
                    if "rack" in q and q["rack"]:
                        for v in q["rack"]["voices"]: walk(host, v)
                    elif q.get("fxBlock"): walk(host, q["fxBlock"].get("plugins"))
                    elif not q.get("sendMarker") and not q.get("channelPick"): hosts.setdefault(host, []).append((q["id"], q.get("name", "?")))
            def items(l):
                for it in l or []:
                    walk(it["id"], it.get("instruments")); walk(it["id"], it.get("plugins")); items(it["kind"].get("children"))
            items(doc["items"]); [walk(s["id"], s.get("plugins")) for s in doc["stems"]]; keys = []
            for h, l in hosts.items():
                try: c.send("plugin.meter", {"host": h, "plugins": [i for i, _ in l], "owner": h}); keys += [(h, i, name) for i, name in l]
                except Exception as e: print("  %s : %s" % (n, e))
            main = c.send("stem.list")["main"]; time.sleep(1.5); start = o.start if o.start is not None else max(0, min([it["startTime"] for it in doc["items"]] or [0]))
            got = {}; reads = 0; c.send("transport.play", {"seconds": start}); t0 = time.time()
            while time.time() - t0 < o.seconds:
                s = c.send("transport.state"); at = s.get("position", s.get("seconds", 0)); 
                def note(k, v): got.setdefault(k, []).append((at - start, v))
                for k, v in c.send("stem.level")["levels"].items(): note("Main" if k == main else "stem " + next(s["name"] for s in doc["stems"] if s["id"] == k), v * 60 - 60)
                for h, i, name in keys:
                    try: note("%s %s" % (name, i[:4]), c.send("plugin.level", {"host": h, "plugin": i})["db"])
                    except Exception as e: note("%s %s" % (name, i[:4]), -60)
                reads += 1; time.sleep(.012)
            c.send("transport.stop"); return got, reads
    finally: p.terminate(); p.wait(); os.path.exists(sock) and os.remove(sock)

def apart(t, r):
    top = lambda l, x, y: max([v for at, v in l if x <= at < y] or [-60]); end = min(t[-1][0], r[-1][0]) if t and r else 0; d = []
    for b in range(1, int(end / o.bucket)):                  # le départ n'est pas comparé : le premier morceau dépend du moment du premier appel
        x, y = b * o.bucket, (b + 1) * o.bucket; v = top(r, x, y); low, high = top(t, x + o.slack, y - o.slack), top(t, x - o.slack, y + o.slack)
        if max(v, high) > -50: d.append(v - high if v > high else v - low if v < low else 0.0)
    return d
def one(n):
    t, nt = play(n, "tracktion"); r, nr = play(n, "rust")
    return n, [(k, d) for k in t for d in [apart(t[k], r.get(k, []))] if d], nt, nr
every = {"Main": [], "stems": [], "plugins": []}; bad = 0
with ThreadPoolExecutor(o.jobs) as ex:
    for n, out, nt, nr in ex.map(one, o.names):
        name = os.path.basename(n).replace(".objekat", ""); w = max([max(map(abs, d)) for _, d in out] or [0]); print("%-20s %2d niveaux  pire %.2f dB  (%d et %d lectures)" % (name, len(out), w, nt, nr))
        for k, d in out:
            every["Main" if k == "Main" else "stems" if k.startswith("stem ") else "plugins"] += d; m = sorted(map(abs, d))
            if m[len(m) // 2] > o.show: bad += 1; print("    %-34s médiane %.2f  pire %.2f   %s" % (k, m[len(m) // 2], m[-1], " ".join("%+.1f" % x for x in d)))
        sys.stdout.flush()
for k, d in every.items():
    if d: m = sorted(map(abs, d)); print("%-8s %5d mesures   écart moyen %+.3f dB   médiane %.3f   95 %% sous %.2f   pire %.2f" % (k, len(m), sum(d) / len(d), m[len(m) // 2], m[int(.95 * (len(m) - 1))], m[-1]))
print("%d niveaux à plus de %.1f dB en médiane" % (bad, o.show))
