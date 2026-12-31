#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""MPE: the notes of a clip play their own curves (M-MID-31 to 34). HEARD: the tones of an export.

Headless, virtual card, Apple's DLSMusicDevice; never a window. F#4 (370 Hz) holds while A4 (440) is bent a tone up (494).
The synth's own reverb keeps the pitch it has just left for half a second: nothing is measured closer than that to a bend.

  A  one note bends, the other holds; the box off: the curves are kept, silent
  B  a ramp, its curvature, a step; pressure and timbre leave the pitch alone
  C  two clips on ONE instrument: each keeps its own bends; 17 notes at once leave nothing hanging
  D  started in the middle, trimmed, cut, joined, looped, duplicated, consolidated
  E  edges mask a curve, the frame stretches it; undo; the file (format 60) reopened; refusals; live playing survives edits

  F  points selected, copied onto other notes, cut; a note takes the number nearest to where it starts, the pitch heard stays (M-MID-38)
  G  recorded from a controller: recognised, each note with its curves, then heard; through a loop; a plain keyboard stays plain

    ./scenario_mpe.py /path/to/objekat.app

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


tmp = tempfile.mkdtemp(prefix="objk-mpe-")
sock = "/tmp/objk-mpe-%d.sock" % os.getpid()
proc = subprocess.Popen([BIN, "--headless", "--api", "--no-recent", "--language=en", "--virtual-audio", "--virtual-midi",
                         "--socket=" + sock], stdout=subprocess.DEVNULL, stderr=open(os.path.join(tmp, "app.err"), "w"),
                        env=dict(os.environ, OBJ_SKIP_REAL_CARD="1"))
for _ in range(240):
    if os.path.exists(sock):
        break
    time.sleep(0.25)

near = lambda a, b, tol=0.06: abs(a - b) <= tol
count = [0]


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


def tones(x, t, w=0.3):
    """Which of F#4, A4, B4 sound around `t`."""
    s = x[int(t * SR):int((t + w) * SR)]
    if s.size == 0 or np.max(np.abs(s)) < 1e-4:
        return ""
    f = np.abs(np.fft.rfft(s * np.hanning(s.size), 1 << 18))
    k = np.arange(f.size) * SR / (1 << 18)
    at = {n: float(np.max(f[np.abs(k - hz) < 5])) for n, hz in (("F", 369.99), ("A", 440.0), ("B", 493.88))}
    return "".join(n for n in "FAB" if at[n] > 0.12 * max(at.values()))


def pitch(x, t, w=0.12):
    s = x[int(t * SR):int((t + w) * SR)]
    f = np.abs(np.fft.rfft(s * np.hanning(s.size), 1 << 18))
    k = np.arange(f.size) * SR / (1 << 18)
    band = (k > 350) & (k < 600)
    return float(k[band][np.argmax(f[band])])


semis = lambda hz: 12 * np.log2(hz / 440.0)

