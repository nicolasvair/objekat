#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Monitoring a GROUP (`rec.monitor`, the speaker beside the [ o ]): its input live through its own chain.

Virtual card and virtual MIDI input ONLY. The level is the Main's (`stem.level`, peak, 60 dB = 1).

  A  audio, stopped: heard inside the group (its very first sample included), silent before and after, off = silent
  B  audio, playing: silent before, heard inside, silent after
  C  the group's chain: an FX, its volume, its mute, a solo elsewhere; a chain with latency at the group's start
  D  what it is added to: the Inputs tab's listening, a second group on the same input, a nested group
  E  recording: the take stays the raw input, is heard with the live, and an export has none of the live
  F  life: off by itself when the inputs close and back with them, undo of a deletion, refusals, not saved
  G  MIDI: the group's instrument, stopped and playing; a note held when the head leaves, when the monitoring
     is switched off, is ended

    ./scenario_group_monitor.py /path/to/objekat.app [parts]

`parts` runs some of them only, each needing nothing of the others: `A` (A to D), `E`, `F`, `G`.

Exit: 0 if every assertion passes, 1 if one fails, 2 on bad usage.
"""

import hashlib, os, re, shutil, struct, subprocess, sys, tempfile, time

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient, ObjekatError

if len(sys.argv) not in (2, 3):
    print(__doc__)
    sys.exit(2)

APP = sys.argv[1]
BIN = os.path.join(APP, "Contents", "MacOS", "objekat")
if not os.path.exists(BIN):
    print("not an app bundle: %s" % APP)
    sys.exit(2)

SETTINGS = os.path.expanduser("~/Library/objekat/Settings.xml")
ok, ko = 0, 0


def section(title):
    print("\n── %s " % title + "─" * max(4, 74 - len(title)))


def check(label, cond, detail=""):
    global ok, ko
    if cond:
        ok += 1
        print("  OK   %-66s" % label)
    else:
        ko += 1
        print("  FAIL %-66s %s" % (label, detail))


def digest():
    try:
        with open(SETTINGS, "rb") as f:
            # Loading an Audio Unit re-dates its record in the known plugins and moves it in the list:
            # nothing of ours. So the words are compared without the dates, whatever their order.
            words = re.sub(rb'infoUpdateTime="[^"]*"', b"", f.read()).split()
            return hashlib.sha256(b" ".join(sorted(words))).hexdigest()[:16]
    except FileNotFoundError:
        return None


def refused(c, cmd, **params):
    try:
        c.send(cmd, params or None)
        return None
    except ObjekatError as e:
        return e.code


def read_wav_float(path):
    """The float32 samples [frames, channels] of a 32-bit float WAV."""
    with open(path, "rb") as f:
        raw = f.read()
    pos, ch, data = 12, 1, b""
    while pos + 8 <= len(raw):
        cid, size = raw[pos:pos + 4], struct.unpack("<I", raw[pos + 4:pos + 8])[0]
        body = raw[pos + 8:pos + 8 + size]
        if cid == b"fmt ":
            ch = struct.unpack("<H", body[2:4])[0]
        elif cid == b"data":
            data = body
        pos += 8 + size + (size & 1)
    return np.frombuffer(data[:len(data) // 4 * 4], dtype="<f4").reshape(-1, ch)


def read_wav_24(path):
    """The samples [frames, channels] of a 24-bit WAV, as floats."""
    raw = open(path, "rb").read()
    pos, ch, data = 12, 1, b""
    while pos + 8 <= len(raw):
        cid, size = raw[pos:pos + 4], struct.unpack("<I", raw[pos + 4:pos + 8])[0]
        body = raw[pos + 8:pos + 8 + size]
        if cid == b"fmt ":
            ch = struct.unpack("<H", body[2:4])[0]
        elif cid == b"data":
            data = body
        pos += 8 + size + (size & 1)
    b = np.frombuffer(data[:len(data) // (3 * ch) * 3 * ch], dtype=np.uint8).reshape(-1, 3).astype(np.int32)
    v = (b[:, 0] << 8 | b[:, 1] << 16 | b[:, 2] << 24) >> 8
    return (v / 8388608.0).reshape(-1, ch)


def db(level):
    return level * 60 - 60


def near(a, b, eps):
    return abs(a - b) < eps


def seek(c, t):
    c.send("transport.stop")
    c.send("transport.seek", {"seconds": t})


def level(c, settle=0.35, window=0.4):
    """The Main's peak in dBFS over `window` seconds, after `settle`."""
    time.sleep(settle)
    c.send("stem.level")
    time.sleep(window)
    return db(c.send("stem.level", {"id": c.send("stem.list")["main"]})["level"])


