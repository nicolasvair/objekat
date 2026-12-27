#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""A cut made while playing is not heard (S-EDI-08). Virtual card only: what it PLAYS is kept (`audio.virtual.capture`) and
compared, sample by sample, with the same passage played without a cut. The matter is a noise, so any sample lost, doubled or
laid elsewhere shows.

    ./scenario_live_cut.py /path/to/objekat.app [plain|fast|group|...]      (ENGINE=rust for the other engine)

Exit: 0 if every assertion passes.
"""
import atexit, os, random, shutil, subprocess, sys, tempfile, time, wave

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient

APP, WANT = sys.argv[1], sys.argv[2:]
BIN = os.path.join(APP, "Contents", "MacOS", "objekat")
SR, ko, serial = 48000, 0, 0
WORK = tempfile.mkdtemp(prefix="objcut-")
SEC = 40
NOISE = np.random.RandomState(7).uniform(-0.25, 0.25, SEC * SR)


def check(label, cond, detail=""):
    global ko
    print("%s %s%s" % ("ok   " if cond else "FAIL ", label, "" if cond else "   " + str(detail)[:600]), flush=True)
    ko += not cond


def app(bs=256, *more):
    global serial
    serial += 1
    sock = "/tmp/objct%d-%d.sock" % (os.getpid(), serial)
    p = subprocess.Popen([BIN, "--headless", "--api", "--no-recent", "--language=en", "--socket=" + sock,
                          "--virtual-audio=bs:%d" % bs, *more] + (["--engine=rust"] if os.environ.get("ENGINE") == "rust" else []),
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    atexit.register(p.kill)
    for _ in range(240):
        if os.path.exists(sock):
            break
        time.sleep(0.25)
    c = ObjekatClient(sock)
    c.connect()
    return lambda m, **k: c.send(m, k or None)


def noise_file(rate=SR):
    f = os.path.join(WORK, "noise%d.wav" % rate)
    if not os.path.exists(f):
        with wave.open(f, "wb") as w:
            w.setnchannels(1); w.setsampwidth(3); w.setframerate(rate)
            v = np.round(NOISE * 8388607).astype("<i4").view(np.uint8).reshape(-1, 4)[:, :3]
            w.writeframes(v.tobytes())
    return f


def read32(path):
    import struct
    raw, pos = open(path, "rb").read(), 12
    while pos + 8 <= len(raw):
        cid, size = raw[pos:pos + 4], struct.unpack("<I", raw[pos + 4:pos + 8])[0]
        if cid == b"data":
            return np.frombuffer(raw[pos + 8:pos + 8 + size // 8 * 8], "<f4").reshape(-1, 2)[:, 0].astype(float)
        pos += 8 + size + (size & 1)


def pos(a):
    return a("transport.state")["position"]


def leaves(a):
    return [o for o in a("object.list")["objects"] if o["kind"] != "group"]


def played(a, seconds, act):
    """Plays from 1 s for `seconds`, `act(t)` called again and again meanwhile; what came out, in place on the timeline."""
    a("transport.seek", seconds=1.0)
    a("audio.virtual.capture", on=True, seconds=seconds + 5)
    a("transport.play")
    end = time.time() + seconds
    while time.time() < end:
        act()
    out = os.path.join(WORK, "out%d.wav" % random.randrange(10 ** 9))
    a("audio.virtual.capture", on=False, path=out)
    a("transport.stop")
    x = read32(out)
    os.remove(out)
    return x


def lag_of(x, ref):
    """Samples to add to a place in `x` to be at the same passage of `ref`: two captures never start on the same block."""
    hot = np.nonzero(np.abs(x) > 0.01)[0][0] + 4800
    probe = x[hot:hot + 4096]
    n = ref[:3 * SR]
    f = np.fft.rfft(n, 2 ** 18) * np.conj(np.fft.rfft(probe, 2 ** 18))
    return int(np.argmax(np.fft.irfft(f))) - hot


def faults(x, ref, tail=0.1):
    """[(second on the timeline, samples, loudest of what was played there, of what should have been)] wherever they differ."""
    off = lag_of(x, ref)
    first = max(np.nonzero(np.abs(x) > 0.01)[0][0], np.nonzero(np.abs(ref) > 0.01)[0][0] - off) + 4800
    # (the first 100 ms are left out: pressing play is not cutting, and the Rust engine starts a loop with a hole of its own)
    start = np.nonzero(np.abs(ref) > 0.001)[0][0]                      # the capture's own first sample of 1.0 s
    n = min(len(x) - int(tail * SR), len(ref) - off - int(tail * SR))
    y, r = x[first:n], ref[first + off:n + off]
    bad = np.nonzero(np.abs(y - r) > 2e-4)[0]
    if len(bad) == 0:
        return []
    runs = np.split(bad, np.nonzero(np.diff(bad) > 64)[0] + 1)
    return [(round(1 + (first + off + q[0] - start) / SR, 4), int(q[-1] - q[0] + 1), round(float(np.abs(y[q[0]:q[-1] + 1]).max()), 3),
             round(float(np.abs(y[q[0]:q[-1] + 1] - r[q[0]:q[-1] + 1]).max()), 3)) for q in runs]


def cutter(a, rnd, cuts, every, near=0.3, whole_groups=False, undo=False):
    last = [time.time()]

    def act():
        if time.time() - last[0] < every:
            time.sleep(0.01); return
        if undo and cuts and cuts[-1] is not None:
            a("edit.undo"); cuts.append(None); last[0] = time.time(); return
        t = pos(a) + rnd.uniform(-near, near)
        those = [o for o in a("object.list")["objects"] if o["kind"] == "group" and o["start"] < 50] if whole_groups else leaves(a)
        o = next((o for o in those if o["start"] + 0.02 < t < o["start"] + o["duration"] - 0.02), None)
        if o:
            a("object.split_at", ids=[o["id"]], seconds=t); cuts.append(round(t, 4))
        last[0] = time.time()
    return act


def plain(bs=256, every=0.45, near=0.3, seconds=16):
    a = app(bs)
    a("project.new")
    a("object.add", path=noise_file(), lane=0, start=0)
    a("wait_idle", timeout_ms=8000)
    ref = played(a, seconds + 1, lambda: time.sleep(0.05))
    f = faults(played(a, 2, lambda: time.sleep(0.05)), ref)
    check("bs %d: without a cut, twice the same to the sample" % bs, not f, f[:4])
    cuts = []
    f = faults(played(a, seconds, cutter(a, random.Random(bs), cuts, every, near)), ref)
    check("bs %d: %d cuts within %.2f s of the head: none is heard" % (bs, len(cuts), near), len(cuts) > 5 and not f,
          "%d faults (second, samples, peak, gap): %s ; cuts %s" % (len(f), f[:9], cuts[:9]))


def case(label, prepare, rate=SR, every=0.45, seconds=13, seed=1, **how):
    a = app(256)
    a("project.new")
    o = a("object.add", path=noise_file(rate), lane=0, start=0)
    oid = o.get("id") or leaves(a)[0]["id"]
    a("wait_idle", timeout_ms=8000)
    prepare(a, oid)
    a("wait_idle", timeout_ms=20000)
    time.sleep(1.5)                                                      # the graph of that change is posted a little later
    ref = played(a, seconds + 1, lambda: time.sleep(0.05))
    f = faults(played(a, 2, lambda: time.sleep(0.05)), ref)
    check("%s: without a cut, twice the same to the sample" % label, not f, f[:4])
    cuts = []
    f = faults(played(a, seconds, cutter(a, random.Random(seed), cuts, every, **how)), ref)
    check("%s: %d cuts%s: none is heard" % (label, sum(c is not None for c in cuts), " and as many undos" if how.get("undo") else ""),
          len(cuts) > 5 and not f, "%d faults (second, samples, peak, gap): %s ; cuts %s" % (len(f), f[:9], cuts[:9]))


def loop(a, oid):
    a("object.set_loop", id=oid, enabled=True)
    a("object.set_loop_range", id=oid, start=0.4, end=1.7)


def heavy(a, oid):
    quiet = os.path.join(WORK, "quiet.wav")
    with wave.open(quiet, "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(SR); w.writeframes(bytes(2 * SR))
    for k in range(150):
        a("object.add", path=quiet, lane=2 + k % 10, start=100 + 2 * (k // 10))
    for o in leaves(a):
        if o["id"] != oid:
            a("group.create", ids=[o["id"]])
    a("group.create", ids=[oid])


def exported():
    """The same rule on a file: cut everywhere, the export is the uncut one, seams included."""
    for label, rate, prepare in (("plain", SR, lambda a, o: None), ("44.1 kHz file", 44100, lambda a, o: None),
                                 ("speed 1.07", SR, lambda a, o: a("object.set_speed", id=o, ratio=1.07)), ("loop", SR, loop)):
        a = app(256)
        a("project.new")
        a("object.add", path=noise_file(rate), lane=0, start=0)
        oid = leaves(a)[0]["id"]
        prepare(a, oid)
        a("wait_idle", timeout_ms=8000)
        out = []
        rnd = random.Random(3)
        for k in range(2):
            path = os.path.join(WORK, "exp %s %d.wav" % (label, k))
            j = a("export.run", format="wav", sample_rate=48000, dithering=False, start=0, end=12, path=path)
            a("job.wait", id=j["job_id"], timeout_ms=60000)
            with wave.open(path) as w:
                b = np.frombuffer(w.readframes(w.getnframes()), np.uint8).reshape(-1, w.getnchannels(), w.getsampwidth())[:, 0, -3:]
            out.append((b[:, 0].astype(np.int64) | b[:, 1].astype(np.int64) << 8 | b[:, 2].astype(np.int8).astype(np.int64) << 16) / 8388608)
            if k == 0:
                for _ in range(25):
                    t = rnd.uniform(0.2, 11.8)
                    o = next((o for o in leaves(a) if o["start"] + 0.02 < t < o["start"] + o["duration"] - 0.02), None)
                    if o:
                        a("object.split_at", ids=[o["id"]], seconds=t)
        gap = np.abs(out[0] - out[1])
        check("export, %s: %d pieces give the uncut file" % (label, len(leaves(a))), len(out[0]) == len(out[1]) and np.abs(out[0]).max() > 0.1 and gap.max() < 2e-4,
              "%d samples differ, worst %.4f at %.4f s" % ((gap > 2e-4).sum(), gap.max(), gap.argmax() / SR))


if __name__ == "__main__":
    todo = {"plain": plain, "small": lambda: plain(64), "large": lambda: plain(1024), "tight": lambda: plain(256, 0.45, 0.02),
            "speed": lambda: case("speed 1.07", lambda a, o: a("object.set_speed", id=o, ratio=1.07)),
            "rate": lambda: case("44.1 kHz file", lambda a, o: None, rate=44100),
            "loop": lambda: case("loop", loop),
            "reverse": lambda: case("reversed", lambda a, o: a("object.set_reversed", id=o, reversed=True)),
            "group": lambda: case("group", lambda a, o: a("group.create", ids=[o]), whole_groups=True),
            "heavy": lambda: case("group, in a project slow to build", heavy, whole_groups=True, every=0.9, seconds=20),
            "undo": lambda: case("undo", lambda a, o: None, undo=True),
            "export": exported}
    for k, f in todo.items():
        if not WANT or k in WANT:
            print("— " + k); f()
    shutil.rmtree(WORK, ignore_errors=True)
    print("\n" + ("ALL PASS" if not ko else "%d FAILED" % ko))
    sys.exit(1 if ko else 0)
