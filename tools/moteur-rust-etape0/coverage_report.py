#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Couverture par sous-système de Tracktion et JUCE, à partir des profils de run_scenarios.py.

    ./coverage_report.py --app objekat.app --work DIR --out DIR2

Écrit files.json (lignes par fichier), report.md (tables). Compte des LIGNES INSTRUMENTÉES (code compilé),
pas des lignes de fichier : un fichier jamais compilé n'apparaît pas.
"""
import argparse, collections, glob, json, os, subprocess
a = argparse.ArgumentParser(); a.add_argument("--app", required=True); a.add_argument("--work", required=True)
a.add_argument("--out", required=True); o = a.parse_args(); os.makedirs(o.out, exist_ok=True)
m = o.app + "/Contents/MacOS/"
dy = m + "objekat.debug.dylib"; binary = dy if os.path.exists(dy) else m + "objekat"
prof = o.work + "/all.profdata"
subprocess.run(["xcrun", "llvm-profdata", "merge", "-sparse", "-o", prof] +
               [p for p in glob.glob(o.work + "/*.profdata") if p != prof], check=True)
d = json.loads(subprocess.run(["xcrun", "llvm-cov", "export", "-summary-only", "-instr-profile", prof, binary],
                              capture_output=True, check=True).stdout)
files = {f["filename"]: (f["summary"]["lines"]["count"], f["summary"]["lines"]["covered"],
                         f["summary"]["functions"]["count"], f["summary"]["functions"]["covered"])
         for f in d["data"][0]["files"]}
json.dump(files, open(o.out + "/files.json", "w"), indent=0)
def key(f):
    if "/modules/juce/modules/" in f: return "JUCE", f.split("/modules/juce/modules/")[1].split("/")[0]
    if "/tracktion_engine/modules/" in f:
        p = f.split("/tracktion_engine/modules/")[1].split("/")
        if p[0] == "3rd_party": return "tiers", p[1]
        return "Tracktion", p[0].replace("tracktion_", "") + "/" + (p[1] if len(p) > 2 else "(racine)")
    return "Objekat", os.path.splitext(f)[1]
g = collections.defaultdict(lambda: collections.defaultdict(lambda: [0, 0, 0, 0, 0, 0]))
for f, v in files.items():
    s, k = key(f); r = g[s][k]; r[0] += 1; r[1] += v[1] > 0
    for i in range(4): r[2 + i] += v[i]
out = []
for s in ("Tracktion", "JUCE", "tiers", "Objekat"):
    out += ["\n## " + s, "", "| Dossier | Fichiers touchés | Lignes compilées | Exécutées | % | Fonctions |", "|---|---|---|---|---|---|"]
    rows = sorted(g[s].items(), key=lambda x: -x[1][3]); t = [sum(r[i] for _, r in rows) for i in range(6)]
    for k, r in rows + [("**total**", t)]:
        out.append("| %s | %d/%d | %d | %d | %.0f | %d/%d |" % (k, r[1], r[0], r[2], r[3], 100 * r[3] / max(1, r[2]), r[5], r[4]))
open(o.out + "/report.md", "w").write("\n".join(out)); print("\n".join(out))