def level_at(c, t):
    seek(c, t)
    return level(c)


def make_zone(c, start, end, lane, **src):
    c.send("timesel.set", {"start": start, "end": end, "lanes": [lane]})
    r = c.send("rec.drop", dict(src or {"first": 0, "count": 1}, lane=lane, time=(start + end) / 2))
    c.send("timesel.clear")
    return r["group"]


def monitor(c, zone, on=True):
    return c.send("rec.monitor", {"group": zone, "on": on})


def wait_pos(c, t):
    end = time.time() + 20
    while time.time() < end and c.send("transport.state")["position"] < t:
        time.sleep(0.02)


def sweep(c, start, end):
    """Plays from `start` to `end`: [(position, dBFS since the previous read)]."""
    main = c.send("stem.list")["main"]
    seek(c, start)
    time.sleep(0.4)
    c.send("transport.play")
    out, limit = [], time.time() + 30
    c.send("stem.level")
    while time.time() < limit:
        time.sleep(0.08)
        lv = c.send("stem.level", {"id": main})["level"]
        pos = c.send("transport.state")["position"]
        out.append((pos, db(lv)))
        if pos >= end:
            break
    c.send("transport.stop")
    return out


def loaded(c, pid):
    for _ in range(80):
        try:
            if c.send("debug.plugin_buses", {"plugin": pid}).get("loaded", True) is not False:
                return True
        except ObjekatError:
            pass
        time.sleep(0.25)
    return False


def lowpass(c, host):
    pid = c.send("plugin.add", {"host": host, "identifier": "aufx,lpas,appl"})["plugin"]["id"]
    assert loaded(c, pid)
    k = next(p["index"] for p in c.send("plugin.get_params", {"plugin": pid})["params"] if any(w in p["name"].lower() for w in ("cutoff", "coupure")))
    c.send("plugin.set_param", {"plugin": pid, "index": k, "value": 0.003})
    return pid


QUIET = -55
ONE = -12.04        # a sine of amplitude 0.25


def fresh(c, tmp, name):
    c.send("transport.stop")
    c.send("project.new")
    c.send("project.save_as", {"path": os.path.join(tmp, name, name + ".objekat.json")})
    c.send("audio.virtual.set_input", {"channel": 0, "signal": "sine", "frequency": 440, "amplitude": 0.25})


