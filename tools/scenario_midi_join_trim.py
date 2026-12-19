#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""A MIDI clip is a window on all its notes, and "Réunir" joins whatever can follow on a lane.

Model (one instance):
  W  every way of making a piece (cut, zone copy, zone hole, carved head or tail, the same inside a group,
     project reopened) keeps all the notes: the piece opened back shows 8 notes out of 8
  T  a take of a recording through a loop (a window on a shared capture): cut, joined, looped, edited, pasted
     into another tab, it still holds the whole capture
  L  a looping clip cut, or trimmed by its head: the pattern stays anchored (bounds follow)
  R  Réunir: MIDI (touching, gap, overlap, different settings, three pieces), groups with a gap, auxes
     (senders), audio (continuous or refused), curves (joined, right-only kept), refusals, one undo

Sound (one instance per render, DLSMusicDevice on each clip, 24-bit export re-read):
  S  a cut, then a join, change nothing to what is heard; a looped clip cut or head-trimmed neither; the
     head of a clip carved by a zone leaves the following notes where they were

    ./scenario_midi_join_trim.py /path/to/objekat.app

Exit: 0 if every assertion passes, 1 otherwise, 2 on bad usage.
"""

import json, os, shutil, struct, subprocess, sys, tempfile, time, traceback, wave

import numpy as np
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient, ObjekatError

if len(sys.argv) < 2:
    print(__doc__)
    sys.exit(2)
BIN = os.path.join(sys.argv[1], "Contents", "MacOS", "objekat")
if not os.path.exists(BIN):
    print("not an app bundle: %s" % sys.argv[1])
    sys.exit(2)

SR = 48000
WORK = tempfile.mkdtemp(prefix="objk-midijoin-")
FAILS, TOTAL = [], [0]


def check(label, ok, detail=""):
    TOTAL[0] += 1
    print(("ok    %s" % label) if ok else "FAIL  %s  %s" % (label, detail), flush=True)
    if not ok:
        FAILS.append(label)


def near(a, b, e=1e-4):
    return abs(a - b) < e


class App:
    def __init__(self, tag):
        self.sock = "/tmp/objk-mj-%d-%s.sock" % (os.getpid(), tag)
        self.proc = subprocess.Popen(
            [BIN, "--headless", "--api", "--no-recent", "--language=en", "--virtual-audio", "--virtual-midi",
             "--socket=" + self.sock],
            stdout=subprocess.DEVNULL, stderr=open(os.path.join(WORK, tag + ".err"), "w"),
            env=dict(os.environ, OBJ_SKIP_REAL_CARD="1"))
        for _ in range(240):
            if os.path.exists(self.sock):
                break
            time.sleep(0.25)
        self.c = ObjekatClient(self.sock).connect()
        self.c.send("project.new")
        self.spb = 60.0 / self("transport.state")["tempo"]

    def __call__(self, command, **params):
        return self.c.send(command, params)

    def refused(self, command, **params):
        try:
            self(command, **params)
            return None
        except ObjekatError as e:
            return e

    def objs(self):
        return {o["id"]: o for o in self("object.list")["objects"]}

    def clip(self, start=10.0, n=8, lane=0, first=60, step=1.0):
        """One note per `step` seconds, at +0.25 s of each."""
        m = self("midi.create_clip", start=start, end=start + n * step, lane=lane)["id"]
        for i in range(n):
            self("midi.add_note", id=m, pitch=first + i, start_beat=(i + .25) * step / self.spb,
                 length_beats=.5 * step / self.spb, velocity=127)
        return m

    def notes(self, i):
        return self("midi.list_notes", id=i)["notes"]

    def shown(self, i):
        """(pitch, instant on the timeline) of what the clip shows."""
        o = self.objs()[i]
        return sorted((n["pitch"], round(o["start"] + n["start_beat"] * self.spb, 3)) for n in self.notes(i)
                      if -1e-6 <= n["start_beat"] * self.spb < o["duration"] - 1e-6)

    def new(self, before):
        return [i for i in self.objs() if i not in before]

    def close(self):
        try:
            self.c.close()
        except Exception:
            pass
        self.proc.terminate()
        try:
            self.proc.wait(15)
        except Exception:
            self.proc.kill()
        if os.path.exists(self.sock):
            os.remove(self.sock)


def run(tag, body):
    print("\n-- %s --" % tag, flush=True)
    app = App(tag)
    try:
        body(app)
    except Exception:
        traceback.print_exc()
        check("%s raised" % tag, False)
    finally:
        app.close()


ALL8 = [(60 + i, 10.25 + i) for i in range(8)]


def windows(a):
    def opened(i, start, dur=8.0):
        a("object.trim", id=i, start=start, duration=dur)
        return a.shown(i)

    m = a.clip()
    r = [i for i in a("object.split_at", ids=[m], seconds=14.0)["ids"] if i != m][0]
    check("W1 cut: each half shows its four", a.shown(m) == ALL8[:4] and a.shown(r) == ALL8[4:],
          "%s %s" % (a.shown(m), a.shown(r)))
    ids = [n["id"] for n in a.notes(m)] + [n["id"] for n in a.notes(r)]
    check("W1 no note id shared by the halves", len(set(ids)) == len(ids) == 16)
    check("W1 right half opened: 8/8", opened(r, 10.0) == ALL8, str(a.shown(r)))
    a("object.remove", ids=[r])
    check("W1 left half opened: 8/8", opened(m, 10.0) == ALL8, str(a.shown(m)))

    a("project.new"); m = a.clip()
    a("timesel.set", start=14, end=16, lanes=[0]); a("timesel.copy")
    a("timesel.clear"); a("transport.seek", seconds=34); a("clipboard.paste")
    n = a.new({m})[0]
    check("W2 zone copy shows two notes", a.shown(n) == [(64, 34.25), (65, 35.25)], str(a.shown(n)))
    check("W2 opened: 8/8", opened(n, 30.0) == [(p, t + 20) for p, t in ALL8], str(a.shown(n)))

    a("project.new"); m = a.clip()
    a("timesel.set", start=12, end=14, lanes=[0]); a("timesel.delete")
    r = a.new({m})[0]
    check("W3 zone hole", a.shown(m) == ALL8[:2] and a.shown(r) == ALL8[4:], "%s %s" % (a.shown(m), a.shown(r)))
    check("W3 right piece opened: 8/8", opened(r, 10.0) == ALL8, str(a.shown(r)))

    a("project.new"); m = a.clip()
    a("timesel.set", start=9, end=12, lanes=[0]); a("timesel.delete")
    check("W4 head carved: the notes do not slide", a.shown(m) == ALL8[2:], str(a.shown(m)))
    check("W4 opened: 8/8", opened(m, 10.0) == ALL8, str(a.shown(m)))
    a("timesel.set", start=15, end=19, lanes=[0]); a("timesel.delete")
    check("W4 tail carved, then opened: 8/8", a.shown(m) == ALL8[:5] and opened(m, 10.0) == ALL8, str(a.shown(m)))

    # Inside a group: a hole through it, then the project reopened.
    a("project.new"); m = a.clip(); s = a.clip(lane=1, first=80)
    g = a("group.create", ids=[m, s])["id"]
    a("group.expand", id=g, expanded=True)
    g2 = [i for i in a("object.split_at", ids=[g], seconds=13.0)["ids"] if i != g][0]
    kids = [o for o in a.objs().values() if o["parent"] == g2 and 60 in [n["pitch"] for n in a.notes(o["id"])]]
    check("W5 deep cut: the right group's clip holds all", len(kids) == 1 and len(a.notes(kids[0]["id"])) == 8)
    folder = os.path.join(WORK, "proj"); os.makedirs(folder, exist_ok=True)
    path = os.path.join(folder, "p.objekat")
    a("project.save_as", path=path); a("project.new"); a("project.open", path=path)
    k = kids[0]["id"]
    check("W5 reopened: it shows its five", a.shown(k) == ALL8[3:], str(a.shown(k)))
    check("W5 opened: 8/8", opened(k, 10.0) == ALL8, str(a.shown(k)))

    # Editing notes leaves the masked ones; "select all" takes the shown ones only.
    a("project.new"); m = a.clip(); a("object.trim", id=m, start=14.0, duration=2.0)
    a("midi.add_note", id=m, pitch=90, start_beat=0.1, length_beats=0.2)
    a("object.trim", id=m, start=10.0, duration=8.0)
    check("W6 edited while trimmed: nothing lost", len(a.shown(m)) == 9, str(a.shown(m)))


def takes(a):
    folder = os.path.join(WORK, "take"); os.makedirs(folder, exist_ok=True)
    path = os.path.join(folder, "t.objekat")
    seq = "11111111-2222-4333-8444-555555555555"

    def take():
        """A clip 12…16 looking at four of the eight notes of a capture that begins at 10 s."""
        a("project.new", discard=True) if a.refused("project.new") else None
        m = a.clip(); a("object.split_at", ids=[m], seconds=16.0)
        a("object.remove", ids=a.new({m})); a("project.save_as", path=path)
        doc = json.load(open(path))
        o = doc["items"][0]
        ns = o["kind"]["notes"]
        cap = [dict(n, id="%08d-0000-4000-8000-000000000000" % k) for k, n in enumerate(sorted(ns, key=lambda n: n["startBeat"]))]
        two = 2.0 / a.spb
        shown = [dict(n, startBeat=n["startBeat"] - two) for n in ns if two <= n["startBeat"] < 3 * two]
        ns[:] = shown
        o["startTime"], o["duration"] = 12.0, 4.0
        o["midiSequence"] = {"id": seq, "offsetBeats": two}
        doc["midiSequences"] = [{"id": seq, "notes": cap}]
        json.dump(doc, open(path, "w"))
        a("project.new"); a("project.open", path=path)
        return m

    def live():
        a("project.save")
        return json.dumps(json.load(open(path))["items"]).count('"midiSequence"')

    def whole(i, start=10.0):
        a("object.trim", id=i, start=start, duration=8.0)
        return a.shown(i) == [(p, round(t - 10 + start, 3)) for p, t in ALL8]

    m = take()
    check("T1 a take shows four notes, and is live", a.shown(m) == ALL8[2:6] and live() == 1, str(a.shown(m)))
    r = [i for i in a("object.split_at", ids=[m], seconds=13.5)["ids"] if i != m][0]    # through a note
    check("T1 cut through a note: both halves still follow the capture", live() == 2)
    a("group.heal", ids=[m, r])
    check("T1 joined: the same take, live", a.shown(m) == ALL8[2:6] and live() == 1 and len(a.notes(m)) == 4, str(a.shown(m)))
    check("T1 opened: 8/8", whole(m), str(a.shown(m)))
    m = take(); a("midi.add_note", id=m, pitch=90, start_beat=0.0, length_beats=0.1); a("midi.delete_notes", id=m,
        note_ids=[n["id"] for n in a.notes(m) if n["pitch"] == 90])
    check("T2 edited, then opened: 8/8", whole(m) and live() == 0, str(a.shown(m)))
    m = take(); a("object.set_loop", id=m, enabled=True); a("object.trim", id=m, start=12.0, duration=2.0)
    a("object.trim", id=m, start=12.0, duration=4.0); a("object.set_loop", id=m, enabled=False)
    check("T3 looped, shortened, opened, loop off: 8/8", whole(m), str(a.shown(m)))
    m = take(); a("timesel.set", start=13, end=14, lanes=[0]); a("timesel.copy"); a("timesel.clear")
    a("transport.seek", seconds=33.0); a("clipboard.paste")
    n = a.new({m})[0]
    check("T4 a zone of it copied: 8/8", a.shown(n) == [(63, 33.25)] and whole(n, 30.0), str(a.shown(n)))
    m = take(); a("selection.set", ids=[m]); a("clipboard.copy"); a("tab.new"); a("transport.seek", seconds=12.0)
    a("clipboard.paste")
    n = a.new(set())[0]
    check("T5 pasted into another tab: 8/8", a.shown(n) == ALL8[2:6] and whole(n), str(a.shown(n)))


def loops(a):
    def looped(start=10.0):
        a("project.new"); m = a.clip(n=2)
        a("object.set_loop", id=m, enabled=True)
        a("object.trim", id=m, start=start, duration=8.0)
        return m
    m = looped()
    r = [i for i in a("object.split_at", ids=[m], seconds=15.0)["ids"] if i != m][0]
    doc = {}
    def walk(arr):
        for o in arr:
            doc[o["id"].upper()] = o
    walk(a("project.get_state")["state"]["items"] if "state" in a("project.get_state") else a("project.get_state")["items"])
    o = doc[r.upper()]
    check("L1 looped, cut at 5 s of a 2 s pattern: IN −1, OUT 1",
          near(o["loopRangeStart"], -1) and near(o["loopRangeEnd"], 1), str((o.get("loopRangeStart"), o.get("loopRangeEnd"))))
    m = looped()
    a("object.trim", id=m, start=10.5, duration=7.5)
    a("object.trim", id=m, start=10.0, duration=8.0)
    n = sorted((x["pitch"], round(x["start_beat"] * a.spb, 3)) for x in a.notes(m))
    check("L2 head trimmed and back: two notes, on the pattern", len(n) == 2, str(n))


def wav(path, secs=4.0, hz=220.0):
    t = np.arange(int(secs * SR)) / SR
    x = (np.sin(2 * np.pi * hz * t) * 12000).astype("<i2")
    with wave.open(path, "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(SR); w.writeframes(x.tobytes())
    return path


def join(a):
    # touching: a cut is undone exactly
    m = a.clip(); r = [i for i in a("object.split_at", ids=[m], seconds=13.4)["ids"] if i != m][0]   # through a note
    res = a("group.heal", ids=[m, r])
    check("R1 two halves → the original", res["merged"] == [m] and a.shown(m) == ALL8 and len(a.notes(m)) == 8
          and all(near(n["length_beats"] * a.spb, .5) for n in a.notes(m)), str(a.notes(m)))
    check("R1 one object 10…18", list(a.objs()) == [m] and near(a.objs()[m]["duration"], 8))
    a("edit.undo")
    check("R1 one undo gives the halves back", set(a.objs()) == {m, r} and a.shown(r) == ALL8[4:], str(a.shown(r)))
    three = a("object.split_at", ids=[r], seconds=16.0)["ids"]
    a("group.heal", ids=[m] + three)
    check("R1 three pieces in one go", a.shown(m) == ALL8 and len(a.objs()) == 1, str(a.shown(m)))

    # gap, different settings, the right one's mask at the outer end
    a("project.new"); x = a.clip(10, 2); y = a.clip(15, 4, first=70)
    a("object.trim", id=y, start=15.0, duration=2.0)
    a("object.set_gain", ids=[x], db=-6); a("object.rename", id=x, name="left")
    a("selection.set", ids=[x, y])
    dry = a("selection.context_action", action="heal_groups", dry_run=True)
    check("R2 the menu offers it on MIDI clips", dry.get("action") == "heal_groups", str(dry))
    a("group.heal", ids=[x, y])
    o = a.objs()[x]
    check("R2 a gap of 3 s: one clip 10…17, silence between", near(o["duration"], 7)
          and a.shown(x) == [(60, 10.25), (61, 11.25), (70, 15.25), (71, 16.25)], str(a.shown(x)))
    check("R2 the left one's settings", near(a("object.get", id=x)["gain_db"], -6) if "gain_db" in a("object.get", id=x)
          else near(o.get("gain_db", -6), -6))
    a("object.trim", id=x, start=10.0, duration=9.0)
    check("R2 the right end still hides what it hid", (73, 18.25) in a.shown(x), str(a.shown(x)))

    # a zone covering the gap / not covering it
    a("project.new"); x = a.clip(10, 2); y = a.clip(15, 2, first=70)
    a("timesel.set", start=11, end=14, lanes=[0])
    e = a.refused("timesel.heal")
    check("R3 a zone that does not cover the gap is refused", e is not None and e.code == "invalid_state", str(e))
    a("timesel.set", start=11, end=16, lanes=[0])
    check("R3 one that covers it joins", a("timesel.heal")["merged"] == [x])

    # groups with a gap
    a("project.new")
    g1 = a("group.create", ids=[a.clip(10, 2)])["id"]; g2 = a("group.create", ids=[a.clip(15, 2, first=70)])["id"]
    a("group.heal", ids=[g1, g2])
    a("group.expand", id=g1, expanded=True)
    tops = [o for o in a.objs().values() if not o["parent"]]
    kids = [o for o in a.objs().values() if o["parent"]]
    check("R4 groups with a gap: one group 10…17, both contents where they were",
          [o["id"] for o in tops] == [g1] and near(tops[0]["duration"], 7)
          and sorted(o["start"] for o in kids) == [10, 15], str(a.objs()))

    # auxes, and who fed them
    a("project.new"); s = a.clip(10, 8, lane=3)
    a1 = a("aux.create", start=10, end=12, lane=0)["id"]; a2 = a("aux.create", start=14, end=16, lane=0)["id"]
    a("send.create", id=s, aux=a2); a("send.set_level", id=s, aux=a2, db=-7)
    a("group.heal", ids=[a1, a2])
    txt = str(a("send.list", id=s))
    check("R5 auxes with a gap: one 10…16", near(a.objs()[a1]["duration"], 6) and a2 not in a.objs())
    check("R5 what fed the right one feeds the survivor, once", a1 in txt and a2 not in txt, txt)

    # an aux cut (its sender then feeds both halves) and joined
    a2 = [i for i in a("object.split_at", ids=[a1], seconds=13.0)["ids"] if i != a1][0]
    a("group.heal", ids=[a1, a2])
    txt = str(a("send.list", id=s))
    check("R5 cut and joined: a single send again", txt.count(a1) >= 1 and a2 not in txt
          and len(a("send.list", id=s)["sends"]) == 1, txt)

    # curves
    a("project.new"); x = a.clip(10, 2); y = a.clip(14, 2, first=70); a("object.set_gain", ids=[x], db=-5)
    a("automation.set_points", id=y, param="volume", points=[{"t": 0, "v": -20}, {"t": 2, "v": 0}])
    a("automation.set_points", id=x, param="pan", points=[{"t": 0, "v": -1}, {"t": 2, "v": 1}])
    a("group.heal", ids=[x, y])
    got = {(l["param"] if isinstance(l["param"], str) else str(l["param"])): l["points"]
           for l in next(v for k, v in a("automation.list", id=x).items() if isinstance(v, list))}

    def at(pts, t):
        pts = sorted(pts, key=lambda p: p["t"])
        return float(np.interp(t, [p["t"] for p in pts], [p["v"] for p in pts]))
    v = got.get("volume", [])
    check("R6 a curve only the right one had is kept, shifted", v and near(at(v, 4), -20) and near(at(v, 5), -10)
          and near(at(v, 6), 0), str(v))
    check("R6 held at the left one's own volume until then", v and near(at(v, 0), -5) and near(at(v, 3.9), -5), str(v))
    p = got.get("pan", [])
    check("R6 the left one's curve is intact", p and near(at(p, 1), 0) and near(at(p, 2), 1), str(p))

    # overlap of notes; refusals
    a("project.new"); x = a.clip(10, 4); y = a.clip(20, 4, first=70); z = a.clip(30, 2, lane=1)
    f = wav(os.path.join(WORK, "tone.wav"))
    before = a.objs()
    for label, ids in (("another lane", [x, z]), ("alone", [x])):
        e = a.refused("group.heal", ids=ids)
        check("R7 refused: %s" % label, e is not None and e.code == "invalid_state", str(e))
    s1 = a("object.add", path=f, lane=0, start=15)["id"]
    for label, ids in (("something in the gap", [x, y]), ("audio + MIDI", [x, s1])):
        e = a.refused("group.heal", ids=ids)
        check("R7 refused: %s" % label, e is not None and e.code == "invalid_state", str(e))
    a("object.remove", ids=[s1]); a("object.set_loop", id=y, enabled=True)
    e = a.refused("group.heal", ids=[x, y])
    check("R7 refused: a loop", e is not None and e.code == "invalid_state", str(e))
    a("selection.set", ids=[x, y])
    e = a.refused("selection.context_action", action="heal_groups", dry_run=True)
    check("R7 the menu greys it", e is not None, str(e))
    check("R7 the refusals changed nothing", set(a.objs()) == set(before))

    # audio
    a("project.new"); s1 = a("object.add", path=f, lane=0, start=10)["id"]
    s2 = [i for i in a("object.split_at", ids=[s1], seconds=12.0)["ids"] if i != s1][0]
    a("object.set_gain", ids=[s2], db=-9)
    a("group.heal", ids=[s1, s2])
    check("R8 a sound cut, one half changed: one clip again", list(a.objs()) == [s1] and near(a.objs()[s1]["duration"], 4))
    s2 = [i for i in a("object.split_at", ids=[s1], seconds=12.0)["ids"] if i != s1][0]
    a("object.move", id=s2, start=13.0)
    e = a.refused("group.heal", ids=[s1, s2])
    check("R8 the two halves apart: refused", e is not None and "audio" in str(e), str(e))


# ---------------------------------------------------------------- sound

def read24(path):
    raw = open(path, "rb").read(); pos, ch, data = 12, 2, b""
    while pos + 8 <= len(raw):
        cid, size = raw[pos:pos + 4], struct.unpack("<I", raw[pos + 4:pos + 8])[0]
        if cid == b"fmt ":
            ch = struct.unpack("<H", raw[pos + 10:pos + 12])[0]
        elif cid == b"data":
            data = raw[pos + 8:pos + 8 + size]
        pos += 8 + size + (size & 1)
    n = len(data) // 3
    b = np.frombuffer(data[:n * 3], dtype=np.uint8).reshape(n, 3).astype(np.int32)
    v = b[:, 0] | (b[:, 1] << 8) | (b[:, 2] << 16)
    return np.where(v & 0x800000, v - 0x1000000, v).astype(np.float64).reshape(-1, ch).sum(1) / 8388608.0


def sound(tag, body, end=8.0):
    """The energy of each 0.25 s slice of the mix over 0…end."""
    app = App(tag)
    try:
        insts = app("plugin.list_available", instruments_only=True)["plugins"]
        dls = next(p for p in insts if p["name"] == "DLSMusicDevice")
        app.inst = {"identifier": dls["identifier"], "format": dls["format"]}
        body(app)
        path = os.path.join(WORK, tag + ".wav")
        r = app("export.run", path=path, format="wav", sample_rate=SR, bit_depth=24, dithering=False, start=0.0, end=end)
        app("job.wait", id=r["job_id"], timeout_ms=120000)
        x = read24(path)
        w = SR // 4
        return np.array([np.sqrt(np.mean(x[i:i + w] ** 2)) for i in range(0, int(end * SR) - w + 1, w)])
    except Exception:
        traceback.print_exc()
        check("%s raised" % tag, False)
        return np.zeros(int(end * 4))
    finally:
        app.close()


def same(label, ref, got, tol=0.15):
    d = np.max(np.abs(ref - got)) / max(ref.max(), 1e-9)
    check("%s (peak %.3f, largest difference %.1f %%)" % (label, ref.max(), 100 * d), ref.max() > 1e-3 and d < tol,
          "\n  ref %s\n  got %s" % (np.round(ref, 3), np.round(got, 3)))


def sounds():
    print("\n-- sound --", flush=True)

    def inst(a, *ids):
        for i in ids:
            a("instrument.set", id=i, **a.inst)

    def plain(a):
        inst(a, a.clip(0.0))

    def cut(a):
        m = a.clip(0.0); inst(a, m); a("object.split_at", ids=[m], seconds=4.0)

    def cut_join(a):
        m = a.clip(0.0); inst(a, m)
        a("group.heal", ids=a("object.split_at", ids=[m], seconds=3.4)["ids"])

    def carved(a):
        m = a.clip(0.0); inst(a, m)
        a("timesel.set", start=0, end=2, lanes=[0]); a("timesel.delete")

    def loop(a):
        m = a.clip(0.0, n=3); inst(a, m)
        a("object.set_loop", id=m, enabled=True); a("object.trim", id=m, start=0.0, duration=12.0)
        return m

    def loop_cut(a):
        a("object.split_at", ids=[loop(a)], seconds=4.0)

    def loop_trim(a):
        a("object.trim", id=loop(a), start=4.0, duration=8.0)

    def loop_off(a):
        m = loop(a); a("object.trim", id=m, start=4.0, duration=8.0)
        a("object.set_loop", id=m, enabled=False); a("object.set_loop", id=m, enabled=True)

    # One instance per render (an instrument's tail leaks from one render to the next), a few at a time.
    with ThreadPoolExecutor(4) as pool:
        job = {n: pool.submit(sound, "s_" + n, f, end) for n, f, end in (
            ("plain", plain, 8.0), ("cut", cut, 8.0), ("join", cut_join, 8.0), ("carved", carved, 8.0),
            ("loop", loop, 12.0), ("loopcut", loop_cut, 12.0), ("looptrim", loop_trim, 12.0), ("loopoff", loop_off, 12.0))}
        got = {n: f.result() for n, f in job.items()}

    ref = got["plain"]
    same("S1 cut between two notes", ref, got["cut"])
    same("S2 cut through a note, then joined", ref, got["join"])
    c = got["carved"]
    check("S3 head carved: silence, then the following notes in place",
          c[:8].max() < 1e-5 and np.max(np.abs(c[9:] - ref[9:])) < 0.2 * ref.max(), "%s\n%s" % (np.round(ref, 3), np.round(c, 3)))

    ref = got["loop"]
    check("S4 the loop repeats its pattern every 3 s", np.max(np.abs(ref[:12] - ref[12:24])) < 0.25 * ref.max(), str(np.round(ref, 3)))
    same("S4 looped, cut in the middle of a cycle", ref, got["loopcut"])
    t = got["looptrim"]
    check("S5 looped, head trimmed: the rest in place", t[:16].max() < 1e-5
          and np.max(np.abs(t[17:] - ref[17:])) < 0.2 * ref.max(), "%s\n%s" % (np.round(ref, 3), np.round(t, 3)))
    u = got["loopoff"]
    check("S6 loop off and on again: the same", np.max(np.abs(u - t)) < 0.1 * ref.max(), "%s\n%s" % (np.round(t, 3), np.round(u, 3)))


run("windows", windows)
run("takes", takes)
run("loops", loops)
run("join", join)
if "--no-sound" not in sys.argv:
    sounds()
shutil.rmtree(WORK, ignore_errors=True)
print("\n%s" % ("ALL PASS (%d)" % TOTAL[0] if not FAILS else "%d FAILED of %d:\n  - %s" % (len(FAILS), TOTAL[0], "\n  - ".join(FAILS))))
sys.exit(1 if FAILS else 0)
