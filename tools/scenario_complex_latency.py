#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Where the Main and the stems leave, and « Latence complexe » (S-AUD-07 to 09, M-AUD-10 to 13, M-MIX-36). Virtual cards only.

  route    a stem on 1-2, on 3-4, nowhere, back to the Main; two stems on one pair add up, aligned whatever their latencies;
           its objects still feed the auxes of the Main; the Main on 3-4
  export   the same samples with the option off and on, whatever the latencies and the pairs
  dry      the same, with no plugin
  delay    a click of the project comes back by a cable and is heard live: the delay measured in what the card plays is the
           one announced, to the sample; straight, through a group, with a plugin of 20 ms in the group and on the Main
  live     while playing: listening switched, latencies, outputs, the option changed: playback goes on, no click, no lost block
  play     the same, with no input
  punch    record pressed while playing, a MIDI group heard, large cards: the take is there and starts where it was pressed,
           even while the listening of the lap before is still being switched
  absent   the card has no 3-4: the Main on 1-2, a stem silent, said; the card that has it comes: both play there again
  file     saved and opened: outputs, latencies, the lock of the category; one tab has it, the other the machine's; ⌘Z in one
           step; a project of before 58; refused during a recording

    ./scenario_complex_latency.py /path/to/objekat.app [section ...]