def part_audio(c, tmp):
    section("A  audio, stopped")
    fresh(c, tmp, "a")
    z = make_zone(c, 4, 8, 0)
    v = level_at(c, 6)
    check("not monitored: silent (%.1f dB)" % v, v < QUIET)
    st = monitor(c, z)
    check("rec.status lists it, the engine has it", st["monitored"] == [z] and st["monitored_live"] == [z], st)
    check("it does not arm", st["armed"] == [], st)
    v = level_at(c, 6)
    check("inside an EMPTY group: heard at unity (%.1f dB)" % v, near(v, ONE, 0.5))
    for t in (4.0, 4.0001, 7.99):
        v = level_at(c, t)
        check("at %.4f s: heard (%.1f dB)" % (t, v), near(v, ONE, 0.6))
    for t in (0.0, 3.9, 3.999, 8.0, 8.5):
        v = level_at(c, t)
        check("at %.3f s: silent (%.1f dB)" % (t, v), v < QUIET)
    odd = make_zone(c, 20.0000113, 22, 0)
    monitor(c, odd)
    v = level_at(c, 20.0000113)
    check("a start between two samples: heard on it (%.1f dB)" % v, near(v, ONE, 0.6))
    monitor(c, odd, False)
    v = level_at(c, 6)
    monitor(c, z, False)
    w = level_at(c, 6)
    check("switched off: silent (%.1f -> %.1f dB)" % (v, w), near(v, ONE, 0.5) and w < QUIET)

    section("B  audio, playing")
    monitor(c, z)
    s = sweep(c, 3.0, 9.0)
    before = [v for p, v in s if p < 3.9]
    inside = [v for p, v in s if 4.35 < p < 7.8]
    after = [v for p, v in s if p > 8.4]
    check("before the group: silent (%.1f dB)" % max(before), max(before) < QUIET)
    check("inside: heard without a hole (%.1f..%.1f dB, %d reads)" % (min(inside), max(inside), len(inside)),
          near(min(inside), ONE, 0.6) and near(max(inside), ONE, 0.6))
    check("after: silent (%.1f dB)" % max(after), max(after) < QUIET)

    section("C  the group's own chain")
    c.send("object.set_gain", {"ids": [z], "db": -12})
    v = level_at(c, 6)
    check("the group's volume at -12 dB (%.1f dB)" % v, near(v, ONE - 12, 0.6))
    c.send("object.set_gain", {"ids": [z], "db": 0})
    c.send("object.set_mute", {"ids": [z], "muted": True})
    v = level_at(c, 6)
    check("muted: silent (%.1f dB)" % v, v < QUIET)
    c.send("object.set_mute", {"ids": [z], "muted": False})
    c.send("solo.set", {"ids": [odd], "on": True})
    v = level_at(c, 6)
    check("another object soloed: silent (%.1f dB)" % v, v < QUIET)
    c.send("solo.clear")
    c.send("solo.set", {"ids": [z], "on": True})
    v = level_at(c, 6)
    check("itself soloed: heard (%.1f dB)" % v, near(v, ONE, 0.6))
    c.send("solo.clear")
    lim = c.send("plugin.add", {"host": z, "identifier": "aufx,lmtr,appl"})["plugin"]["id"]
    loaded(c, lim)
    time.sleep(0.5)
    v = level_at(c, 4.0)
    check("a limiter (latency) in the chain, head on the start: heard (%.1f dB)" % v, v > -20)
    c.send("plugin.remove", {"host": z, "plugin": lim})
    fx = lowpass(c, z)
    v = level_at(c, 6)
    check("a lowpass on the group is heard on the live (%.1f dB)" % v, QUIET - 30 < v < ONE - 9)
    c.send("plugin.remove", {"host": z, "plugin": fx})
    v = level_at(c, 6)
    check("removed: the bare input again (%.1f dB)" % v, near(v, ONE, 0.6))

    section("D  what it is added to")
    c.send("input.monitor", {"first": 0, "on": True})
    v = level_at(c, 6)
    check("with the Inputs tab's listening: both, +6 dB (%.1f dB)" % v, near(v, ONE + 6.02, 0.8))
    v = level_at(c, 1)
    check("outside the group: the Inputs tab alone (%.1f dB)" % v, near(v, ONE, 0.6))
    c.send("input.monitor", {"first": 0, "on": False})
    z2 = make_zone(c, 5, 7, 3)
    monitor(c, z2)
    v = level_at(c, 6)
    check("two groups on the same input add up (%.1f dB)" % v, near(v, ONE + 6.02, 0.8))
    v = level_at(c, 7.5)
    check("... where both exist only (%.1f dB)" % v, near(v, ONE, 0.6))
    monitor(c, z2, False)
    outer = c.send("group.create", {"ids": [z]})["id"]
    st = c.send("rec.status")
    check("grouped: still monitored", st["monitored"] == [z] and st["monitored_live"] == [z], st)
    for t in (4.0, 6.0):
        v = level_at(c, t)
        check("nested, at %.1f s: heard (%.1f dB)" % (t, v), near(v, ONE, 0.6))
    c.send("object.set_gain", {"ids": [outer], "db": -6})
    v = level_at(c, 6)
    check("... through the outer group's volume (%.1f dB)" % v, near(v, ONE - 6, 0.6))
    v = level_at(c, 8.5)
    check("... silent after it (%.1f dB)" % v, v < QUIET)


