#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""The reference and the clips that follow it (M-MID-39 to 44, S-MID-10). HEARD: the pitch of an export, to a few cents.

Headless, virtual card, Apple's DLSMusicDevice; never a window. The reference plays a chord where F#4 (66) sits 40 cents low, then one
where it sits 40 cents high; a clip that follows holds F#4 alone on its own instrument, the reference is muted.

  A  roles; heard on each chord, held past a change, 50 ms, silence, moved, muted, its own vibrato kept; free again
  B  detached, put back, undo; frozen; a foreign note
  C  loops: of the clip, of its group; frozen written out; refused in a group
  D  consolidated, pasted in another project, joined; the file reopened; the pitch grid

    ./scenario_reference_tuning.py /path/to/objekat.app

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


tmp = tempfile.mkdtemp(prefix="objk-tun-")
sock = "/tmp/objk-tun-%d.sock" % os.getpid()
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


def cents(x, t, w=0.35, near=66):
    """How far from the piano's `near` the strongest partial around it sounds, in cents."""
    s = x[int(t * SR):int((t + w) * SR)]
    if s.size == 0 or np.max(np.abs(s)) < 1e-4:
        return None
    f = np.abs(np.fft.rfft(s * np.hanning(s.size), 1 << 20))
    k = np.arange(f.size) * SR / (1 << 20)
    hz = 440 * 2 ** ((near - 69) / 12)
    band = (k > hz * 0.95) & (k < hz * 1.05)
    return 1200 * np.log2(float(k[band][np.argmax(f[band])]) / hz)


