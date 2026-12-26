#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""A looping clip whose speed is not 1 plays its loop from IN — proven on the AUDIO.

    objekat.app/Contents/MacOS/objekat --headless --api --no-audio --no-recent --language=en \
        --socket=/tmp/o.sock
    ./scenario_loop_speed_in_point.py /tmp/o.sock [--keep=FOLDER] [--only=wav|flac|cases]

Engine patch 0061 (@see engine-patches/3.5/README.md). `WaveNodeRealTime` scaled the LENGTH of the
loop by the speed but not its START: the right period, read from IN / speed.

The source is a RAMP (sample value = second of the file), so every rendered sample reads back the
second heard, finer than a sample. It is compared to what the waveform DRAWS
(@see WaveformDrawing.LoopFold and its two callers):
    file second(u) = source_offset + (IN + ((u − min(0, IN)) mod P)) × speed       IN, P local.
Speeds 0.5 / 0.8 / 1 / 1.22 / 1.5 / 2, IN at and away from the start of the clip, clip trimmed or not,
trimmed INTO its loop, WAV and FLAC (played through a proxy), renders starting inside the loop, a
clip in a group, a save and reopen. One noise case is measured by correlation, ramp apart.

`--only` runs one third, so that three instances can share the work; `--keep` keeps the exports, to
compare two builds byte for byte.

