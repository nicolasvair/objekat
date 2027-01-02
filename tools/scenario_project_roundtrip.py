#!/usr/bin/env python3
"""Ouvrir puis enregistrer un projet n'en perd rien (spec M-PRJ-04, 06, 08, 09 ; docs/portage/lot-1.md).

    scenario_project_roundtrip.py APP        (un .app ou l'exécutable seul ; macOS, Linux, Windows)

Les projets sont ceux de `tools/fixtures/projets/`. Chacun est ouvert dans une app lancée sans fenêtre ni son, enregistré, et le fichier écrit
est comparé valeur par valeur. Puis : un champ et un type d'une version future, un projet plus récent, un projet illisible, un dossier déplacé
pendant qu'il est ouvert, `--project`.
Écrit pour l'app Rust : l'app Swift ne garde pas ce qu'elle ne connaît pas.
"""
import json, os, shutil, sys, time
HERE = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, HERE)
import app_launch
from objekat_cli import ObjekatClient, ObjekatError

APP, FIX = sys.argv[1], HERE + "/fixtures/projets"
R = os.path.realpath(app_launch.temp_dir("objrt")); SOCK = os.path.join(R, "s" + app_launch.ADDRESS_EXT); ENV = app_launch.home_env(R)
fails = []


def check(label, ok, detail=""):
    print(("ok    " if ok else "FAIL  ") + label + ("" if ok else "  -> %s" % str(detail)[:400])); ok or fails.append(label)


def read(path):
    with open(path, encoding="utf-8") as f: return json.load(f)


def write(path, doc):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as f: json.dump(doc, f)


def same(a, b, at=""):
    """Les différences, valeur par valeur ; ni l'ordre des clés ni `1` ou `1.0` ne comptent, mais `true` n'est pas `1`."""
    if isinstance(a, dict) and isinstance(b, dict):
        return [d for k in sorted(set(a) | set(b)) for d in (same(a[k], b[k], at + "/" + k) if k in a and k in b else [at + "/" + k])]
    if isinstance(a, list) and isinstance(b, list) and len(a) == len(b):
        return [d for i, (x, y) in enumerate(zip(a, b)) for d in same(x, y, "%s/%d" % (at, i))]
    return [] if a == b and isinstance(a, bool) == isinstance(b, bool) else ["%s: %r -> %r" % (at, a, b)]


def future(x):
    for v in (x.values() if isinstance(x, dict) else x if isinstance(x, list) else ()): future(v)
    if isinstance(x, dict): x["XX_future"] = {"big": 9007199254740993, "small": 0.1, "list": [1, None, "é\"\\"]}


def start(*more):
    p = app_launch.launch(APP, "--no-audio", "--language=en", "--socket=" + SOCK, *more, env=ENV)
    for _ in range(300):
        try: return p, ObjekatClient(SOCK, timeout=60).connect()
        except OSError:
            if p.poll() is not None: break
            time.sleep(.1)
    raise SystemExit("FAIL  the app does not answer (code %s)" % p.poll())


