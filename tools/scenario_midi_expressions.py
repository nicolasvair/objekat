#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""The expressions of a MIDI clip (controllers, pitch bend, pressures): recorded, kept, edited, HEARD.

Headless, virtual card and virtual MIDI input, Apple's DLSMusicDevice; never a window. What is heard is measured on exports:
the pitch of a held A4 (440 Hz), a whole tone up when the bend is at its top.

  R  a recording keeps them (bend, CC 1, sustain, pressure, poly), the notes are as long as the keys were held
  L  through a loop: each take its window; an edge pulled out shows more; an edit detaches
  H  heard: bend, value in force after a trim / a cut / a start in the middle, rest at the clip's end, sustain, loop,
     duplicate, consolidation
  E  edited: set, select, copy, cut, paste, undo
  F  the file: format 56, reopened as it was

    ./scenario_midi_expressions.py /path/to/objekat.app      (Debug build: debug.transport_loop)

Exit: 0 if every assertion passes, 1 if one fails, 2 on bad usage.
"""
import json, os, subprocess, sys, tempfile, time

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient, ObjekatError

if len(sys.argv) != 2:
    print(__doc__)
    sys.exit(2)
BIN = os.path.join(sys.argv[1], "Contents", "MacOS", "objekat")
if not os.path.exists(BIN):
    print("not an app bundle: %s" % sys.argv[1])
    sys.exit(2)

ok = ko = 0
SR = 48000


def check(label, cond, detail=""):
    global ok, ko
    if cond:
        ok += 1
        print("  OK    %s" % label)
    else:
        ko += 1
        print("  FAIL  %s   %s" % (label, str(detail)[:600]))


tmp = tempfile.mkdtemp(prefix="objk-expr-")
sock = "/tmp/objk-expr-%d.sock" % os.getpid()
proc = subprocess.Popen([BIN, "--headless", "--api", "--no-recent", "--language=en", "--virtual-audio", "--virtual-midi",
                         "--socket=" + sock], stdout=subprocess.DEVNULL, stderr=open(os.path.join(tmp, "app.err"), "w"),
                        env=dict(os.environ, OBJ_SKIP_REAL_CARD="1"))
for _ in range(240):
    if os.path.exists(sock):
        break
    time.sleep(0.25)

near = lambda a, b, tol=0.06: abs(a - b) <= tol
count = [0]


def expr(c, i):
    return {e["kind"]: e["points"] for e in c.send("midi.expressions", {"id": i})["expressions"]}


def kids(c, g):
    return [o for o in c.send("object.list")["objects"] if o["parent"] == g]


def export(c, a, b):
    count[0] += 1
    path = os.path.join(tmp, "x%d.wav" % count[0])
    r = c.send("export.run", {"path": path, "format": "wav", "sample_rate": SR, "bit_depth": 24, "dithering": False, "start": a, "end": b})
    job = c.send("job.wait", {"id": r["job_id"], "timeout_ms": 120000})
    if job.get("result", {}).get("phase") == "failed":
        return np.zeros(int((b - a) * SR))
    raw = open(path, "rb").read()
    d = np.frombuffer(raw[raw.index(b"data") + 8:], dtype=np.uint8)
    d = d[:len(d) // 6 * 6].reshape(-1, 3).astype(np.int32)
    v = d[:, 0] | d[:, 1] << 8 | d[:, 2] << 16
    return np.where(v & 0x800000, v - 0x1000000, v).reshape(-1, 2)[:, 0] / 8388608.0


def hz(x, t, w=0.3):
    """The fundamental of an A4 bent or not, around `t` (s): the strongest bin between 350 and 600 Hz. 0 = silence."""
    s = x[int(t * SR):int((t + w) * SR)]
    if s.size == 0 or np.max(np.abs(s)) < 1e-4:
        return 0
    f = np.abs(np.fft.rfft(s * np.hanning(s.size), 1 << 18))
    k = np.arange(f.size) * SR / (1 << 18)
    band = (k > 350) & (k < 600)
    return float(k[band][np.argmax(f[band])])


A4, UP = 440.0, 493.88
is_a = lambda f: abs(f - A4) < 5
is_up = lambda f: abs(f - UP) < 5


try:
    with ObjekatClient(sock) as c:
        c.send("project.new")
        c.send("input.enable")
        P = os.path.join(tmp, "p", "p.objekat")
        saved = c.send("project.save_as", {"path": P})
        c.send("project.set_tempo", {"bpm": 120})
        spb = 60.0 / c.send("transport.state")["tempo"]
        vid = c.send("midi.virtual.status")["device_id"]
        dls = next(p for p in c.send("plugin.list_available", {"instruments_only": True})["plugins"] if p["name"] == "DLSMusicDevice")
        inst = {"identifier": dls["identifier"], "format": dls["format"]}

        def clip(start, end, lane, notes, lanes=()):
            m = c.send("midi.create_clip", {"start": start, "end": end, "lane": lane})["id"]
            for p, s, l in notes:
                c.send("midi.add_note", {"id": m, "pitch": p, "start_beat": s / spb, "length_beats": l / spb, "velocity": 110})
            for k, pts in lanes:
                c.send("midi.set_expression", {"id": m, "kind": k, "points": [[t / spb, v] for t, v in pts]})
            return m

        def wrap(ids):
            g = c.send("group.create", {"ids": ids})["id"]
            c.send("instrument.set", dict(inst, id=g))
            c.send("group.expand", {"id": g, "expanded": True})
            return g

        def zone(lane):
            c.send("timesel.set", {"start": 0, "end": 60, "lanes": [lane]})
            g = c.send("rec.drop", {"midi": vid, "lane": lane, "time": 30})["group"]
            c.send("timesel.clear")
            c.send("group.expand", {"id": g, "expanded": True})
            return g

        print("\n== R recorded")
        g = zone(0)
        c.send("rec.arm", {"group": g, "on": True})
        c.send("debug.transport_loop", {"enabled": False})
        c.send("transport.seek", {"seconds": 1.0})
        c.send("rec.start")
        time.sleep(0.3)
        ev = [{"kind": "cc", "note": 64, "velocity": 127, "delay_ms": 100}, {"kind": "on", "note": 60, "velocity": 90, "delay_ms": 200},
              {"kind": "off", "note": 60, "velocity": 0, "delay_ms": 400}, {"kind": "cc", "note": 64, "velocity": 0, "delay_ms": 900},
              {"kind": "cc", "note": 0, "velocity": 3, "delay_ms": 150}, {"kind": "cc", "note": 123, "velocity": 0, "delay_ms": 950},
              {"kind": "pressure", "note": 0, "velocity": 55, "delay_ms": 300}, {"kind": "poly", "note": 60, "velocity": 44, "delay_ms": 350},
              {"kind": "cc", "note": 1, "velocity": 20, "delay_ms": 500}, {"kind": "cc", "note": 1, "velocity": 20, "delay_ms": 560}]
        ev += [{"kind": "bend", "note": 0, "velocity": 8192 + 80 * i, "delay_ms": 400 + 2 * i} for i in range(101)]
        c.send("midi.virtual.send", {"events": ev})
        time.sleep(1.4)
        t = c.send("rec.stop")["last_takes"][0]
        e = expr(c, t["object"])
        check("the kinds sent, and only them (no bank, no channel mode)", sorted(e) == ["bend", "cc1", "cc64", "poly60", "pressure"], sorted(e))
        check("the note is as long as the key was held (0.2 s)", len(t["notes"]) == 1 and near(t["notes"][0]["length_beats"] * spb, 0.2, 0.04), t["notes"])
        check("the pedal beside it: down, then up 0.8 s later", [v for _, v in e["cc64"]] == [127, 0]
              and near((e["cc64"][1][0] - e["cc64"][0][0]) * spb, 0.8, 0.04), e["cc64"])
        n0 = t["notes"][0]["start_beat"]
        check("the pedal 0.1 s before the note, the pressure 0.1 s after", near((n0 - e["cc64"][0][0]) * spb, 0.1, 0.03)
              and near((e["pressure"][0][0] - n0) * spb, 0.1, 0.03) and e["pressure"][0][1] == 55 and e["poly60"][0][1] == 44, (n0, e["pressure"]))
        check("a repeated value is one point", [v for _, v in e["cc1"]] == [20], e["cc1"])
        b = e["bend"]
        check("101 messages in 0.2 s thinned to ~20, the last value exact", 12 <= len(b) <= 26 and b[-1][1] == 16192, (len(b), b[-1:]))
        check("... in order, climbing", b == sorted(b) and [v for _, v in b] == sorted(v for _, v in b))
        c.send("rec.arm", {"group": g, "on": False})

        print("\n== L through a loop")
        g2 = zone(20)
        c.send("rec.arm", {"group": g2, "on": True})
        c.send("debug.transport_loop", {"start": 1.0, "end": 2.0, "enabled": True})
        c.send("transport.seek", {"seconds": 1.0})
        c.send("rec.start")
        time.sleep(0.2)
        c.send("midi.virtual.send", {"events": [{"kind": "cc", "note": 1, "velocity": 10 + i, "delay_ms": 100 * i} for i in range(24)]})
        time.sleep(2.5)
        tk = sorted(c.send("rec.stop")["last_takes"], key=lambda t: t["pass"])
        c.send("debug.transport_loop", {"enabled": False})
        ex = [expr(c, t["object"])["cc1"] for t in tk]
        check("three passes, each its own second of it", len(tk) == 3 and all(0 <= p[0] * spb < 1.0 for x in ex for p in x), ex)
        check("a pass starts with the value in force", ex[1][0][0] == 0 and abs(ex[1][0][1] - ex[0][-1][1]) <= 1 and ex[2][0][0] == 0, ex)
        one = tk[1]["object"]
        c.send("object.trim", {"id": one, "start": 1.5, "duration": 0.5})
        check("edge pushed in: the value in force there", expr(c, one)["cc1"][0] == [0, [v for b_, v in ex[1] if b_ * spb <= 0.5 + 1e-6][-1]], (expr(c, one), ex[1]))
        c.send("object.trim", {"id": one, "start": 1.0, "duration": 1.0})
        check("edge pulled back: what it held", expr(c, one)["cc1"] == ex[1], (expr(c, one)["cc1"], ex[1]))
        doc = lambda: json.load(open(json_path))
        c.send("project.save")
        json_path = next(os.path.join(r, f) for r, _, fs in os.walk(os.path.join(tmp, "p")) for f in fs if f.endswith(".objekat") or f.endswith(".objekat.json"))
        d = doc()
        check("F format 56, the sequence carries the capture's", d["version"] == 56 and d["midiSequences"][0]["expressions"][0]["kind"] == "cc1",
              (d["version"], d.get("midiSequences")))
        c.send("midi.set_expression", {"id": one, "kind": "cc1", "points": [[0, 5]]})
        c.send("object.trim", {"id": one, "start": 1.0, "duration": 1.5})
        check("an edit detaches: pulling the edge shows no more", expr(c, one)["cc1"] == [[0, 5]], expr(c, one))
        for z in (g, g2):
            c.send("object.remove", {"ids": [z]})

        print("\n== H heard")
        held = [(69, 0.0, 2.9)]
        bend = [("bend", [(1.0, 16383)])]
        m = clip(0, 3, 0, held, bend)
        n = clip(4, 6, 0, [(69, 0.0, 1.5)])
        g = wrap([m, n])
        x = export(c, 0, 6)
        check("bent from the point on", is_a(hz(x, 0.4)) and is_up(hz(x, 1.5)), (hz(x, 0.4), hz(x, 1.5)))
        check("the next clip of the same instrument is not bent", is_a(hz(x, 4.4)), hz(x, 4.4))
        x = export(c, 1.6, 6)
        # The note is struck at 0: from 1.6 nothing retriggers it; the next clip proves the state is clean.
        check("an export from the middle: the next clip still in tune", is_a(hz(x, 2.8)), hz(x, 2.8))
        c.send("object.remove", {"ids": [g]})

        g = wrap([clip(0, 4, 0, [(69, 0.0, 0.8), (69, 2.0, 1.5)], bend)])
        m = kids(c, g)[0]["id"]
        x = export(c, 1.5, 4)
        check("a start in the middle: the value in force is sent", is_up(hz(x, 0.9)), hz(x, 0.9))
        c.send("object.trim", {"id": m, "start": 1.5, "duration": 2.5})
        check("trimmed past the point: kept behind the edge", [p[1] for p in expr(c, m)["bend"]] == [16383] and expr(c, m)["bend"][0][0] < 0, expr(c, m))
        check("... and still heard", is_up(hz(export(c, 0, 4), 2.4)))
        c.send("object.trim", {"id": m, "start": 0, "duration": 4})
        check("pulled back: where it was", near(expr(c, m)["bend"][0][0] * spb, 1.0, 1e-6), expr(c, m))
        c.send("object.split_at", {"ids": [m], "seconds": 1.8})
        two = sorted(kids(c, g), key=lambda k: k["start"])
        rb = expr(c, two[1]["id"])["bend"] if len(two) == 2 else []
        check("cut: each half keeps the point, masked behind the right one's edge", len(rb) == 1 and near(rb[0][0] * spb, -0.8, 1e-4) and rb[0][1] == 16383,
              [expr(c, k["id"]) for k in two])
        x = export(c, 0, 4)
        check("... heard on both sides", is_a(hz(x, 0.3)) and is_up(hz(x, 2.4)), (hz(x, 0.3), hz(x, 2.4)))
        c.send("group.heal", {"ids": [k["id"] for k in two]})
        one_ = kids(c, g)
        check("joined: one clip, the bend where it was", len(one_) == 1 and near(expr(c, one_[0]["id"])["bend"][0][0] * spb, 1.0, 1e-4)
              and len(expr(c, one_[0]["id"])["bend"]) == 1, [expr(c, k["id"]) for k in one_])
        x = export(c, 0, 4)
        check("... heard", is_a(hz(x, 0.3)) and is_up(hz(x, 2.4)), (hz(x, 0.3), hz(x, 2.4)))
        c.send("edit.undo")
        c.send("object.remove", {"ids": [two[0]["id"]]})
        c.send("object.trim", {"id": two[1]["id"], "start": 0, "duration": 4})
        check("the right half pulled back to 0: the bend where it was", near(expr(c, two[1]["id"])["bend"][0][0] * spb, 1.0, 1e-4), expr(c, two[1]["id"]))
        for _ in range(3):
            c.send("edit.undo")
        check("undo: one clip, its bend", len(kids(c, g)) == 1 and len(expr(c, kids(c, g)[0]["id"])["bend"]) == 1)
        check("... heard again", is_up(hz(export(c, 0, 4), 2.4)))
        c.send("object.remove", {"ids": [g]})

        g = wrap([clip(0, 4, 0, [(69, 0.0, 0.3)], [("cc64", [(0.1, 127), (2.0, 0)])])])
        x = export(c, 0, 4)
        lv = lambda a: float(np.sqrt(np.mean(x[int(a * SR):int((a + 0.2) * SR)] ** 2)))
        check("the pedal holds the note until it comes up", lv(1.5) > 1e-3 and lv(3.0) < lv(1.5) / 10, (lv(1.5), lv(3.0)))
        c.send("object.remove", {"ids": [g]})

        g = wrap([clip(0, 1, 0, [(69, 0.0, 0.45), (69, 0.5, 0.4)], [("bend", [(0.48, 16383)])])])
        m = kids(c, g)[0]["id"]
        c.send("object.set_loop", {"id": m, "enabled": True})
        c.send("object.set_duration", {"id": g, "duration": 3.0})
        c.send("object.set_duration", {"id": m, "duration": 3.0})
        x = export(c, 0, 4)
        f = [hz(x, t_, 0.25) for t_ in (0.1, 0.6, 1.1, 1.6, 2.1, 2.6)]
        check("a looping clip: each turn starts in tune, then bends", all(is_a(f[i]) for i in (0, 2, 4)) and all(is_up(f[i]) for i in (1, 3, 5)), f)
        c.send("object.trim", {"id": m, "start": 0.25, "duration": 2.75})
        x = export(c, 0, 4)
        f = [hz(x, t_, 0.25) for t_ in (0.6, 1.1, 1.6, 2.1, 2.6)]
        check("its head trimmed: notes and bends stay on the pattern", all(is_up(f[i]) for i in (0, 2, 4)) and all(is_a(f[i]) for i in (1, 3)), f)
        c.send("object.set_loop", {"id": m, "enabled": False})
        c.send("object.remove", {"ids": [g]})

        m = clip(0, 3, 0, held, bend)
        c.send("instrument.set", dict(inst, id=m))
        x = export(c, 0, 3)
        check("a clip with its own instrument", is_a(hz(x, 0.4)) and is_up(hz(x, 1.5)), (hz(x, 0.4), hz(x, 1.5)))
        c.send("selection.set", {"ids": [m]})
        c.send("edit.copy")
        c.send("transport.seek", {"seconds": 5})
        c.send("edit.paste")
        cp = [o for o in c.send("object.list")["objects"] if o["id"] != m and near(o["start"], 5, 0.1)]
        check("copied: its own expressions", len(cp) == 1 and expr(c, cp[0]["id"]) == expr(c, m), cp)
        r = c.send("consolidate.make", {"id": m})
        if r.get("job_id"):
            c.send("job.wait", {"id": r["job_id"], "timeout_ms": 120000})
        x = export(c, 0, 3)
        check("consolidated: the same bend", is_a(hz(x, 0.4)) and is_up(hz(x, 1.5)), (hz(x, 0.4), hz(x, 1.5)))

        print("\n== E edited")
        m = clip(10, 14, 5, [(60, 0, 1)], [("cc1", [(0.0, 10), (1.0, 50), (1.5, 90), (3.0, 20)])])
        c.send("midi.piano_roll", {"id": m, "open": True})
        check("the roll shows what the clip holds", c.send("midi.expressions", {"id": m})["shown"] == "cc1")
        c.send("midi.select_expression", {"id": m, "kind": "cc1", "from": 1.0 / spb, "to": 2.0 / spb})
        check("⌘C goes to it", c.send("edit.copy")["branch"] == "midi_notes")
        c.send("transport.seek", {"seconds": 12.0})
        c.send("edit.paste")
        pts = expr(c, m)["cc1"]
        check("⌘V at the caret", [[round(b_ * spb, 3), v] for b_, v in pts] == [[0, 10], [1, 50], [1.5, 90], [2, 50], [2.5, 90]], pts)
        check("the notes have not moved", len(c.send("midi.list_notes", {"id": m})["notes"]) == 1)
        c.send("edit.undo")
        check("one undo", [v for _, v in expr(c, m)["cc1"]] == [10, 50, 90, 20], expr(c, m))
        c.send("midi.select_expression", {"id": m, "kind": "cc1", "from": 0.9 / spb, "to": 1.6 / spb})
        c.send("edit.cut")
        check("⌘X takes the passage", [v for _, v in expr(c, m)["cc1"]] == [10, 20], expr(c, m))
        c.send("midi.select_expression", {"id": m, "kind": "bend", "from": 0, "to": 1})
        c.send("transport.seek", {"seconds": 10.0})
        c.send("edit.paste")
        check("pasted into another kind: scaled to it", max(v for _, v in expr(c, m)["bend"]) == round(90 / 127 * 16383), expr(c, m).get("bend"))
        c.send("midi.set_expression", {"id": m, "kind": "bend", "points": []})
        check("an emptied expression is gone", "bend" not in expr(c, m))
        for bad in ({"kind": "cc200", "points": []}, {"kind": "bend", "points": [[1]]}):
            try:
                c.send("midi.set_expression", dict(bad, id=m))
                check("refused: %s" % bad, False)
            except ObjekatError:
                check("refused: %s" % bad, True)

        print("\n== F the file")
        before = expr(c, m)
        c.send("project.save")
        c.send("project.open", {"path": json_path})
        check("reopened: the same points", expr(c, m) == before, (expr(c, m), before))
finally:
    proc.terminate()
    try:
        proc.wait(10)
    except subprocess.TimeoutExpired:
        proc.kill()

print("\n%d OK, %d FAIL   (%s)" % (ok, ko, tmp))
sys.exit(1 if ko else 0)