Exit: 0 if every assertion passes, 1 otherwise.
"""

import os, struct, subprocess, sys, tempfile

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient

opts = dict(a[2:].split("=", 1) for a in sys.argv[2:] if a.startswith("--") and "=" in a)
if len(sys.argv) < 2 or len(opts) != len(sys.argv) - 2 or set(opts) - {"keep", "only"}:
    print(__doc__)
    sys.exit(2)

SOCK = sys.argv[1]
WORK = tempfile.mkdtemp(prefix="objekat_loopspeed_")
KEEP = opts.get("keep", WORK)
PARTS = (opts["only"],) if "only" in opts else ("wav", "flac", "cases")
os.makedirs(KEEP, exist_ok=True)
SR = 48000
FILE_SECONDS = 10.0
TOL = 1.5 / SR      # seconds of source
SEAM = 0.006        # seconds of timeline: a point this close to a fold is not asserted (the best resampler, a file's, rings ~5 ms at half speed)
SPEEDS = (0.5, 0.8, 1.0, 1.22, 1.5, 2.0)
DUR = 2.5
fails = []
count = 0


def check(label, ok, detail=""):
    global count
    count += 1
    print(("ok    " if ok else "FAIL  ") + label + ("  " + detail if detail else ""))
    if not ok:
        fails.append(label)


def write_wav(path, x):
    i = np.round(x * (2 ** 23 - 1)).astype(np.int32)
    b = np.stack([i & 255, (i >> 8) & 255, (i >> 16) & 255], axis=1).astype(np.uint8)
    data = np.repeat(b, 2, axis=0).tobytes()
    with open(path, "wb") as f:
        f.write(b"RIFF" + struct.pack("<I", 36 + len(data)) + b"WAVE")
        f.write(b"fmt " + struct.pack("<IHHIIHH", 16, 1, 2, SR, SR * 6, 6, 24))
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
    assert fmt[5] == 24, fmt
    n = len(data) // 3
    b = np.frombuffer(data[:n * 3], dtype=np.uint8).reshape(n, 3).astype(np.int32)
    v = b[:, 0] | (b[:, 1] << 8) | (b[:, 2] << 16)
    v = np.where(v >= 2 ** 23, v - 2 ** 24, v)
    return (v / 2.0 ** 23)[::fmt[1]]


RAMP = os.path.join(WORK, "ramp.wav")
FLAC = os.path.join(WORK, "ramp_flac.flac")
NOISE = os.path.join(WORK, "noise.wav")
N = int(FILE_SECONDS * SR)
write_wav(RAMP, -0.8 + 1.6 * np.arange(N) / N)
spec = np.fft.rfft(np.random.default_rng(1).standard_normal(N))
spec[int(4000 * FILE_SECONDS):] = 0
noise = np.fft.irfft(spec, N)
noise *= 0.5 / np.abs(noise).max()
write_wav(NOISE, noise)
subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", RAMP, "-c:a", "flac", "-sample_fmt", "s32",
                "-bits_per_raw_sample", "24", FLAC], check=True)

# (label, trim of the head in file seconds, loop IN / OUT in local seconds)
SHAPES = (("IN 0, untrimmed", 0.0, 0.0, 0.7),
          ("IN 0.2, untrimmed", 0.0, 0.2, 0.8),
          ("IN 0, trimmed", 1.1, 0.0, 0.7),
          ("IN 0.35, trimmed", 1.1, 0.35, 0.95),
          ("trimmed into its loop", 1.1, -0.25, 0.5))

with ObjekatClient(SOCK) as c:
    def cmd(name, **params):
        return c.send(name, params or None)

    def mix(name, start, end):
        out = os.path.join(KEEP, name + ".wav")
        r = cmd("export.run", format="wav", sample_rate=SR, bit_depth=24, dithering=False,
                start=start, end=end, path=out)
        job = cmd("job.wait", id=r["job_id"], timeout_ms=180000)
        res = job.get("result", {})
        assert res.get("phase") != "failed" and "error" not in res, job
        return read_channel0(out), start

    def clear():
        ids = [o["id"] for o in cmd("object.list")["objects"] if not o.get("parent")]
        if ids:
            cmd("object.remove", ids=ids)
        cmd("timesel.clear")
        cmd("selection.clear")

    def looping_clip(path, start, speed, trim, lo, hi, lane=0, dur=DUR):
        """`trim` is cut off the head first, so `source_offset` is not 0; then speed, then loop."""
        cid = cmd("object.add", path=path, lane=lane, start=start)["id"]
        if trim:
            cmd("object.trim", id=cid, start=start + trim, duration=FILE_SECONDS - trim)
            cmd("object.move", id=cid, start=start)
        if speed != 1.0:
            cmd("object.set_speed", id=cid, ratio=speed)
        cmd("object.set_loop", id=cid, enabled=True)
        cmd("object.set_duration", id=cid, duration=dur)
        cmd("object.set_loop_range", id=cid, start=lo, end=hi)
        return cid

    def worst(sig, cid, frm=0.0):
        """The largest gap (seconds of source) between what is heard and what is drawn."""
        x, t0 = sig
        o = cid if isinstance(cid, dict) else cmd("object.get", id=cid)
        so, sp, lo, hi = o["source_offset"], o["speed"], o["loop_start"], o["loop_end"]
        # the engine folds on whole samples of the file
        a = round((so + lo * sp) * SR) / SR
        L = round((so + hi * sp) * SR) / SR - a
        i = np.arange(int(np.ceil((max(o["start"] + frm, t0) + SEAM - t0) * SR)),
                      int((o["start"] + o["duration"] - SEAM - t0) * SR))
        i = i[i < len(x)]
        u = i / SR + t0 - o["start"]
        r = (max(0.0, so - a) + u * sp) % L
        keep = (r > SEAM * sp) & (L - r > SEAM * sp)
        got = (x[i] + 0.8) / 1.6 * FILE_SECONDS
        assert keep.sum() > 0.8 * len(i) > 1000, (keep.sum(), len(i))
        return float(np.abs(got - (a + r))[keep].max()), o

    def verdict(label, sig, cid):
        w, o = worst(sig, cid)
        check(label, w < TOL, "worst gap %.2f samples" % (w * SR))
        return o

    # ---- every speed x every shape, WAV and FLAC, one after the other on one lane ----
    for kind, path in (("wav", RAMP), ("flac", FLAC)):
        if kind not in PARTS:
            continue
        clear()
        placed, t = [], 1.0
        for sp in SPEEDS:
            for name, trim, lo, hi in SHAPES:
                placed.append((sp, name, looping_clip(path, t, sp, trim, lo, hi)))
                t += DUR + 0.5
        cmd("wait_idle", timeout_ms=60000)
        full = mix("all_" + kind, 0.0, t)
        for sp, name, cid in placed:
            o = verdict("%-4s speed %.2f, %s" % (kind, sp, name), full, cid)
            if "trimmed" in name and "un" not in name:
                assert o["source_offset"] > 1.0, o
        # a render that starts in the middle of the loop, at its second and third pass
        for sp, name, cid in placed:
            if name == "IN 0.35, trimmed" or (kind == "wav" and name == "IN 0.2, untrimmed"):
                s = cmd("object.get", id=cid)["start"]
                for into in (0.93, 1.61):
                    verdict("%-4s speed %.2f, %s, render from %.2f s into it" % (kind, sp, name, into),
                            mix("mid_%s_%.2f_%s_%.2f" % (kind, sp, name[3:6].strip(", "), into),
                                s + into, s + DUR), cid)
        if kind == "wav":
            proj = os.path.join(WORK, "p.objekat")
            cmd("project.save_as", path=proj)
            cmd("project.open", path=proj)
            cmd("wait_idle", timeout_ms=60000)
            again = mix("all_wav_reopened", 0.0, t)
            check("after a save and reopen: the same render",
                  len(again[0]) == len(full[0]) and float(np.abs(again[0] - full[0]).max()) < 1e-5)

    if "cases" in PARTS:
        # ---- the clip inside a group; the loop set BEFORE the speed (the bounds rescale) ----
        clear()
        a = looping_clip(RAMP, 1.0, 1.5, 1.1, 0.35, 0.95)
        before = cmd("object.get", id=a)          # grouping gives the child a new id
        cmd("group.create", ids=[a])
        verdict("speed 1.50 in a group", mix("group", 0.0, 4.0), before)
        clear()
        a = looping_clip(RAMP, 1.0, 1.0, 0.0, 0.3, 1.2)
        cmd("object.set_speed", id=a, ratio=1.5)
        verdict("loop first, speed 1.50 after", mix("speed_after", 0.0, 4.0), a)

        # ---- the reported case, by correlation with the source ----
        clear()
        a = looping_clip(NOISE, 0.0, 1.5, 0.0, 0.2, 0.8)
        x, _ = mix("noise_mix", 0.0, 0.5)
        at_source_rate = np.interp(np.arange(int(0.45 * 1.5 * SR)) / 1.5, np.arange(len(x)), x)
        cc = np.fft.irfft(np.fft.rfft(noise, 2 * N) * np.conj(np.fft.rfft(at_source_rate, 2 * N)))
        found = int(np.argmax(cc[:N])) / SR
        check("noise, speed 1.5, loop 0.2–0.8: read from 0.300 s of the file", abs(found - 0.3) < TOL,
              "found %.4f s" % found)
        clear()

print("\n%d assertions, %d failed" % (count, len(fails)))
sys.exit(1 if fails else 0)
