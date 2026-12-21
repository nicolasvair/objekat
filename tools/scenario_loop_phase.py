#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""A looping clip plays what its waveform draws, wherever the render starts — proven on the AUDIO.

    objekat.app/Contents/MacOS/objekat --headless --api --no-audio --no-recent --language=en \
        --socket=/tmp/o.sock
    ./scenario_loop_phase.py /tmp/o.sock

Audit pont 2026-11-16, constats 0 and 4 (@see docs/evaluation_audit_pont_2026-12-21_boucles.md):
  0. a render starting BEFORE a looping clip (or before the group holding it) read the file
     linearly from 0, head included, instead of folding onto IN (engine patch 0057);
  4. a looping child pushed below zero lost the phase of its cut head (OBJEngineCore.mm,
     updatePosition: — the loop restarted at IN on the zero).

The fixture is a RAMP (sample value = second of the source), so every point reads back the second
of the file heard there; it is compared to the model's fold (@see WaveformDrawing.LoopFold):
    source(u) = IN + ((max(0, so − IN) + u) mod L)       u = time since the MODEL's left edge.
Points near a fold seam are avoided (a sample on either side of OUT is a legitimate reading).

Exit: 0 if every assertion passes, 1 otherwise.
"""

import os, struct, sys, tempfile

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient

if len(sys.argv) != 2:
    print(__doc__)
    sys.exit(2)

SOCK = sys.argv[1]
WORK = tempfile.mkdtemp(prefix="objekat_loopphase_")
FILE_SECONDS = 10.0
TOL = 0.02          # seconds of source
SEAM = 0.03         # a point this close to a fold is not asserted
fails = []
count = 0


def check(label, ok, detail=""):
    global count
    count += 1
    print(("ok    " if ok else "FAIL  ") + label + ("" if ok else "  " + detail))
    if not ok:
        fails.append(label)


def write_wav(path, x, sr=48000):
    i = np.round(x * (2 ** 23 - 1)).astype(np.int32)
    b = np.stack([i & 255, (i >> 8) & 255, (i >> 16) & 255], axis=1).astype(np.uint8)
    data = np.repeat(b, 2, axis=0).tobytes()
    with open(path, "wb") as f:
        f.write(b"RIFF" + struct.pack("<I", 36 + len(data)) + b"WAVE")
        f.write(b"fmt " + struct.pack("<IHHIIHH", 16, 1, 2, sr, sr * 6, 6, 24))
        f.write(b"data" + struct.pack("<I", len(data)) + data)


def read_channel0(path):
    raw = open(path, "rb").read()
    pos, fmt, data = 12, None, b""
    while pos + 8 <= len(raw):
        cid, size = raw[pos:pos + 4], struct.unpack("<I", raw[pos + 4:pos + 8])[0]
        if cid == b"fmt ":
            fmt = struct.unpack("<HHIIHH", raw[pos + 8:pos + 24])
        elif cid == b"data":
            data = raw[pos + 8:pos + 8 + size]
        pos += 8 + size + (size & 1)
    ch = fmt[1]
    n = len(data) // 3
    b = np.frombuffer(data[:n * 3], dtype=np.uint8).reshape(n, 3).astype(np.int32)
    v = b[:, 0] | (b[:, 1] << 8) | (b[:, 2] << 16)
    v = np.where(v >= 2 ** 23, v - 2 ** 24, v)
    return (v / 2.0 ** 23)[::ch]


RAMP = os.path.join(WORK, "ramp.wav")
SILENCE = os.path.join(WORK, "silence.wav")
write_wav(RAMP, np.linspace(-0.8, 0.8, int(FILE_SECONDS * 48000)))
write_wav(SILENCE, np.zeros(int(FILE_SECONDS * 48000)))


def source_second(v):
    return (v + 0.8) / 1.6 * FILE_SECONDS


with ObjekatClient(SOCK) as c:
    def cmd(name, **params):
        return c.send(name, params or None)

    serial = [0]

    def mix(start, end, sr=48000):
        serial[0] += 1
        out = os.path.join(WORK, "r%04d.wav" % serial[0])
        r = cmd("export.run", format="wav", sample_rate=sr, bit_depth=24, dithering=False,
                start=start, end=end, path=out)
        job = cmd("job.wait", id=r["job_id"], timeout_ms=180000)
        res = job.get("result", {})
        assert res.get("phase") != "failed" and "error" not in res, job
        return read_channel0(out), sr, start

    def heard(sig, t):
        x, sr, t0 = sig
        i = int(round((t - t0) * sr))
        return source_second(x[i]) if 0 <= i < len(x) and abs(x[i]) > 1e-4 else None

    def clear():
        ids = [o["id"] for o in cmd("object.list")["objects"] if not o.get("parent")]
        if ids:
            cmd("object.remove", ids=ids)
        cmd("timesel.clear")
        cmd("selection.clear")

    def looping_clip(start, IN, OUT, duration=6.0, lane=0):
        cid = cmd("object.add", path=RAMP, lane=lane, start=start)["id"]
        cmd("object.set_loop", id=cid, enabled=True)
        cmd("object.set_duration", id=cid, duration=duration)
        cmd("object.set_loop_range", id=cid, start=IN, end=OUT)
        return cid

    def expect(label, sig, model_start, IN, L, times, so=0.0):
        phase0 = max(0.0, so - IN)
        bad = []
        for t in times:
            u = t - model_start
            r = (phase0 + u) % L
            if r < SEAM or L - r < SEAM:
                continue
            want = IN + r
            got = heard(sig, t)
            if got is None or abs(got - want) > TOL:
                bad.append("t=%.2f heard %s want %.2f" % (t, "—" if got is None else "%.2f" % got, want))
        check(label, not bad, "; ".join(bad))

    # ---- 0: a top-level looping clip, wherever the render starts, at 48 and 44.1 kHz ----
    for S in (2.0, 0.0):
        for sr in (48000, 44100):
            for t0 in (0.0, S + 0.01, S + 1.0):
                clear()
                looping_clip(S, 3.0, 5.5)
                times = [S + u for u in (0.2, 1.2, 2.2, 3.2, 4.2) if S + u >= t0]
                expect("0 clip at %.0f s, IN 3 / OUT 5.5, %d Hz, render from %.2f s" % (S, sr, t0),
                       mix(t0, S + 6.0, sr), S, 3.0, 2.5, times)

    # ---- 0: the same clip inside a group, the render starting before the group ----
    for t0 in (0.0, 1.5, 2.01):
        clear()
        sil = cmd("object.add", path=SILENCE, lane=1, start=1.0)["id"]
        cid = looping_clip(2.0, 1.2, 3.2)
        cmd("group.create", ids=[sil, cid])
        expect("0 child of a group at 2 s (group at 1 s), render from %.2f s" % t0,
               mix(t0, 7.0), 2.0, 1.2, 2.0, [t for t in (2.1, 2.6, 3.3, 4.45, 5.7) if t >= t0])

    # ---- 4: a looping child pushed to −1 s (group trimmed by 2 s, then brought back to 0) ----
    for (IN, OUT) in ((1.5, 2.2), (0.5, 1.2), (1.2, 3.2)):
        for t0 in (0.0, 0.5):
            clear()
            sil = cmd("object.add", path=SILENCE, lane=1, start=1.0)["id"]
            cid = looping_clip(2.0, IN, OUT)
            g = cmd("group.create", ids=[sil, cid])["id"]
            cmd("object.trim", id=g, start=3.0, duration=8.0)
            cmd("object.move", id=g, start=0.0)
            expect("4 child at −1 s, IN %.1f / OUT %.1f, render from %.1f s" % (IN, OUT, t0),
                   mix(t0, 5.0), -1.0, IN, OUT - IN,
                   [t for t in (0.1, 0.65, 1.3, 2.05, 2.6, 3.45, 4.4) if t >= t0])

    # ---- control: a clip trimmed INTO its loop keeps its anchored pattern (so > IN) ----
    clear()
    cid = looping_clip(2.0, 1.0, 3.0)
    cmd("object.trim", id=cid, start=3.5, duration=4.5)
    got = cmd("object.get", id=cid)
    so = got["source_offset"]
    IN = so + got["loop_start"] if got.get("loop_start") is not None else 1.0
    L = (got["loop_end"] - got["loop_start"]) if got.get("loop_end") is not None else 2.0
    for t0 in (0.0, 3.6):
        expect("control: clip trimmed into its loop (so %.2f, IN %.2f), render from %.1f s"
               % (so, IN, t0), mix(t0, 8.0), 3.5, IN, L,
               [t for t in (3.7, 4.3, 5.1, 6.6, 7.7) if t >= t0], so=so)

print("\n%d assertions, %d failed" % (count, len(fails)))
sys.exit(1 if fails else 0)