def part_record(c, tmp):
    section("E  recording and export")
    fresh(c, tmp, "e")
    z = make_zone(c, 0, 6, 0)
    fx = lowpass(c, z)
    monitor(c, z)
    c.send("rec.arm", {"group": z, "on": True})
    seek(c, 0)
    c.send("rec.start")
    wait_pos(c, 1.0)
    v = level(c, 0.1, 0.4)
    check("while recording: heard through the FX (%.1f dB)" % v, QUIET - 30 < v < ONE - 9 and v > -80)
    wait_pos(c, 4.5)
    take = c.send("rec.stop")["last_takes"][0]
    c.send("rec.arm", {"group": z, "on": False})
    x = read_wav_float(take["path"])[:, 0][int(0.5 * 48000):int(3.5 * 48000)]
    rms = float(np.sqrt(np.mean(x ** 2)))
    check("the take is the raw input (RMS %.4f = 0.1768)" % rms, abs(20 * np.log10(rms / 0.17678)) < 0.1, rms)
    check("still monitored after the take", c.send("rec.status")["monitored_live"] == [z])
    c.send("plugin.remove", {"host": z, "plugin": fx})
    c.send("audio.virtual.set_input", {"channel": 0, "signal": "sine", "frequency": 997, "amplitude": 0.25})
    s = [v for p, v in sweep(c, 0.0, 4.0) if 1.0 < p < 3.8]
    check("the take plays WITH the live (%.1f dB)" % max(s), near(max(s), ONE + 6.02, 1.0), s)
    path = os.path.join(tmp, "out.wav")
    seek(c, 2.0)
    r = c.send("export.run", {"format": "wav", "sample_rate": 48000, "bit_depth": 24, "dithering": False,
                              "start": 0.0, "end": 6.0, "path": path})
    c.send("job.wait", {"id": r["job_id"], "timeout_ms": 180000})
    y = read_wav_24(path)[:, 0]
    mid, tail = y[48000:3 * 48000], y[int(5.2 * 48000):int(5.9 * 48000)]
    pk = 20 * np.log10(np.max(np.abs(mid)) + 1e-9)
    tl = 20 * np.log10(np.max(np.abs(tail)) + 1e-9)
    check("the export has the take alone (%.1f dB)" % pk, near(pk, ONE, 0.5))
    check("... nothing where only the live sounds (%.1f dB)" % tl, tl < -90)
    v = level_at(c, 5.5)
    check("after the export: heard again (%.1f dB)" % v, near(v, ONE, 0.6))


