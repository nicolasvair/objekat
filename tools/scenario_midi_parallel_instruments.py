#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Several instruments PLAYED IN PARALLEL on one MIDI object (a layer: same notes, outputs summed).

  A  one instrument: the reference level
  B  instrument.add of the same instrument: two coherent copies summed → +6.0 dB, two distinct ids
  C  one of the two bypassed: back to the reference; on again: +6 dB
  D  one removed (instrument.remove + plugin): back to the reference; undo: +6 dB again
  E  saved and reopened: still two instruments, still +6 dB
  F  the release tail rings past the object's end with two instruments too
  G  instrument.remove without `plugin`: all go, nothing heard

    ./scenario_midi_parallel_instruments.py /path/to/objekat.app

Headless only (never a window); DLSMusicDevice as instrument. Exit: 0 if every assertion passes, 1 otherwise.
"""
import math, os, subprocess, sys, tempfile, time, wave
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from objekat_cli import ObjekatClient

if len(sys.argv) < 2:
    print(__doc__); sys.exit(2)
BIN = os.path.join(sys.argv[1], "Contents", "MacOS", "objekat")
if not os.path.exists(BIN):
    print("not an app bundle: %s" % sys.argv[1]); sys.exit(2)
SR = 48000
WORK = tempfile.mkdtemp(prefix="objk-par-")
RESULTS = []


def check(label, ok, detail=""):
    RESULTS.append(bool(ok))
    print("  %s  %s%s" % ("ok  " if ok else "FAIL", label, "" if ok else "   -> %s" % (detail,)))


def read(path):
    w = wave.open(path)
    ch, raw = w.getnchannels(), w.readframes(w.getnframes())
    n = len(raw) // 3
    return [int.from_bytes(raw[i * 3:i * 3 + 3], "little", signed=True) / 8388608.0 for i in range(0, n, ch)]


def db(x, a, b):
    s = x[int(a * SR):int(b * SR)]
    r = math.sqrt(sum(t * t for t in s) / max(1, len(s)))
    return 20 * math.log10(r) if r > 0 else -999.0


sock = "/tmp/objk-par-%d.sock" % os.getpid()
proc = subprocess.Popen([BIN, "--headless", "--api", "--no-recent", "--language=en", "--virtual-audio",
                         "--virtual-midi", "--socket=" + sock], stdout=subprocess.DEVNULL,
                        stderr=subprocess.DEVNULL, env=dict(os.environ, OBJ_SKIP_REAL_CARD="1"))
for _ in range(240):
    if os.path.exists(sock):
        break
    time.sleep(0.25)
c = ObjekatClient(sock).connect()
try:
    dls = next(p for p in c.send("plugin.list_available", {"instruments_only": True})["plugins"]
               if p["name"] == "DLSMusicDevice")
    INST = {"identifier": dls["identifier"], "format": dls["format"]}
    spb = 60.0 / c.send("transport.state")["tempo"]

    def render(tag, end=4.0):
        c.send("wait_idle", {"timeout_ms": 15000})
        path = os.path.join(WORK, tag + ".wav")
        if os.path.exists(path):
            os.remove(path)
        r = c.send("export.run", {"path": path, "format": "wav", "sample_rate": SR, "bit_depth": 24,
                                  "dithering": False, "start": 0.0, "end": end})
        job = c.send("job.wait", {"id": r["job_id"], "timeout_ms": 120000})
        if job.get("result", {}).get("phase") == "failed":
            return [0.0] * int(end * SR)
        return read(path)

    lvl = lambda x: db(x, 0.1, 0.9)

    c.send("project.new")
    m = c.send("midi.create_clip", {"start": 0.0, "end": 1.0, "lane": 0})["id"]
    old = c.send("midi.list_notes", {"id": m})["notes"]
    if old:
        c.send("midi.delete_notes", {"id": m, "note_ids": [n["id"] for n in old]})
    c.send("midi.add_note", {"id": m, "pitch": 60, "start_beat": 0.0, "length_beats": 0.8 / spb, "velocity": 100})

    print("\n── A  one instrument")
    c.send("instrument.set", {"id": m, **INST})
    ref = lvl(render("one"))
    check("the reference sounds: %.1f dB" % ref, ref > -60)

    print("\n── B  a second one in parallel")
    r = c.send("instrument.add", {"id": m, **INST})
    ids = [i["id"] for i in r["instruments"]]
    check("two instruments, two ids", len(ids) == 2 and ids[0] != ids[1], r)
    check("instrument.list agrees", [i["id"] for i in c.send("instrument.list", {"id": m})["instruments"]] == ids)
    two = lvl(render("two"))
    check("summed: %.2f dB over the reference (6.02 expected)" % (two - ref), abs(two - ref - 6.02) < 0.5)

    print("\n── C  bypass one")
    t = c.send("instrument.toggle", {"id": m, "plugin": ids[1]})
    check("bypassed", t["enabled"] is False, t)
    x = lvl(render("byp"))
    check("one heard: %.2f dB from the reference" % (x - ref), abs(x - ref) < 0.5)
    c.send("instrument.toggle", {"id": m, "plugin": ids[1]})
    x = lvl(render("byp_off"))
    check("both again: +%.2f dB" % (x - ref), abs(x - ref - 6.02) < 0.5)

    print("\n── D  remove one, undo")
    c.send("instrument.remove", {"id": m, "plugin": ids[0]})
    left = [i["id"] for i in c.send("instrument.list", {"id": m})["instruments"]]
    check("the other stays", left == [ids[1]], left)
    check("its branch stays, empty", c.send("instrument.list", {"id": m})["branches"] == [None, ids[1]])
    x = lvl(render("rm"))
    check("one heard: %.2f dB from the reference" % (x - ref), abs(x - ref) < 0.5)
    c.send("edit.undo")
    back = [i["id"] for i in c.send("instrument.list", {"id": m})["instruments"]]
    check("undo: both back, in order", back == ids, back)
    x = lvl(render("undo"))
    check("undo: +%.2f dB" % (x - ref), abs(x - ref - 6.02) < 0.5)

    print("\n── E  saved and reopened")
    path = os.path.join(WORK, "par.objekat")
    c.send("project.save_as", {"path": path})
    c.send("project.new")
    c.send("project.open", {"path": path})
    c.send("wait_idle", {"timeout_ms": 20000})
    back = [i["id"] for i in c.send("instrument.list", {"id": m})["instruments"]]
    check("two instruments after the reopening", back == ids, back)
    x = render("reopen")
    check("reopened: +%.2f dB" % (lvl(x) - ref), abs(lvl(x) - ref - 6.02) < 0.5)

    print("\n── F  the tail with two instruments")
    check("past the end (1.05-1.3 s): %.1f dB, not cut" % db(x, 1.05, 1.3), db(x, 1.05, 1.3) > -90)

    print("\n── G  remove all")
    c.send("instrument.remove", {"id": m})
    check("no instrument left", c.send("instrument.list", {"id": m})["instruments"] == [])
    x = lvl(render("none"))
    check("nothing heard: %.1f dB" % x, x < -120)
finally:
    c.close(); proc.terminate()

print("\n%d/%d passed" % (sum(RESULTS), len(RESULTS)))
sys.exit(0 if all(RESULTS) else 1)
