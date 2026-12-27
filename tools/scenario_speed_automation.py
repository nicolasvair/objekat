#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""The automated speed (ParamRef.speed, engine patch 0055) — model AND engine, with no screen.

  * a speed curve makes the object's length the time its source range takes at that speed;
  * the points the edit did not touch follow their material;
  * the ENGINE follows: an export of a 440 Hz sine under a 0 → +12 st ramp is re-read and its
    frequency measured along the way;
  * undo, reverse, the neighbour's bound, removing the curve.

    objekat.app/Contents/MacOS/objekat --headless --api --no-audio --no-recent --socket=/tmp/o.sock
    ./scenario_speed_automation.py /tmp/o.sock <scratch dir>

Exit: 0 if every assertion passes, 1 otherwise.
"""

import math, os, struct, sys, wave

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient

if len(sys.argv) != 3:
    print(__doc__)
    sys.exit(2)
SOCK, TMP = sys.argv[1], sys.argv[2]
os.makedirs(TMP, exist_ok=True)
SR = 48000
fails = []


def check(label, ok, detail=""):
    print(("ok    " if ok else "FAIL  ") + label + ("" if ok else "  " + str(detail)))
    if not ok:
        fails.append(label)


def write_sine(path, freq, secs):
    with wave.open(path, "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(SR)
        w.writeframes(b"".join(struct.pack("<h", int(16000 * math.sin(2 * math.pi * freq * i / SR)))
                               for i in range(int(secs * SR))))


def read_wav(path):
    with wave.open(path, "rb") as w:
        n, ch, sw = w.getnframes(), w.getnchannels(), w.getsampwidth()
        raw = w.readframes(n)
    out = []
    for i in range(n):
        b = raw[(i * ch) * sw:(i * ch) * sw + sw]
        v = int.from_bytes(b, "little", signed=True)
        out.append(v / float(1 << (8 * sw - 1)))
    return out


def freq_at(sig, t, win=0.04):
    a, b = int((t - win / 2) * SR), int((t + win / 2) * SR)
    seg = sig[max(0, a):b]
    zc = [i for i in range(1, len(seg)) if seg[i - 1] < 0 <= seg[i]]
    if len(zc) < 3:
        return 0.0
    # interpolated crossings
    xs = [i - 1 + (-seg[i - 1]) / (seg[i] - seg[i - 1]) for i in zc]
    return (len(xs) - 1) / ((xs[-1] - xs[0]) / SR)


def rms(sig, t0, t1):
    seg = sig[int(t0 * SR):int(t1 * SR)]
    return math.sqrt(sum(x * x for x in seg) / max(1, len(seg)))


SINE = os.path.join(TMP, "sine440.wav")
write_sine(SINE, 440.0, 2.0)
RAMP_D = 2 * math.log2(1 + math.log(2))          # W⁻¹(2) for 0 → +12 st over 2 s ≈ 1.5194

with ObjekatClient(SOCK) as c:
    def cmd(name, **params):
        return c.send(name, params or None)

    def obj(i):
        return cmd("object.get", id=i)

    def speed_pts(i):
        for l in cmd("automation.list", id=i)["lanes"]:
            if l["param"] == "speed":
                return l["points"]
        return []

    cmd("project.new")
    oid = cmd("object.add", path=SINE, lane=0, start=0.0)["id"]
    d0 = obj(oid)["duration"]
    check("the sine is 2 s", abs(d0 - 2.0) < 1e-3, d0)

    # --- 1. a ramp: the length follows -----------------------------------------------------------
    cmd("automation.set_points", id=oid, param="speed", points=[{"t": 0, "v": 0}, {"t": 2, "v": 12}])
    d1 = obj(oid)["duration"]
    check("ramp 0→+12 st: duration = W⁻¹(2 s of source) ≈ %.4f" % RAMP_D, abs(d1 - RAMP_D) < 1e-6, d1)

    # --- 2. the engine follows: export and measure ------------------------------------------------
    out = os.path.join(TMP, "ramp.wav")
    if os.path.exists(out):
        os.remove(out)
    j = cmd("export.run", format="wav", sample_rate=SR, bit_depth=24, dithering=False,
            start=0.0, end=2.0, path=out)
    cmd("job.wait", id=j["job_id"], timeout_ms=120000)
    sig = read_wav(out)                                # first channel of every frame
    for t in (0.1, 0.5, 1.0, 1.4):
        expect = 440 * 2 ** (t / 2)                   # rate(t) = 2^(6t/12)
        f = freq_at(sig, t)
        check("export: %.0f Hz expected at %.1f s (got %.1f)" % (expect, t, f), abs(f - expect) / expect < 0.02, f)
    check("export: sound until the end of the window", rms(sig, RAMP_D - 0.06, RAMP_D - 0.02) > 0.05,
          rms(sig, RAMP_D - 0.06, RAMP_D - 0.02))
    check("export: silence after it", rms(sig, RAMP_D + 0.02, 1.9) < 1e-3, rms(sig, RAMP_D + 0.02, 1.9))

    # --- 3. undo gives the static object back -------------------------------------------------------
    cmd("edit.undo")
    check("undo: no curve", speed_pts(oid) == [], speed_pts(oid))
    check("undo: 2 s again", abs(obj(oid)["duration"] - 2.0) < 1e-6, obj(oid)["duration"])

    # --- 4. the untouched points follow their material --------------------------------------------
    cmd("automation.set_points", id=oid, param="speed",
        points=[{"t": 0, "v": 0}, {"t": 0.5, "v": 0}, {"t": 1.0, "v": 0}, {"t": 1.5, "v": 0}])
    check("flat curve at 0 st: length unchanged", abs(obj(oid)["duration"] - 2.0) < 1e-6, obj(oid)["duration"])
    # a volume curve to be carried
    cmd("automation.set_points", id=oid, param="volume", points=[{"t": 1.5, "v": -6}])
    cmd("automation.wheel_curvature", id=oid, param="speed", index=0, steps=0)  # no-op guard
    # raise point 1 to +12 st through the batch door (the transform's), point by point identical else
    lanes = cmd("automation.list", id=oid)["lanes"]
    pts = [p for l in lanes if l["param"] == "speed" for p in l["points"]]
    pts[1] = dict(pts[1], v=12)
    # set_points replaces every point; to keep the others IDENTICAL we resend them unchanged
    cmd("automation.set_points", id=oid, param="speed",
        points=[{"t": p["t"], "v": p["v"], "c": p["c"]} for p in pts])
    sp = speed_pts(oid)
    ts = [round(p["t"], 6) for p in sp]
    check("edited point stays at 0.5 s", abs(sp[1]["t"] - 0.5) < 1e-9, ts)
    check("the points after it come EARLIER (a speed-up)", sp[2]["t"] < 1.0 and sp[3]["t"] < 1.5, ts)
    vol = [p for l in cmd("automation.list", id=oid)["lanes"] if l["param"] == "volume" for p in l["points"]]
    check("the volume point, on source 1.5 s, comes earlier too", vol and vol[0]["t"] < 1.5, vol)
    check("the length shrank", obj(oid)["duration"] < 2.0, obj(oid)["duration"])

    # --- 5. removing the curve brings the static length back --------------------------------------
    cmd("automation.set_points", id=oid, param="speed", points=[])
    check("no curve: 2 s again", abs(obj(oid)["duration"] - 2.0) < 1e-6, obj(oid)["duration"])
    vol = [p for l in cmd("automation.list", id=oid)["lanes"] if l["param"] == "volume" for p in l["points"]]
    check("the volume point back on 1.5 s", vol and abs(vol[0]["t"] - 1.5) < 1e-6, vol)

    # --- 6. the neighbour bounds the length (matter cropped) --------------------------------------
    nid = cmd("object.add", path=SINE, lane=0, start=2.5)["id"]
    cmd("automation.set_points", id=oid, param="speed", points=[{"t": 0, "v": -12}])
    check("slowed ×½: cropped at the neighbour (2.5 s)", abs(obj(oid)["duration"] - 2.5) < 1e-6, obj(oid)["duration"])


    # --- 7. cut, trim, reverse under a curve: model AND engine ------------------------------------
    def export(name, end=2.0):
        out = os.path.join(TMP, name)
        if os.path.exists(out):
            os.remove(out)
        j = cmd("export.run", format="wav", sample_rate=SR, bit_depth=24, dithering=False,
                start=0.0, end=end, path=out)
        cmd("job.wait", id=j["job_id"], timeout_ms=120000)
        return read_wav(out)

    def W(t):                                          # the ramp 0 → +12 st over 2 s, closed form
        return (2 / math.log(2)) * (2 ** (t / 2) - 1)

    cmd("project.new")
    a = cmd("object.add", path=SINE, lane=0, start=0.0)["id"]
    cmd("automation.set_points", id=a, param="speed", points=[{"t": 0, "v": 0}, {"t": 2, "v": 12}])
    halves = cmd("object.split_at", seconds=0.8, ids=[a])["ids"]
    right = [h for h in halves if h != a][0]
    ro = obj(right)
    check("cut: the right half enters the file at W(0.8)", abs(ro["source_offset"] - W(0.8)) < 1e-4,
          (ro.get("source_offset"), W(0.8)))
    check("cut: the two halves still end at %.4f" % RAMP_D,
          abs(ro["start"] + ro["duration"] - RAMP_D) < 1e-6, ro)
    sig = export("cut.wav")
    for t in (0.5, 1.0, 1.4):
        expect = 440 * 2 ** (t / 2)
        f = freq_at(sig, t)
        check("cut export: %.0f Hz at %.1f s (got %.1f)" % (expect, t, f), abs(f - expect) / expect < 0.02, f)
    cmd("edit.undo")

    cmd("object.trim", id=a, start=0.3, duration=RAMP_D - 0.3)
    ao = obj(a)
    check("trim left: the entry advances by W(0.3)", abs(ao["source_offset"] - W(0.3)) < 1e-4,
          (ao.get("source_offset"), W(0.3)))
    sig = export("trim.wav")
    for t in (0.5, 1.0, 1.4):
        expect = 440 * 2 ** (t / 2)
        f = freq_at(sig, t)
        check("trim export: %.0f Hz at %.1f s (got %.1f)" % (expect, t, f), abs(f - expect) / expect < 0.02, f)
    cmd("edit.undo")

    cmd("object.set_reversed", id=a, reversed=True)
    ao = obj(a)
    check("reverse: length unchanged", abs(ao["duration"] - RAMP_D) < 1e-6, ao["duration"])
    sig = export("rev.wav")
    for t in (0.1, 0.5, 1.0):
        expect = 440 * 2 ** ((RAMP_D - t) / 2)        # the curve is mirrored with the matter
        f = freq_at(sig, t)
        check("reverse export: %.0f Hz at %.1f s (got %.1f)" % (expect, t, f), abs(f - expect) / expect < 0.02, f)
    cmd("edit.undo")

    cmd("object.set_loop", id=a, enabled=True)
    check("a loop and a curve live together", obj(a).get("loop") is True, obj(a))      # (@see scenario_loop_reverse_speed.py)

print("ALL PASS" if not fails else "%d FAIL" % len(fails))
sys.exit(1 if fails else 0)
