#!/usr/bin/env python3
"""The very start of a render must survive plugin latency — a scenario that asserts (engine patch 0060).

A render drops the latency of the graph from the start of what it writes. When that latency ends in the
middle of a block, the block is written from its middle: `writeAudioBlock` used to write its beginning
instead, so the first samples of EVERY object were wrong as soon as one plugin had latency.

The object listened to carries no plugin (an impulse on sample 0, then noise). The latency comes from another
object, SILENT, carrying 0, 1, 4 or 5 AUPeakLimiter (96 samples each at 48 kHz): the render must then be the
same, sample for sample, as the one without any limiter.

    ./scenario_render_latency_start.py PATH/objekat.app [--keep DIR]

Launches its own headless instances, two at a time. `--keep` leaves the renders in DIR, to compare
two builds on the samples (not on the whole files: their header holds the date). Exit: 0 if every assertion passes, 1 otherwise.
"""

import glob, os, random, shutil, signal, subprocess, sys, tempfile, time, wave
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient

if len(sys.argv) not in (2, 4) or (len(sys.argv) == 4 and sys.argv[2] != "--keep"):
    print(__doc__)
    sys.exit(2)

BINARY = os.path.join(os.path.abspath(sys.argv[1]), "Contents/MacOS/objekat")
KEEP = os.path.abspath(sys.argv[3]) if len(sys.argv) == 4 else None
ROOT = os.path.realpath(tempfile.mkdtemp(prefix="objk-lat-", dir="/tmp"))
SR = 48000
LIMITER = "AudioUnit:Effects/aufx,lmtr,appl"
COUNTS = (0, 1, 4, 5)
fails = []


def check(label, ok, detail=""):
    print(("ok    " if ok else "FAIL  ") + label + ("" if ok else "  " + str(detail)), flush=True)
    if not ok:
        fails.append(label)


def write16(path, values):
    raw = b"".join(int(v * 32767).to_bytes(2, "little", signed=True) * 2 for v in values)
    with wave.open(path, "wb") as w:
        w.setnchannels(2); w.setsampwidth(2); w.setframerate(SR); w.writeframes(raw)


def frames(path):
    """24-bit frames of a render, whatever its format (a consolidated wave is 32-bit float), as a list."""
    out = path + ".s24.wav"
    subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEI24", path, out], check=True)
    with wave.open(out) as w:
        size, raw = w.getnchannels() * 3, w.readframes(w.getnframes())
    os.remove(out)
    return [raw[i:i + size] for i in range(0, len(raw), size)]


def left(frame):
    return int.from_bytes(frame[:3], "little", signed=True)


class App:
    """A fresh headless instance."""

    def __init__(self, name):
        self.sock = os.path.join(ROOT, name + ".sock")
        self.log = open(os.path.join(ROOT, name + ".log"), "w")

    def __enter__(self):
        self.p = subprocess.Popen([BINARY, "--headless", "--api", "--no-audio", "--no-recent", "--language=en",
                                   "--socket=" + self.sock], stdout=self.log, stderr=subprocess.STDOUT,
                                  env=dict(os.environ, LLVM_PROFILE_FILE="/dev/null"))
        t = time.time()
        while not os.path.exists(self.sock):
            if time.time() - t > 90 or self.p.poll() is not None:
                raise RuntimeError("the app does not start")
            time.sleep(.1)
        time.sleep(.3)
        self.c = ObjekatClient(self.sock, timeout=120)
        self.c.connect()
        return lambda name, **p: self.c.send(name, p or None)

    def __exit__(self, *_):
        self.p.send_signal(signal.SIGTERM)
        try:
            self.p.wait(8)
        except subprocess.TimeoutExpired:
            self.p.kill()
        self.log.close()