def part_life(c, tmp):
    section("F  life")
    fresh(c, tmp, "f")
    z = make_zone(c, 2, 6, 0)
    monitor(c, z)
    c.send("input.disable")
    time.sleep(0.5)
    st = c.send("rec.status")
    v = level_at(c, 4)
    check("inputs closed: nothing live, silent (%.1f dB)" % v, st["monitored_live"] == [] and v < QUIET, st)
    c.send("input.enable")
    time.sleep(0.5)
    v = level_at(c, 4)
    check("open again: heard again (%.1f dB)" % v, near(v, ONE, 0.6) and c.send("rec.status")["monitored_live"] == [z])
    c.send("object.remove", {"ids": [z]})
    v = level_at(c, 4)
    check("group deleted: silent (%.1f dB)" % v, v < QUIET and c.send("rec.status")["monitored"] == [])
    c.send("edit.undo")
    v = level_at(c, 4)
    check("deletion undone: heard again (%.1f dB)" % v, near(v, ONE, 0.6), c.send("rec.status"))
    c.send("rec.assign", {"group": z})
    v = level_at(c, 4)
    st = c.send("rec.status")
    check("no input any more: monitoring off (%.1f dB)" % v, v < QUIET and st["monitored"] == [], st)
    check("a group without an input is refused", refused(c, "rec.monitor", group=z, on=True) == "invalid_state")
    check("switching off is always possible", refused(c, "rec.monitor", group=z, on=False) is None)
    c.send("edit.undo")
    monitor(c, z)
    c.send("project.save")
    path = os.path.join(tmp, "f", "f.objekat.json")
    text = open(path).read().lower()
    check("nothing about it in the file", "monitoredgroup" not in text)
    c.send("project.open", {"path": path})
    v = level_at(c, 4)
    check("reopened: off, silent (%.1f dB)" % v, v < QUIET and c.send("rec.status")["monitored"] == [])


def note(c, on, pitch=60):
    c.send("midi.virtual.send", {"events": [{"kind": "on" if on else "off", "note": pitch, "velocity": 120 if on else 0}]})


def part_midi(c, tmp):
    section("G  MIDI")
    fresh(c, tmp, "g")
    vid = c.send("midi.virtual.status")["device_id"]
    dls = next(p for p in c.send("plugin.list_available", {"instruments_only": True})["plugins"] if p["name"] == "DLSMusicDevice")
    z = make_zone(c, 4, 6, 0, midi=vid)
    c.send("instrument.set", {"id": z, "identifier": dls["identifier"], "format": dls["format"]})
    time.sleep(1.5)

    def struck(t):
        seek(c, t)
        time.sleep(0.5)
        note(c, True)
        v = level(c, 0.1, 0.4)
        note(c, False)
        time.sleep(1.5)
        return v
    v = struck(5)
    check("not monitored: silent (%.1f dB)" % v, v < QUIET)
    st = monitor(c, z)
    check("monitored on the engine", st["monitored_live"] == [z], st)
    ref = struck(5)
    check("stopped inside: the instrument is heard (%.1f dB)" % ref, ref > -40)
    v = struck(4.0)
    check("on the group's first sample: heard (%.1f dB)" % v, near(v, ref, 3))
    v = struck(3)
    check("before the group: silent (%.1f dB)" % v, v < QUIET)
    v = level_at(c, 5)
    check("... and nothing comes out on entering it (%.1f dB)" % v, v < QUIET)

    # Leaving with a key held: a hung note would still sound on the way back in.
    seek(c, 4.2)
    time.sleep(0.4)
    c.send("transport.play")
    wait_pos(c, 5.4)
    note(c, True)
    v = level(c, 0.1, 0.3)
    check("playing inside: heard (%.1f dB)" % v, near(v, ref, 6))
    wait_pos(c, 6.4)
    v = level(c, 0.1, 0.3)
    check("past the end: silent (%.1f dB)" % v, v < QUIET)
    seek(c, 5)
    time.sleep(0.8)
    v = level(c, 0, 0.4)
    check("back inside, key still down: the note was ended (%.1f dB)" % v, v < ref - 25, ref)
    note(c, False)

    # Jumping out while stopped, key held
    seek(c, 5)
    time.sleep(0.3)
    note(c, True)
    time.sleep(0.3)
    seek(c, 1)
    time.sleep(0.3)
    seek(c, 5)
    time.sleep(0.8)
    v = level(c, 0, 0.4)
    check("moved out and back, stopped: the note was ended (%.1f dB)" % v, v < ref - 25, ref)
    note(c, False)

    # The loop on the group itself, then one that starts before it: a key held through the wrap
    for a, b, kept in ((4, 6, True), (3, 6, False)):
        c.send("debug.transport_loop", {"start": a, "end": b, "enabled": True})
        seek(c, 5.2)
        time.sleep(0.4)
        c.send("transport.play")
        wait_pos(c, 5.5)
        note(c, True)
        time.sleep(0.6)
        end = time.time() + 5
        while time.time() < end and not 4.1 < c.send("transport.state")["position"] < 4.6:
            time.sleep(0.02)
        v = level(c, 0.6 if kept else 0.7, 0.3)
        note(c, False)
        c.send("transport.stop")
        time.sleep(1)
        if kept:
            check("loop = the group: the held key goes on over the wrap (%.1f dB)" % v, v > ref - 20, ref)
        else:
            check("loop from before the group: the held key was ended (%.1f dB)" % v, v < ref - 25, ref)
    c.send("debug.transport_loop", {"start": 4, "end": 6, "enabled": False})

    # Switched off with a key held (the control first: the same key, nothing switched, still sounds)
    seek(c, 5)
    time.sleep(1)
    note(c, True)
    time.sleep(1.1)
    v = level(c, 0, 0.4)
    check("control: a key held that long still sounds (%.1f dB)" % v, v > ref - 20, ref)
    note(c, False)
    time.sleep(1.5)
    note(c, True)
    time.sleep(0.3)
    monitor(c, z, False)
    time.sleep(0.8)
    v = level(c, 0, 0.4)
    check("switched off, key down: the note was ended (%.1f dB)" % v, v < ref - 25, ref)
    note(c, False)
    monitor(c, z)
    v = struck(5)
    check("on again: heard (%.1f dB)" % v, near(v, ref, 3))

    # Armed as well: the notes are captured as played, and a take plays with the live
    c.send("rec.arm", {"group": z, "on": True})
    seek(c, 3)
    c.send("rec.start")
    wait_pos(c, 4.5)
    note(c, True, 64)
    v = level(c, 0.05, 0.3)
    note(c, False, 64)
    wait_pos(c, 6.3)
    take = c.send("rec.stop")["last_takes"][0]
    c.send("rec.arm", {"group": z, "on": False})
    check("recording: heard (%.1f dB), one note captured" % v, near(v, ref, 6) and [n["pitch"] for n in take["notes"]] == [64], take)
    s = [x for p, x in sweep(c, 3.0, 6.5) if 4.4 < p < 5.9]
    check("the take plays through the same instrument (%.1f dB)" % max(s), near(max(s), ref, 6))


