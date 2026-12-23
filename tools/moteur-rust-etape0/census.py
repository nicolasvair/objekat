#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Recense les nœuds du graphe Tracktion à l'ouverture de projets (build Debug : OBJ_GRAPH_CENSUS).

    ./census.py --app objekat.app --work DIR --out census.json projet.objekat ...      (des COPIES)

Chaque groupe a son propre lecteur (TracktionNodePlayer), donc son propre relevé : ils s'impriment AVANT
celui du graphe principal qui les contient. Un « état » = le graphe principal + les relevés de groupes
imprimés depuis le graphe principal précédent ; on garde l'état le plus gros. HOME est faux (journal et
Settings.xml isolés).
La sonde d'origine NE VOIT PAS les nœuds des clips (rangés dans CombiningNode) : appliquer d'abord
census_inner.patch au sous-module (mesure seulement, à retirer ensuite), qui les imprime en [GRAPH-IN]. Carte virtuelle : le graphe de lecture n'est bâti que si un appareil tourne.
"""
import argparse, collections, json, os, re, shutil, signal, subprocess, sys, time
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
from objekat_cli import ObjekatClient

def states(text):
    out, pend = [], []
    cnt = lambda s: collections.Counter({k: int(n) for n, k in re.findall(r"(\d+)x ([^,\n]+)", s)})
    for m in re.finditer(r"(\[GRAPH-IN\] (\d+) noeuds dans (\d+) clips|rebuild #\d+ - \d+ noeuds - ([\d.]+) ms.*?)\n\[GRAPH\]   types:(.*)", text):
        g = {"inner": m[1].startswith("[GRAPH-IN]"), "clips": int(m[3] or 0), "types": cnt(m[5])}
        g["n"] = sum(g["types"].values()); pend.append(g)
        if not g["inner"] and "PlayHeadPositionNode" in g["types"]: out.append(pend); pend = []
    return out, pend

a = argparse.ArgumentParser(); a.add_argument("--app", required=True); a.add_argument("--work", required=True)
a.add_argument("--out", required=True); a.add_argument("projects", nargs="+"); o = a.parse_args()
res = []
for i, p in enumerate(o.projects):
    w = os.path.join(os.path.abspath(o.work), "c%d" % i); shutil.rmtree(w, ignore_errors=True)
    os.makedirs(w + "/h/Library")
    subprocess.run(["cp", "-Rc", os.path.expanduser("~/Library/objekat"), w + "/h/Library/objekat"])
    env = dict(os.environ, HOME=w + "/h", CFFIXED_USER_HOME=w + "/h", LLVM_PROFILE_FILE=w + "/%p%c.profraw")
    app = subprocess.Popen([o.app + "/Contents/MacOS/objekat", "--headless", "--api", "--no-recent",
        "--virtual-audio", "--language=en", "--socket=" + w + "/s"], env=env, start_new_session=True,
        stdout=open(w + "/app.log", "w"), stderr=subprocess.STDOUT)
    r = {"project": os.path.basename(p)}
    try:
        t0 = time.time()
        while not os.path.exists(w + "/s") and time.time() - t0 < 90: time.sleep(.2)
        with ObjekatClient(w + "/s", timeout=600) as c:
            t0 = time.time(); r["open"] = c.send("project.open", {"path": os.path.abspath(p)})
            c.send("wait_idle"); time.sleep(5); c.send("wait_idle"); r["open_s"] = round(time.time() - t0, 1)
            r["model"] = c.send("perf.census"); r["dialogs"] = c.send("app.dialogs")
    except Exception as e: r["error"] = repr(e)
    finally:
        try: os.killpg(app.pid, signal.SIGTERM); app.wait(15)
        except (OSError, subprocess.TimeoutExpired): os.killpg(app.pid, signal.SIGKILL)
    st, rest = states(open(w + "/app.log", errors="replace").read())
    if st:
        best = max(st, key=lambda s: sum(g["n"] for g in s))
        tot = sum((g["types"] for g in best), collections.Counter())
        r.update(states=len(st), leftover=len(rest), main_nodes=best[-1]["n"], groups=sum(not g["inner"] for g in best) - 1,
                 inner_nodes=sum(g["n"] for g in best if g["inner"]), clips=sum(g["clips"] for g in best),
                 nodes=sum(tot.values()), types=dict(tot.most_common()))
    res.append(r); print(json.dumps(r, ensure_ascii=False)[:3000], "\n", flush=True)
json.dump(res, open(o.out, "w"), indent=1, ensure_ascii=False)
