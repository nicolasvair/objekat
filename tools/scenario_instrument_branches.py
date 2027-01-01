#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""One branch per instrument (docs/spec, M-MID-48 to 50, S-MID-11; E-MID-15). On a MIDI clip and on a MIDI group.

  B1  two instruments: +6.02 dB over one; the engine's chain agrees with the model (debug.chain_audit)
  B2  an effect in ONE branch touches that instrument only (a fixed gain: the sum is computed, not guessed)
  B3  the branch's gain and mute
  B4  an effect AFTER the branches is common to both
  B5  a latency in one branch: the other waits for it (the sum is that of B1, to the sample)
  B6  the instrument removed: its branch stays, silent, its effect too; set again: it goes back there, heard through it
  B7  an instrument dropped on the branch that has one replaces it, the effect stays
  B8  the branch removed: instrument and effects go; one is left, without block, its effects ahead of the common ones
  B9  saved and reopened: same branches, same sound
  B10 a project from before format 62 (two instruments, no branch): bare branches at 0 dB, the same sound

    ./scenario_instrument_branches.py /path/to/objekat.app

Headless, DLSMusicDevice. Exit: 0 if every assertion passes, 1 otherwise.
"""
import glob, json, math, os, subprocess, sys, tempfile, time, wave
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from objekat_cli import ObjekatClient, ObjekatError

if len(sys.argv) < 2:
    print(__doc__); sys.exit(2)
BIN = os.path.join(sys.argv[1], "Contents", "MacOS", "objekat")
SR = 48000
WORK = tempfile.mkdtemp(prefix="objk-branch-")
RESULTS = []


def check(label, ok, detail=""):
    RESULTS.append(bool(ok))
    print("  %s  %s%s" % ("ok  " if ok else "FAIL", label, "" if ok else "   -> %s" % (detail,)))


def read(path):
    w = wave.open(path)
    ch, raw = w.getnchannels(), w.readframes(w.getnframes())
    return [int.from_bytes(raw[i * 3:i * 3 + 3], "little", signed=True) / 8388608.0 for i in range(0, len(raw) // 3, ch)]


def lvl(x):
    s = x[int(0.1 * SR):int(0.9 * SR)]
    r = math.sqrt(sum(t * t for t in s) / max(1, len(s)))
    return 20 * math.log10(r) if r > 0 else -999.0


def gap(x, y):
    return max((abs(p - q) for p, q in zip(x, y)), default=1.0)


lin = lambda db: 10 ** (db / 20)
sock = "/tmp/objk-branch-%d.sock" % os.getpid()
proc = subprocess.Popen([BIN, "--headless", "--api", "--no-recent", "--language=en", "--virtual-audio",
                         "--socket=" + sock], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                        env=dict(os.environ, OBJ_SKIP_REAL_CARD="1"))
for _ in range(240):
    if os.path.exists(sock):
        break
    time.sleep(0.25)
c = ObjekatClient(sock).connect()
n = [0]


def render():
    c.send("wait_idle", {"timeout_ms": 15000})
    n[0] += 1
    path = os.path.join(WORK, "r%d.wav" % n[0])
    r = c.send("export.run", {"path": path, "format": "wav", "sample_rate": SR, "bit_depth": 24,
                              "dithering": False, "start": 0.0, "end": 1.2})
    job = c.send("job.wait", {"id": r["job_id"], "timeout_ms": 60000})
    return [0.0] * int(1.2 * SR) if job.get("result", {}).get("phase") == "failed" else read(path)


def part(name, on_group):
    print("\n━━ %s" % name)
    c.send("project.new")
    spb = 60.0 / c.send("transport.state")["tempo"]
    m = c.send("midi.create_clip", {"start": 0.0, "end": 1.0, "lane": 0})["id"]
    old = c.send("midi.list_notes", {"id": m})["notes"]
    if old:
        c.send("midi.delete_notes", {"id": m, "note_ids": [k["id"] for k in old]})
    c.send("midi.add_note", {"id": m, "pitch": 60, "start_beat": 0.0, "length_beats": 0.8 / spb, "velocity": 100})
    h = c.send("group.create", {"ids": [m]})["id"] if on_group else m
    ls = lambda: c.send("instrument.list", {"id": h})
    chain = lambda: c.send("plugin.list", {"host": h})["plugins"]

    def voice(i, **p):
        c.send("plugin.set_voice", {"host": h, "block": ls()["block"], "voice": i, **p})

    def gain(db, branch=None, kind="gainTester", **p):
        fx = c.send("debug.add_test_plugin", {"host": h, "type": kind, **({"gain_db": db} if db is not None else {}), **p})["plugin"]
        if branch is not None:
            r = c.send("plugin.drop_at", {"from": h, "plugin": fx, "host": h,
                                          "series": {"voice": ls()["block"], "index": branch}})
            assert r["placed"], r
        return fx

    def audit(label):
        c.send("wait_idle", {"timeout_ms": 15000})
        r = c.send("debug.chain_audit", {"host": h})
        check("%s: the engine laid the model's chain" % label, not r["differences"], r)

    def ratio(label, x, want):
        got = lin(lvl(x) - ref)
        check("%s: %.3f × one instrument (%.3f expected)" % (label, got, want), abs(got - want) < 0.02, got)

    c.send("instrument.set", {"id": h, **INST})
    one = render(); ref = lvl(one)
    check("B1 one instrument sounds (%.1f dB), no block" % ref, ref > -60 and ls()["block"] is None)
    c.send("instrument.add", {"id": h, **INST})
    two = render(); ids = [i["id"] for i in ls()["instruments"]]
    ratio("B1 two", two, 2.0)
    check("B1 two branches", ls()["branches"] == ids and ls()["block"] is not None, ls())
    audit("B1")

    fx = gain(-20, branch=1)
    ratio("B2 -20 dB in the second branch", render(), 1 + lin(-20))
    audit("B2")
    voice(0, gain_db=-12)
    ratio("B3 the first branch at -12 dB", render(), lin(-12) + lin(-20))
    voice(0, muted=True)
    ratio("B3 the first branch muted", render(), lin(-20))
    voice(0, gain_db=0, muted=False)
    common = gain(-6)
    ratio("B4 -6 dB after the branches", render(), (1 + lin(-20)) * lin(-6))
    c.send("edit.undo")
    check("B4 undone", common not in [p["id"] for p in chain()])

    lat = gain(None, branch=0, kind="latencyTester", latency_ms=20)
    time.sleep(0.6)          # it asks for a rebuild on its own timer
    c.send("plugin.toggle", {"host": h, "plugin": fx})
    x = render(); g = gap(x, two)
    check("B5 20 ms in one branch: the same sum (max %.1e)" % g, g < 1e-3, g)
    c.send("plugin.toggle", {"host": h, "plugin": fx})
    c.send("plugin.remove", {"host": h, "plugin": lat})

    c.send("instrument.remove", {"id": h, "plugin": ids[1]})
    check("B6 removed: the branch stays, empty", ls()["branches"] == [ids[0], None], ls()["branches"])
    check("B6 its effect too", fx in json.dumps(chain()))
    ratio("B6 the other one alone", render(), 1.0)
    audit("B6")
    c.send("instrument.set", {"id": h, **INST})
    b = ls()["branches"]
    check("B6 set again: in the empty branch", b[0] == ids[0] and b[1] not in (None, ids[1]), b)
    ratio("B6 heard through its effect", render(), 1 + lin(-20))

    c.send("instrument.set", {"id": h, "branch": 1, **INST})
    b2 = ls()["branches"]
    check("B7 replaced in its branch", b2[0] == ids[0] and b2[1] not in (None, b[1]), b2)
    ratio("B7 the effect stayed", render(), 1 + lin(-20))
    c.send("edit.undo")
    check("B7 undo: the one before", ls()["branches"] == b, ls()["branches"])
    ratio("B7 undo, still two heard", render(), 1 + lin(-20))
    audit("B7 undo")
    c.send("edit.redo")

    path = os.path.join(WORK, "p-" + ("g" if on_group else "c"), "b.objekat")
    c.send("project.save_as", {"path": path})
    c.send("project.new"); c.send("project.open", {"path": path}); c.send("wait_idle", {"timeout_ms": 20000})
    check("B9 reopened: same branches", ls()["branches"] == b2, ls()["branches"])
    ratio("B9 same sound", render(), 1 + lin(-20))

    common = gain(-6)
    voice(0, remove=True)
    check("B8 the first branch removed: one instrument, no block", [i["id"] for i in ls()["instruments"]] == [b2[1]]
          and ls()["block"] is None, ls())
    order = [p["id"] for p in chain()]
    check("B8 its effect before the common one", order == [fx, common], order)
    ratio("B8 heard through both", render(), lin(-26))
    audit("B8")
    c.send("edit.undo")
    check("B8 undo: both branches back", ls()["branches"] == b2, ls()["branches"])

    # An older file: the instruments and nothing else.
    c.send("plugin.remove", {"host": h, "plugin": common}); c.send("plugin.remove", {"host": h, "plugin": fx})
    c.send("project.save")
    stripped = [0]

    def strip(o):
        if isinstance(o, dict):
            for k in list(o):
                v = o[k]
                if k == "groupType":
                    del o[k]
                elif k == "plugins" and isinstance(v, list) and any(isinstance((p.get("rack") or {}).get("instrumentSlots"), list)
                                                                   for p in v if isinstance(p, dict)):
                    o[k] = [p for p in v if not (p.get("rack") or {}).get("instrumentSlots")]; stripped[0] += 1
                else:
                    strip(v)
        elif isinstance(o, list):
            for v in o:
                strip(v)
    for f in glob.glob(os.path.join(os.path.dirname(path), "**", "*"), recursive=True):
        if os.path.isfile(f) and open(f, "rb").read(1) == b"{":
            doc = json.load(open(f))
            if isinstance(doc, dict) and "items" in doc:
                strip(doc); doc["version"] = 61; json.dump(doc, open(f, "w"))
    check("B10 the file held the block (else this proves nothing)", stripped[0] >= 1, stripped)
    c.send("project.new"); c.send("project.open", {"path": path}); c.send("wait_idle", {"timeout_ms": 20000})
    check("B10 older file: two bare branches", ls()["branches"] == b2
          and [p.get("wet_db") for p in chain()] == [[0, 0]], (ls()["branches"], chain()))
    x = render(); g = gap(x, two)
    check("B10 same sound (max %.1e)" % g, g < 1e-3, g)


try:
    dls = next(p for p in c.send("plugin.list_available", {"instruments_only": True})["plugins"]
               if p["name"] == "DLSMusicDevice")
    INST = {"identifier": dls["identifier"], "format": dls["format"]}
    part("a MIDI clip", False)
    part("a MIDI group", True)
finally:
    c.close(); proc.terminate()
print("\n%d / %d" % (sum(RESULTS), len(RESULTS)))
sys.exit(0 if RESULTS and all(RESULTS) else 1)
