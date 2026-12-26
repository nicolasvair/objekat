#!/usr/bin/env python3
"""M-AUD-02: the buffer a SCRIPT sets is applied and never remembered; the next launch takes the menu's.

Uses the REAL card (nothing is played), so only under the guard, which gives everything back:

    tools/audio_state_guard.py run -- tools/scenario_audio_menu_memory.py /path/to/objekat.app

Skipped with OBJ_SKIP_REAL_CARD=1. Only the default engine writes Settings.xml.
"""
import os, re, subprocess, sys, time
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from objekat_cli import ObjekatClient

if len(sys.argv) != 2: print(__doc__); sys.exit(2)
if os.environ.get("OBJ_SKIP_REAL_CARD") == "1": print("skipped: real card"); sys.exit(0)
if not os.environ.get("OBJEKAT_AUDIO_GUARD"): print("run me under tools/audio_state_guard.py run --"); sys.exit(2)
SETTINGS = os.path.expanduser("~/Library/objekat/Settings.xml"); bad = 0


def check(label, ok, detail=""):
    global bad; bad += not ok; print(("ok    " if ok else "FAIL  ") + label + ("" if ok else "  " + str(detail)))


def session(f):
    sock = "/tmp/obmem_%d.sock" % os.getpid()
    p = subprocess.Popen([sys.argv[1] + "/Contents/MacOS/objekat", "--headless", "--api", "--no-recent", "--socket=" + sock],
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    for _ in range(240):
        if os.path.exists(sock): break
        time.sleep(0.25)
    with ObjekatClient(sock) as c:
        out = f(c); time.sleep(4.0)      # the file is written two seconds after the change
    p.terminate(); p.wait(20)
    if os.path.exists(sock): os.remove(sock)
    return out


def remembered():
    m = re.search(r'audioDeviceBufferSize="([\d.]+)"', open(SETTINGS, encoding="utf-8").read()); return m and float(m.group(1))


def change(c):
    now = c.send("audio.status")["buffer_size"]
    other = next(n for n in (256, 128, 512) if n != now and n in c.send("audio.devices")["buffer_sizes"])
    return now, other, c.send("audio.set_buffer_size", {"frames": other})["buffer_size"]


before = remembered(); now, asked, got = session(change)
check("the script's buffer is applied", got == asked, (now, asked, got))
check("the file keeps the menu's", remembered() == before, (before, remembered()))
again = session(lambda c: c.send("audio.status")["buffer_size"])
check("the next launch takes it again", again == now, (now, again))
sys.exit(1 if bad else 0)
