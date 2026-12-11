#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""The release tail of a MIDI object rings past its end (it used to be cut dead at the edge).

  A  a note cut by the object's end (object 0-1 s): after 1.0 the render matches the same note in an
     object long enough to hold its whole release (0-3 s), to 1 dB, segment by segment
  B  a fade-out drawn on the object is the cut that was asked for: silent past the end again
  C  the fade-out cleared: the tail comes back (the window follows the fade, not only a load)
  D  the object moved: the tail moves with it (nothing heard at the old place, the tail at the new)
  E  past end + tail (3 s by default) nothing rings: no stuck note, even for a note held across the end

    ./scenario_midi_release_tail.py /path/to/objekat.app

Headless only (`--headless --virtual-audio --virtual-midi`, never a window); DLSMusicDevice as instrument.
Exit: 0 if every assertion passes, 1 otherwise, 2 on bad usage.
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
WORK = tempfile.mkdtemp(prefix="objk-tail-")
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


sock = "/tmp/objk-tail-%d.sock" % os.getpid()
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
    spb = 60.0 / c.send("transport.state")["tempo"]

    def scene(start, end, note_len=1.0):
        c.send("project.new")
        m = c.send("midi.create_clip", {"start": start, "end": end, "lane": 0})["id"]
        old = c.send("midi.list_notes", {"id": m})["notes"]
        if old:
            c.send("midi.delete_notes", {"id": m, "note_ids": [n["id"] for n in old]})
        c.send("midi.add_note", {"id": m, "pitch": 60, "start_beat": 0.0, "length_beats": note_len / spb,
                                 "velocity": 110})
        c.send("instrument.set", {"id": m, "identifier": dls["identifier"], "format": dls["format"]})
        c.send("wait_idle", {"timeout_ms": 15000})
        return m

    def render(tag, end=5.0):
        c.send("wait_idle", {"timeout_ms": 15000})
        path = os.path.join(WORK, tag + ".wav")
        r = c.send("export.run", {"path": path, "format": "wav", "sample_rate": SR, "bit_depth": 24,
                                  "dithering": False, "start": 0.0, "end": end})
        c.send("job.wait", {"id": r["job_id"], "timeout_ms": 120000})
        return read(path)

    SEGS = [(1.0, 1.05), (1.05, 1.3), (1.3, 2.0), (2.0, 3.0)]

    print("\n── A  the tail rings past the end")
    scene(0.0, 3.0); ref = render("ref")
    m = scene(0.0, 1.0); cut = render("cut")
    check("before the end, identical", abs(db(cut, 0.2, 0.9) - db(ref, 0.2, 0.9)) < 0.5)
    for a, b in SEGS:
        check("%.2f-%.2f s: %.1f dB, reference %.1f dB" % (a, b, db(cut, a, b), db(ref, a, b)),
              abs(db(cut, a, b) - db(ref, a, b)) < 1.0)

    print("\n── B  a fade-out drawn = the cut asked for")
    c.send("object.set_fade", {"id": m, "out": 0.2})
    x = render("fade")
    check("inside the fade, sound (0.8-0.9 s): %.1f dB" % db(x, 0.8, 0.9), db(x, 0.8, 0.9) > -80)
    check("past the end, silence (1.0-3.0 s): %.1f dB" % db(x, 1.0, 3.0), db(x, 1.0, 3.0) < -120)

    print("\n── C  the fade cleared: the tail comes back")
    c.send("object.set_fade", {"id": m, "out": 0.0})
    x = render("nofade")
    check("1.05-1.3 s: %.1f dB, reference %.1f dB" % (db(x, 1.05, 1.3), db(ref, 1.05, 1.3)),
          abs(db(x, 1.05, 1.3) - db(ref, 1.05, 1.3)) < 1.0)

    print("\n── D  the object moved: the tail moves with it")
    c.send("object.move", {"id": m, "start": 2.0})
    x = render("moved", 6.0)
    check("nothing left at the old place (0-1.9 s): %.1f dB" % db(x, 0.0, 1.9), db(x, 0.0, 1.9) < -120)
    check("the tail at the new one (3.05-3.3 s): %.1f dB, reference %.1f dB" % (db(x, 3.05, 3.3), db(ref, 1.05, 1.3)),
          abs(db(x, 3.05, 3.3) - db(ref, 1.05, 1.3)) < 1.0)

    print("\n── E  nothing rings past end + tail")
    scene(0.0, 1.0, note_len=4.0); x = render("held", 6.0)
    check("a note held across the end still decays after it (1.3-2.0 s < 1.0-1.05 s)",
          db(x, 1.3, 2.0) < db(x, 1.0, 1.05) - 6, (db(x, 1.0, 1.05), db(x, 1.3, 2.0)))
    check("past end + 3 s, silence (4.1-6.0 s): %.1f dB" % db(x, 4.1, 6.0), db(x, 4.1, 6.0) < -120)
finally:
    c.close(); proc.terminate()

print("\n%d/%d passed" % (sum(RESULTS), len(RESULTS)))
sys.exit(0 if all(RESULTS) else 1)
