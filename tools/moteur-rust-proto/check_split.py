#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Preuves internes, sans Tracktion :  ./check_split.py --work DIR
1. Même son avec un seul bloc (512) et avec deux (session 512 en avance + aval de l'entrée à 32).
2. Le retard d'une impulsion envoyée dans l'entrée, contre la latence annoncée par le plugin traversé.
3. DÉBUT des rendus : le même projet décalé de 1 s donne le même son (un amorçage manqué se verrait ici)."""
import argparse, json, os, subprocess, sys, tempfile
HERE = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, HERE + "/../moteur-rust-etape0")
import numpy as np
from reference import read, diff
a = argparse.ArgumentParser(); a.add_argument("--work", required=True); o = a.parse_args(); bad = 0; T = tempfile.mkdtemp()
def r(cmd, f, out, *x):
    p = subprocess.run([HERE + "/build/op-proto", cmd, f, T + "/" + out, *x], capture_output=True, text=True); assert p.returncode == 0, p.stderr; return json.loads(p.stdout), read(T + "/" + out)[0]
def say(ok, *m): global bad; bad += not ok; print("ok " if ok else "NON", *m)
for n in "clip_44k chaine latence groupes groupe_latence envois aux_vers_aux stems dense".split():
    f = "%s/projects/%s/%s.objekat" % (o.work, n, n)
    _, m = r("render", f, "m.wav", "--block=512"); j, s = r("split", f, "s.wav", "--live-fx=none"); k = min(m.shape[1], s.shape[1])
    d = diff(m[:, :k], s[:, :k]); say(d["same"] and not j["feed_missed"], n, "un bloc = deux blocs :", d)
    for fx in ("none", "limiter"):
        j, x = r("split", f, "a.wav", "--live-fx=" + fx); _, y = r("split", f, "b.wav", "--live-fx=" + fx, "--impulse=0.25")
        i = int(np.argmax(np.abs(y - x).max(0) > 1e-5)) - 48005; say(i == j["live_plugin_latency"], "   entrée,", fx, ": retard", i, "annoncé", j["live_plugin_latency"])
    if "AUMatrixReverb" in open(f).read(): continue                    # réverb à modulation : pas invariante dans le temps
    p = json.load(open(f))
    def mv(i): i["startTime"] += 1.024; [mv(c) for c in i["kind"].get("children", [])]
    for i in p["items"]: mv(i)
    q = "%s/projects/%s/_decale.objekat" % (o.work, n); json.dump(p, open(q, "w"))
    try: _, z = r("render", q, "z.wav", "--block=512")
    finally: os.remove(q)
    d = diff(m[:, :150000], z[:, 49152:49152 + 150000]); say(d["same"] or d["max"] <= -100, n, "décalé de 1,024 s :", d)
print("%d problème(s)" % bad); sys.exit(bad > 0)