try:
    with ObjekatClient(sock) as c:
        c.send("project.new")
        P = os.path.join(tmp, "p", "p.objekat")
        c.send("project.save_as", {"path": P})
        c.send("project.set_tempo", {"bpm": 120})
        spb = 60.0 / c.send("transport.state")["tempo"]
        dls = next(p for p in c.send("plugin.list_available", {"instruments_only": True})["plugins"] if p["name"] == "DLSMusicDevice")
        inst = {"identifier": dls["identifier"], "format": dls["format"]}
        notes = lambda m: c.send("midi.list_notes", {"id": m})["notes"]
        kids = lambda g: sorted((o for o in c.send("object.list")["objects"] if o["parent"] == g), key=lambda o: o["start"])

        def clip(start, end, lane, held, mpe=True):
            """held = [(pitch, start_s, length_s, {kind: [(s, value[, curvature])]})]"""
            m = c.send("midi.create_clip", {"start": start, "end": end, "lane": lane})["id"]
            for p, s, l, curves in held:
                n = c.send("midi.add_note", {"id": m, "pitch": p, "start_beat": s / spb, "length_beats": l / spb, "velocity": 110})["note"]["id"]
                for k, pts in curves.items():
                    c.send("midi.set_note_curve", {"id": m, "note_id": n, "kind": k, "points": [[q[0] / spb] + list(q[1:]) for q in pts]})
            if mpe:
                c.send("midi.set_mpe", {"id": m, "enabled": True})
            return m

        def wrap(ids):
            g = c.send("group.create", {"ids": ids})["id"]
            c.send("instrument.set", dict(inst, id=g))
            c.send("group.expand", {"id": g, "expanded": True})
            return g

        rm = lambda *ids: c.send("object.remove", {"ids": list(ids)})
        step = {"bend": [(0, 0, 1), (1.0, 2)]}          # holds, then a tone up at 1 s

        print("\n== A one note bends")
        m = clip(0, 3, 0, [(66, 0, 2.9, {}), (69, 0, 2.9, step)])
        c.send("instrument.set", dict(inst, id=m))
        x = export(c, 0, 3)
        check("A1 only the bent note moves", tones(x, 0.4) == "FA" and tones(x, 1.6) == "FB", (tones(x, 0.4), tones(x, 1.6)))
        c.send("midi.set_mpe", {"id": m, "enabled": False})
        x = export(c, 0, 3)
        check("A2 box off: silent curve, kept", tones(x, 1.6) == "FA" and "bend" in notes(m)[1], (tones(x, 1.6), notes(m)))
        c.send("edit.undo")
        check("A3 undone: MPE again, heard", c.send("midi.list_notes", {"id": m})["mpe"] and tones(export(c, 0, 3), 1.6) == "FB")
        rm(m)

        print("\n== B shapes")
        heard = {}
        for name, cv in (("straight", 0), ("bent", 0.8)):
            m = clip(0, 3, 0, [(69, 0, 2.9, {"bend": [(0.5, 0, cv), (2.5, 4)]})])
            c.send("instrument.set", dict(inst, id=m))
            x = export(c, 0, 3)
            heard[name] = [semis(pitch(x, t)) for t in (0.2, 1.44, 2.6)]
            rm(m)
        check("B1 a ramp: 0, 2, 4 semitones", all(near(a, b, 0.12) for a, b in zip(heard["straight"], (0, 2, 4))), heard)
        check("B2 the curvature holds the middle down, not the ends", heard["bent"][1] < 1 and near(heard["bent"][0], 0, 0.12) and near(heard["bent"][2], 4, 0.12), heard)
        m = clip(0, 2, 0, [(69, 0, 1.9, {"pressure": [(0, 0), (1.5, 1)], "timbre": [(0, 1), (1.5, 0)]})])
        c.send("instrument.set", dict(inst, id=m))
        check("B3 pressure and timbre leave the pitch alone", near(semis(pitch(export(c, 0, 2), 0.3)), 0, 0.3))
        rm(m)

        print("\n== C one instrument, several clips")
        g = wrap([clip(0, 3, 0, [(66, 0, 2.9, {})]), clip(0, 3, 1, [(69, 0, 2.9, step)])])
        x = export(c, 0, 3)
        check("C1 two clips, two channels", tones(x, 0.4) == "FA" and tones(x, 1.6) == "FB", (tones(x, 0.4), tones(x, 1.6)))
        rm(g)
        g = wrap([clip(0, 3, 0, [(69, 0, 1.0, {"bend": [(0, 2)]})]), clip(0, 3, 1, [(69, 1.5, 1.4, {})], mpe=False)])
        x = export(c, 0, 3)
        check("C2 a plain clip beside an MPE one plays in tune", tones(x, 0.4) == "B" and tones(x, 2.2) == "A", (tones(x, 0.4), tones(x, 2.2)))
        rm(g)
        m = clip(0, 4, 0, [(40 + k, 0.05 * k, 2.0, {}) for k in range(17)])
        c.send("instrument.set", dict(inst, id=m))
        x = export(c, 0, 8)
        lv = lambda a: float(np.sqrt(np.mean(x[int(a * SR):int((a + 0.2) * SR)] ** 2)))
        check("C3 17 notes at once: sound, then silence", lv(1.5) > 1e-3 and lv(6.5) < lv(1.5) / 30, (lv(1.5), lv(6.5)))
        rm(m)

        print("\n== D pieces")
        g = wrap([clip(0, 4, 0, [(66, 0, 3.9, {}), (69, 0, 3.9, step), (71, 3.95, 0.02, {})])])
        m = kids(g)[0]["id"]
        c.send("object.split_at", {"ids": [m], "seconds": 1.8})
        two = kids(g)
        cut = [next(n for n in notes(o["id"]) if "bend" in n) for o in two]
        check("D1 cut: both halves MPE, the curve whole in each", len(two) == 2 and all(c.send("midi.list_notes", {"id": o["id"]})["mpe"] for o in two)
              and cut[0]["bend"] == cut[1]["bend"] and near(cut[1]["start_beat"] * spb, -1.8, 1e-4) and cut[0]["id"] != cut[1]["id"], cut)
        c.send("group.heal", {"ids": [o["id"] for o in two]})
        one = kids(g)
        x = export(c, 0, 4)
        check("D2 joined: one clip, still MPE, heard as before", len(one) == 1 and tones(x, 0.4) == "FA" and tones(x, 2.4) == "FB", (len(one), tones(x, 0.4), tones(x, 2.4)))
        rm(g)
        g = wrap([clip(0, 2, 0, [(66, 0.0, 1.9, {}), (69, 0.0, 1.9, {"bend": [(0, 0, 1), (0.8, 2)]})])])
        m = kids(g)[0]["id"]
        c.send("object.set_loop", {"id": m, "enabled": True})
        c.send("object.set_duration", {"id": g, "duration": 6.0})
        c.send("object.set_duration", {"id": m, "duration": 6.0})
        x = export(c, 0, 6)
        f = [tones(x, t) for t in (0.4, 1.5, 2.4, 3.5, 4.4, 5.5)]
        check("D3 a loop: each turn starts in tune, then bends", f == ["FA", "FB"] * 3, f)
        rm(g)
        m = clip(0, 3, 0, [(66, 0, 2.9, {}), (69, 0, 2.9, step)])
        c.send("instrument.set", dict(inst, id=m))
        c.send("selection.set", {"ids": [m]})
        c.send("edit.copy")
        c.send("transport.seek", {"seconds": 5})
        c.send("edit.paste")
        cp = next(o for o in c.send("object.list")["objects"] if o["id"] != m and near(o["start"], 5, 0.1))
        strip = lambda ns: [{k: v for k, v in n.items() if k != "id"} for n in ns]
        check("D4 pasted: MPE, same curves, its own notes", c.send("midi.list_notes", {"id": cp["id"]})["mpe"] and strip(notes(cp["id"])) == strip(notes(m))
              and not {n["id"] for n in notes(m)} & {n["id"] for n in notes(cp["id"])}, notes(cp["id"]))
        rm(cp["id"])
        r = c.send("consolidate.make", {"id": m})
        if r.get("job_id"):
            c.send("job.wait", {"id": r["job_id"], "timeout_ms": 60000})
        x = export(c, 0, 3)
        check("D5 consolidated: the same sound", tones(x, 0.4) == "FA" and tones(x, 1.6) == "FB", (tones(x, 0.4), tones(x, 1.6)))
        c.send("project.new")
        c.send("project.save_as", {"path": os.path.join(tmp, "q", "q.objekat")})
        c.send("project.set_tempo", {"bpm": 120})

        print("\n== E edited, saved, live")
        m = clip(0, 4, 0, [(66, 0, 1, {}), (69, 1.0, 1.0, {"bend": [(0, 0, 0.5), (0.5, 2)], "pressure": [(0, 0.5)]})])
        ids = [n["id"] for n in notes(m)]
        c.send("midi.stretch_notes", {"id": m, "note_ids": ids, "edge": "right", "to": 4.0 / spb})
        n = notes(m)[1]
        check("E1 the frame stretches the curve", near(n["length_beats"] * spb, 2, 1e-6) and near(n["bend"][1][0] * spb, 1.0, 1e-6) and n["bend"][0][2] == 0.5, n)
        c.send("edit.undo")
        c.send("midi.update_note", {"id": m, "note_id": ids[1], "start_beat": 0.5, "length_beats": 0.5})
        n = notes(m)[1]
        check("E2 moved and shortened: the curve is untouched", near(n["bend"][1][0] * spb, 0.5, 1e-6), n)
        c.send("edit.undo")
        c.send("midi.set_note_curve", {"id": m, "note_id": ids[1], "kind": "bend", "points": [[1, 99], [0, -99]]})
        check("E3 in order, within +-48", [q[:2] for q in notes(m)[1]["bend"]] == [[0, -48], [1, 48]], notes(m)[1])
        c.send("midi.set_note_curve", {"id": m, "note_id": ids[1], "kind": "bend", "points": []})
        check("E4 empty removes it", "bend" not in notes(m)[1] and "pressure" in notes(m)[1])
        c.send("edit.undo")
        c.send("edit.undo")
        check("E5 undone twice", near(notes(m)[1]["bend"][1][1], 2, 1e-6), notes(m)[1])
        for label, args in (("an unknown kind", {"kind": "cc1", "points": []}), ("a bad point", {"kind": "bend", "points": [[1]]}), ("no points", {"kind": "bend"})):
            try:
                c.send("midi.set_note_curve", dict(args, id=m, note_id=ids[1]))
                check("E6 refused: " + label, False)
            except ObjekatError:
                check("E6 refused: " + label, True)
        c.send("instrument.set", dict(inst, id=m))
        c.send("transport.seek", {"seconds": 0.8})
        c.send("transport.play")
        for k in range(12):
            time.sleep(0.05)
            c.send("midi.set_note_curve", {"id": m, "note_id": ids[1], "kind": "bend", "points": [[0, k / 6.0]]})
        check("E7 edited while it plays: still playing", c.send("transport.state")["playing"])
        c.send("transport.stop")
        # Live: a sounding note goes away with its channel, whatever made it go.
        c.send("midi.delete_notes", {"id": m, "note_ids": ids})
        c.send("object.set_duration", {"id": m, "duration": 30})
        level = lambda: max(c.send("stem.level")["levels"].values())
        def held(name, act):
            n = c.send("midi.add_note", {"id": m, "pitch": 48, "start_beat": 0, "length_beats": 50})["note"]["id"]
            c.send("midi.set_note_curve", {"id": m, "note_id": n, "kind": "bend", "points": [[0, 0], [8, 7]]})
            c.send("transport.seek", {"seconds": 0})
            c.send("transport.play")
            time.sleep(0.8)
            on = level()
            act(n)
            time.sleep(4.5)
            off = level()
            quiet = off < on / 50
            check("E10 live, %s" % name, on > 0.01 and quiet == ("silence" in name), (on, off))
            c.send("transport.stop")
            left = [x["id"] for x in notes(m)]
            if left:
                c.send("midi.delete_notes", {"id": m, "note_ids": left})
            c.send("midi.set_mpe", {"id": m, "enabled": True})
        held("left alone, it still sounds (witness)", lambda n: None)
        held("the note deleted: silence", lambda n: c.send("midi.delete_notes", {"id": m, "note_ids": [n]}))
        held("jumped past it: silence", lambda n: c.send("transport.seek", {"seconds": 26}))
        n2 = c.send("midi.add_note", {"id": m, "pitch": 60, "start_beat": 0.0, "length_beats": 1})["note"]["id"]
        c.send("midi.delete_notes", {"id": m, "note_ids": [n2]})
        c.send("midi.add_note", {"id": m, "pitch": 69, "start_beat": 1, "length_beats": 1})
        c.send("midi.set_note_curve", {"id": m, "note_id": notes(m)[0]["id"], "kind": "bend", "points": [[0, 2]]})
        c.send("midi.add_note", {"id": m, "pitch": 60, "start_beat": 0, "length_beats": 1})
        c.send("project.save")
        path = next(os.path.join(r, f) for r, _, fs in os.walk(os.path.join(tmp, "q")) for f in fs if f.endswith(".objekat"))
        d = json.load(open(path))
        it = next(o for o in d["items"] if o["id"] == m)
        check("E8 the file: format 60, mpe, flat curves", d["version"] == 60 and it.get("mpe") is True and len(it["kind"]["notes"][0]["bend"]) == 3
              and "bend" not in it["kind"]["notes"][1], it["kind"]["notes"])
        was = notes(m)
        c.send("project.open", {"path": path})
        for _ in range(100):
            if any(o["id"] == m for o in c.send("object.list")["objects"]):
                break
            time.sleep(0.1)
        check("E9 reopened as it was", c.send("midi.list_notes", {"id": m})["mpe"] and notes(m) == was, notes(m))

        print("\n== F the hand's selection: copy, paste, cut")
        c.send("project.new")
        c.send("project.save_as", {"path": os.path.join(tmp, "r", "r.objekat")})
        c.send("project.set_tempo", {"bpm": 120})
        m = clip(0, 8, 0, [(60, 0, 2, {"bend": [(0, 0, 0.4), (0.5, 2), (1.5, -1)]}), (64, 2, 2, {"bend": [(0.25, 5), (1.8, 1)]}), (67, 4, 2, {})])
        a, b, d = [n["id"] for n in notes(m)]
        pick = lambda **k: c.send("midi.select_curve_points", dict(k, id=m, kind="bend"))
        bend = lambda i: notes(m)[i].get("bend", [])
        near_pts = lambda p, q: len(p) == len(q) and all(near(x, y, 1e-6) for r, s in zip(p, q) for x, y in zip(r[:2], s[:2]))
        try:
            pick()
            check("F1 refused with the piano roll closed", False)
        except ObjekatError:
            check("F1 refused with the piano roll closed", True)
        c.send("midi.piano_roll", {"id": m, "open": True})
        check("F2 every point; the piano roll shows the pitch", len(pick()["points"]) == 5 and c.send("midi.expressions", {"id": m})["shown"] == "note.bend")
        pick(points=[[a, 0], [a, 1]])
        c.send("edit.copy")
        c.send("midi.select_notes", {"id": m, "note_ids": [b, d]})
        c.send("edit.paste")
        check("F3 pasted on the notes selected: what was under the passage goes, the rest stays",
              near_pts(bend(1), [[0, 0], [1, 2], [3.6, 1]]) and near_pts(bend(2), [[0, 0], [1, 2]]) and near(bend(2)[0][2], 0.4, 1e-6), (bend(1), bend(2)))
        c.send("edit.undo")
        check("F4 one undo", near_pts(bend(1), [[0.5, 5], [3.6, 1]]) and bend(2) == [], (bend(1), bend(2)))
        pick(points=[[a, 1]])
        c.send("edit.cut")
        check("F5 cut takes the point, the notes stay", near_pts(bend(0), [[0, 0], [3, -1]]) and len(notes(m)) == 3, bend(0))
        c.send("edit.undo")
        pick(points=[[b, 0]])
        c.send("edit.cut")
        check("F6 the start of the curve moves a semitone up: the number follows, the pitch heard stays",
              notes(m)[1]["pitch"] == 65 and near_pts(bend(1), [[3.6, 0]]), notes(m)[1])
        c.send("edit.undo")
        check("F6 in the same undo step", notes(m)[1]["pitch"] == 64 and near_pts(bend(1), [[0.5, 5], [3.6, 1]]), notes(m)[1])
        c.send("midi.set_note_curve", {"id": m, "note_id": d, "kind": "bend", "points": [[0, 3]]})
        check("F6 the command stays exact", notes(m)[2]["pitch"] == 67 and near_pts(bend(2), [[0, 3]]), notes(m)[2])
        c.send("midi.set_mpe", {"id": m, "enabled": False})
        check("F7 MPE off: the curve is no longer shown", c.send("midi.expressions", {"id": m})["shown"] is None)

        print("\n== G recorded")
        c.send("project.new")
        c.send("project.set_tempo", {"bpm": 120})
        c.send("input.enable")
        vid = c.send("midi.virtual.status")["device_id"]

        def zone(lane):
            c.send("timesel.set", {"start": 0, "end": 4, "lanes": [lane]})
            g = c.send("rec.drop", {"midi": vid, "lane": lane, "time": 2})["group"]
            c.send("timesel.clear")
            c.send("rec.arm", {"group": g, "on": True})
            return g

        def take(events, seconds):
            c.send("transport.seek", {"seconds": 0})
            c.send("rec.start")
            time.sleep(0.3)
            c.send("midi.virtual.send", {"events": [dict(zip(("kind", "note", "velocity", "channel", "delay_ms"), e)) for e in events]})
            time.sleep(seconds)
            return c.send("rec.stop")["last_takes"]

        def read(g, t):
            c.send("group.expand", {"id": g, "expanded": True})
            return c.send("midi.list_notes", {"id": t["object"]})

        g = zone(0)
        plain = read(g, take([("on", 60, 100, 1, 0), ("bend", 0, 12000, 1, 100), ("off", 60, 0, 1, 300)], 0.6)[0])
        check("G1 a plain keyboard: a plain clip, its bend the clip's", plain["mpe"] is False and not plain["notes"][0].get("bend"), plain)
        # F#4 holds on channel 2, A4 slides a tone up on channel 3: 8192 + 2/48 * 8191.
        up = 8192 + 341
        slide = [("bend", 0, 8192, 2, 0), ("on", 66, 110, 2, 0), ("pressure", 0, 90, 2, 50), ("bend", 0, 8192, 3, 0), ("on", 69, 110, 3, 0)]
        slide += [("bend", 0, 8192 + 341 * i // 50, 3, 500 + 4 * i) for i in range(1, 51)] + [("off", 66, 0, 2, 2600), ("off", 69, 0, 3, 2600), ("cc", 64, 0, 1, 2650)]
        t = take(slide, 3.0)[0]
        got = read(g, t)
        ns = sorted(got["notes"], key=lambda n: n["pitch"])
        b = ns[-1].get("bend", [])
        check("G2 a controller: MPE, two notes", got["mpe"] is True and [n["pitch"] for n in ns] == [66, 69], got)
        check("G3 the slide is the note's, in a few points", 3 <= len(b) <= 8 and near(b[0][1], 0, 0.01) and near(b[-1][1], 2, 0.02) and near(b[-1][0], 1.4, 0.1), b)
        check("G4 the other holds, its pressure kept", not ns[0].get("bend") and near(ns[0]["pressure"][-1][1], 90 / 127, 0.01), ns[0])
        c.send("instrument.set", dict(inst, id=g))
        x = export(c, 0, 4)
        on = t["start"] + min(n["start_beat"] for n in ns) * spb
        check("G5 heard as played", tones(x, on + 0.15) == "FA" and tones(x, on + 1.9) == "FB", (tones(x, on + 0.15), tones(x, on + 1.9)))
        one = read(g, take([("on", 60, 100, 5, 0), ("bend", 0, up, 5, 100), ("off", 60, 0, 5, 300)], 0.6)[0])
        check("G6 the input is known: one note is enough", one["mpe"] is True and near(one["notes"][0]["bend"][-1][1], 2, 0.02), one)
        # What it announces when plugged in counts, long before the take: here a reach of 24.
        c.send("midi.virtual.send", {"events": [{"kind": "cc", "note": n, "velocity": v, "channel": 2} for n, v in ((101, 0), (100, 0), (6, 24))]})
        time.sleep(0.2)
        one = read(g, take([("on", 60, 100, 5, 0), ("bend", 0, up, 5, 100), ("off", 60, 0, 5, 300)], 0.6)[0])
        check("G7 the reach announced before the take", near(one["notes"][0]["bend"][-1][1], 1, 0.02), one)
        c.send("debug.transport_loop", {"start": 0, "end": 1, "enabled": True})
        ts = take([e for k in range(3) for e in (("on", 60, 100, 2, k * 900), ("bend", 0, up, 2, k * 900 + 200), ("off", 60, 0, 2, k * 900 + 400), ("bend", 0, 8192, 2, k * 900 + 450))], 3.0)
        got = [read(g, t) for t in ts]
        check("G8 through a loop: every take is MPE, its notes curved", len(ts) >= 3 and all(r["mpe"] for r in got)
              and sum(1 for r in got for n in r["notes"] if n.get("bend")) == 3, got)
finally:
    proc.terminate()
    proc.wait(20)

print("\n%d OK, %d FAIL   (%s)" % (ok, ko, tmp))
sys.exit(1 if ko else 0)
