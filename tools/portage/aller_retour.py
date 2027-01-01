#!/usr/bin/env python3
"""Les deux apps devant les mêmes projets : mêmes réponses, et chacune ouvre le fichier de l'autre (docs/portage/lot-1.md, point 5).

    aller_retour.py APP_SWIFT APP_RUST [PROJET ...]      (sans projet : ceux de tools/fixtures/projets)

Sur Mac. Ni fenêtre, ni son, ni vraie carte ; dossier d'utilisateur jetable, projets copiés. Compare les commandes de lecture du lot 1, leur
description (`help`), et le fichier que chacune écrit, rouvert par l'autre. Les différences voulues sont dans VOULU ; tout le reste est une erreur.
"""
import json, os, re, shutil, struct, sys, time
HERE = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, HERE + "/.."); FIX = HERE + "/../fixtures/projets"
import app_launch
from objekat_cli import ObjekatClient, ObjekatError

# Ce qui diffère exprès, par chemin : la fiche dit pourquoi.
VOULU = [r"/_readme", r"/viewport", r"/leftPanel",                                       # la vue : lot 5
         r"/(channels|source_sample_rate|source_bit_depth|source_format|engine_\w+)$",    # lire un son, moteur : lot 3
         r"/last_load/(duration_ms|fx_link_diverg\w+)", r"/absent$",                      # états de plugins : lot 4
         r"/(listening|tuning|pitchGrid|extensions)\b",                                   # réécrits tels quels, l'app Swift les normalise
         r"/controlMappings$",                                                            # une liste vide : gardée
         ]
READS = ["project.get_state", "object.list", "stem.list", "marker_lane.list", "comment.list", "project.missing_files", "project.load_status",
         "project.rescan_missing"]
CMDS = READS + ["project.open", "project.save", "project.save_as", "project.new", "project.schema", "project.set_snap", "project.set_time_lock",
                "project.set_grid_mode", "object.get", "object.list_markers", "debug.save_menu", "app.info", "app.dialogs", "app.set_dialog_policy"]


PRES = 0                                  # memes_gestes.py : un calcul peut finir au dernier chiffre près


def diff(a, b, at=""):
    if any(re.search(v, at) for v in VOULU): return []
    if isinstance(a, dict) and isinstance(b, dict):
        return [d for k in sorted(set(a) | set(b)) for d in diff(a.get(k, "(rien)"), b.get(k, "(rien)"), at + "/" + k)]
    if at.endswith("/objectDefinitions") and isinstance(a, list) and isinstance(b, list):       # l'app Swift les écrit dans un ordre au hasard
        a, b = (sorted(x, key=lambda d: d["id"]) for x in (a, b))
    if isinstance(a, list) and isinstance(b, list) and len(a) == len(b):
        return [d for i, (x, y) in enumerate(zip(a, b)) for d in diff(x, y, "%s/%d" % (at, i))]
    if isinstance(a, str) and isinstance(b, str) and at.endswith("/stateXML"):
        if 'type="vst"' in a[:200] and 'type="vst"' in b[:200]: return []                         # un plugin chargé rend son état à lui : lot 4
        a, b = (re.sub(r"^<\?xml.*?\?>\s*", "", x).strip().replace("&#233;", "é") for x in (a, b))
    if isinstance(a, float) and re.search(r"/(pressure|bend|timbre)/", at): a, b = (struct.pack("f", x) for x in (a, b))   # un `Float` de Swift
    if isinstance(a, (int, float)) and "/midiExpressions/" in at: b = round(b, 5)           # l'app Swift arrondit en écrivant, pas l'app Rust
    if isinstance(a, int) and isinstance(b, int) and a > 2 ** 53 - 1: a, b = float(a), float(b)                              # un nombre JSON de Swift
    if PRES and isinstance(a, float) and isinstance(b, (int, float)) and abs(a - b) <= PRES * max(1, abs(a)): return []
    return [] if a == b and isinstance(a, bool) == isinstance(b, bool) else ["%s: %.90r | %.90r" % (at, a, b)]


