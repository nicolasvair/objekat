#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""The tunings an extension brings to the piano roll (docs/spec/modele/controle.md, M-CTL-18): read, chosen, undone, saved,
kept when the extension is not there. What is drawn is not seen here.

    ./scenario_tuning.py /path/to/objekat.app
Launches its own instances, with a folder of extensions of its own. Exit: 0 if every assertion passes, 1 otherwise.
"""
import json, os, shutil, subprocess, sys, tempfile, time
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient, ObjekatError

if len(sys.argv) < 2:
    print(__doc__); sys.exit(2)
APP, WORK = os.path.abspath(sys.argv[1]), tempfile.mkdtemp(prefix="objk_tuning_")
EXT, SOCK, NAME = os.path.join(WORK, "ext"), "/tmp/objk-tuning-%d.sock" % os.getpid(), "just-intervals"
os.makedirs(EXT)
shutil.copytree(os.path.join(HERE, "scripts", NAME), os.path.join(EXT, NAME))
os.makedirs(os.path.join(EXT, "broken"))
json.dump({"name": "Broken", "tunings": "t.json"}, open(os.path.join(EXT, "broken", "manifest.json"), "w"))
json.dump({"tunings": [{"id": "x", "name": "X", "ratios": ["1/1"]}]}, open(os.path.join(EXT, "broken", "t.json"), "w"))
bad = 0


def check(label, ok, detail=""):
    global bad
    print("%-5s %s%s" % ("ok" if ok else "FAIL", label, "" if ok else "   %r" % (detail,)))
    bad += not ok


app = subprocess.Popen([APP + "/Contents/MacOS/objekat", "--headless", "--api", "--no-audio", "--no-recent", "--language=en",
                        "--diag-dir=" + os.path.join(WORK, "diag"), "--socket=" + SOCK],
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                       env=dict(os.environ, OBJ_SKIP_REAL_CARD="1", OBJEKAT_EXTENSIONS_DIR=EXT))
try:
    for _ in range(300):
        if os.path.exists(SOCK): break
        time.sleep(.1)
    S = ObjekatClient(SOCK).connect().send

    def listed(): return {s["name"]: s for s in S("extension.list")["scripts"]}
    def kept(): return S("extension.project")

    def saved(path):
        S("project.save_as", {"path": path})
        p = path
        if os.path.isdir(p): p = [os.path.join(p, f) for f in os.listdir(p) if f.endswith(".objekat.json")][0]
        text = open(p).read()
        return p, json.loads(text[text.index("{"):]).get("extensions") or {}

    l = listed()
    t = {x["id"]: x for x in l[NAME]["tunings"]}
    check("the extension brings three tunings", l[NAME]["available"] and list(t) == ["just", "harmonic", "pythagorean"], l[NAME])
    check("a true third, 14 cents under", t["just"]["degrees"][4]["ratio"] == "5/4" and abs(t["just"]["degrees"][4]["cents"] + 13.69) < 0.01, t["just"])
    check("a file that cannot be read: greyed, with the reason", not l["broken"]["available"] and "12 ratios" in str(l["broken"]), l["broken"])

    r = S("extension.tuning.set", {"script": NAME, "tuning": "just", "root": 2})
    check("chosen, on D", r == {"tuning": "just", "root": 2}, r)
    path, ext = saved(os.path.join(WORK, "one.objekat.json"))
    check("saved with the project", ext.get(NAME, {}).get("data") == {"tuning": "just", "root": 2}, ext)
    r = S("midi.pitch_grid")
    check("the grid shows its intervals, snapped", r == {"mode": "intervals", "snap": True, "just": None}, r)
    S("edit.undo")
    r = S("midi.pitch_grid")
    check("undone: the semitones", r["mode"] == "semitones", r)
    _, ext = saved(os.path.join(WORK, "two.objekat.json"))
    check("one undo takes it back", not ext.get(NAME, {}).get("data"), ext)
    for p, code in (({"script": NAME, "tuning": "nope"}, "not_found"), ({"script": NAME, "tuning": "just", "root": 12}, "bad_params")):
        try: S("extension.tuning.set", p); check("refused", False, p)
        except ObjekatError as e: check("refused: " + code, code in str(e) + str(getattr(e, "code", "")), str(e))

    shutil.move(os.path.join(EXT, NAME), os.path.join(WORK, "away"))
    S("extension.reload")
    S("project.open", {"path": path})
    _, ext = saved(os.path.join(WORK, "three.objekat.json"))
    check("extension absent: the project opens and keeps the choice", ext.get(NAME, {}).get("data") == {"tuning": "just", "root": 2}, ext)
    shutil.move(os.path.join(WORK, "away"), os.path.join(EXT, NAME))
    S("extension.reload")
    r = S("extension.tuning.set", {"script": NAME, "tuning": "harmonic"})
    check("back: another one replaces it", r == {"tuning": "harmonic", "root": 0}, r)
    r = S("extension.tuning.set", {})
    _, ext = saved(os.path.join(WORK, "four.objekat.json"))
    check("none: nothing is left in the project", r == {"tuning": None, "root": None} and not ext.get(NAME, {}).get("data"), (r, ext))

    def grid(path):
        S("project.save_as", {"path": path})
        text = open(path).read()
        return json.loads(text[text.index("{"):]).get("pitchGrid")

    S("extension.tuning.set", {"script": NAME, "tuning": "just", "root": 2})
    r = S("midi.pitch_grid", {"mode": "frequencies", "snap": False})
    check("frequencies, free", r == {"mode": "frequencies", "snap": False, "just": None}, r)
    path = os.path.join(WORK, "grid.objekat.json")
    check("saved with the project", grid(path) == {"mode": "frequencies", "snap": False}, grid(path))
    check("the tuning is kept meanwhile", S("midi.pitch_grid", {"mode": "intervals"})["mode"] == "intervals")
    S("midi.pitch_grid", {"mode": "frequencies"}); S("project.save_as", {"path": path})
    S("extension.tuning.set", {}); S("project.new")
    r = S("midi.pitch_grid")
    check("a new project: semitones, snapped", r == {"mode": "semitones", "snap": True, "just": None}, r)
    check("... and writes nothing", grid(os.path.join(WORK, "none.objekat.json")) is None)
    for p, code in (({"mode": "intervals"}, "invalid_state"), ({"mode": "x"}, "bad_params"), ({"just": "9/8"}, "not_found")):
        try: S("midi.pitch_grid", p); check("refused", False, p)
        except ObjekatError as e: check("refused: " + code, code in str(e) + str(getattr(e, "code", "")), str(e))
    S("project.open", {"path": path})
    r = S("midi.pitch_grid")
    check("reopened as it was", r == {"mode": "frequencies", "snap": False, "just": None}, r)
    d = json.loads(open(path).read()[open(path).read().index("{"):]); d["pitchGrid"] = {"mode": "later"}
    json.dump(d, open(path, "w")); S("project.new"); S("project.open", {"path": path})
    r = S("midi.pitch_grid")
    check("a mode of a later build: opened all the same", r == {"mode": "intervals", "snap": True, "just": None}, r)
    i = {x["ratio"]: x for x in listed()[NAME]["intervals"]}
    check("the extension brings eight intervals", len(i) == 8 and i["3/2"]["name"] == "Fifth" and abs(i["3/2"]["semitones"] - 7.01955) < 0.001, i)
    r = S("midi.pitch_grid", {"just": "3/2"})
    check("the fifth alone", r["just"] == "3/2", r)
    check("saved", grid(path).get("just") == "3/2", grid(path))
    S("project.new")
    check("a new project has none", S("midi.pitch_grid")["just"] is None)
    S("project.open", {"path": path})
    check("reopened with it", S("midi.pitch_grid")["just"] == "3/2")
    shutil.move(os.path.join(EXT, NAME), os.path.join(WORK, "away")); S("extension.reload")
    check("extension absent: none shown, the choice kept", S("midi.pitch_grid")["just"] is None and grid(path).get("just") == "3/2")
    shutil.move(os.path.join(WORK, "away"), os.path.join(EXT, NAME)); S("extension.reload")
    check("back with the extension", S("midi.pitch_grid")["just"] == "3/2")
    check("none", S("midi.pitch_grid", {"just": "none"})["just"] is None)
finally:
    app.terminate(); app.wait(20)
print("%d FAIL   (%s)" % (bad, WORK))
sys.exit(1 if bad else 0)
