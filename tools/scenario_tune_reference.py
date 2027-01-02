#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""« Tune… »: the extension just-intervals tunes the reference by springs, from its panel (docs/spec/modele/midi.md, M-MID-45;
interface/midi.md, I-MID-42). The calculation alone is `scripts/just-intervals/test_tune.py`. The panel is not seen here.

    ./scenario_tune_reference.py /path/to/objekat.app
Launches its own instance, with a folder of extensions of its own. Exit: 0 if every assertion passes, 1 otherwise.
"""
import json, math, os, shutil, subprocess, sys, tempfile, time
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient, ObjekatError

if len(sys.argv) < 2:
    print(__doc__); sys.exit(2)
APP, WORK = os.path.abspath(sys.argv[1]), tempfile.mkdtemp(prefix="objk_springs_")
EXT, SOCK, NAME = os.path.join(WORK, "ext"), "/tmp/objk-springs-%d.sock" % os.getpid(), "just-intervals"
os.makedirs(EXT)
shutil.copytree(os.path.join(HERE, "scripts", NAME), os.path.join(EXT, NAME))
bad = 0


def check(label, ok, detail=""):
    global bad
    print("%-5s %s%s" % ("ok" if ok else "FAIL", label, "" if ok else "   %r" % (detail,)))
    bad += not ok


cents = lambda n, d: 1200 * math.log2(n / d)
near = lambda a, b, tol=0.7: abs(a - b) <= tol
app = subprocess.Popen([APP + "/Contents/MacOS/objekat", "--headless", "--api", "--no-audio", "--no-recent", "--language=en",
                        "--diag-dir=" + os.path.join(WORK, "diag"), "--socket=" + SOCK],
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                       env=dict(os.environ, OBJ_SKIP_REAL_CARD="1", OBJEKAT_EXTENSIONS_DIR=EXT))
try:
    for _ in range(300):
        if os.path.exists(SOCK): break
        time.sleep(.1)
    S = ObjekatClient(SOCK).connect().send

    def until(what, seconds=10):
        end = time.time() + seconds
        while time.time() < end:
            r = what()
            if r: return r
            time.sleep(.05)
        return what()

    def refused(cmd, p):
        try: S(cmd, p); return ""
        except ObjekatError as e: return str(getattr(e, "code", "")) + str(e)

    S("project.new")
    S("project.set_tempo", {"bpm": 60})
    def clip(start, lane, pitches, length=2.0):
        m = S("midi.create_clip", {"start": start, "end": start + length, "lane": lane})["id"]
        ids = [S("midi.add_note", {"id": m, "pitch": p, "start_beat": 0, "length_beats": length, "velocity": 100})["note"]["id"] for p in pitches]
        S("midi.set_mpe", {"id": m, "enabled": True})
        return m, ids

    raw = lambda m: {n["id"]: (n["pitch"], n.get("bend")) for n in S("midi.list_notes", {"id": m})["notes"]}
    def height(m):
        return {n["id"]: 100 * (n["pitch"] + (n["bend"][0][1] if n.get("bend") else 0)) for n in S("midi.list_notes", {"id": m})["notes"]}
    seen = set()
    def tune(m):
        check("started", until(lambda: not refused("extension.tune", {"id": m})))      # the program before it may still be leaving
        p = until(lambda: next((x for x in S("extension.panel.list")["panels"] if x["state"] == "open" and x["panel_id"] not in seen), None))
        seen.add(p["panel_id"])
        until(lambda: S("extension.panel.get", {"panel_id": p["panel_id"]})["status"])
        return p["panel_id"]
    def hand(panel, values=None, press=None):
        S("extension.panel.input", dict({"panel_id": panel}, **dict({"values": values} if values else {}, **({"press": press} if press else {}))))

    m, (c, e, g, b) = clip(0, 0, [60, 64, 67, 70])
    other, _ = clip(0, 1, [72])
    S("midi.set_note_curve", {"id": m, "note_id": e, "kind": "bend", "points": [[0, 0], [1, 0], [1.5, 1]]})
    l = {x["name"]: x for x in S("extension.list")["scripts"]}[NAME]
    check("the extension tunes, and shows nothing in the menus of the extensions", l["tuner"] and l["available"] and not l["entries"] and len(l["tunings"]) == 3, l)
    check("refused: not the reference", "invalid_state" in refused("extension.tune", {"id": m}))
    S("midi.set_tuning_role", {"id": m, "role": "reference"})
    S("midi.set_tuning_role", {"id": other, "role": "follows"})
    r = S("midi.reference_notes")["notes"]
    check("the notes of the reference", len(r) == 4 and all(n["clip"] == m and n["start"] == 0 and n["end"] == 2 for n in r), r)
    before = raw(m)

    print("== under the hand")
    p = tune(m)
    h = until(lambda: (lambda x: x if raw(m) != before else None)(height(m)))
    check("open: a true fifth already", h and near(h[g] - h[c], cents(3, 2), 8), h)
    hand(p, {"held": 0, "purity": 100, "seventh": "natural"})
    ok = lambda: (lambda h: near(h[e] - h[c], cents(5, 4)) and near(h[g] - h[c], cents(3, 2)) and near(h[b] - h[c], cents(7, 4)))(height(m))
    check("natural seventh: 4 5 6 7", until(ok), height(m))
    n = next(n for n in S("midi.list_notes", {"id": m})["notes"] if n["id"] == e)
    check("the curve keeps its shape", len(n["bend"]) == 3 and near(n["bend"][2][1] - n["bend"][0][1], 1, 1e-3), n)
    f = S("midi.list_notes", {"id": other})["notes"][0]
    check("the clip that follows goes with it", near(100 * f["tuning_lift"], height(m)[c] - 6000), f)
    check("one at a time", "under way" in refused("extension.tune", {"id": m}))
    tuned = raw(m)
    hand(p, {"on": False})
    check("switched off: the notes as they were", until(lambda: raw(m) == before), raw(m))
    f = S("midi.list_notes", {"id": other})["notes"][0]
    check("... and the clip that follows too", near(100 * f.get("tuning_lift", 0), 0, .01), f)
    hand(p, {"held": 20}); hand(p, {"held": 0}); time.sleep(.3)
    check("a setting moved meanwhile is not heard", raw(m) == before, raw(m))
    hand(p, {"on": True})
    check("switched on: tuned again, the panel never closed", until(ok) and S("extension.panel.get", {"panel_id": p})["state"] == "open", (tuned, raw(m)))
    hand(p, {"purity": 0})
    check("no purity: the piano", until(lambda: near(height(m)[b], 7000, .01) and near(height(m)[e], 6400, .01)), height(m))
    hand(p, press="cancel")
    check("cancelled: everything as it was", until(lambda: raw(m) == before), raw(m))
    refused("edit.redo", {})
    check("... and nothing to redo", raw(m) == before, raw(m))

    print("== kept, undone, done again")
    p = tune(m)
    hand(p, {"held": 0, "seventh": "natural"})
    until(ok)
    hand(p, {"on": False}); until(lambda: raw(m) == before)
    hand(p, {"purity": 90}); hand(p, {"purity": 100}); hand(p, press="validate")
    check("validated while off: the tuning stays, with the last values", until(ok), height(m))
    kept = raw(m)
    p = tune(m)
    check("it opens on, whatever it was left at", S("extension.panel.get", {"panel_id": p})["values"]["on"] is True)
    check("its values are remembered, and again adds nothing up", until(ok) and all(near(100 * kept[k][0] + 100 * kept[k][1][0][1], v, .01) for k, v in height(m).items()), height(m))
    hand(p, press="cancel")
    S("edit.undo")
    check("one undo for all of it", raw(m) == before, raw(m))
    S("edit.redo")
    check("redone", ok(), height(m))
    S("edit.undo")

    print("== what is picked")
    S("midi.select_notes", {"id": m, "note_ids": [e]})
    p = tune(m)
    check("one note picked: it alone moves", until(lambda: raw(m)[e] != before[e]) and all(raw(m)[k] == before[k] for k in (c, g, b)), raw(m))
    app_pid = subprocess.run(["pgrep", "-f", os.path.join(EXT, NAME, "tune.py")], capture_output=True, text=True).stdout.split()
    check("its program found", len(app_pid) == 1, app_pid)
    subprocess.run(["kill"] + app_pid)
    check("its program dead: everything as it was", until(lambda: raw(m) == before), raw(m))
    S("midi.select_notes", {"id": m, "note_ids": []})

    print("== the document leaves")
    first = next(t["id"] for t in S("tab.list")["tabs"] if t.get("active", t.get("is_active")))
    p = tune(m)
    until(lambda: raw(m) != before)
    S("tab.new")
    S("tab.select", {"id": first})
    check("another tab: given back", raw(m) == before, raw(m))
    r = S("midi.tune_notes", {"id": m, "heights": {b: 69.69}})
    check("by hand, no panel: one undo", raw(m)[b][0] == 70 and near(height(m)[b], 6969, .01), raw(m))
    S("edit.undo")
    check("undone", raw(m) == before)
    check("refused: a note of another clip, a panel that is gone", "not_found" in refused("midi.tune_notes", {"id": other, "heights": {b: 60}})
          and "invalid_state" in refused("midi.tune_notes", {"id": m, "heights": {b: 60}, "panel_id": p}))
finally:
    app.terminate(); app.wait(10)
    shutil.rmtree(WORK, ignore_errors=True)
print("%d FAIL" % bad)
sys.exit(1 if bad else 0)
