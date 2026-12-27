#!/usr/bin/env python3
"""What the `scenario_spec_*.py` share: one section per rule of docs/spec, each on its own headless instances, several at once.

    scenario_spec_X.py --app=/path/to/objekat.app [--jobs=3] [SECTION ...]

A section is a function `f(t)` under `@section("M-XXX-01")`. `t.open()` launches a fresh instance (simulated card, no
recent project) and returns its client; everything a section opened is stopped when it ends. `t.check(label, cond, detail)`.
"""
import json, math, os, shutil, subprocess, sys, tempfile, time, traceback, wave
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient, ObjekatError
import bridge_scenario_common as B

SR = B.SR
SECTIONS = []
APPLE_AU = ("aufx,lpas,appl", "AudioUnit")


def section(name):
    def deco(f):
        SECTIONS.append((name, f)); return f
    return deco


class Client(ObjekatClient):
    """`c("object.list", id=…)` = send; `c.fails("cmd", …)` = the ObjekatError it must answer (None if it was accepted)."""
    def __call__(self, cmd, **params): return self.send(cmd, params or None)

    def fails(self, cmd, **params):
        try: self.send(cmd, params or None)
        except ObjekatError as e: return e
        return None

    def idle(self, wait=0.3):
        self.send("wait_idle"); time.sleep(wait); self.send("wait_idle")

    def job(self, r, ms=180000):
        return self.send("job.wait", {"id": r["job_id"], "timeout_ms": ms})

    def export(self, path, start=0.0, end=3.0, **more):
        """An export read again in 24 bits: one list of samples per channel."""
        self.send("wait_idle")
        self.job(self.send("export.run", dict({"format": "wav", "sample_rate": SR, "dithering": False,
                                               "start": start, "end": end, "path": path}, **more)))
        return B.read_wav(path)


class Trial:
    def __init__(self, app, name, work):
        self.app, self.name, self.dir, self.lines, self.bad, self.running = app, name, work, [], 0, []
        os.makedirs(work, exist_ok=True)

    def check(self, label, cond, detail=""):
        self.lines.append("  %s %s%s" % ("OK  " if cond else "FAIL", label, "" if cond else "   " + str(detail)[:400]))
        self.bad += 0 if cond else 1
        return bool(cond)

    def note(self, text): self.lines.append("  ..   " + text)

    def path(self, *p):
        q = os.path.join(self.dir, *p); os.makedirs(os.path.dirname(q), exist_ok=True); return q

    def open(self, *flags, card="--virtual-audio"):
        k = len(self.running); sock = "/tmp/obspec_%d_%x_%d.sock" % (os.getpid(), abs(hash(self.name)) % 0xFFFFFF, k)
        if os.path.exists(sock): os.remove(sock)
        log = open(self.path("app%d.log" % k), "w")
        proc = subprocess.Popen([self.app + "/Contents/MacOS/objekat", "--headless", "--api", card, "--no-recent",
                                 "--language=en", "--socket=" + sock, *flags], stdout=log, stderr=log)
        self.running.append((proc, sock))
        for _ in range(480):
            if os.path.exists(sock): break
            if proc.poll() is not None: raise RuntimeError("the app died at launch, see " + log.name)
            time.sleep(0.25)
        return self.connect(sock, proc)

    def connect(self, sock, proc):
        """One more connection to an instance already open."""
        c = Client(sock); c.connect(); c.proc, c.sock = proc, sock
        return c

    def stop(self, c=None):
        for proc, sock in self.running:
            if c is not None and c.proc is not proc: continue
            if proc.poll() is None: proc.kill(); proc.wait(20)
            if os.path.exists(sock): os.remove(sock)

    def sine(self, name="sine.wav", seconds=4.0, hz=220.0, dbfs=-12.0):
        p = self.path(name); B.make_sine(p, seconds, hz, dbfs); return p


def louder(a, b):
    """The largest difference between two renders, over every channel."""
    return max(max((abs(x - y) for x, y in zip(p, q)), default=0) for p, q in zip(a, b))


def saved(c, path):
    """The project written at `path`, and the document it holds."""
    os.makedirs(os.path.dirname(path), exist_ok=True); c.send("project.save_as", {"path": path})
    return json.load(open(path))


def rewrite(path, f):
    d = json.load(open(path)); f(d); json.dump(d, open(path, "w")); return d


def add(c, path, start=0.0, **more):
    """`object.add`, and the id of the object it made."""
    r = c.send("object.add", dict({"path": path, "start": start}, **more))
    return r.get("id") or r["ids"][0]


def objects(doc):
    """Every object of a session document, groups included."""
    def walk(x):
        if isinstance(x, dict):
            if "startTime" in x and "kind" in x: yield x
            for k, v in x.items():
                if k != "plugins": yield from walk(v)
        elif isinstance(x, list):
            for v in x: yield from walk(v)
    return list(walk(doc.get("items", [])))


def main(doc):
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    opts = dict(a[2:].split("=", 1) if "=" in a else (a[2:], "") for a in sys.argv[1:] if a.startswith("--"))
    if "app" not in opts: print(doc); sys.exit(2)
    root = tempfile.mkdtemp(prefix="obspec_")
    todo = [(n, f) for n, f in SECTIONS if not args or n in args]

    def run(job):
        n, f = job; t = Trial(opts["app"], n, os.path.join(root, n)); t0 = time.time()
        try: f(t)
        except Exception as e: t.check("the section ran to its end", False, "%s\n%s" % (e, traceback.format_exc()[-900:]))
        finally: t.stop()
        print("\n%s  (%.0f s)\n%s" % (n, time.time() - t0, "\n".join(t.lines)), flush=True); return t

    with ThreadPoolExecutor(int(opts.get("jobs", 3))) as ex: done = list(ex.map(run, todo))
    bad = sum(t.bad for t in done)
    if bad: print("kept: " + root)
    else: shutil.rmtree(root, ignore_errors=True)
    print("\n=== %d checks, %d FAILED ===" % (sum(1 for t in done for l in t.lines if not l.startswith("  ..")), bad)); sys.exit(1 if bad else 0)