try:
    with ObjekatClient(sock) as c:
        c.send("project.new")
        c.send("project.save_as", {"path": os.path.join(tmp, "p", "p.objekat")})
        c.send("project.set_tempo", {"bpm": 120})
        spb = 0.5
        dls = next(p for p in c.send("plugin.list_available", {"instruments_only": True})["plugins"] if p["name"] == "DLSMusicDevice")
        inst = {"identifier": dls["identifier"], "format": dls["format"]}
        clipinfo = lambda m: c.send("midi.list_notes", {"id": m})
        notes = lambda m: clipinfo(m)["notes"]
        objects = lambda: c.send("object.list")["objects"]
        rm = lambda *ids: c.send("object.remove", {"ids": list(ids)})
        role = lambda m, r: c.send("midi.set_tuning_role", {"id": m, "role": r})
        lifts = lambda m: [round(n.get("tuning_lift", 0) * 100) for n in notes(m)]

        def clip(start, end, lane, held, own=True):
            """held = [(pitch, start_s, length_s, bend points [(s, semitones)])]"""
            m = c.send("midi.create_clip", {"start": start, "end": end, "lane": lane})["id"]
            for p, s, l, pts in held:
                n = c.send("midi.add_note", {"id": m, "pitch": p, "start_beat": s / spb, "length_beats": l / spb, "velocity": 110})["note"]["id"]
                if pts:
                    c.send("midi.set_note_curve", {"id": m, "note_id": n, "kind": "bend", "points": [[q[0] / spb, q[1]] for q in pts]})
            c.send("midi.set_mpe", {"id": m, "enabled": True})
            if own:
                c.send("instrument.set", dict(inst, id=m))
            return m

        def refused(cmd, args):
            try:
                c.send(cmd, args)
                return False
            except ObjekatError:
                return True

        def heard(a, b, at, **k):
            x = export(c, a, b)
            return [cents(x, t - a, **k) for t in at]

        def is_(got, want, tol=4):
            return all(g is not None and abs(g - w) <= tol for g, w in zip(got, want))

        low, high = [(0, -0.4)], [(0, 0.4)]
        ref = clip(0, 8, 0, [(54, 0, 2, low), (54, 2, 2, high)], own=False)

        print("\n== A following")
        m = clip(0, 8, 2, [(66, 0.5, 1, []), (66, 2.5, 1, []), (66, 5, 1, [])])
        check("A1 free: the piano", is_(heard(0, 8, (0.8, 2.8, 5.3)), (0, 0, 0)), heard(0, 8, (0.8, 2.8, 5.3)))
        role(m, "follows")
        check("A2 no reference yet: nothing moves, nothing to freeze", lifts(m) == [0, 0, 0] and refused("midi.freeze_tuning", {"id": m}))
        role(ref, "reference")
        got = heard(0, 8, (0.8, 2.8, 5.3))
        check("A3 heard: each note its chord's, the last one's in the silence", is_(got, (-40, 40, 40)), got)
        check("A4 nothing is written", lifts(m) == [-40, 40, 40] and not any("bend" in n for n in notes(m)), notes(m))
        c.send("object.move", {"id": m, "start": 1.6})
        got = heard(0, 10, (2.4, 4.4))
        check("A5 moved: tuned again where it is", is_(got, (40, 40)) and lifts(m) == [40, 40, 40], (got, lifts(m)))
        c.send("edit.undo")
        rm(m)
        m = clip(0, 8, 2, [(66, 1.5, 1.6, []), (66, 1.96, 0.02, []), (66, 1.9, 0.02, [])])
        role(m, "follows")
        got = heard(0, 4, (1.6, 2.6))
        check("A6 held over a change: its height stays; 50 ms before the change: the next chord", is_(got, (-40, -40)) and lifts(m) == [-40, 40, -40], (got, lifts(m)))
        rm(m)
        m = clip(0, 4, 2, [(66, 0, 1.9, [(0, 0), (0.9, 0), (0.91, 1)])])
        role(m, "follows")
        x = export(c, 0, 4)
        got = [cents(x, 0.4), cents(x, 1.45, near=67)]
        check("A7 its own curve rides on it", is_(got, (-40, -40)), got)
        role(m, "free")
        check("A8 free again: its own height", is_(heard(0, 4, (0.4,)), (0,)) and "tuning_lift" not in notes(m)[0], notes(m))
        c.send("edit.undo")
        check("A9 one undo", clipinfo(m)["tuning_role"] == "follows" and lifts(m) == [-40])
        role(ref, "free")
        check("A10 the reference withdrawn: its own height", lifts(m) == [0] and is_(heard(0, 4, (0.4,)), (0,)))
        c.send("edit.undo")
        check("A11 a disabled note no longer dictates", c.send("midi.set_notes_enabled", {"enabled": False, "note_ids": [notes(ref)[0]["id"]]})["changed"] == 1
              and lifts(m) == [40], lifts(m))
        c.send("edit.undo")
        c.send("midi.set_mpe", {"id": m, "enabled": False})
        check("A12 refused without MPE", refused("midi.set_tuning_role", {"id": m, "role": "reference"}))
        rm(m)

        print("\n== B detached, frozen")
        m = clip(0, 4, 2, [(66, 0.5, 1, []), (66, 2.5, 1, [])])
        role(m, "follows")
        first = notes(m)[0]["id"]
        c.send("midi.set_notes_following", {"following": False, "note_ids": [first]})
        n = notes(m)[0]
        check("B1 detached: the height it had is its own", n["tuning_detached"] and abs(n["bend"][0][1] + 0.4) < 1e-4 and n["tuning_lift"] == 0, n)
        c.send("midi.set_note_curve", {"id": ref, "note_id": notes(ref)[0]["id"], "kind": "bend", "points": [[0, 0.2]]})
        got = heard(0, 4, (0.8, 2.8))
        check("B2 the reference moves: it does not", is_(got, (-40, 40)), got)
        c.send("midi.set_notes_following", {"following": True, "note_ids": [first]})
        got = heard(0, 4, (0.8,))
        check("B3 put back: it follows", is_(got, (20,)) and not notes(m)[0]["tuning_detached"], (got, notes(m)[0]))
        for _ in range(3):
            c.send("edit.undo")
        check("B4 undone", lifts(m) == [-40, 40] and "bend" not in notes(m)[0], notes(m))
        c.send("midi.freeze_tuning", {"id": m})
        role(ref, "free")
        got = heard(0, 4, (0.8, 2.8))
        check("B5 frozen: free, written, the same sound with no reference", clipinfo(m)["tuning_role"] == "free" and is_(got, (-40, 40)), got)
        c.send("edit.undo")
        rm(m)
        third = 12 * np.log2(5 / 4) - 4
        tri = clip(10, 14, 0, [(60, 0, 3, []), (64, 0, 3, [(0, third)]), (67, 0, 3, [(0, 12 * np.log2(1.5) - 7)])], own=False)
        role(tri, "reference")
        m = clip(10, 14, 2, [(69, 0.5, 1, []), (76, 2, 1, [])])
        role(m, "follows")
        got = [heard(10, 14, (10.8,), near=69)[0], heard(10, 14, (12.3,), near=76)[0]]
        check("B6 C E G: the A is 5/3, the E is the chord's", is_(got, (1200 * np.log2(5 / 3) - 900, third * 100)), got)
        rm(m, tri)

        print("\n== C loops")
        role(ref, "reference") if clipinfo(ref)["tuning_role"] != "reference" else None
        m = clip(0, 1, 2, [(66, 0, 0.9, [])])
        role(m, "follows")
        c.send("object.set_loop", {"id": m, "enabled": True})
        c.send("object.set_duration", {"id": m, "duration": 4.0})
        got = heard(0, 4, (0.4, 1.4, 2.4, 3.4))
        check("C1 each turn follows its place", is_(got, (-40, -40, 40, 40)), got)
        c.send("midi.freeze_tuning", {"id": m})
        got = heard(0, 4, (0.4, 1.4, 2.4, 3.4))
        o = next(o for o in objects() if o["id"] == m)
        check("C2 frozen: written out turn by turn", is_(got, (-40, -40, 40, 40)) and len(notes(m)) == 4 and len({n["id"] for n in notes(m)}) == 4, (got, notes(m)))
        c.send("edit.undo")
        rm(m)
        m = clip(0, 1, 2, [(66, 0, 0.9, [])], own=False)
        role(m, "follows")
        g = c.send("group.create", {"ids": [m]})["id"]
        c.send("instrument.set", dict(inst, id=g))
        c.send("object.set_loop", {"id": g, "enabled": True})
        c.send("object.set_duration", {"id": g, "duration": 4.0})
        got = heard(0, 4, (0.4, 1.4, 2.4, 3.4))
        check("C3 in a group that loops too", is_(got, (-40, -40, 40, 40)), got)
        check("C4 one pattern cannot hold two heights: refused", refused("midi.freeze_tuning", {"id": m}))
        rm(g)

        print("\n== D leaving")
        m = clip(0, 4, 2, [(66, 0.5, 1, []), (66, 2.5, 1, [])])
        role(m, "follows")
        c.send("object.split_at", {"ids": [m], "seconds": 2.0})
        two = sorted((o for o in objects() if o["id"] != ref), key=lambda o: o["start"])
        check("D1 cut: both follow", len(two) == 2 and all(clipinfo(o["id"])["tuning_role"] == "follows" for o in two) and is_(heard(0, 4, (0.8, 2.8)), (-40, 40)))
        c.send("edit.undo")
        m = next(o for o in objects() if o["id"] != ref)["id"]
        c.send("selection.set", {"ids": [m]})
        c.send("edit.copy")
        r = c.send("consolidate.make", {"id": m})
        if r.get("job_id"):
            c.send("job.wait", {"id": r["job_id"], "timeout_ms": 60000})
        got = heard(0, 4, (0.8, 2.8))
        check("D2 consolidated: the same sound", is_(got, (-40, 40)), got)
        role(ref, "free")
        got = heard(0, 4, (0.8, 2.8))
        check("D3 and it stays", is_(got, (-40, 40)), got)
        c.send("consolidate.unmake", {"placement": next(o for o in objects() if o["id"] != ref)["id"]})
        top = next(o for o in objects() if o["id"] != ref)
        if top["kind"] == "group":
            c.send("group.expand", {"id": top["id"], "expanded": True})
        inside = next((o["id"] for o in objects() if o["id"] != ref and not refused("midi.list_notes", {"id": o["id"]})), None)
        check("D4 taken apart: free, its heights written", clipinfo(inside)["tuning_role"] == "free" and is_(heard(0, 4, (0.8, 2.8)), (-40, 40)), clipinfo(inside))
        role(ref, "reference")
        rm(top["id"])
        m = clip(0, 4, 2, [(66, 0.5, 1, []), (66, 2.5, 1, [])])
        role(m, "follows")
        check("D5 the grid takes the reference", c.send("midi.pitch_grid", {"mode": "reference"})["mode"] == "reference")
        c.send("midi.set_notes_following", {"following": False, "note_ids": [notes(m)[0]["id"]]})
        was = clipinfo(m), clipinfo(ref)
        c.send("project.save")
        path = next(os.path.join(r, f) for r, _, fs in os.walk(os.path.join(tmp, "p")) for f in fs if f.endswith(".objekat"))
        d = json.load(open(path))
        it = {o["id"]: o for o in d["items"]}
        check("D6 the file: roles, one detached note, no correction", it[m]["tuningRole"] == "follows" and it[ref]["tuningRole"] == "reference"
              and [n.get("tuningDetached") for n in it[m]["kind"]["notes"]] == [True, None] and "tuning" not in d, it[m])
        c.send("selection.set", {"ids": [m]})
        c.send("edit.copy")
        c.send("tab.new")
        for _ in range(200):
            if not objects():
                break
            time.sleep(0.1)
        c.send("edit.paste")
        got = objects()
        i = clipinfo(got[0]["id"]) if got else {}
        check("D7 pasted in another project: free, its heights written", len(got) == 1 and i["tuning_role"] == "free"
              and [round(n["bend"][0][1], 3) for n in i["notes"]] == [-0.4, 0.4], i)
        c.send("project.open", {"path": path})
        for _ in range(100):
            if any(o["id"] == m for o in objects()):
                break
            time.sleep(0.1)
        check("D8 reopened as it was", (clipinfo(m), clipinfo(ref)) == was and c.send("midi.pitch_grid")["mode"] == "reference", clipinfo(m))
finally:
    proc.terminate()
    proc.wait(20)

print("\n%d OK, %d FAIL   (%s)" % (ok, ko, tmp))
sys.exit(1 if ko else 0)