proc, c = start()
try:
    def cmd(name, **p): return c.send(name, p or None)
    def refused(name, **p):
        try: cmd(name, **p); return ""
        except ObjekatError as e: return str(e)
    def through(name, doc):
        """Ouvert dans un dossier, enregistré sur place, relu."""
        path = os.path.join(R, name, "a.objekat"); write(path, doc)
        cmd("project.open", path=path, repair_plugin_ids=False); cmd("project.save")
        return path, read(path)

    # 1. Chaque champ du format 62, puis un champ inconnu à chaque niveau.
    whole = read(FIX + "/complet.objekat")
    path, back = through("complet", whole); note = back.pop("_readme")
    check("complete: nothing lost", same(whole, back) == [], same(whole, back)[:5])
    check("complete: the notice is at the head", note == cmd("project.schema")["note"] and len(note) > 400)
    strange = read(FIX + "/complet.objekat"); future(strange); _, back = through("futur", strange); del back["_readme"]
    check("unknown fields: kept at every level", same(strange, back) == [], same(strange, back)[:5])
    state = cmd("project.get_state"); del state["_readme"]
    listed = cmd("object.list")["objects"]
    check("get_state: the document of the file", state == back, same(state, back)[:5])
    check("object.list: every object has a row", len(listed) >= len(whole["items"]) and cmd("app.info")["object_count"] == len(listed))

    # 2. Les vieux formats : la conversion est comparée à celle de l'app Swift par `cargo test` ; ici, elle est stable.
    for n in (25, 31, 42, 56, 59, 61):
        old = read("%s/format-%d.objekat" % (FIX, n)); _, one = through("v%d" % n, old); _, two = through("v%db" % n, one)
        check("format %d: opens, becomes format 62, then stays as it is" % n, one["version"] == 62 and same(one, two) == [], same(one, two)[:5])
    old["version"] = 24; f = os.path.join(R, "v24", "a.objekat"); write(f, old); before = cmd("app.info")["project_path"]
    check("format 24: refused with its reason", "format 24 is too old" in refused("project.open", path=f))
    check("refused: the open project stays", cmd("app.info")["project_path"] == before)

    # 3. Un projet plus récent, avec un objet d'un type inconnu : ouvert, jamais écrasé.
    newer = read(FIX + "/complet.objekat"); newer["version"] = 99
    newer["items"].append(dict(newer["items"][0], id="000000F0-0000-4000-8000-0000000000F0", kind={"type": "hologram", "x": 1}, stemID=newer["stems"][0]["id"]))
    f = os.path.join(R, "newer", "a.objekat"); write(f, newer); cmd("app.dialogs", clear=True); cmd("project.open", path=f, repair_plugin_ids=False)
    check("newer: told once", [d["title"] for d in cmd("app.dialogs")["dialogs"]] == ["Project from a newer version"])
    check("newer: the unknown object is shown", [o["name"] for o in cmd("object.list")["objects"] if o["kind"] == "unknown"] == [newer["items"][-1].get("label") or "Unknown type"])
    check("newer: never written over", "never written over" in refused("project.save") and "never written over" in refused("project.save_as", path=f) and read(f) == newer)
    g = os.path.join(R, "newer", "b.objekat"); cmd("project.save_as", path=g); back = read(g); back.pop("_readme", None)
    check("newer: saved elsewhere, whole, and under its own number", same(newer, back) == [], same(newer, back)[:5])

    # 4. Un fichier abîmé.
    f = os.path.join(R, "bad.objekat"); open(f, "w").write('{"version": 62, "items": [')
    check("damaged: refused", refused("project.open", path=f).count("could not read the project") == 1 and not cmd("project.load_status")["last_load"]["success"])

    # 5. Le dossier est déplacé pendant que le projet est ouvert (M-PRJ-01).
    d = os.path.join(R, "ici"); sound = os.path.join(d, "samples", "rec", "a.wav"); os.makedirs(os.path.dirname(sound)); open(sound, "wb").close()
    doc = {"version": 62, "items": [{"id": "00000064-0000-4000-8000-000000000064", "startTime": 0, "duration": 1, "lane": 0, "volume": 0, "pan": 0,
           "kind": {"type": "clip", "filePath": p}} for p in ("samples/rec/a.wav", os.path.join(R, "gone.wav"))]}
    doc["items"][1]["id"] = "00000065-0000-4000-8000-000000000065"
    write(os.path.join(d, "P.objekat"), doc); cmd("project.open", path=os.path.join(d, "P.objekat"))
    lost = cmd("project.missing_files")
    check("missing: the one that is not there", [(f["path"], f["reason"]) for f in lost["files"]] == [(os.path.join(R, "gone.wav"), "absent")], lost)
    e = os.path.join(R, "là bas"); os.rename(d, e); saved = cmd("project.save")["path"]
    check("moved: saved where the folder is", os.path.samefile(saved, os.path.join(e, "P.objekat")) and not os.path.exists(d), saved)
    check("moved: the path in the file stays relative", read(saved)["items"][0]["kind"]["filePath"] == "samples/rec/a.wav")
    check("moved: its sound is still found", cmd("project.rescan_missing") == {"path_count": 1, "object_count": 1})
    shutil.rmtree(e); cmd("project.set_snap", enabled=False)
    check("gone: the save says so, and makes nothing again", "cannot be found" in refused("project.save") and not os.path.exists(e) and cmd("app.info")["dirty"])
    c.close(); app_launch.stop(proc)

    # 6. `--project`, et un projet qui n'existe pas.
    proc, c = start("--project=" + path)
    check("--project: open at launch", cmd("app.info")["project_name"] == "a" and len(cmd("object.list")["objects"]) > 0)
    c.close(); app_launch.stop(proc)
    proc = app_launch.launch(APP, "--no-audio", "--socket=" + SOCK, "--project=" + os.path.join(R, "no.objekat"), env=ENV)
    check("--project: a missing file stops the launch", proc.wait(30) == 2)
finally:
    app_launch.stop(proc); shutil.rmtree(R, ignore_errors=True)
print("ALL PASS" if not fails else "FAILED %s" % fails)
sys.exit(1 if fails else 0)
