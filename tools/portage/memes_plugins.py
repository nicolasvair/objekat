#!/usr/bin/env python3
"""Les deux apps devant les mêmes plugins : même catalogue, mêmes réglages, mêmes états, même projet enregistré (docs/portage/lot-4.md, étapes A et C).

    memes_plugins.py APP_SWIFT APP_RUST [--reels=N] [--noms]

Sur Mac, sans fenêtre ni vraie carte, sur un projet neuf. Sans option : les effets d'Objekat et ceux d'Apple. `--reels=N` : N autres, pris au
hasard parmi ceux de la machine. Aucun nom n'est écrit, sauf demandé : ce qui sort d'ici peut finir dans le dépôt public.
"""
import json, os, plistlib, random, re, subprocess, sys, tempfile
from aller_retour import App

OPTIONS = [a for a in sys.argv[1:] if a.startswith("--")]; APPS = [a for a in sys.argv[1:] if not a.startswith("--")]
# Un dossier jetable ne suffit pas à l'app Swift : sa liste de plugins va dans les préférences de son identifiant, même lancée ainsi.
PREFS = plistlib.load(open(APPS[0] + "/Contents/Info.plist", "rb"))["CFBundleIdentifier"]
if PREFS == "org.labelpeche.objekat":
    raise SystemExit("L'app Swift doit être une copie d'identifiant différent (docs/portage/lot-4.md, point 8) : sinon elle change les préférences de la personne.")
REELS = next((int(o.split("=")[1]) for o in OPTIONS if o.startswith("--reels")), 0); NOMS = "--noms" in OPTIONS
fautes = 0


def ecart(quoi, a, b):
    global fautes
    if a != b:
        fautes += 1
        if quoi.startswith("catalogue") and not NOMS: return
        print("  ÉCART %s\n    Swift %s\n    Rust  %s" % (quoi, json.dumps(a, ensure_ascii=False)[:600], json.dumps(b, ensure_ascii=False)[:600]))


def proche(a, b): return isinstance(a, float) and abs(a - b) < 1e-6 or a == b


def main():
    subprocess.run(["defaults", "write", PREFS, "AppleLanguages", "-array", "en"], check=True)      # un plugin traduit ses noms pour une app en paquet
    apps = [App(a, n) for a, n in zip(APPS, ("Swift", "Rust"))]
    try:
        for a in apps: a.ask("job.wait", id=a.ask("plugin.scan")["job_id"], timeout_ms=60000)
        cat = [a.ask("plugin.list_available") for a in apps]
        cle = lambda p: (p["format"], p["identifier"])
        un, autre = ({cle(p): p for p in c["plugins"]} for c in cat)
        print("catalogue : %d et %d" % (len(un), len(autre)))
        ecart("catalogue, en trop ou en moins", sorted(map(str, un.keys() - autre.keys())), sorted(map(str, autre.keys() - un.keys())))
        for k in un.keys() & autre.keys(): ecart("catalogue" + (" %s" % (k,) if NOMS else ""), un[k], autre[k])
        ecart("ordre des Audio Units", [cle(p) for p in cat[0]["plugins"] if p["format"] != "VST3"], [cle(p) for p in cat[1]["plugins"] if p["format"] != "VST3"])
        externes = [p for p in cat[0]["plugins"] if p["format"] != "TracktionInternal" and not p["ara"]]
        choisis = [p for p in cat[0]["plugins"] if p["format"] == "TracktionInternal"] + [p for p in externes if p["manufacturer"] == "Apple" and p["name"] != "AUNetSend"]      # lui prend un port réseau : jamais deux fois le même
        choisis += random.Random(REELS).sample([p for p in externes if p["manufacturer"] != "Apple"], REELS)
        essais(apps, choisis)
    finally:
        for a in apps: a.stop()
        subprocess.run(["defaults", "delete", PREFS])
    print("TOUT PAREIL" if not fautes else "%d ÉCARTS" % fautes); sys.exit(bool(fautes))


