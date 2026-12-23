#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Prototype du moteur Rust : ses rendus contre les références de Tracktion (tools/moteur-rust-etape0).

    ./verify.py --work DIR [nom ...] [--hosts N] [--skip N] [--ref A]

DIR est le dossier de travail de reference.py (projects/, A/). `--skip` ignore le début, que Tracktion exporte
abîmé dès qu'un plugin a de la latence (voir le rapport de l'étape 0). L'export de Tracktion tourne au bloc de la carte et son son en
dépend : `--block` doit être celui du jour de la référence. Le seuil est -100 dBFS et 0 de décalage.
"""
import argparse, json, os, subprocess, sys
from concurrent.futures import ThreadPoolExecutor
HERE = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, HERE + "/../moteur-rust-etape0")
import numpy as np
from reference import read, diff, db
NAMES = "clip_brut clip_44k fondus gain_pan_mute canaux chaine latence etage_gain parallele rack_imbrique rack_muet rack_envois bacs trims mono automation automation_groupe auto_envoi auto_etages auto_points auto_latence groupes groupe_latence groupe_fenetre envois aux_vers_aux stems varispeed vitesses inverse inverse_varie courbe_vitesse courbe_varie boucle boucle_groupe boucle_periode boucle_fx boucle_imbriquee boucle_midi groupe_rogne consolide bus_infini temps_negatif sidechain cle_croisee cle_stems cle_rack cle_boucle cle_groupe_enfant cle_stem_membre cle_main envois_fx envois_fx_groupe envoi_marque muets_herites dense".split()
a = argparse.ArgumentParser(); a.add_argument("names", nargs="*"); a.add_argument("--work", required=True); a.add_argument("--ref", default="A")
a.add_argument("--hosts", type=int, default=0); a.add_argument("--skip", type=int, default=0); a.add_argument("--block", type=int, default=512); a.add_argument("--warm", type=int, default=0); a.add_argument("--compat", action="store_true"); a.add_argument("--jobs", type=int, default=3)
o = a.parse_args(); out = o.work + "/rust%s" % ((o.hosts or ""), ); os.makedirs(out, exist_ok=True)

# Défaut de l'export de Tracktion, établi (voir README). Passages comptés à part avec --compat, jamais tus.
KNOWN = {"dense": [(194304, 194400), (247584, 247680)], "auto_latence": [(115008, 115200)],
         "boucle_fx": [(k, k + 96) for k in (69504, 127104, 184704, 208704)],      # à chaque tour, la latence d'un enfant se perd
         "groupe_rogne": [(29184, 29240), (88771, 88867)],       # attaque adoucie avant le bord, puis la même perte
         "envois_fx_groupe": [(29184, 29236), (113056, 113152)],                    # les deux mêmes
         "cle_croisee": [(21504, 26712), (112512, 112704), (143808, 144000)]}       # idem ; l'attaque adoucie s'entend ensuite par la clé   # fin de groupe coupée de sa latence, 96
# Réverbs à modulation interne : amorcées aussi longtemps que chez Tracktion (un hôte isolé apporte déjà un bloc).
BLOCKS = {256: 95, 512: 48}   # mesuré, par taille de bloc
WARM = {"envois": (BLOCKS.get(o.block, 0), 0), "dense": (BLOCKS.get(o.block, 0), 96)}

def go(n):
    p = subprocess.run([HERE + "/build/op-proto", "render", "%s/projects/%s/%s.objekat" % (o.work, n, n), "%s/%s.wav" % (out, n), "--seconds=%d" % (8 if n == "dense" else 5),
                        "--hosts=%d" % o.hosts, "--block=%d" % o.block, "--warm=%d" % (max(0, WARM.get(n, (0, 0))[0] - (o.hosts > 0)) if o.compat else o.warm), "--warm-samples=%d" % (WARM.get(n, (0, 0))[1] if o.compat else 0)] + ["--compat"] * o.compat, capture_output=True, text=True, timeout=120)
    if p.returncode: return n, None, p.stderr.strip()[-300:]
    r, _ = read("%s/%s/%s.wav" % (o.work, o.ref, n)); x, _ = read("%s/%s.wav" % (out, n)); s = o.skip
    if r.shape != x.shape: return n, None, "longueurs %s %s" % (r.shape, x.shape)
    known = 0
    for a_, b_ in KNOWN.get(n, []) if o.compat else []:
        known += int((np.abs(r[:, a_:b_] - x[:, a_:b_]).max(0) > 1e-5).sum()); x[:, a_:b_] = r[:, a_:b_]
    d = diff(r[:, s:], x[:, s:]); e = np.abs(r[:, s:] - x[:, s:]).max(0)
    d["known"] = known; d["over"] = int((e > 1e-5).sum()); d["first_over"] = int(np.argmax(e > 1e-5)) + s if d["over"] else None
    return n, d, json.loads(p.stdout)
names = o.names or NAMES
if o.hosts and "boucle_midi" in names and not o.names:
    names.remove("boucle_midi"); print("écarté  boucle_midi : un hôte isolé ne reçoit pas encore les notes (étape 7)")
bad = 0
with ThreadPoolExecutor(o.jobs) as ex:
    for n, d, j in ex.map(go, names):
        if d is None: bad += 1; print("ÉCHEC %-15s %s" % (n, j)); continue
        ok = d["same"] or (d["max"] <= -100 and d["lag"] == 0); bad += not ok
        print("%-5s %-15s écart max %7.1f dBFS  décalage %s  >-100 dB : %s éch. (1er %s)  gain %s dB  %s" % ("ok" if ok else "NON", n, d["max"], d.get("lag", 0), d["over"], d["first_over"], d.get("gain_db", 0), ("défauts Tracktion connus : %d éch. " % d["known"] if d["known"] else "") + str(j["skipped"] or "")))
print("%d hors seuil" % bad); sys.exit(bad > 0)
