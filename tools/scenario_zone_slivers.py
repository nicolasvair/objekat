#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Zone slivers (the 18 December 2026 "stacked kicks") — a scenario that ASSERTS.

    objekat.app/Contents/MacOS/objekat --headless --api --no-audio --no-recent --socket=/tmp/o.sock
    ./scenario_zone_slivers.py /tmp/o.sock [repro_project.objekat]

Kicks on a 113 BPM grid, a zone of ONE beat over the first, ⌘D repeated: the zone's bounds land a
few ulp off the neighbours' edges, and nothing may come of it — no clip under 1 ms, the engine's
length equal to the model's, and once the copies are deleted nothing left where they were.
Same at the root and inside an open group, then for the ⌥ zone drag and the zone delete.
Optional: a project holding 0-length clips (the user's) — the engine must create none of them.
"""
import math, os, struct, sys, tempfile, wave
HERE = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient, ObjekatError

SOCK = sys.argv[1]; REPRO = sys.argv[2] if len(sys.argv) > 2 else None
fails = []
def check(label, ok, detail=""):
    print(("ok    " if ok else "FAIL  ") + label + ("" if ok else "  " + detail))
    if not ok: fails.append(label)

ROOT = tempfile.mkdtemp(prefix="slivers_")
def tone(name, secs, f):
    p = os.path.join(ROOT, name)
    with wave.open(p, "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(44100)
        w.writeframes(b"".join(struct.pack("<h", int(8000 * math.sin(2 * math.pi * f * n / 44100)))
                               for n in range(int(44100 * secs))))
    return p
KICK = tone("kick.wav", 0.2528125, 60)   # the user's kick length
ALT  = tone("alt.wav", 0.2528125, 90)    # the « consolidated » first kick, same length
BEAT = 60 / 113
FLOOR = 1e-3

with ObjekatClient(SOCK) as c:
    def cmd(n, **p): return c.send(n, p or None)
    def clips():
        return [o for o in cmd("object.list")["objects"] if o.get("kind") == "clip"]
    def engine():
        cmd("wait_idle", timeout_ms=5000)
        try: return {e["id"]: e["end"] - e["start"] for e in cmd("debug.engine_layout")["entries"]}
        except ObjekatError as e:
            if "unknown command" not in str(e): raise
            return None

    def assert_clean(tag):
        cs = clips(); eng = engine()
        tiny = [o for o in cs if o["duration"] < FLOOR]
        check(tag + ": no clip under 1 ms", not tiny, str([(o["start"], o["duration"]) for o in tiny]))
        if eng is None: print("not checked  " + tag + ": engine length (this app has no engine yet)"); return cs
        bad = [(o["start"], o["duration"], eng.get(o["id"])) for o in cs
               if eng.get(o["id"]) is not None and abs(eng[o["id"]] - o["duration"]) > 1e-4]
        check(tag + ": engine length = model length", not bad, str(bad))
        return cs

    def kicks(in_group):
        cmd("project.new"); cmd("project.set_tempo", bpm=113)
        t = 0.0; ids = []
        for k in range(8):       # positions accumulated like successive ⌥-copies → float noise
            ids.append(cmd("object.add", path=(ALT if k == 0 else KICK), lane=0, start=t)["id"]); t += BEAT
        if in_group:
            cmd("group.create", ids=ids)
            gid = [o for o in cmd("object.list")["objects"] if o.get("kind") == "group"][0]["id"]
            cmd("group.expand", id=gid, expanded=True)
        cmd("wait_idle", timeout_ms=5000)
        return 1 if in_group else 0      # the kicks' display row

    for in_group in (False, True):
        where = "group" if in_group else "root"
        row = kicks(in_group)
        cmd("timesel.set", start=0.0, end=BEAT, lanes=[row])
        for _ in range(7): cmd("object.duplicate")
        cs = assert_clean("⌘D×7 " + where)
        n_alt = sum(1 for o in cs if "alt.wav" in str(o.get("path", o)))
        cmd("timesel.clear")
        alts = [o["id"] for o in cs if "alt" in (o.get("name") or "")]
        if alts:
            cmd("object.remove", ids=alts)
            left = [o for o in clips() if 0 < o["start"] < 8 * BEAT - 1e-6]
            check("⌘D×7 " + where + ": nothing left under the deleted copies", not left,
                  str([(o["start"], o["duration"]) for o in left]))
        else:
            check("⌘D×7 " + where + ": copies found by name", False, str([o.get("name") for o in cs]))

    # ⌥ zone drag from an off-grid start (the zone itself drifting by a few ulp)
    row = kicks(False)
    lo = BEAT * 3; hi = lo + BEAT
    for k in range(1, 4):
        cmd("timesel.set", start=lo, end=hi, lanes=[row])
        cmd("debug.timesel_translate", dt=k * BEAT, alt=True)
    assert_clean("⌥ zone drag")

    # zone delete with bounds a few ulp off the edges
    row = kicks(False)
    cmd("timesel.set", start=BEAT * 2 + 3e-16, end=BEAT * 4 - 3e-16, lanes=[row])
    cmd("timesel.delete")
    assert_clean("zone delete")

    if REPRO:
        cmd("project.open", path=REPRO); cmd("wait_idle", timeout_ms=20000)
        eng = engine()
        # The repro file's clips of 0 s: the engine must have created none of them.
        import json
        d = json.load(open(REPRO))
        zeros = []
        def walk(lst):
            for o in lst:
                k = o["kind"]
                if k["type"] == "group": walk(k["children"])
                elif o["duration"] == 0: zeros.append(o["id"])
        walk(d["items"])
        heard = [i for i in zeros if eng.get(i, 0) > 1e-6]
        check("repro file: %d zero-length clips, none heard" % len(zeros), zeros and not heard, str(heard))

print("\n%d failure(s)" % len(fails)); sys.exit(1 if fails else 0)
