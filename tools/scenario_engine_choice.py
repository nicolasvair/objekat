#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Which audio engine a launch runs on (Shared/AudioEngineChoice.swift): the argument, else the setting, else Rust.

The setting is given through AppKit's argument domain (`-pref.audioEngine X`), and the untouched case runs in a home of its own:
nothing is written into the user's preferences, and what they hold does not decide the result. Each launch also exports a tone: the
engine named is the one that answers, and it plays.

    ./scenario_engine_choice.py /path/to/objekat.app
"""
import atexit, math, os, shutil, struct, subprocess, sys, tempfile, time, wave
from concurrent.futures import ThreadPoolExecutor

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from objekat_cli import ObjekatClient

BIN = os.path.join(sys.argv[1], "Contents", "MacOS", "objekat")
WORK = tempfile.mkdtemp(prefix="objeng-")
TONE = os.path.join(WORK, "tone.wav")
with wave.open(TONE, "wb") as w:
    w.setnchannels(1); w.setsampwidth(2); w.setframerate(48000)
    w.writeframes(b"".join(struct.pack("<h", int(8000 * math.sin(i * 0.0576))) for i in range(48000)))

CASES = [  # what is said, the argument, the setting, the engine expected
    ("nothing said", None, None, "rust"),
    ("setting: rust", None, "rust", "rust"),
    ("setting: tracktion", None, "tracktion", "tracktion"),
    ("setting: unreadable", None, "nonsense", "rust"),
    ("argument tracktion", "tracktion", None, "tracktion"),
    ("argument tracktion over the setting rust", "tracktion", "rust", "tracktion"),
    ("argument rust over the setting tracktion", "rust", "tracktion", "rust"),
    ("unknown argument: the setting decides", "nonsense", "tracktion", "tracktion"),
]


def run(k):
    name, argument, setting, want = CASES[k]
    home = os.path.join(WORK, "home%d" % k); os.makedirs(home + "/Library/Preferences")
    sock = "/tmp/objeng%d-%d.sock" % (os.getpid(), k)
    args = [BIN, "--headless", "--api", "--no-recent", "--language=en", "--virtual-audio=bs:256", "--socket=" + sock]
    args += ["--engine=" + argument] if argument else []
    args += ["-pref.audioEngine", setting] if setting else []
    p = subprocess.Popen(args, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                         env=dict(os.environ, OBJ_SKIP_REAL_CARD="1", HOME=home, CFFIXED_USER_HOME=home))
    atexit.register(p.kill)
    for _ in range(480):
        if os.path.exists(sock): break
        time.sleep(0.25)
    try:
        c = ObjekatClient(sock); c.connect()
        said = c.send("app.info")["audio_engine"]
        real = "rust" if c.on_rust() else "tracktion"
        c.send("project.new")
        c.send("object.add", {"path": TONE, "start": 0, "lane": 0})
        out = os.path.join(WORK, "out%d.wav" % k)
        job = c.send("export.run", {"path": out, "format": "wav", "start": 0, "end": 1})["job_id"]
        c.send("job.wait", {"id": job, "timeout_ms": 60000})
        raw = open(out, "rb").read()[4096:]
        return [("%s: %s" % (name, want), said == want, said), ("%s: that engine answers" % name, real == want, real),
                ("%s: it plays" % name, any(raw), len(raw))]
    except Exception as e:
        return [(name, False, repr(e))]
    finally:
        p.terminate()
        try: p.wait(15)
        except subprocess.TimeoutExpired: p.kill()


with ThreadPoolExecutor(4) as pool:
    results = [r for rs in pool.map(run, range(len(CASES))) for r in rs]
for label, ok, detail in results:
    print("%s %s%s" % ("ok   " if ok else "FAIL ", label, "" if ok else "   " + str(detail)))
shutil.rmtree(WORK, ignore_errors=True)
bad = sum(not ok for _, ok, _ in results)
print("ALL PASS" if not bad else "%d FAILED" % bad)
sys.exit(1 if bad else 0)