before = digest()
SOCK = "/tmp/objk-grpmon-%d.sock" % os.getpid()
if os.path.exists(SOCK):
    os.remove(SOCK)
tmp = tempfile.mkdtemp(prefix="objk-grpmon-")
proc = subprocess.Popen([BIN, "--headless", "--api", "--no-recent", "--language=en", "--virtual-audio",
                         "--virtual-midi", "--socket=" + SOCK], stdout=subprocess.DEVNULL,
                        stderr=open(os.path.join(tmp, "app.err"), "w"),
                        env=dict(os.environ, OBJ_SKIP_REAL_CARD="1"))
try:
    for _ in range(160):
        if os.path.exists(SOCK):
            break
        time.sleep(0.25)
    with ObjekatClient(SOCK) as c:
        c.send("debug.export_keeps_solo", {"on": True})   # a file ignores the solo (S-EXP-04): this is how it is heard
        c.send("input.enable")
        parts = sys.argv[2] if len(sys.argv) == 3 else "AEFG"
        for letter, part in (("A", part_audio), ("E", part_record), ("F", part_life), ("G", part_midi)):
            if letter in parts:
                part(c, tmp)
    check("the app is still there", proc.poll() is None)
finally:
    proc.terminate()
    try:
        proc.wait(timeout=20)
    except subprocess.TimeoutExpired:
        proc.kill()
    shutil.rmtree(tmp, ignore_errors=True)
check("Settings.xml says what it said", digest() == before)
print("\n%d passed, %d failed" % (ok, ko))
sys.exit(1 if ko else 0)
