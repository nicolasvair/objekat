#!/usr/bin/env python3
"""A render asked right after a reversal must be reversed — a scenario that asserts.

A reversed object plays a reversed COPY of its file, made in the background. A render on a copy of the
project (isolated render, consolidation, background export) used to start without it and to write the sound
the right way round. Each case below renders immediately after `object.set_reversed`, on a file never seen
before, whose first half is loud and second half quiet: a reversed render therefore STARTS quiet.

    objekat.app/Contents/MacOS/objekat --headless --api --no-audio --no-recent --socket=/tmp/orr.sock
    ./scenario_reverse_then_render.py /tmp/orr.sock

Exit: 0 if every assertion passes, 1 otherwise.
"""

import array, glob, math, os, shutil, subprocess, sys, tempfile, wave

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient, ObjekatError

if len(sys.argv) != 2:
    print(__doc__)
    sys.exit(2)

ROOT = os.path.realpath(tempfile.mkdtemp(prefix="objk-orr-", dir="/tmp"))
SR = 48000
fails = []
count = 0
c = ObjekatClient(sys.argv[1])
c.connect()


def cmd(name, **p):
    return c.send(name, p or None)


def check(label, ok, detail=""):
    print(("ok    " if ok else "FAIL  ") + label + ("" if ok else "  " + str(detail)))
    if not ok:
        fails.append(label)


def source(secs):
    """A new file each time (the reversed copy is named after the file)."""
    global count
    count += 1
    path = os.path.join(ROOT, "src%d.wav" % count)
    def second(a):
        m = (int(a * 32767 * math.sin(2 * math.pi * 480 * i / SR)) for i in range(SR))
        return array.array("h", [x for v in m for x in (v, v)]).tobytes()
    loud, quiet = second(.5), second(.05)
    with wave.open(path, "wb") as w:
        w.setnchannels(2); w.setsampwidth(2); w.setframerate(SR)
        for i in range(secs):
            w.writeframes(loud if i < secs // 2 else quiet)
    return path


def head(path):
    """Peak of the first second, whatever the format."""
    out = os.path.join(ROOT, "head.wav")
    subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEI16", path, out], check=True)
    with wave.open(out) as w:
        return max(abs(v) for v in array.array("h", w.readframes(SR))) / 32768


def reversed_ok(label, path):
    p = head(path)
    check(label, 0.02 < p < 0.1, "peak at the start %.3f (0.05 reversed, 0.5 not reversed)" % p)


def fresh(secs):
    cmd("project.new")
    o = cmd("object.add", path=source(secs), lane=0, start=0.0)["id"]
    cmd("wait_idle", timeout_ms=30000)
    return o


def wait(r):
    return cmd("job.wait", id=r["job_id"], timeout_ms=60000)


try:
    for secs in (4, 300):
        o = fresh(secs)
        out = os.path.join(ROOT, "iso%d.wav" % secs)
        cmd("object.set_reversed", id=o, reversed=True)
        wait(cmd("object.render_isolated", id=o, path=out, start=0.0, end=2.0))
        reversed_ok("isolated render, %d s source" % secs, out)

    for bg in (True, False):
        o = fresh(120)
        out = os.path.join(ROOT, "exp%s.wav" % bg)
        cmd("object.set_reversed", id=o, reversed=True)
        wait(cmd("export.run", path=out, start=0.0, end=2.0, format="wav", remember=False, background=bg))
        reversed_ok("export, background=%s" % bg, out)

    # Two objects on the same file share one reversed copy.
    o = fresh(120)
    twin = cmd("object.add", path=os.path.join(ROOT, "src%d.wav" % count), lane=1, start=0.0)["id"]
    cmd("object.set_reversed", id=o, reversed=True)
    cmd("object.set_reversed", id=twin, reversed=True)
    out = os.path.join(ROOT, "twins.wav")
    wait(cmd("export.run", path=out, start=0.0, end=2.0, format="wav", remember=False, background=True))
    p = head(out)
    check("two objects on one file", 0.06 < p < 0.2, "peak %.3f (0.1 expected)" % p)

    o = fresh(20)
    folder = os.path.join(ROOT, "proj")
    os.makedirs(folder)
    cmd("project.save_as", path=folder + "/p.objekat")
    cmd("wait_idle", timeout_ms=30000)
    cmd("object.set_reversed", id=o, reversed=True)
    wait(cmd("consolidate.make", id=o))
    waves = [f for f in glob.glob(folder + "/samples/consolidate/*") if f.endswith((".wav", ".flac"))]
    check("one consolidated wave", len(waves) == 1, waves)
    for w in waves:
        reversed_ok("consolidation", w)

    # The next render of the session is not held up by any of this.
    o = fresh(4)
    out = os.path.join(ROOT, "plain.wav")
    wait(cmd("object.render_isolated", id=o, path=out, start=0.0, end=2.0))
    check("an object not reversed renders as it is", 0.4 < head(out) < 0.6)
except (ObjekatError, Exception) as e:
    check("the scenario runs to its end", False, repr(e))

shutil.rmtree(ROOT, ignore_errors=True)
print("%d failure(s)" % len(fails))
sys.exit(1 if fails else 0)
