#!/usr/bin/env python3
"""Les scénarios attendus verts, un par un, là où le relais sh de run_scenarios.py ne tourne pas.

    scenarios_windows.py APP [SYSTÈME]     (windows par défaut, dans scenarios.json)

Un scénario reçoit l'app, ou l'adresse d'une instance neuve : son en-tête le dit, et s'il veut aussi un dossier.
"""
import json, os, re, shutil, subprocess, sys, time

OUTILS = os.path.dirname(os.path.dirname(os.path.abspath(__file__))); sys.path.insert(0, OUTILS)
import app_launch

app = os.path.abspath(sys.argv[1]); rouges = []
with open(OUTILS + "/portage/scenarios.json", encoding="utf-8") as f: noms = json.load(f)[(sys.argv[2:] or ["windows"])[0]]
for demande in noms:
    nom, *cas = demande.split(); print("== " + demande, flush=True); script = "%s/scenario_%s.py" % (OUTILS, nom)
    with open(script, encoding="utf-8") as f: texte = f.read()
    recoit = re.search(r"scenario_%s\.py[ \t]+(\S+)(?:[ \t]+([/<]\S*))?" % nom, texte); carte = "--no-audio" if re.search(r"objekat --headless[^\n]*--no-audio", texte) else "--virtual-audio"
    p = None; cible = app; dossier = app_launch.temp_dir("objsc"); ou = [os.path.join(dossier, os.path.basename(recoit[2]) if "." in os.path.basename(recoit[2]) else "travail")] if recoit and recoit[2] else []
    try:
        if recoit and "sock" in recoit[1]:
            cible = os.path.join(dossier, "s" + app_launch.ADDRESS_EXT)
            p = app_launch.launch(app, carte, "--language=en", "--socket=" + cible, env=app_launch.home_env(dossier))
            fin = time.time() + 30
            while not os.path.exists(cible) and time.time() < fin and p.poll() is None: time.sleep(.05)
        if subprocess.run([sys.executable, script, cible] + ou + cas, timeout=400).returncode: rouges.append(nom)
    except subprocess.TimeoutExpired: rouges.append(nom + " (délai)")
    finally:
        if p: app_launch.stop(p)
        shutil.rmtree(dossier, ignore_errors=True)
print("rouges : " + ", ".join(rouges) if rouges else "tous verts, %d" % len(noms)); sys.exit(bool(rouges))
