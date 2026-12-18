#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""⌘G on a time selection over groups that hold groups — a scenario that ASSERTS.

    objekat.app/Contents/MacOS/objekat --headless --api --no-audio --no-recent --socket=/tmp/o.sock
    ./scenario_group_zone_nested.py /tmp/o.sock        (DEBUG build: debug.engine_layout)

B holds a clip and the group A (two clips). A zone over B's row crashed the app when it cut B
(18 December 2026): the group taken in left the engine without its descendants. Every case checks
that the app answers, that the new group holds exactly the zone's material, that the engine's tree
is the model's, then undo (the state before, whole) and redo.
The zone is laid over B's row (top level) or inside B open (the sub-group path).
Exit: 0 if every assertion passes, 1 otherwise.
"""
import math, os, struct, sys, tempfile, wave
HERE = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient

if len(sys.argv) != 2:
    print(__doc__); sys.exit(2)
fails, count = [], 0
def check(label, ok, detail=""):
    global count
    count += 1
    print(("ok    " if ok else "FAIL  ") + label + ("" if ok else "  " + str(detail)[:600]))
    if not ok: fails.append(label)

ROOT = tempfile.mkdtemp(prefix="gzn_")
SR = 48000
def ramp(name, secs, f):
    p = os.path.join(ROOT, name)
    with wave.open(p, "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(SR)
        w.writeframes(b"".join(struct.pack("<h", int(6000 * math.sin(2 * math.pi * f * n / SR)))
                               for n in range(int(SR * secs))))
    return p
TONES = [ramp("t%d.wav" % i, 4, f) for i, f in enumerate((110, 173, 251, 307))]

def kids(o): return o["kind"].get("children", []) if o["kind"]["type"] == "group" else []
def walk(items, parent=None):
    for o in items:
        yield o, parent
        yield from walk(kids(o), o["id"])
def end(o): return o["startTime"] + o["duration"]
R = lambda x: round(x, 4)

with ObjekatClient(sys.argv[1], timeout=120) as c:
    def cmd(n, **p): return c.send(n, p or None)
    def model():
        cmd("wait_idle", timeout_ms=15000)
        return cmd("project.get_state")["items"]
    def shape(items):
        """Everything that counts, ids included, whatever the order of siblings."""
        return sorted((o["id"], par or "", o["lane"], R(o["startTime"]), R(o["duration"])) for o, par in walk(items))
    def material(items, lo=-1e9, hi=1e9):
        """What is heard: (file, instant, length) of every clip through the windows of its groups."""
        out = []
        def go(o, a, b):
            s, e = max(a, o["startTime"]), min(b, end(o))
            if e - s < 1e-6: return
            if o["kind"]["type"] == "group":
                for k in kids(o): go(k, s, e)
            else:
                k = o["kind"]
                out.append((os.path.basename(k["filePath"]), R(s), R(e), R(o["startTime"] - k["sourceOffset"])))
        for o in items: go(o, lo, hi)
        return sorted(out)
    def joined(mat):
        """Pieces of the same file at the same phase that touch, put back together."""
        out = []
        for f, s, e, ph in sorted(mat, key=lambda m: (m[0], m[3], m[1])):
            if out and out[-1][0] == f and out[-1][3] == ph and abs(out[-1][2] - s) < 1e-3:
                out[-1] = (f, out[-1][1], e, ph)
            else: out.append((f, s, e, ph))
        return out
    def engine_errors(items):
        es = cmd("debug.engine_layout")["entries"]; by = {}
        bad = []
        for e in es:
            if not e["id"]: bad.append("unknown clip under %s" % e["parent"])
            elif e["id"] in by: bad.append("twice: " + e["id"][:8])
            by[e["id"]] = e
        ids = set()
        for o, par in walk(items):
            ids.add(o["id"]); e = by.get(o["id"])
            if e is None: bad.append("absent: " + o["id"][:8]); continue
            if (e["parent"] or None) != par: bad.append("parent of " + o["id"][:8])
            if abs(e["start"] - o["startTime"]) > 2e-3 or abs(e["end"] - end(o)) > 2e-3:
                bad.append("%s engine [%.3f,%.3f] model [%.3f,%.3f]"
                           % (o["id"][:8], e["start"], e["end"], o["startTime"], end(o)))
        return bad + ["ghost: " + i[:8] for i in by if i and i not in ids]
    serial = [0]
    def mix(a, b):
        serial[0] += 1; out = os.path.join(ROOT, "m%d.wav" % serial[0])
        r = cmd("export.run", format="wav", sample_rate=SR, bit_depth=16, dithering=False, start=a, end=b, path=out)
        res = cmd("job.wait", id=r["job_id"], timeout_ms=90000).get("result", {})
        assert res.get("phase") != "failed" and "error" not in res, res
        raw = open(out, "rb").read(); i = raw.index(b"data") + 8
        n = (len(raw) - i) // 4
        return [v for v, _ in struct.iter_unpack("<hh", raw[i:i + 4 * n])]

    def tree(deep=False):
        """B [0, 6.5]: a clip on lane 0, A [2, 6.5] (two clips) on lane 1. `deep`: A inside one more group."""
        cmd("project.new")
        add = lambda i, lane, t: cmd("object.add", path=TONES[i], lane=lane, start=t)["id"]
        clip, a1, a2 = add(0, 0, 0.0), add(1, 1, 2.0), add(2, 2, 2.5)
        a = cmd("group.create", ids=[a1, a2])["id"]
        inner = cmd("group.create", ids=[a])["id"] if deep else a
        return cmd("group.create", ids=[clip, inner])["id"], a

    def run(tag, t1, t2, rows, b_open=False, a_open=False, deep=False, audio=False):
        b, a = tree(deep)
        if b_open: cmd("group.expand", id=b, expanded=True)
        if a_open: cmd("group.expand", id=a, expanded=True)
        before = model(); base = cmd("object.get", id=b)["display_lane"]
        heard = mix(0, 7) if audio else None
        cmd("timesel.set", start=t1, end=t2, lanes=[base + r for r in rows])
        new = cmd("timesel.group")["id"]
        after = model()
        check(tag + ": the same material is heard", joined(material(after)) == joined(material(before)),
              (joined(material(before)), joined(material(after))))
        g = next(o for o, _ in walk(after) if o["id"] == new)
        check(tag + ": the new group spans the zone", (R(g["startTime"]), R(end(g))) == (R(t1), R(t2)))
        if 0 in rows:      # the whole of B was asked for: all the zone's material is in the new group
            check(tag + ": the new group holds all of the zone",
                  material([g]) == material(after, t1, t2), (material([g]), material(after, t1, t2)))
        check(tag + ": engine = model", not engine_errors(after), engine_errors(after))
        if audio:
            now = mix(0, 7)
            bad = [i for i, (x, y) in enumerate(zip(heard, now)) if abs(x - y) > 8
                   and min(abs(i / SR - t) for t in (t1, t2)) > 0.005]
            check(tag + ": the mix is the same", max(heard) > 3000 and len(now) == len(heard) and not bad,
                  (max(heard), len(bad), bad[:3]))
        cmd("edit.undo"); m = model()
        check(tag + ": one undo gives everything back", shape(m) == shape(before))
        check(tag + ": engine = model after undo", not engine_errors(m), engine_errors(m))
        cmd("edit.redo"); m = model()
        check(tag + ": redo", shape(m) == shape(after))
        check(tag + ": engine = model after redo", not engine_errors(m), engine_errors(m))

    # Top level: the zone takes B's row.
    run("root, cut both sides", 1, 5, [0], audio=True)
    run("root, cut inside A", 3, 5, [0])
    run("root, cut left only", 1, 7, [0])
    run("root, cut right only", 0, 5, [0])
    run("root, B whole", 0, 6.5, [0], audio=True)
    run("root, B and A open", 1, 5, [0, 1, 2, 3, 4], b_open=True, a_open=True)
    run("root, three levels", 3, 5, [0], deep=True, audio=True)
    # Inside B, open: the zone takes A.
    run("inside B, A whole", 1, 6.5, [2], b_open=True)
    run("inside B, A cut", 3, 5, [2], b_open=True, audio=True)
    run("inside B, A cut, A open", 3, 5, [2, 3, 4], b_open=True, a_open=True)
    run("inside B, clip and A cut", 3, 5, [1, 2], b_open=True)

print("\n%d/%d" % (count - len(fails), count))
print("ALL PASS" if not fails else "FAILED: " + "; ".join(fails))
sys.exit(1 if fails else 0)
