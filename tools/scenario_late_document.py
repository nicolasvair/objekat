#!/usr/bin/env python3
"""A gesture that takes a plugin away while the engine still translates the document of the gesture BEFORE: the copy, the paste,
the undo and the move that follow must keep the settings of the plugin, never the ones it is born with (2026-12-24).

    objekat --headless --api --no-recent --virtual-audio --socket=/tmp/ld.sock
    scenario_late_document.py /tmp/ld.sock [rounds]
"""
import math, os, sys, tempfile, time
HERE = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient, ObjekatError
from bridge_scenario_common import SR, _write24
ROUNDS = int(sys.argv[2]) if len(sys.argv) > 2 else 12
TMP = tempfile.mkdtemp(prefix="latedoc_"); SRC = os.path.join(TMP, "tone.wav"); fails = []; total = 0
_write24(SRC, [0.3 * math.sin(2 * math.pi * 440 * i / SR) for i in range(SR * 4)])
LPF = {"identifier": "aufx,lpas,appl", "format": "AudioUnit"}; ASK = SET = 0.2
def check(name, ok, detail=""):
    global total; total += 1; fails.append(name) if not ok else None; print("%s  %s   %s" % ("ok  " if ok else "FAIL", name, detail))
with ObjekatClient(sys.argv[1]) as c:
    c.send("app.set_dialog_policy", {"policy": "assume_yes"}); c.send("project.new")
    c.send("audio.virtual.set_input", {"channel": 0, "signal": "sine", "frequency": 440, "amplitude": 0.5}); c.send("input.enable")
    known = next(p for p in c.send("plugin.list_available")["plugins"] if "lpas" in p["identifier"] and p["format"] == "AudioUnit"); LPF = {"identifier": known["identifier"], "format": "AudioUnit"}
    idle = lambda: c.send("wait_idle", {"timeout_ms": 60000})
    def cutoff(pid):                       # by its id: its name is in the language of the Mac
        for p in c.send("plugin.get_params", {"plugin": pid}).get("params", []):
            if p["param_id"] == "0": return p["index"], p["value"]
        return None, -1.0
    def settle(pid, want=None):
        v = -1.0
        for _ in range(40):
            try: v = cutoff(pid)[1]
            except ObjekatError: v = -1.0
            if v >= 0 and (want is None or abs(v - want) < .01): return v
            time.sleep(.1)
        return v
    def leaves(l): return [i for p in l for i in (leaves(p["plugins"]) if p.get("is_fx_block") else [p["id"]])]      # a copied object keeps its FX in a block
    plugs = lambda host: leaves(c.send("plugin.list", {"host": host})["plugins"])
    # Something for the document to be long about: what is asked just before the gesture is still under way when it lands.
    ballast = [c.send("object.add", {"path": SRC, "lane": 40 + i % 20, "start": 5.0 * (i // 20)})["id"] for i in range(160)]; idle()
    beat = [0]
    def stir(round):
        beat[0] += 1; c.send("object.move", {"id": ballast[beat[0] % 160], "lane": 70 + beat[0] % 7}); time.sleep((round % 6) * .008)
    def lead(lane):
        o = c.send("object.add", {"path": SRC, "lane": lane, "start": 0.0})["id"]; p = c.send("plugin.add", {"host": o, **LPF})["plugin"]["id"]; settle(p)
        c.send("plugin.set_param", {"plugin": p, "index": cutoff(p)[0], "value": ASK}); settle(p, SET); time.sleep(.6); return o, p
    def rounds(name, one):
        got = [one(r) for r in range(ROUNDS)]; bad = [round(v, 3) for v in got if abs(v - SET) > .01]
        check("%s keeps the settings, %d times" % (name, ROUNDS), not bad, "wrong: %s" % bad if bad else "")

    host = c.send("input.host", {"first": 0})["host_id"]; ip = c.send("plugin.add", {"host": host, **LPF})["plugin"]["id"]; settle(ip)
    c.send("plugin.set_param", {"plugin": ip, "index": cutoff(ip)[0], "value": ASK}); settle(ip, SET); time.sleep(.6)
    # What the engine reads back of it (Tracktion's own scale is not the AudioUnit's): the copies are held to that, not to what was asked.
    SET = cutoff(lead(3)[1])[1]; time.sleep(.3)
    probe = c.send("object.add", {"path": SRC, "lane": 3, "start": 6.0})["id"]; fresh = settle(c.send("plugin.add", {"host": probe, **LPF})["plugin"]["id"])
    check("the setting is not the one it is born with", abs(fresh - SET) > .05, "%.3f, born %.3f" % (SET, fresh))
    def from_input(r):
        c.send("input.host", {"first": 0}); settle(ip, SET); time.sleep(.2); stir(r); c.send("input.host", {"first": 0, "open": False}); time.sleep((r % 4) * .01)
        g = c.send("rec.drop", {"first": 0, "count": 1, "lane": 8, "time": 1})["group"]; v = settle(plugs(g)[0], SET); c.send("edit.undo", {}); idle(); return v
    rounds("a zone dropped from an input just closed", from_input)

    def removed(r):
        o, p = lead(2); stir(r); c.send("object.remove", {"ids": [o]}); time.sleep((r % 4) * .01); c.send("edit.undo", {}); v = settle(p, SET); c.send("object.remove", {"ids": [o]}); idle(); return v
    rounds("deleting an object then undoing", removed)
    def cut(r):
        o, p = lead(2); before = {x["id"] for x in c.send("object.list")["objects"]}; c.send("selection.set", {"ids": [o]}); stir(r); c.send("edit.cut", {}); time.sleep((r % 4) * .01); c.send("edit.paste", {})
        new = [x["id"] for x in c.send("object.list")["objects"] if x["id"] not in before]; v = settle(plugs(new[0])[0], SET) if new else -1.0
        c.send("object.remove", {"ids": new or [o]}); idle(); return v
    rounds("cut and paste", cut)
    def twice(r):
        o, p = lead(2); stir(r); new = c.send("object.duplicate", {"ids": [o]})["ids"]; v = min(settle(plugs(new[0])[0], SET), settle(p, SET)); c.send("object.remove", {"ids": [o] + new}); idle(); return v
    rounds("a duplicate", twice)
    def split(r):
        o, p = lead(2); before = {x["id"] for x in c.send("object.list")["objects"]}; stir(r); c.send("object.split_at", {"seconds": 2.0, "ids": [o]})
        all_ = [x["id"] for x in c.send("object.list")["objects"] if x["id"] not in before] + [o]; vs = [settle(k, SET) for x in all_ for k in plugs(x)]; c.send("object.remove", {"ids": all_}); idle()
        return max(vs, key=lambda v: abs(v - SET)) if len(vs) == 2 else -1.0
    rounds("both halves of a cut", split)
    def moved(r):
        o, p = lead(2); t = c.send("object.add", {"path": SRC, "lane": 4, "start": 0.0})["id"]; stir(r); q = c.send("plugin.move", {"from": o, "plugin": p, "to": t})["plugins"][0]; v = settle(q, SET); c.send("object.remove", {"ids": [o, t]}); idle(); return v
    rounds("a plugin moved to another object", moved)
print("\n%d checks, %d failed" % (total, len(fails))); sys.exit(1 if fails else 0)
