#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Where a take falls, whatever way the player listens to themselves (S-MID-04). Virtual card and virtual MIDI only.

A click of the project comes back through a "cable" (the virtual card's loopback). The take must hold it where the project
plays it, to the sample, when the input is heard: not at all, by the Inputs tab, by the group, by both; with and without a
plugin of 20 ms in the group's chain and in the input's; from a stop and punched in; at the three buffer sizes; in a loop,
at every lap.

MIDI: a virtual player lays a note at the moment each click is heard out of the card (`midi.virtual.send`, `click`).

    ./scenario_take_alignment.py /path/to/objekat.app [64|256|1024|loop|midi64|midi256|midi1024|midifar ...]

`complex:N` among them: the same with « Latence complexe » on and what is heard live at N samples (0 = the card's), the Main at 1024.

Exit: 0 if every assertion passes.
"""
import atexit, os, shutil, statistics, subprocess, sys, tempfile, time, wave

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient

APP, WANT = sys.argv[1], [w for w in sys.argv[2:] if not w.startswith("complex:")]
COMPLEX = next((int(w[8:]) for w in sys.argv[2:] if w.startswith("complex:")), None)
BIN = os.path.join(APP, "Contents", "MacOS", "objekat")
SR, LAG_MS, ko, serial = 48000, 20, 0, 0
WORK = tempfile.mkdtemp(prefix="objalign-")


def check(label, cond, detail=""):
    global ko
    print("%s %s%s" % ("ok   " if cond else "FAIL ", label, "" if cond else "   " + str(detail)[:300]), flush=True)
    ko += not cond


def app(*more, card="--virtual-audio"):
    global serial
    serial += 1
    sock = "/tmp/objal%d-%d.sock" % (os.getpid(), serial)
    p = subprocess.Popen([BIN, "--headless", "--api", "--no-recent", "--language=en", "--socket=" + sock, card, *more]
                        ,
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    atexit.register(p.kill)
    for _ in range(240):
        if os.path.exists(sock):
            break
        time.sleep(0.25)
    c = ObjekatClient(sock)
    c.connect()
    if COMPLEX is not None: c.send("audio.set_complex_latency", {"on": True, "input_latency": COMPLEX})
    return lambda m, **k: c.send(m, k or None)


def wait_pos(a, t):
    end = time.time() + 15
    while time.time() < end and a("transport.state")["position"] < t:
        time.sleep(0.02)


def project(a, name, at):
    """The project's clicks at the seconds `at`, on the Main."""
    a("project.new")
    a("project.save_as", path=os.path.join(WORK, name, name + ".objekat"))
    if COMPLEX is not None: a("stem.set_latency", id=a("stem.list")["main"], frames=1024)
    x = np.zeros(8 * SR, dtype="<i2")
    for t in at:
        x[int(t * SR)] = 16000
    f = os.path.join(WORK, name + ".wav")
    with wave.open(f, "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(SR); w.writeframes(x.tobytes())
    a("object.add", path=f, lane=5, start=0)


def zone(a, start, end, **src):
    a("timesel.set", start=start, end=end, lanes=[0])
    g = a("rec.drop", lane=0, time=(start + end) / 2, **(src or {"first": 0, "count": 1}))["group"]
    a("timesel.clear")
    return g


def lag(a, host):
    a("debug.add_test_plugin", host=host, type="latencyTester", latency_ms=LAG_MS)
    a("wait_idle", timeout_ms=5000)
    time.sleep(0.6)        # the engine reads the plugins' latency on a tick


def samples(path):
    """[frames, channels], 16, 24 or 32 bits float."""
    import struct
    raw, pos = open(path, "rb").read(), 12
    while pos + 8 <= len(raw):
        cid, size = raw[pos:pos + 4], struct.unpack("<I", raw[pos + 4:pos + 8])[0]
        if cid == b"fmt ":
            _, ch, sr, _, _, bits = struct.unpack("<HHIIHH", raw[pos + 8:pos + 24])
        elif cid == b"data":
            b = raw[pos + 8:pos + 8 + size]
        pos += 8 + size + (size & 1)
    n = len(b) // (ch * bits // 8) * ch
    if bits == 24:
        u = np.frombuffer(b[:n * 3], np.uint8).reshape(-1, 3).astype(np.int32)
        x = ((u[:, 0] << 8 | u[:, 1] << 16 | u[:, 2] << 24) >> 8) / 8388608.0
    else:
        x = np.frombuffer(b[:n * bits // 8], "<f4" if bits == 32 else "<i2").astype(float)
        if bits == 16:
            x = x / 32768
    return x.reshape(-1, ch), sr


def first_click(take, want):
    """The gap, in samples, between the first click of the take after `want` - 0.2 s and `want`."""
    x, sr = samples(take["path"])
    org = take["start"] - take["source_offset"]
    k = max(0, int((want - 0.2 - org) * sr))
    y = np.abs(x[k:, 0])
    hot = np.nonzero(y > 0.1)[0]
    return None if len(hot) == 0 else int(round((org + (k + hot[0]) / sr - want) * sr))


def listen(a, g, way):
    a("input.set_monitor_gain", first=0, db=-24)      # what is heard comes back by the cable: kept from circling
    a("input.monitor", first=0, on=way in ("input", "both"))
    a("rec.monitor", group=g, on=way in ("group", "both"))


def audio(bs):
    a = app()
    a("input.enable")
    a("audio.set_buffer_size", frames=bs)
    time.sleep(0.4)
    project(a, "a%d" % bs, (0.8,))
    a("audio.virtual.set_input", channel=0, signal="loopback")
    g = zone(a, 0, 4)
    a("object.set_gain", ids=[g], db=-18)      # what is heard comes back by the cable: kept from growing
    a("rec.arm", group=g, on=True)
    host = a("input.host", first=0)["host_id"]
    for step in ("no latency", "20 ms in the group", "20 ms in the group and in the input"):
        if step == "20 ms in the group": lag(a, g)
        if step.endswith("input"): lag(a, host)
        for way in ("none", "input", "group", "both"):
            listen(a, g, way)
            time.sleep(0.4)
            for mode in ("cold", "punch"):
                a("transport.seek", seconds=0)
                if mode == "punch":
                    a("transport.play"); wait_pos(a, 0.2)
                a("rec.start"); wait_pos(a, 1.15)
                e = first_click(a("rec.stop")["last_takes"][0], 0.8)
                a("edit.undo")
                check("bs %d, %s, heard by %s, %s: %s sample(s)" % (bs, step, way, mode, e), e is not None and abs(e) <= 1, e)
    return a


def loop():
    a = app()
    a("input.enable")
    project(a, "loop", (1.0,))
    a("audio.virtual.set_input", channel=0, signal="loopback")
    g = zone(a, 0, 4)
    a("object.set_gain", ids=[g], db=-18)
    a("rec.arm", group=g, on=True)
    for step in ("no latency", "20 ms in the group"):
        if step != "no latency": lag(a, g)
        for way in ("none", "input", "group"):
            listen(a, g, way)
            time.sleep(0.4)
            a("debug.transport_loop", start=0.5, end=2.0, enabled=True)
            a("transport.seek", seconds=0); a("rec.start"); time.sleep(6.2)
            takes = sorted(a("rec.stop")["last_takes"], key=lambda t: t["pass"])
            a("debug.transport_loop", enabled=False)
            e = [first_click(t, 1.0) for t in takes[:3]]
            for _ in takes: a("edit.undo")
            check("loop, %s, heard by %s: three laps %s" % (step, way, e), len(e) == 3 and all(v is not None and abs(v) <= 1 for v in e), e)


def midi(bs, card="--virtual-audio"):
    """A note played at the very moment each click is HEARD out of the card."""
    a = app("--virtual-midi", card=card)
    a("input.enable")
    a("audio.set_buffer_size", frames=bs)
    time.sleep(0.4)
    at = [0.7 + 0.1513 * k for k in range(16)]
    project(a, "m%d" % bs, at)
    dev = next(d["id"] for d in a("input.list.midi_inputs")["midi_inputs"] if d["virtual"])
    g = zone(a, 0, 6, midi=dev)
    dls = next(p for p in a("plugin.list_available", instruments_only=True)["plugins"] if p["name"] == "DLSMusicDevice")
    a("instrument.set", id=g, identifier=dls["identifier"], format=dls["format"])
    a("object.set_gain", ids=[g], db=-60)            # its sound must not pass for a click
    a("rec.arm", group=g, on=True)
    time.sleep(1.5)
    for step in ("no latency", "20 ms in the group"):
        if step != "no latency": lag(a, g)
        for on in (False, True):
            a("rec.monitor", group=g, on=on)
            time.sleep(0.4)
            for mode in ("cold", "punch"):
                a("transport.seek", seconds=0)
                a("midi.virtual.send", events=[e for k in range(16) for e in (
                    {"kind": "on", "note": 40 + k, "velocity": 90, "click": k + 1},
                    {"kind": "off", "note": 40 + k, "velocity": 0, "click": k + 1, "delay_ms": 40})])
                if mode == "punch":
                    a("transport.play"); wait_pos(a, 0.2)
                a("rec.start"); wait_pos(a, at[-1] + 0.25)
                take = a("rec.stop")["last_takes"][0]
                a("edit.undo")
                got = {n["pitch"]: n["start_beat"] / 2 for n in take["notes"]}        # 120 to the minute
                gaps = [1000 * (got[40 + k] + take["start"] - take["source_offset"] - at[k]) for k in range(16) if 40 + k in got]
                m = statistics.median(gaps) if gaps else 99
                check("MIDI bs %d, %s, heard by the group %s, %s: %.2f ms (%.2f to %.2f), %d notes"
                      % (bs, step, on, mode, m, min(gaps or [0]), max(gaps or [0]), len(gaps)), len(gaps) == 16 and abs(m) < 1.5)


if __name__ == "__main__":
    todo = {"64": lambda: audio(64), "256": lambda: audio(256), "1024": lambda: audio(1024), "loop": loop, "midi64": lambda: midi(64), "midi256": lambda: midi(256),
            "midi1024": lambda: midi(1024),
            "midifar": lambda: midi(256, "--virtual-audio=inlat:300,outlat:960")}
    for k, f in todo.items():
        if not WANT or k in WANT:
            print("— " + k); f()
    shutil.rmtree(WORK, ignore_errors=True)
    print("\n" + ("ALL PASS" if not ko else "%d FAILED" % ko))
    sys.exit(1 if ko else 0)
