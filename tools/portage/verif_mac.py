#!/usr/bin/env python3
"""L'app Rust et l'app Swift côte à côte, sur un Mac : sans fenêtre, sans projet récent, dossier utilisateur jetable.

    verif_mac.py RUST SWIFT          (deux .app ; code 1 si une vérification échoue)
"""
import json, os, shutil, sys, time
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import app_launch
from objekat_cli import ObjekatClient, ObjekatError

RUST, SWIFT = sys.argv[1:3]
ROOT = app_launch.temp_dir("objv"); bad = 0


def check(name, ok, detail=""):
    global bad; bad += not ok
    print("  %s %s%s" % ("OK  " if ok else "FAIL", name, "" if ok else "  -> %s" % (detail,)), flush=True)


class App:
    """Une instance neuve, avec le vrai dossier utilisateur si `own` (la langue du compte y est)."""
    def __init__(self, app, *args, own=False):
        sock = "%s/%d.sock" % (ROOT, time.monotonic_ns() % 10**9)
        env = None if own else app_launch.home_env(ROOT)
        self.p = app_launch.launch(app, "--no-audio", "--socket=" + sock, *args, env=env)
        end = time.time() + 90
        while True:
            try: self.c = ObjekatClient(sock, timeout=60).connect(); return
            except OSError:
                if self.p.poll() is not None or time.time() > end:
                    self.p.kill(); raise RuntimeError("pas de réponse de %s" % app)
                time.sleep(.1)
    def __enter__(self): return self
    def __exit__(self, *_): self.c.close(); app_launch.stop(self.p)
    def ask(self, cmd, params=None):
        """La réponse, ou le code et le message de l'erreur."""
        try: return self.c.send(cmd, params)
        except ObjekatError as e: return [e.code, e.message]


COMMANDS = ("help", "wait_idle", "batch", "app.info", "app.set_dialog_policy", "app.dialogs", "project.new", "project.save_as")
ASKED = [("help", {"name": n}) for n in COMMANDS] + [
    ("help", {"name": "nope"}), ("nope", None), ("help", {"name": 3}),
    ("app.set_dialog_policy", {"policy": "maybe"}), ("app.set_dialog_policy", None), ("app.set_dialog_policy", {"policy": "assume_no"}),
    ("app.dialogs", None), ("app.dialogs", {"clear": "x"}), ("app.set_dialog_policy", {"policy": "ask"}),
    ("wait_idle", {"timeout_ms": 2.5}), ("batch", None), ("batch", {"commands": []}), ("batch", {"commands": [{"cmd": "batch"}]}),
    ("batch", {"commands": [{"cmd": "app.dialogs"}, {"x": 1}, {"cmd": "nope"}], "stop_on_error": False}),
    ("batch", {"commands": [{"cmd": "app.dialogs"}, {"cmd": "nope"}, {"cmd": "app.dialogs"}]}),
    ("project.new", None), ("project.save_as", None)]
try:
    with App(RUST, "--language=fr") as r, App(SWIFT, "--language=fr") as s:
        for cmd, params in ASKED:
            a, b = r.ask(cmd, params), s.ask(cmd, params)
            check("même réponse : %s %s" % (cmd, json.dumps(params) if params else ""), a == b, "\n      rust  %s\n      swift %s" % (a, b))
        a, b = r.ask("app.info"), s.ask("app.info")
        check("app.info : mêmes champs", set(a) == set(b), sorted(set(a) ^ set(b)))
        # Ce qui dépend de l'instance, ou du moteur (lot 3).
        own = {"api_socket", "active_tab", "build", "engine_ready", "sample_rate", "buffer_size", "output_device", "audio_running"}
        diff = {k: (a[k], b[k]) for k in set(a) & set(b) - own if a[k] != b[k]}
        check("app.info : mêmes valeurs", not diff, diff)

        folder = {x: "%s/%s/Vide.objekat" % (ROOT, x) for x in ("rust", "swift")}
        a, b = r.ask("project.save_as", {"path": folder["rust"]}), s.ask("project.save_as", {"path": folder["swift"]})
        check("project.save_as : même réponse", a == {"path": folder["rust"], "name": "Vide"} and b == dict(a, path=folder["swift"]), (a, b))
        check("mêmes dossiers créés", *(lambda x, y: (x == y, (x, y)))(*(sorted(os.listdir(os.path.dirname(f))) for f in folder.values())))
        docs = [json.load(open(f)) for f in folder.values()]
        for d in docs: d.pop("_readme", None); d["stems"][0].pop("id")
        print("  ..   écrit par Swift seulement : %s" % sorted(set(docs[1]) - set(docs[0])))
        check("projet vide : mêmes valeurs", all(docs[1].get(k) == v for k, v in docs[0].items()), docs)

        opened = s.ask("project.open", {"path": folder["rust"]})
        check("l'app Swift ouvre le projet vide de l'app Rust", isinstance(opened, dict) and opened.get("object_count") == 0, opened)
        said = s.ask("app.dialogs"); check("et sans rien avoir à en dire", said["count"] == 0, said)

    langs = []
    for app in (RUST, SWIFT):
        with App(app, own=True) as x: langs.append(x.ask("app.info")["language"])
    check("même langue sans --language (%s)" % langs[0], langs[0] == langs[1], langs)
finally:
    shutil.rmtree(ROOT, ignore_errors=True)
print("%s" % ("tout est bon" if not bad else "%d échecs" % bad)); sys.exit(1 if bad else 0)
