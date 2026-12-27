#!/usr/bin/env python3
"""Rules of docs/spec/moteur that no other scenario asserts, one section per rule, on exports read again in 24 bits.

    ./scenario_spec_sound.py --app=/path/to/objekat.app [--jobs=3] [SECTION ...]

  S-CRB-02  starting in the middle of a curve gives the right value at once
  M-PLG-04  several instruments on a MIDI clip or a group: every note plays them all, their outputs add up
  S-EDI-04  a clip whose file is gone is silent, the rest of the project plays
  S-EDI-06  reversed, a clip reads the same range of its file from its end to its start
  S-EXP-06  what goes over 0 dBFS is clipped in the file, not before
"""
import math, os, random, wave
from spec_scenario_common import *
import bridge_scenario_common as B

EPS = 2e-6
CURVE = 2e-5            # -94 dB: a curve is computed in steps that begin with the export


def noise(path, seconds, seed=1, amp=0.4):
    r = random.Random(seed)
    with wave.open(path, "wb") as w:
        w.setnchannels(1); w.setsampwidth(3); w.setframerate(SR)
        w.writeframes(b"".join(int(r.uniform(-amp, amp) * 8388607).to_bytes(3, "little", signed=True) for _ in range(int(seconds * SR))))
    return path


@section("S-CRB-02")
def start_in_a_curve(t):
    c = t.open()
    a = add(c, noise(t.path("n.wav"), 4.0))
    b = add(c, noise(t.path("m.wav"), 4.0, 2), lane=2)
    c("automation.set_points", id=a, param="volume", points=[{"t": 0.0, "v": 0.0}, {"t": 4.0, "v": -36.0}])
    c("automation.set_points", id=b, param="pan", points=[{"t": 0.0, "v": -100.0}, {"t": 4.0, "v": 100.0}])
    whole = c.export(t.path("whole.wav"), end=4.0)
    for at in (1.0, 2.5):
        part = c.export(t.path("from%g.wav" % at), start=at, end=4.0)
        tail = [ch[int(at * SR):] for ch in whole]
        t.check("started at %g s, the first 50 ms are those of the whole file" % at,
                louder([ch[:SR // 20] for ch in part], [ch[:SR // 20] for ch in tail]) < CURVE,
                louder([ch[:SR // 20] for ch in part], [ch[:SR // 20] for ch in tail]))
        t.check("…and the rest too", louder(part, tail) < CURVE, louder(part, tail))


@section("M-PLG-04")
def layered_instruments(t):
    c = t.open()
    synth = "AudioUnit:Synths/aumu,dls ,appl"
    m = c("midi.create_clip", start=0.0, end=3.0, lane=0)["id"]
    add(c, t.sine(seconds=0.5), start=2.4, lane=6)             # something to export when the clip is silent
    c("midi.add_note", id=m, pitch=60, start_beat=0.0, length_beats=4.0, velocity=100)
    c("instrument.add", id=m, identifier=synth)
    level = lambda n: B.rms(c.export(t.path(n), end=3.0)[0], 0.1, 1.5)
    one = level("one.wav")
    t.check("one instrument plays", one > 1e-3, one)
    c("instrument.add", id=m, identifier=synth)
    ids = [i["id"] for i in c("instrument.list", id=m)["instruments"]]
    t.check("two instruments are on the clip", len(ids) == 2, ids)
    db = 20 * math.log10(level("two.wav") / one)
    t.check("the same one twice plays 6 dB louder", abs(db - 6.02) < 0.5, db)
    c("instrument.toggle", id=m, plugin=ids[1])
    db = 20 * math.log10(max(1e-9, level("off.wav")) / one)
    t.check("one of the two turned off: the first alone", abs(db) < 0.3, db)
    c("edit.undo")
    db = 20 * math.log10(max(1e-9, level("undone.wav")) / one)
    t.check("⌘Z: both again", abs(db - 6.02) < 0.5, db)
    c("instrument.remove", id=m, plugin=ids[1])
    c("instrument.toggle", id=m, plugin=ids[0])
    t.check("a lone instrument turned off is silent", level("mute.wav") < 1e-5)
    c("edit.undo")
    db = 20 * math.log10(max(1e-9, level("back.wav")) / one)
    t.check("⌘Z turns it on again", abs(db) < 0.3, db)


@section("S-EDI-04")
def missing_file(t):
    c = t.open()
    gone = noise(t.path("gone.wav"), 3.0, 3); kept = noise(t.path("kept.wav"), 3.0, 4)
    a = add(c, gone); b = add(c, kept, lane=2)
    c("object.set_mute", ids=[a], muted=True)
    alone = c.export(t.path("alone.wav"))
    c("object.set_mute", ids=[a], muted=False)
    path = c("project.save_as", path=t.path("p", "p.objekat"))["path"]
    c("project.new")
    for root, _, files in os.walk(t.dir):
        for f in files:
            if f.startswith("gone"): os.remove(os.path.join(root, f))
    c("project.open", path=path)
    c.idle()
    t.check("both objects are there", len(c("object.list")["objects"]) == 2)
    after = c.export(t.path("after.wav"), end=3.0, allow_missing=True)
    t.check("the file is the one of the other object alone", louder(alone, after) < EPS, louder(alone, after))


@section("S-EDI-06")
def reversed_range(t):
    c = t.open()
    a = add(c, noise(t.path("n.wav"), 4.0, 5))
    c("object.set_source_offset", id=a, offset=0.5)
    c("object.set_duration", id=a, duration=2.0)
    fwd = c.export(t.path("fwd.wav"), end=2.0)
    c("object.set_reversed", id=a, reversed=True)
    c.idle(1.0)
    rev = c.export(t.path("rev.wav"), end=2.0)
    edge = 480                                              # the engine smooths the first and last instants of a block
    x = [ch[edge:-edge] for ch in rev]; y = [ch[::-1][edge:-edge] for ch in fwd]
    t.check("the same samples from the end to the start", louder(x, y) < 1e-4, louder(x, y))
    t.check("…which is not the forward clip", louder(x, [ch[edge:-edge] for ch in fwd]) > 0.1)
    c("object.set_reversed", id=a, reversed=False)
    c.idle(1.0)
    t.check("turned back, the first file", louder(c.export(t.path("back.wav"), end=2.0), fwd) < EPS)


@section("S-EXP-06")
def clipping(t):
    c = t.open()
    p = t.sine("s.wav", seconds=2.0, dbfs=-6.0)
    ids = [add(c, p, lane=2 * k) for k in range(3)]
    c("object.set_mute", ids=ids[1:], muted=True)
    one = c.export(t.path("one.wav"), end=2.0)
    c("object.set_mute", ids=ids[1:], muted=False)
    three = [[min(1.0, max(-1.0, 3 * v)) for v in ch] for ch in one]
    for bits, tol in ((24, 3e-6), (16, 4e-5)):
        got = c.export(t.path("three%d.wav" % bits), end=2.0, bit_depth=bits)
        t.check("%d bits: the sum cut at 0 dBFS, nothing else changed" % bits, louder(got, three) < tol, louder(got, three))
    g = c("group.create", ids=ids)["id"]
    c("object.set_gain", ids=[g], db=-12.0)
    want = [[3 * v * 10 ** (-12 / 20) for v in ch] for ch in one]
    got = c.export(t.path("group.wav"), end=2.0)
    t.check("a group that goes over inside and is turned down is not clipped", louder(got, want) < 1e-5, louder(got, want))


if __name__ == "__main__":
    main(__doc__)