def renders(n):
    """Every kind of render of the project whose silent object carries `n` limiters → {kind: path}."""
    out = {}
    with App("a%d" % n) as cmd:
        def wait(r):
            j = cmd("job.wait", id=r["job_id"], timeout_ms=60000)
            if j.get("status") in ("failed", "error"):
                raise RuntimeError(j)

        def export(kind, start, end, background, dithering=False):
            out[kind] = os.path.join(ROOT, "%s_%d.wav" % (kind, n))
            wait(cmd("export.run", path=out[kind], format="wav", sample_rate=SR, bit_depth=24,
                     dithering=dithering, start=start, end=end, background=background))

        cmd("project.new")
        folder = os.path.join(ROOT, "p%d" % n)
        os.makedirs(folder)
        cmd("project.save_as", path=folder + "/p.objekat")
        heard = cmd("object.add", path=ROOT + "/heard.wav", lane=0, start=0.0)["id"]
        silent = cmd("object.add", path=ROOT + "/silent.wav", lane=1, start=0.0)["id"]
        for _ in range(n):
            cmd("plugin.add", host=silent, identifier=LIMITER, format="AudioUnit")
        cmd("wait_idle", timeout_ms=30000)
        export("direct", 0.0, 1.0, False)
        export("background", 0.0, 1.0, True)
        export("mid_clip", 0.35, 1.0, False)
        export("mid_clip_background", 0.35, 1.0, True)
        export("dithered", 0.0, 1.0, False, dithering=True)
        group = cmd("group.create", ids=[heard, silent])["id"]
        out["isolated"] = os.path.join(ROOT, "isolated_%d.wav" % n)
        wait(cmd("object.render_isolated", id=group, path=out["isolated"]))
        wait(cmd("consolidate.make", id=group))
        waves = [f for f in glob.glob(folder + "/**/consolidate/*", recursive=True) if f.endswith((".wav", ".flac"))]
        if len(waves) != 1:
            raise RuntimeError("one consolidated wave expected: %s" % waves)
        out["consolidated"] = os.path.join(ROOT, "consolidated_%d.wav" % n)
        subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEF32", waves[0], out["consolidated"]], check=True)
    return {k: frames(p) for k, p in out.items()}


try:
    r = random.Random(1)
    # Shorter than the silent object, hence than their group: a group cuts at its own end what its plugins'
    # latency pushes past it, which is not what is tested here.
    write16(ROOT + "/heard.wav", [.9] + [0.0] * 999 + [.3 * r.uniform(-1, 1) for _ in range(SR * 9 // 10 - 1000)])
    write16(ROOT + "/silent.wav", [0.0] * SR)
    with ThreadPoolExecutor(2) as pool:
        got = dict(zip(COUNTS, pool.map(renders, COUNTS)))

    for kind, ref in got[0].items():
        head = [abs(left(f)) for f in ref[:900]]
        # Not on the ranges that start in the middle of the noise: there, only the comparison speaks.
        if not kind.startswith("mid_clip"):
            check("%s, no latency: the impulse is on sample 0" % kind,
                  head[0] == max(head) and head[0] > .7 * 2 ** 23, head[:3])
        for n in COUNTS[1:]:
            x = got[n][kind]
            # The dither is random: 16 steps of 24 bits. Everything else: bit for bit.
            tol = 16 if kind == "dithered" else 0
            bad = [i for i, (a, b) in enumerate(zip(ref, x)) if a != b and abs(left(a) - left(b)) > tol
                   or (not tol and a != b)]
            # The bake keeps a tail, longer with latency: only its content is compared.
            ok_length = len(x) >= len(ref) if kind == "consolidated" else len(x) == len(ref)
            check("%s, %d samples of latency" % (kind, 96 * n), ok_length and not bad,
                  "%d / %d frames, %d differ, from %s to %s" % (len(x), len(ref), len(bad), bad[:1], bad[-1:]))
except Exception as e:
    check("the scenario runs to its end", False, repr(e))

if KEEP:
    os.makedirs(KEEP, exist_ok=True)
    for f in glob.glob(ROOT + "/*_*.wav"):
        shutil.copy(f, KEEP)
shutil.rmtree(ROOT, ignore_errors=True)
print("%d failure(s)" % len(fails))
sys.exit(1 if fails else 0)