class App:
    def __init__(self, path, name):
        self.home = app_launch.temp_dir("obj2"); self.name = name; sock = self.home + "/s.sock"
        self.proc = app_launch.launch(path, "--no-audio", "--language=en", "--socket=" + sock, env=dict(app_launch.home_env(self.home), OBJ_SKIP_REAL_CARD="1"))
        for _ in range(300):
            try: self.c = ObjekatClient(sock, timeout=60).connect(); return
            except OSError: time.sleep(.1)
        raise SystemExit(name + " ne répond pas")

    def ask(self, cmd, **p):
        try: return self.c.send(cmd, p or None)
        except ObjekatError as e: return {"error": str(e)}

    def seen(self, path, neutral):
        """Tout ce que l'app dit d'un projet, son dossier remplacé par `<ici>`."""
        out = {"open": self.ask("project.open", path=path, repair_plugin_ids=False)}
        out.update((r, self.ask(r)) for r in READS)
        for o in out["object.list"].get("objects", []):
            out["get " + o["id"]] = self.ask("object.get", id=o["id"])
            out["marks " + o["id"]] = self.ask("object.list_markers", object=o["id"])
        return json.loads(json.dumps(out).replace(neutral, "<ici>"))

    def stop(self): app_launch.stop(self.proc); shutil.rmtree(self.home, ignore_errors=True)


def normal(seen, known):
    """Un identifiant créé à l'ouverture n'est pas le même d'une app à l'autre, ni la couleur tirée avec lui."""
    new = {}
    def walk(x):
        if isinstance(x, dict):
            if isinstance(x.get("id"), str) and len(x["id"]) == 36 and x["id"] not in known:
                x.pop("colorIndex", None); x.pop("color_index", None)
            return {re.sub(ID, name, k): walk(v) for k, v in x.items()}
        if isinstance(x, list): return [walk(v) for v in x]
        return re.sub(ID, name, x) if isinstance(x, str) else x
    ID = r"[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}"
    def name(m): return m[0] if m[0] in known else "<neuf>"
    return walk(seen)


def main():
    swift, rust = App(sys.argv[1], "Swift"), App(sys.argv[2], "Rust"); bad = 0
    def tell(label, d):
        nonlocal bad
        bad += bool(d); print("%-46s %s" % (label, "pareil" if not d else "%d différences" % len(d)))
        for x in d[:12]: print("      " + x)
    try:
        for cmd in CMDS: 
            d = diff(swift.ask("help", name=cmd), rust.ask("help", name=cmd))
            if d: tell("help " + cmd, d)
        tell("project.schema", diff(swift.ask("project.schema"), rust.ask("project.schema")))
        whole = json.load(open(FIX + "/complet.objekat", encoding="utf-8")); twice = rust.home + "/doublons.objekat"
        whole["stems"][0]["plugins"] = [whole["items"][0]["plugins"][0]]; whole["fxLinks"][0]["name"] = "a\nb"
        json.dump(whole, open(twice, "w", encoding="utf-8"))                       # un identifiant de plugin porté deux fois, et son rapport
        files = sys.argv[3:] or [twice] + sorted(FIX + "/" + f for f in os.listdir(FIX) if f.endswith(".objekat") and "attendu" not in f)
        for n, f in enumerate(files):
            known = open(f, encoding="utf-8").read().upper()
            label = os.path.basename(f) if not sys.argv[3:] else "projet %d" % (n + 1)     # jamais le nom d'un vrai projet
            there = {}
            for app in (swift, rust):
                d = "%s/p%d" % (app.home, n); os.makedirs(d); shutil.copy(f, d + "/a.objekat")
                there[app] = normal(app.seen(d + "/a.objekat", app.home), known)
            tell(label + " : mêmes réponses", diff(there[swift], there[rust]))
            written = {app: app.ask("project.save") and "%s/p%d/a.objekat" % (app.home, n) for app in (swift, rust)}
            read = {app: normal(json.loads(open(p, encoding="utf-8").read().replace(app.home, "<ici>")), known) for app, p in written.items()}
            tell(label + " : même fichier", diff(read[swift], read[rust]))
            for writer, reader in ((rust, swift), (swift, rust)):
                d = "%s/x%d" % (reader.home, n); os.makedirs(d); shutil.copy(written[writer], d + "/a.objekat")
                again = normal(reader.seen(d + "/a.objekat", reader.home), known)["project.get_state"]
                mine = normal(json.loads(json.dumps(reader.ask("project.get_state")).replace(reader.home, "<ici>")), known)
                tell("%s : fichier %s ouvert par %s" % (label, writer.name, reader.name), diff(read[writer], again) + diff(mine, again))
    finally: swift.stop(); rust.stop()
    print("TOUT PAREIL" if not bad else "%d comparaisons différentes" % bad); sys.exit(bool(bad))


if __name__ == "__main__": main()