def essais(apps, choisis):
    dossier = tempfile.mkdtemp(); r = random.Random(7)
    son = os.path.join(os.path.dirname(os.path.abspath(__file__)), "../fixtures/bip.wav")
    hotes = [a.ask("object.add", path=son)["id"] for a in apps]; poses = []
    for i, p in enumerate(choisis):
        nom = "%s %s" % (p["format"], p["name"]) if NOMS or p["manufacturer"] in ("Apple", "Tracktion") else "plugin %d (%s)" % (i, p["format"])
        rep = [a.ask("plugin.add", host=h, identifier=p["identifier"], format=p["format"]) for a, h in zip(apps, hotes)]
        ids = [x.get("plugin", {}).get("id") for x in rep]
        ecart(nom + ", posé", ids[0] is not None, ids[1] is not None)
        if None in ids: print("  %s : %s" % (nom, [x.get("error") for x in rep])); continue
        poses.append((nom, ids))
        lire = lambda: [a.ask("plugin.get_params", plugin=i)["params"] for a, i in zip(apps, ids)]
        def comparer(quand):
            g, d = lire(); ecart("%s, nombre de réglages %s" % (nom, quand), len(g), len(d))
            for x, y in zip(g, d):
                if not all(proche(x[k], y[k]) for k in x): ecart("%s, réglage %s" % (nom, quand), x, y)
            return d
        def etats(quand):
            e = [a.ask("plugin.get_state", plugin=i) for a, i in zip(apps, ids)]; ecart("%s, état %s" % (nom, quand), *(x.get("state", re.sub("for [0-9A-F-]{36}", "", x.get("error", ""))) for x in e))
        l = comparer("au départ"); etats("au départ")
        for k in r.sample(range(len(l)), min(6, len(l))) + [len(l), -1]:
            v = round(r.uniform(l[k]["min"], l[k]["max"]), 4) if 0 <= k < len(l) else 0
            rs = [a.ask("plugin.set_param", plugin=i, index=k, value=v) for a, i in zip(apps, ids)]
            for x in rs: x.pop("plugin", 0)
            if not proche(rs[0].pop("value", 0), rs[1].pop("value", 0)) or rs[0] != rs[1]: ecart("%s, réponse au réglage %d" % (nom, k), *rs)
        comparer("après réglage"); etats("après réglage")
    print("plugins posés : %d" % len(poses))
    voyages(apps, hotes, poses, son)
    # Le même fichier rouvert par les deux : mêmes réglages. (Un plugin peut relire son propre état autrement qu'il ne l'a écrit.)
    for q, de in enumerate(("Swift", "Rust")):
        f = "%s/%d.objekat.json" % (dossier, q); apps[q].ask("project.save_as", path=f)
    for q, de in enumerate(("Swift", "Rust")):
        f = "%s/%d.objekat.json" % (dossier, q); vus = []
        for i, a in enumerate(apps):        # apps neuves : une instance déjà là garderait ses réglages
            a.stop(); a = apps[i] = App(APPS[i], a.name)
            a.ask("project.open", path=f); a.ask("wait_idle", timeout_ms=60000)
            vus.append([[round(p["value"], 5) + 0. for p in a.ask("plugin.get_params", plugin=ids[q])["params"]] for _, ids in poses])
        for (nom, _), x, y in zip(poses, *vus): ecart("%s, fichier de %s rouvert" % (nom, de), x, y)

def voyages(apps, hotes, poses, son):
    """Chaque chaîne copiée, déplacée, coupée avec son objet, annulée (étape C) : les réglages suivent, et personne n'en garde de vieux."""
    def lus(quand, hs):
        for a in apps: a.ask("wait_idle", timeout_ms=60000)
        chaines = [[q for p in a.ask("plugin.list", host=h).get("plugins", []) for q in dedans(p)] for a, h in zip(apps, hs)]; ecart("combien " + quand, *map(len, chaines)); out = []
        for k, (p, q) in enumerate(zip(*chaines)):
            v = [[round(x["value"], 4) + 0. for x in a.ask("plugin.get_params", plugin=i["id"])["params"]] for a, i in zip(apps, (p, q))]; out.append(v)
            ecart("%s %s" % (p["name"] if NOMS or p["manufacturer"] in ("Apple", "Tracktion") else "plugin %d" % k, quand), *v)
        return out
    dedans = lambda p: p["plugins"] if p.get("is_fx_block") else [p]           # une copie d'objet range sa chaîne dans un FX link
    def fideles(quoi, a, b):
        """Un plugin peut relire son propre état autrement qu'il ne l'a écrit : autant d'infidèles des deux côtés, pas davantage."""
        ecart(quoi, *([x[k] == y[k] for x, y in zip(a, b)] for k in range(2))); print("%s : %d plugins sur %d" % (quoi, sum(x[1] == y[1] for x, y in zip(a, b)), len(a)))
    tous = lambda c, *l: [a.ask(c, **p) for a, p in zip(apps, l if len(l) == 2 else (l[0] if l else {},) * 2)]
    ids = lambda hs: [[p["id"] for p in a.ask("plugin.list", host=h)["plugins"]] for a, h in zip(apps, hs)]
    avant = lus("avant", hotes); deux = [a.ask("object.add", path=son, lane=1)["id"] for a in apps]
    tous("plugin.copy", *({"from": h, "to": d, "plugins": i} for h, d, i in zip(hotes, deux, ids(hotes)))); copies = lus("copié", deux)
    fideles("copiés avec leurs réglages", avant, copies)
    tous("plugin.remove", *({"host": d, "plugin": i[0]} for d, i in zip(deux, ids(deux)))); lus("un de moins", deux); tous("edit.undo"); lus("revenu", deux)
    tous("plugin.move", *({"from": d, "to": h, "plugins": i[1:3]} for h, d, i in zip(hotes, deux, ids(deux)))); lus("déplacé", hotes); lus("parti", deux); tous("edit.undo"); lus("rentré", hotes)
    tous("selection.set", *({"ids": [d]} for d in deux)); tous("edit.cut"); tous("edit.paste")
    trois = [next(o["id"] for o in reversed(a.ask("object.list")["objects"]) if o["id"] in a.ask("selection.get")["ids"]) for a in apps]; colles = lus("collé", trois)
    fideles("coupés puis collés avec leurs réglages", copies, colles)
    for _ in range(2): tous("edit.undo")
    lus("revenu du coupé", deux); print("voyages : %d plugins" % len(avant))


main()