Exit: 0 if every assertion passes.
"""
import atexit, json, os, shutil, subprocess, sys, tempfile, time, wave

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient, ObjekatError

APP, WANT = sys.argv[1], sys.argv[2:]
BIN = os.path.join(APP, "Contents", "MacOS", "objekat")
SR, ko, serial = 48000, 0, 0
WORK = tempfile.mkdtemp(prefix="objcplx-")


def check(label, cond, detail=""):
    global ko
    print("%s %s%s" % ("ok   " if cond else "FAIL ", label, "" if cond else "   " + str(detail)[:400]), flush=True)
    ko += not cond


def app(card="in:2,out:4,sr:48000,bs:64", *more):
    global serial
    serial += 1
    sock = "/tmp/objcx%d-%d.sock" % (os.getpid(), serial)
    p = subprocess.Popen([BIN, "--headless", "--api", "--no-recent", "--language=en", "--socket=" + sock, "--virtual-audio=" + card, *more],
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, env=dict(os.environ, OBJ_AUDIO_PROBE="1"))
    atexit.register(p.kill)
    for _ in range(240):
        if os.path.exists(sock): break
        time.sleep(0.25)
    c = ObjekatClient(sock); c.connect()
    a = lambda m, **k: c.send(m, k or None)
    a("app.set_dialog_policy", policy="assume_yes")
    return a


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


def refused(a, m, **k):
    try: a(m, **k); return False
    except ObjekatError as e: return e.code


def sound(name, x):
    f = os.path.join(WORK, name + ".wav")
    with wave.open(f, "wb") as w:
        w.setnchannels(1); w.setsampwidth(3); w.setframerate(SR)
        w.writeframes(b"".join(int(v).to_bytes(3, "little", signed=True) for v in np.round(np.clip(x, -1, 1) * 8388607)))
    return f


def noise(name, seed, seconds=6):
    """Low, soft noise: no jump of its own that would pass for a click, and never twice the same."""
    r = np.random.default_rng(seed).normal(size=seconds * SR + 400)
    k = np.hanning(200); k /= np.sqrt(np.sum(k ** 2))
    x = np.convolve(r, k, "valid")[:seconds * SR]
    x *= 0.1 / np.std(x); n = SR // 100; ramp = np.linspace(0, 1, n); x[:n] *= ramp; x[-n:] *= ramp[::-1]
    return sound(name, x)


def fresh(a, name):
    a("transport.stop"); a("project.new"); a("project.save_as", path=os.path.join(WORK, name, name + ".objekat"))
    return a("stem.list")["main"]


def stem(a, name, path, lane, **k):
    s = a("stem.add", name=name)["id"]; o = a("object.add", path=path, lane=lane, start=0)["id"]
    a("stem.assign", stem=s, ids=[o])
    for m, v in k.items(): a("stem.set_" + m, id=s, **{"output": {"output": v}, "latency": {"frames": v}}[m])
    return s, o


def settle(a):
    a("wait_idle", timeout_ms=10000); time.sleep(0.35)


def played(a, pair=1, seconds=1.5, at=0.0):
    """What the card plays on a pair, from the head at `at`: [frames, 2], cut at the first sound. Played again when the machine
    missed a block: a hole says nothing of the mix."""
    for _ in range(4):
        a("transport.stop"); a("transport.seek", seconds=at); settle(a); a("perf.audio_probe", action="reset")
        f = os.path.join(WORK, "cap.wav")
        a("audio.virtual.capture", on=True, seconds=20, pair=pair)
        a("transport.play"); time.sleep(seconds); p = a("perf.audio_probe", action="stats"); a("transport.stop"); time.sleep(0.1)
        a("audio.virtual.capture", on=False, path=f)
        if not p.get("missed"): break
        print("     %d blocks missed: played again" % p["missed"])
    x = samples(f)[0]; hot = np.nonzero(np.abs(x[:, 0]) > 1e-6)[0]
    return x[hot[0]:] if len(hot) else x[:0]


def rms(x): return 20 * np.log10(np.sqrt(np.mean(np.square(x))) + 1e-12) if len(x) else -240.0


def gap(got, want, n=SR):
    """dB between two sounds, the first laid where it fits best (the capture starts a few samples early or late)."""
    n = min(n, len(got) - 700, len(want) - 700)
    if n < SR // 2: return 0.0
    w = want[600:600 + n]; best = 0.0
    c = np.fft.irfft(np.fft.rfft(got[:n + 1300], 1 << 18) * np.conj(np.fft.rfft(w, 1 << 18)))
    k = int(np.argmax(c[:1300]))
    if k + n > len(got): return 0.0
    return rms(got[k:k + n] - w) - rms(w)


def export(a, name):
    f = os.path.join(WORK, name + ".wav")
    r = a("export.run", format="wav", sample_rate=48000, bit_depth=24, dithering=False, start=0.0, end=4.0, path=f)
    a("job.wait", id=r["job_id"], timeout_ms=60000)
    return samples(f)[0]


def route():
    a = app(); main = fresh(a, "route"); A, B = noise("a", 1), noise("b", 2); xa, xb = samples(A)[0][:, 0], samples(B)[0][:, 0]
    s, oa = stem(a, "A", A, 0); t, ob = stem(a, "B", B, 1)
    one = played(a); check("both to the Main: their sum on 1-2, %.0f dB" % gap(one[:, 0], xa + xb), gap(one[:, 0], xa + xb) < -90)
    check("nothing on 3-4", len(played(a, 2)) == 0)
    # The pair just opened, the project at rest: heard at once, not at the next change.
    a("stem.set_output", id=s, output="3-4"); y = played(a, 2)
    check("the first gesture to 3-4 is heard at once (%.0f dB)" % gap(y[:, 0], xa), gap(y[:, 0], xa) < -90)
    for complex_ in (False, True):
        a("audio.set_complex_latency", on=complex_, input_latency=0); w = "complex, " if complex_ else ""
        for la, lb in ((512, 512),) if not complex_ else ((512, 512), (0, 2048), (2048, 128)):
            a("stem.set_latency", id=s, frames=la); a("stem.set_latency", id=t, frames=lb)
            a("stem.set_output", id=s, output="3-4"); a("stem.set_output", id=t, output="main")
            x, y = played(a, 1), played(a, 2)
            check("%s%d/%d: A on 3-4 alone (%.0f dB), B alone on 1-2 (%.0f dB)" % (w, la, lb, gap(y[:, 0], xa), gap(x[:, 0], xb)), gap(y[:, 0], xa) < -90 and gap(x[:, 0], xb) < -90)
            a("stem.set_output", id=t, output="3-4"); y = played(a, 2)
            check("%s%d/%d: both on 3-4 add up, aligned (%.0f dB)" % (w, la, lb, gap(y[:, 0], xa + xb)), gap(y[:, 0], xa + xb) < -90)
            check("%s%d/%d: and nothing on 1-2" % (w, la, lb), len(played(a, 1)) == 0)
    a("stem.set_output", id=t, output="none"); y = played(a, 2)
    check("B has no output: A alone (%.0f dB)" % gap(y[:, 0], xa), gap(y[:, 0], xa) < -90)
    a("transport.seek", seconds=0); a("transport.play"); time.sleep(0.8); l = a("stem.level")["levels"]; a("transport.stop")
    check("… its meter lives, the Main's does not", l[t] > 0.3 and l[main] == 0, l)
    a("stem.set_output", id=main, output="3-4"); a("stem.set_output", id=s, output="main"); a("stem.set_output", id=t, output="1-2")
    x, y = played(a, 1), played(a, 2)
    check("the Main on 3-4, B on 1-2 (%.0f, %.0f dB)" % (gap(y[:, 0], xa), gap(x[:, 0], xb)), gap(y[:, 0], xa) < -90 and gap(x[:, 0], xb) < -90)
    # An object of a stem on 3-4 still feeds an aux of the Main.
    a("stem.set_output", id=main, output="1-2"); a("stem.set_output", id=t, output="none"); a("stem.set_output", id=s, output="3-4")
    aux = a("aux.create", lane=3, start=0, end=6)["id"]; a("send.create", id=oa, aux=aux); a("send.set_level", id=oa, aux=aux, db=0); x = played(a, 1)
    check("its objects feed an aux of the Main (%.0f dB)" % gap(x[:, 0], xa), gap(x[:, 0], xa) < -90)
    check("the Main cannot go nowhere, nor to itself", refused(a, "stem.set_output", id=main, output="none") and refused(a, "stem.set_output", id=main, output="main"))
    check("2-3 is not a pair, 100 is not a latency", refused(a, "stem.set_output", id=s, output="2-3") and refused(a, "stem.set_latency", id=s, frames=100))


def exports(plugin=True):
    a = app(); main = fresh(a, "export"); A, B = noise("a", 1), noise("b", 2)
    s, oa = stem(a, "A", A, 0); t, _ = stem(a, "B", B, 1)
    if plugin: a("debug.add_test_plugin", host=oa, type="latencyTester", latency_ms=20)
    settle(a); ref = export(a, "ref"); check("the reference sounds (%.0f dB)" % rms(ref), rms(ref) > -30)
    for il, lm, ls in ((0, 512, 512), (256, 2048, 0), (2048, 64, 1024)):
        a("audio.set_complex_latency", on=True, input_latency=il); a("stem.set_latency", id=main, frames=lm); a("stem.set_latency", id=s, frames=ls)
        check("option on, inputs %d, Main %d, stem %d: the same samples" % (il, lm, ls), np.array_equal(export(a, "x"), ref))
    a("stem.set_output", id=main, output="3-4"); check("the Main on 3-4: the same samples", np.array_equal(export(a, "x"), ref))
    a("stem.set_output", id=s, output="3-4"); on = export(a, "x"); a("audio.set_complex_latency", on=False)
    check("a stem out of the Main: still in the file, the same on and off", np.array_equal(export(a, "x"), on) and np.array_equal(on, ref))


def delay():
    for bs, spec in ((64, "in:2,out:4,sr:48000,bs:64"), (256, "in:2,out:4,sr:48000,bs:256,inlat:300,outlat:960")):
        a = app(spec); main = fresh(a, "delay%d" % bs); a("input.enable"); time.sleep(0.4)
        x = np.zeros(4 * SR); x[SR // 2] = 0.9; a("object.add", path=sound("click", x), lane=5, start=0)
        a("audio.virtual.set_input", channel=0, signal="loopback")
        a("timesel.set", start=0, end=4, lanes=[0]); g = a("rec.drop", lane=0, time=2, first=0, count=1)["group"]; a("timesel.clear")
        a("object.set_gain", ids=[g], db=-24); a("input.set_monitor_gain", first=0, db=-24)

        def measured():
            f = os.path.join(WORK, "cap.wav"); a("transport.seek", seconds=0); settle(a)
            a("audio.virtual.capture", on=True, seconds=5); a("transport.play"); time.sleep(1.1); a("transport.stop"); a("audio.virtual.capture", on=False, path=f)
            y = np.abs(samples(f)[0][:, 0]); k = int(np.argmax(y)); after = y[k + 20:]; hot = np.nonzero(after > 0.02 * y[k])[0]
            return int(hot[0]) + 20 if len(hot) else None
        for step in ("no plugin", "20 ms in the group", "10 ms more on the Main"):
            if step.startswith("20"): a("debug.add_test_plugin", host=g, type="latencyTester", latency_ms=20)
            if step.startswith("10"): a("debug.add_test_plugin", host=main, type="latencyTester", latency_ms=10)
            settle(a); time.sleep(0.6)
            for on, il in ((False, 0), (True, 0), (True, 512), (True, 2048)):
                a("audio.set_complex_latency", on=on, input_latency=il)
                a("rec.monitor", group=g, on=False); a("input.monitor", first=0, on=True); m = measured(); d = a("audio.monitor_delay", input="1")["delay"]
                check("card %d, %s, %s, straight: %s measured, %s announced" % (bs, step, "inputs at %d" % il if on else "off", m, d["samples"]), m == d["samples"], d)
                a("input.monitor", first=0, on=False); a("rec.monitor", group=g, on=True); m = measured(); d = a("audio.monitor_delay", group=g)["delay"]
                check("     … through the group: %s measured, %s announced (%s)" % (m, d["samples"], d.get("worst_name")), m == d["samples"], d)
                check("     … the plugin that adds the most", d.get("worst") == (None if step == "no plugin" else 960), d)
        a("input.disable"); time.sleep(0.4); check("inputs closed: nothing to announce", a("audio.monitor_delay", input="1")["delay"] is None)


def live(inputs=True):
    a = app("in:2,out:4,sr:48000,bs:128"); main = fresh(a, "live")
    if inputs: a("input.enable")
    x = np.sin(2 * np.pi * 220 * np.arange(60 * SR) / SR) * 0.3; f = sound("sine", x); s, _ = stem(a, "S", f, 0); a("object.add", path=f, lane=1, start=0)
    if inputs: a("audio.virtual.set_input", channel=0, signal="sine", frequency=220, amplitude=0.1)
    settle(a)
    slope = 2 * np.pi * 220 / SR * 0.7            # the three together, at most

    def during(label, steps, quiet=True):
        for pair in (1, 2):
            a("transport.seek", seconds=0); settle(a); a("perf.audio_probe", action="reset"); a("audio.virtual.capture", on=True, seconds=60, pair=pair)
            a("transport.play"); time.sleep(0.5)
            for m, k in steps: a(m, **k); time.sleep(0.45)
            st, p = a("transport.state"), a("perf.audio_probe", action="stats"); a("audio.virtual.capture", on=False, path=os.path.join(WORK, "cap.wav")); a("transport.stop")
            y = samples(os.path.join(WORK, "cap.wav"))[0][:, 0]; y = y[SR // 4:]; jump = float(np.max(np.abs(np.diff(y))))
            # A curtain of 5 ms at most adds its own slope.
            check("%s, on %s: goes on, no click (%.4f)" % (label, ("1-2", "3-4")[pair - 1], jump), st["playing"] and jump < slope + 0.7 / 240 + 0.002, (st, jump, slope))
        return p
    S = lambda **k: ("audio.set_complex_latency", k); L = lambda i, n: ("stem.set_latency", {"id": i, "frames": n}); O = lambda i, o: ("stem.set_output", {"id": i, "output": o}); I = lambda on: ("input.monitor", {"first": 0, "on": on})
    if inputs: during("off, listening switched", [I(True), I(False), I(True), I(False)])
    a("stem.set_output", id=s, output="3-4"); a("stem.set_output", id=s, output="main")
    during("the option switched", [S(on=True), S(on=False), S(on=True)])
    if inputs: during("on, listening switched", [I(True), I(False), I(True)])
    during("the Main's latency", [L(main, 2048), L(main, 0), L(main, 1024)])
    during("a stem's output", [O(s, "3-4"), O(s, "none"), O(s, "3-4"), O(s, "main")])
    a("stem.set_output", id=s, output="3-4")
    during("that stem's latency", [L(s, 2048), L(s, 128), L(s, 512)])
    during("the latency of the inputs", [S(input_latency=512), S(input_latency=2048), S(input_latency=0)])
    p = a("perf.audio_probe", action="stats"); print("     sonde :", {k: v for k, v in p.items() if k in ("card_late", "output_pairs", "session_block", "input_block", "complex_latency")})


def punch():
    for bs, il in ((1024, 0), (2048, 0), (64, 1024)):
        a = app("in:2,out:4,sr:48000,bs:%d" % bs, "--virtual-midi"); fresh(a, "punch%d" % bs); a("input.enable"); a("audio.set_complex_latency", on=True, input_latency=il)
        a("object.add", path=noise("a", 1), lane=5, start=0)
        dev = next(d["id"] for d in a("input.list.midi_inputs")["midi_inputs"] if d["virtual"])
        a("timesel.set", start=0, end=6, lanes=[0]); g = a("rec.drop", lane=0, time=3, midi=dev)["group"]; a("timesel.clear")
        dls = next(p for p in a("plugin.list_available", instruments_only=True)["plugins"] if p["name"] == "DLSMusicDevice")
        a("instrument.set", id=g, identifier=dls["identifier"], format=dls["format"]); a("rec.arm", group=g, on=True); time.sleep(1.2); a("rec.monitor", group=g, on=True); time.sleep(0.4)
        late = []
        for _ in range(6):
            a("transport.seek", seconds=0); a("midi.virtual.send", events=[{"kind": "on", "note": 40, "velocity": 90, "delay_ms": 500}, {"kind": "off", "note": 40, "velocity": 0, "delay_ms": 560}])
            a("transport.play")
            while a("transport.state")["position"] < 0.2: time.sleep(0.01)
            a("rec.start"); time.sleep(0.9); q = a("rec.stop")["last_takes"]; late.append(round(q[0]["start"] - 0.2, 3) if q else None)
            if q: a("edit.undo")
        check("card %d, inputs at %d: six takes, late by %s s" % (bs, il, late), all(v is not None and v < 0.15 for v in late), late)


def absent():
    a = app("in:2,out:2,out2:4,sr:48000,sr2:48000,bs:128"); main = fresh(a, "absent"); A, B = noise("a", 1), noise("b", 2); xa, xb = samples(A)[0][:, 0], samples(B)[0][:, 0]
    s, _ = stem(a, "S", A, 0, output="3-4"); a("object.add", path=B, lane=1, start=0); a("stem.set_output", id=main, output="3-4")
    l = {x["id"]: x for x in a("stem.list")["stems"]}
    check("no 3-4 on this card: said for both, the choice kept", all(l[i]["output"] == "3-4" and l[i]["output_absent"] for i in (main, s)), l)
    x = played(a); check("the Main plays on 1-2, alone (%.0f dB)" % gap(x[:, 0], xb), gap(x[:, 0], xb) < -90)
    o = a("audio.outputs"); check("the pairs: 1-2 there, 3-4 not", [(q["pair"], q["present"]) for q in o["pairs"]] == [("1-2", True), ("3-4", False)], o)
    a("audio.set_device", name="OBJ Virtual Out 2"); time.sleep(0.5)
    l = {x["id"]: x for x in a("stem.list")["stems"]}; check("another card has it: nothing absent any more", not any(l[i]["output_absent"] for i in (main, s)), l)
    y = played(a, 2); check("both on 3-4 (%.0f dB)" % gap(y[:, 0], xa + xb), gap(y[:, 0], xa + xb) < -90)
    check("nothing on 1-2", len(played(a, 1)) == 0)
    a("audio.set_device", name="OBJ Virtual"); time.sleep(0.5); x = played(a); check("back on the first card: 1-2 again (%.0f dB)" % gap(x[:, 0], xb), gap(x[:, 0], xb) < -90)


def file():
    a = app(); main = fresh(a, "file"); A = noise("a", 1); s, _ = stem(a, "S", A, 0)
    get = lambda: {x["id"]: (x["output"], x["latency"], x["own_latency"]) for x in a("stem.list")["stems"]}
    other = lambda: (lambda o: (o["complex_latency"], o["input_latency"]))(a("audio.status")["other"])
    check("to begin with: the Main on 1-2 at 512, a stem to the Main, the option off", get() == {main: ("1-2", 512, True), s: ("main", 512, False)} and other() == (False, 0), (get(), other()))
    steps = [("stem.set_output", dict(id=s, output="3-4")), ("stem.set_latency", dict(id=s, frames=128)), ("stem.set_output", dict(id=main, output="3-4")),
             ("stem.set_latency", dict(id=main, frames=2048)), ("stem.set_output", dict(id=s, output="none"))]
    seen = [get()]
    for m, k in steps: a(m, **k); seen.append(get())
    check("five gestures, five states", len({str(x) for x in seen}) == 6, seen)
    back = []
    for _ in steps: a("edit.undo"); back.append(get())
    check("⌘Z: one step each", back == seen[-2::-1], (back, seen))
    for _ in steps: a("edit.redo")
    check("redone", get() == seen[-1]); a("edit.undo")
    a("audio.set_complex_latency", on=True, input_latency=256); a("audio.lock", setting="other"); a("project.save")
    check("locked: a change is refused", refused(a, "audio.set_complex_latency", on=False) == "invalid_state")
    path = a("app.info").get("project_path") or os.path.join(WORK, "file", "file.objekat"); path = path if os.path.isfile(path) else next(os.path.join(WORK, "file", f) for f in os.listdir(os.path.join(WORK, "file")) if f.startswith("file.objekat"))
    d = json.load(open(path)); m, t = d["stems"][0], d["stems"][1]
    check("in the file", d["version"] >= 60 and m["outputPair"] == 1 and m["latency"] == 2048 and t["outputPair"] == 1 and t["latency"] == 128 and not t["routeToMain"]
          and d["audioLocks"]["other"] == {"complexLatency": True, "inputLatency": 256}, (m, t, d.get("audioLocks")))
    first = a("tab.list"); one = first.get("active") or first.get("current"); a("tab.new"); check("another tab, no lock: the machine's", other() == (True, 256) or other() == (False, 0), other()); free = other()
    if one: a("tab.select", id=one); check("back on the first: the project's", other() == (True, 256), other())
    b = app(); b("project.open", path=path); time.sleep(0.5)
    st = {x["name"]: (x["output"], x["latency"]) for x in b("stem.list")["stems"]}; o = b("audio.status")["other"]
    check("opened elsewhere: all is there, the locked option on", list(st.values())[0] == ("3-4", 2048) and st["S"] == ("3-4", 128) and (o["complex_latency"], o["input_latency"]) == (True, 256), (st, o))
    b("audio.lock", setting="other", on=False); o = b("audio.status")["other"]; check("unlocked: the machine's given back", (o["complex_latency"], o["input_latency"]) == (False, 0), o)
    check("the choices of the stems are kept, the option off", b("stem.list")["stems"][0]["latency"] == 2048)
    d["version"] = 57; d.pop("audioLocks", None)
    for q in d["stems"]: q.pop("outputPair", None); q.pop("latency", None)
    old = os.path.join(WORK, "file", "old.objekat"); json.dump(d, open(old, "w")); b("project.open", path=old); time.sleep(0.5)
    st = [(x["output"], x["latency"]) for x in b("stem.list")["stems"]]; check("a project of before: the Main on 1-2, the detached stem with no output", st == [("1-2", 512), ("none", 512)], st)


def taking():
    b = app(); fresh(b, "taking"); b("stem.add", name="S")
    b("input.enable"); b("timesel.set", start=0, end=4, lanes=[3]); g = b("rec.drop", lane=3, time=2, first=0, count=1)["group"]; b("rec.arm", group=g, on=True); b("transport.seek", seconds=0); b("rec.start"); time.sleep(0.6)
    q = b("stem.list"); sid = q["stems"][1]["id"]
    check("during a recording: output, latency, option, lock refused", all(refused(b, m, **k) == "invalid_state" for m, k in (("stem.set_output", dict(id=sid, output="1-2")), ("stem.set_latency", dict(id=sid, frames=64)),
          ("audio.set_complex_latency", dict(on=True)), ("audio.lock", dict(setting="other")))))
    b("rec.stop")


if __name__ == "__main__":
    for n, f in (("route", route), ("export", exports), ("dry", lambda: exports(False)), ("delay", delay), ("live", live), ("play", lambda: live(False)), ("punch", punch), ("absent", absent), ("file", file), ("taking", taking)):
        if not WANT or n in WANT: print("— " + n, flush=True); f()
    shutil.rmtree(WORK, ignore_errors=True)
    print("\n" + ("ALL PASS" if not ko else "%d FAILED" % ko)); sys.exit(1 if ko else 0)
