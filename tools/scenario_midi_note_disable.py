#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""DISABLED MIDI notes (format 51): kept in the model, drawn greyed, never heard.

Measured through exports (24-bit WAV re-read) on a MIDI clip carrying Apple's DLSMusicDevice:

  D1  baseline: both notes sound
  D2  midi.set_notes_enabled false on the second note: list_notes says disabled, its window is silent,
      the first note untouched; the file says `disabled: true` on that note only, format 51
  D3  undo: the note is enabled again and sounds
  D4  re-enabled by the command: it sounds
  D5  the saved project reopened: the note is still disabled and still silent
  D6  copy / paste of the notes into another clip: the copy of the disabled note is disabled and silent
  D7  consolidation: the disabled note is not in the wave

Each measurement runs in its OWN app instance (the instrument's tail leaks between two renders of one instance,
@see scenario_midi_mute.py).

    ./scenario_midi_note_disable.py /path/to/objekat.app

Exit: 0 if every assertion passes, 1 otherwise, 2 on bad usage.
"""

import json, os, shutil, struct, subprocess, sys, tempfile, time, traceback

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient, ObjekatError

if len(sys.argv) < 2:
    print(__doc__)
    sys.exit(2)

APP = sys.argv[1]
BIN = os.path.join(APP, "Contents", "MacOS", "objekat")
if not os.path.exists(BIN):
    print("not an app bundle: %s" % APP)
    sys.exit(2)

SR = 48000
WORK = tempfile.mkdtemp(prefix="objk-notedis-")
FAILS = []
TOTAL = [0]

WA = (0.45, 1.45)     # note A: pitch 60 at 0.5 s
WB = (5.95, 6.95)     # note B: pitch 72 at 6.0 s (far enough for A's tail to have died)
SILENT = 2e-6
LOUD = 1e-3


def check(label, ok, detail=""):
    TOTAL[0] += 1
    if ok:
        print("ok    " + label)
    else:
        FAILS.append(label)
        print("FAIL  %s  %s" % (label, detail))


class App:
    def __init__(self, tag):
        self.sock = "/tmp/objk-notedis-%d-%s.sock" % (os.getpid(), tag)
        if os.path.exists(self.sock):
            os.remove(self.sock)
        self.err = os.path.join(WORK, "app-%s.err" % tag)
        self.proc = subprocess.Popen(
            [BIN, "--headless", "--api", "--no-recent", "--language=en", "--virtual-audio", "--virtual-midi",
             "--socket=" + self.sock],
            stdout=subprocess.DEVNULL, stderr=open(self.err, "w"), env=dict(os.environ, OBJ_SKIP_REAL_CARD="1"))
        for _ in range(240):
            if os.path.exists(self.sock):
                break
            time.sleep(0.25)
        self.c = ObjekatClient(self.sock).connect()
        self.c.send("project.new")
        insts = self.c.send("plugin.list_available", {"instruments_only": True})["plugins"]
        dls = next(p for p in insts if p["name"] == "DLSMusicDevice")
        self.inst = {"identifier": dls["identifier"], "format": dls["format"]}
        self.spb = 60.0 / self.c.send("transport.state")["tempo"]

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


def read_wav(path):
    raw = open(path, "rb").read()
    pos, fmt, data = 12, None, b""
    while pos + 8 <= len(raw):
        cid, size = raw[pos:pos + 4], struct.unpack("<I", raw[pos + 4:pos + 8])[0]
        body = raw[pos + 8:pos + 8 + size]
        if cid == b"fmt ":
            fmt = struct.unpack("<HHIIHH", body[:16])
        elif cid == b"data":
            data = body
        pos += 8 + size + (size & 1)
    tag, ch, sr, _, _, bits = fmt
    if tag == 3 and bits == 32:
        x = np.frombuffer(data[:len(data) // 4 * 4], dtype="<f4").astype(np.float64)
    elif bits == 24:
        n = len(data) // 3
        b = np.frombuffer(data[:n * 3], dtype=np.uint8).reshape(n, 3).astype(np.int32)
        v = b[:, 0] | (b[:, 1] << 8) | (b[:, 2] << 16)
        x = np.where(v & 0x800000, v - 0x1000000, v).astype(np.float64) / 8388608.0
    else:
        raise ValueError("unsupported wav %r" % (fmt,))
    return x.reshape(-1, ch)


def wave_signal(w):
    if w.endswith(".flac"):
        wav = os.path.join(WORK, os.path.basename(w) + ".dec.wav")
        subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEI24", w, wav], check=True)
        w = wav
    return read_wav(w)


def rms(x, a, b):
    s = x[int(a * SR):int(b * SR)]
    return float(np.sqrt(np.mean(s ** 2))) if s.size else 0.0


def export(app, name, start=0.0, end=8.0):
    path = os.path.join(WORK, name + ".wav")
    if os.path.exists(path):
        os.remove(path)
    r = app.c.send("export.run", {"path": path, "format": "wav", "sample_rate": SR, "bit_depth": 24,
                                  "dithering": False, "start": start, "end": end})
    job = app.c.send("job.wait", {"id": r["job_id"], "timeout_ms": 120000})
    if job.get("result", {}).get("phase") == "failed":
        return np.zeros((int((end - start) * SR), 2))
    return read_wav(path)


def wait_job(app, r):
    job = app.c.send("job.wait", {"id": r["job_id"], "timeout_ms": 180000})
    res = job.get("result", {})
    return res.get("phase") != "failed" and "error" not in res, res


def scene(app, start=0.0, lane=0):
    """One MIDI clip [start, start + 8 s] with its own instrument: A (60) at +0.5 s, B (72) at +6.0 s."""
    m = app.c.send("midi.create_clip", {"start": start, "end": start + 8.0, "lane": lane})["id"]
    a = app.c.send("midi.add_note", {"id": m, "pitch": 60, "start_beat": 0.5 / app.spb,
                                     "length_beats": 0.4 / app.spb, "velocity": 127})["note"]["id"]
    b = app.c.send("midi.add_note", {"id": m, "pitch": 72, "start_beat": 6.0 / app.spb,
                                     "length_beats": 0.4 / app.spb, "velocity": 127})["note"]["id"]
    app.c.send("instrument.set", {"id": m, **app.inst})
    return m, a, b


def notes(app, m):
    return {n["id"]: n for n in app.c.send("midi.list_notes", {"id": m})["notes"]}


def levels(x, shift=0.0):
    return rms(x, WA[0] + shift, WA[1] + shift), rms(x, WB[0] + shift, WB[1] + shift)


def run(tag, body):
    print("\n── %s ──" % tag)
    app = App(tag)
    try:
        body(app)
    except Exception:
        traceback.print_exc()
        check("%s raised" % tag, False)
    finally:
        app.close()


PROJ = os.path.join(WORK, "proj", "dis.objekat")


def d1(app):
    scene(app)
    la, lb = levels(export(app, "d1"))
    check("D1 baseline: A sounds (%.4f), B sounds (%.4f)" % (la, lb), la > LOUD and lb > LOUD)


def d2(app):
    m, a, b = scene(app)
    r = app.c.send("midi.set_notes_enabled", {"enabled": False, "note_ids": [b]})
    check("D2 one note changed", r.get("changed") == 1, str(r))
    ns = notes(app, m)
    check("D2 list_notes: B disabled, A enabled", ns[b]["disabled"] is True and ns[a]["disabled"] is False, str(ns))
    r = app.c.send("midi.set_notes_enabled", {"enabled": False, "note_ids": [b]})
    check("D2 disabling again changes nothing", r.get("changed") == 0, str(r))
    la, lb = levels(export(app, "d2"))
    check("D2 A still sounds (%.4f), disabled B is silent (%.2e)" % (la, lb), la > LOUD and lb < SILENT)
    app.c.send("project.save_as", {"path": PROJ})
    doc = json.load(open(PROJ))
    check("D2 saved: format 56", doc.get("version") == 56, str(doc.get("version")))
    clip = next(o for o in doc["items"] if o["id"].lower() == m.lower())
    by = {n["id"].lower(): n for n in clip["kind"]["notes"]}
    check("D2 saved: `disabled: true` on B, no key on A",
          by[b.lower()].get("disabled") is True and "disabled" not in by[a.lower()], json.dumps(clip["kind"]["notes"]))


def d3(app):
    m, a, b = scene(app)
    app.c.send("midi.set_notes_enabled", {"enabled": False, "note_ids": [b]})
    app.c.send("edit.undo")
    check("D3 undo: B enabled again", notes(app, m)[b]["disabled"] is False)
    la, lb = levels(export(app, "d3"))
    check("D3 after undo: B sounds (%.4f)" % lb, la > LOUD and lb > LOUD)


def d4(app):
    m, a, b = scene(app)
    app.c.send("midi.set_notes_enabled", {"enabled": False, "note_ids": [a, b]})
    r = app.c.send("midi.set_notes_enabled", {"enabled": True, "note_ids": [b]})
    check("D4 re-enable: one note changed", r.get("changed") == 1, str(r))
    la, lb = levels(export(app, "d4"))
    check("D4 A still disabled, silent (%.2e); B re-enabled, sounds (%.4f)" % (la, lb), la < SILENT and lb > LOUD)


def d5(app):
    app.c.send("project.open", {"path": PROJ})
    clips = [o for o in app.c.send("object.list")["objects"] if o.get("kind") == "midi"]
    check("D5 reopened: one MIDI clip", len(clips) == 1, str(clips))
    ns = list(notes(app, clips[0]["id"]).values())
    dis = sorted(n["pitch"] for n in ns if n["disabled"])
    check("D5 reopened: B (72) still disabled", dis == [72], str(ns))
    la, lb = levels(export(app, "d5"))
    check("D5 reopened: A sounds (%.4f), B silent (%.2e)" % (la, lb), la > LOUD and lb < SILENT)


def d6(app):
    m, a, b = scene(app)
    app.c.send("midi.set_notes_enabled", {"enabled": False, "note_ids": [b]})
    m2 = app.c.send("midi.create_clip", {"start": 0.0, "end": 8.0, "lane": 1})["id"]
    app.c.send("instrument.set", {"id": m2, **app.inst})
    app.c.send("midi.piano_roll", {"id": m, "open": True})
    app.c.send("midi.piano_roll", {"id": m2, "open": True})
    app.c.send("midi.select_notes", {"id": m, "note_ids": [a, b]})
    r = app.c.send("edit.copy")
    check("D6 copy: branch midi_notes", r.get("branch") == "midi_notes", str(r))
    app.c.send("midi.focus", {"id": m2, "time": 0.5})
    r = app.c.send("edit.paste")
    check("D6 paste: branch midi_notes", r.get("branch") == "midi_notes", str(r))
    ns = list(notes(app, m2).values())
    dis = sorted(n["pitch"] for n in ns if n["disabled"])
    check("D6 pasted: 2 notes, the copy of B disabled", len(ns) == 2 and dis == [72], str(ns))
    # Silence the source clip so that only the pasted copy is measured.
    app.c.send("midi.set_notes_enabled", {"enabled": False, "note_ids": [a]})
    # The copy lands at 0.5 s (the block starts at its first note): A' at 0.5 s, B' at 6.0 s.
    la, lb = levels(export(app, "d6"))
    check("D6 pasted A' sounds (%.4f), pasted B' silent (%.2e)" % (la, lb), la > LOUD and lb < SILENT)


def d7(app):
    m, a, b = scene(app)
    proj = os.path.join(WORK, "d7proj")
    app.c.send("project.save_as", {"path": os.path.join(proj, "d7.objekat")})
    app.c.send("midi.set_notes_enabled", {"enabled": False, "note_ids": [b]})
    ok, res = wait_job(app, app.c.send("consolidate.make", {"id": m}))
    check("D7 consolidation ran (%s)" % ("ok" if ok else res), ok)
    waves = []
    for root, _, files in os.walk(proj):
        waves += [os.path.join(root, f) for f in files
                  if f.endswith((".wav", ".flac")) and "consolidate" in root]
    check("D7 one wave written (%s)" % waves, len(waves) == 1)
    if len(waves) != 1:
        return
    la, lb = levels(wave_signal(waves[0]))
    check("D7 wave: A in it (%.4f), disabled B not (%.2e)" % (la, lb), la > LOUD and lb < SILENT)


def main():
    os.makedirs(os.path.dirname(PROJ), exist_ok=True)
    for tag, f in (("D1", d1), ("D2", d2), ("D3", d3), ("D4", d4), ("D5", d5), ("D6", d6), ("D7", d7)):
        run(tag, f)
    print("\n%d checks, %d failed" % (TOTAL[0], len(FAILS)))
    if FAILS:
        for f in FAILS:
            print("  FAIL " + f)
        return 1
    shutil.rmtree(WORK, ignore_errors=True)
    print("ALL PASS")
    return 0


if __name__ == "__main__":
    sys.exit(main())
