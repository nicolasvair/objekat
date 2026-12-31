#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""A MIDI FILE let go on the timeline (spec M-MID-24 to 30, I-MID-18, 19) — asserted headless through
`debug.file_drop` (DEBUG build only), the very function the timeline's drop calls once the files are read.

    ./scenario_midi_file_drop.py /path/to/objekat.app [file.mid]

The reading of the file itself is asserted by `test_midi_file.swift`. NOT covered: the ghost under the mouse and
the tempo question's window.

Exit: 0 if every assertion passes, 1 otherwise, 2 on bad usage.
"""
import json, math, os, struct, subprocess, sys, tempfile, time, wave

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient, ObjekatError

if len(sys.argv) < 2:
    print(__doc__)
    sys.exit(2)
BIN = os.path.join(sys.argv[1], "Contents", "MacOS", "objekat")
WORK = os.path.realpath(tempfile.mkdtemp(prefix="objk-midifile-"))
SOCK = "/tmp/objk-midif-%d.sock" % os.getpid()
FAILS = []


def check(label, ok, detail=""):
    print("ok    " + label if ok else "FAIL  %s  %s" % (label, detail))
    if not ok:
        FAILS.append(label)


def near(a, b, eps=1e-3):
    return abs(a - b) < eps


def smf(name, tracks, bpm=None, kind=1):
    """tracks: (name, [events]); each event is raw bytes, its delta included. 96 ticks a beat."""
    def chunk(i, b):
        return i + struct.pack(">I", len(b)) + b
    end = b"\0\xff\x2f\0"
    out = []
    if bpm:
        out.append(b"\0\xff\x51\x03" + struct.pack(">I", round(60e6 / bpm))[1:])
    for title, events in tracks:
        out.append((b"\0\xff\x03" + bytes([len(title)]) + title.encode() if title else b"") + b"".join(events))
    path = os.path.join(WORK, name)
    with open(path, "wb") as f:
        f.write(chunk(b"MThd", struct.pack(">HHH", kind, len(out), 96)) + b"".join(chunk(b"MTrk", t + end) for t in out))
    return path


def note(pitch, wait=0, beats=1, ch=0):
    return bytes([wait, 0x90 | ch, pitch, 100, 96 * beats, 0x80 | ch, pitch, 0])


def rms(path, t0, t1):
    with wave.open(path, "rb") as w:
        assert w.getsampwidth() == 3
        sr, n = w.getframerate(), w.getnchannels()
        w.setpos(int(t0 * sr))
        raw = w.readframes(int((t1 - t0) * sr))
    v = [int.from_bytes(raw[i:i + 3], "little", signed=True) / 8388608 for i in range(0, len(raw) - 2, 3 * n)]
    return math.sqrt(sum(x * x for x in v) / max(1, len(v)))


proc = subprocess.Popen([BIN, "--headless", "--api", "--no-recent", "--language=en", "--virtual-audio",
                         "--virtual-midi", "--socket=" + SOCK],
                        stdout=subprocess.DEVNULL, stderr=open(os.path.join(WORK, "app.err"), "w"),
                        env=dict(os.environ, OBJ_SKIP_REAL_CARD="1"))
try:
    for _ in range(240):
        if os.path.exists(SOCK):
            break
        time.sleep(0.25)
    c = ObjekatClient(SOCK).connect()
    send = c.send

    def fresh(grid="bpm", bpm=120):
        send("project.new")
        send("project.set_grid_mode", {"mode": grid})
        send("project.set_tempo", {"bpm": bpm})
        send("wait_idle", {"timeout_ms": 120000, "settle_ms": 200})

    def objects():
        return {o["id"]: o for o in send("object.list")["objects"]}

    def depth():
        return send("perf.census")["undo_depth"]

    def children(gid):
        send("group.expand", {"id": gid, "expanded": True})     # object.list shows what an open group holds
        return sorted((o for o in objects().values() if o.get("parent") == gid),
                      key=lambda o: o["lane"])

    def tempo():
        return send("project.set_tempo", {"bpm": send("transport.state")["tempo"]})["tempo"]

    two = smf("Two.mid", [("Bass", [note(40, beats=1)]), ("", [note(60, wait=96), bytes([0, 0xB0, 1, 64])])], bpm=90)
    one = smf("One.mid", [("Lead", [note(72)])])

    # 1. Two tracks at the project's tempo.
    fresh()
    d0 = depth()
    r = send("debug.file_drop", {"paths": [two], "lane": 0, "start": 2.0, "tempo": "project"})
    gid = r["placed"][0]["id"]
    kids = children(gid)
    check("two tracks: one group named after the file", len(r["placed"]) == 1 and r["placed"][0]["name"] == "Two", r)
    check("a clip per track, named, one lane each", [(k["name"], k["lane"]) for k in kids] == [("Bass", 0), ("Track 2", 1)], kids)
    check("the tracks start together", kids and all(near(k["start"], 2.0) for k in kids), kids)
    check("seconds at the project's tempo", near(objects()[gid]["duration"], 1.0), objects()[gid])
    notes = send("midi.list_notes", {"id": kids[1]["id"]})["notes"] if len(kids) > 1 else []
    check("the notes keep their beats", [(n["pitch"], n["start_beat"], n["length_beats"]) for n in notes] == [(60, 1, 1)], notes)
    state = json.dumps(send("project.get_state"))
    check("the expressions are there", '"cc1"' in state)
    check("the tempo has not moved, one undo point", near(tempo(), 120) and depth() == d0 + 1, (tempo(), depth()))
    send("edit.undo")
    check("one undo takes it all back", not objects())

    # 2. The file's tempo, in bars: the drop and what was there keep their bar.
    fresh()
    old = send("debug.file_drop", {"paths": [one], "lane": 3, "start": 4.0})["placed"][0]
    check("one track: a clip named after the file", old["name"] == "One", old)
    d0 = depth()
    r = send("debug.file_drop", {"paths": [two], "lane": 0, "start": 2.0, "tempo": "file"})
    objs = objects()
    check("file tempo taken", near(tempo(), 90), tempo())
    check("the drop keeps its bar", near(r["placed"][0]["start"], 2.0 * 120 / 90), r)
    check("what was there keeps its bar", near(objs[old["id"]]["start"], 4.0 * 120 / 90), objs[old["id"]])
    check("one undo point for both", depth() == d0 + 1, (d0, depth()))
    send("edit.undo")
    check("undo gives the tempo back too", near(tempo(), 120) and list(objects()) == [old["id"]]
          and near(objects()[old["id"]]["start"], 4.0), (tempo(), objects()))

    # 3. In seconds nothing slides.
    fresh("time")
    r = send("debug.file_drop", {"paths": [two], "lane": 0, "start": 2.0, "tempo": "file"})
    check("grid in seconds: the drop stays", near(r["placed"][0]["start"], 2.0) and near(objects()[r["placed"][0]["id"]]["duration"], 2 * 60 / 90), r)

    # 4. The question: asked only when the tempos differ, and unanswered nothing happens.
    fresh()
    d0 = depth()
    try:
        send("debug.file_drop", {"paths": [two]})
        check("a differing tempo asks", False)
    except ObjekatError:
        check("a differing tempo asks, nothing laid down", not objects() and depth() == d0)
    send("project.set_tempo", {"bpm": 90})
    check("same tempo: no question", len(send("debug.file_drop", {"paths": [two]})["placed"]) == 1)

    # 5. Refusals and mixes.
    fresh()
    bad = os.path.join(WORK, "bad.mid")
    open(bad, "wb").write(b"hello" * 50)
    wav = os.path.join(WORK, "a.wav")
    with wave.open(wav, "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(48000); w.writeframes(b"\0\0" * 48000)
    try:
        send("debug.file_drop", {"paths": [bad]})
        check("an unreadable file is refused", False)
    except ObjekatError:
        check("an unreadable file is refused", not objects())
    r = send("debug.file_drop", {"paths": [wav, one, bad]})
    check("with a sound: a row each, in order, the bad one left out",
          [(p["name"], p["lane"]) for p in r["placed"]] == [("a.wav", 0), ("One", 1)], r)
    r = send("debug.file_drop", {"paths": [one, one], "lane": 4, "mode": "sequential"})
    check("end to end", near(r["placed"][1]["start"], 0.5) and r["placed"][0]["lane"] == r["placed"][1]["lane"], r)

    # 5b. An MPE file: one clip, its notes with their curves, whatever the channels.
    zone = bytes([0, 0xB0, 101, 0, 0, 100, 6, 0, 6, 15])
    mpe = smf("Mpe.mid", [("Lead", [zone, bytes([0, 0xE1, 0, 64, 0, 0x91, 60, 100, 0, 0x92, 64, 100, 48, 0xE1, 0, 96, 48, 0x81, 60, 0, 0, 0x82, 64, 0])])], kind=0)
    fresh()
    r = send("debug.file_drop", {"paths": [mpe], "lane": 0, "start": 0.0})
    got = send("midi.list_notes", {"id": r["placed"][0]["id"]})
    curve = got["notes"][0].get("bend", []) if got["notes"] else []
    check("an MPE file: one clip, MPE on", len(r["placed"]) == 1 and got["mpe"] is True and [n["pitch"] for n in got["notes"]] == [60, 64], got)
    check("... the bend is the note's, in beats and semitones", len(curve) == 3 and near(curve[2][0], 0.5) and near(curve[2][1], 24, 0.01)
          and not got["notes"][1].get("bend"), got)

    # 6. Sound: one instrument on the group plays every track. And the file given, if any.
    for path, t1 in [(two, 1.0)] + [(p, 60.0) for p in sys.argv[2:]]:
        name = os.path.basename(path)
        fresh()
        gid = send("debug.file_drop", {"paths": [path], "tempo": "file"})["placed"][0]["id"]
        kids = children(gid)
        print("      %s: tempo %s, %s" % (name, tempo(), [(k["name"], len(send("midi.list_notes", {"id": k["id"]})["notes"]), round(k["duration"], 2)) for k in kids]))
        inst = [p for p in send("plugin.list_available", {"instruments_only": True})["plugins"] if p["name"] == "DLSMusicDevice"]
        if not inst:
            print("skip  no DLSMusicDevice")
            break
        send("instrument.set", {"id": gid, "identifier": inst[0]["identifier"]})
        send("wait_idle", {"timeout_ms": 120000, "settle_ms": 500})
        out = os.path.join(WORK, name + ".wav")
        job = send("export.run", {"path": out, "format": "wav", "sample_rate": 48000, "bit_depth": 24, "start": 0, "end": t1})
        send("job.wait", {"id": job["job_id"], "timeout_ms": 120000})
        level = rms(out, 0, t1)
        check("%s is heard through the group's instrument" % name, level > 1e-3, level)
    c.close()
finally:
    proc.terminate()
    try:
        proc.wait(15)
    except Exception:
        proc.kill()
    if os.path.exists(SOCK):
        os.remove(SOCK)
print("%d failure(s)" % len(FAILS))
sys.exit(1 if FAILS else 0)
