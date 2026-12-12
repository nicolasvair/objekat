#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""A bare Esc (12 December 2026): with a solo on, it leaves the solo (and deselects, as before) but leaves the
plugin windows alone; with no solo, it also closes them. s + Esc = the solo only (not reachable from here: it is a
held-key chord of the monitor). Headless opens no editor window, so `closed_editors` says what the press DECIDED.

    objekat.app/Contents/MacOS/objekat --headless --api --no-audio --no-recent --socket=/tmp/o.sock
    ./scenario_escape.py /tmp/o.sock
"""

import sys, os

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient

SOCK = sys.argv[1]
BIP = os.path.join(HERE, "fixtures", "bip.wav")
ok, ko = 0, 0


def check(label, cond, detail=""):
    global ok, ko
    if cond:
        ok += 1
        print(f"  OK  {label}")
    else:
        ko += 1
        print(f"  KO  {label}  {detail}")


c = ObjekatClient(SOCK).__enter__()
c.send("project.new", {})
a = c.send("object.add", {"path": BIP, "lane": 0, "start": 0.0})["id"]
c.send("object.add", {"path": BIP, "lane": 1, "start": 0.0})

c.send("selection.set", {"ids": [a]})
c.send("solo.set", {"ids": [a], "on": True})
r = c.send("debug.escape", {})
check("1st Esc with a solo: had a solo", r.get("had_solo") is True, r)
check("1st Esc with a solo: editors kept", r.get("closed_editors") is False, r)
check("1st Esc: solo off", c.send("solo.get", {}).get("active") is False, c.send("solo.get", {}))
check("1st Esc: deselected", not c.send("selection.get", {}).get("ids"), c.send("selection.get", {}))

r = c.send("debug.escape", {})
check("2nd Esc: no solo left", r.get("had_solo") is False, r)
check("2nd Esc: editors closed", r.get("closed_editors") is True, r)

c.send("solo.set", {"ids": [a], "on": True})
c.send("solo.clear", {})   # what s + Esc does
r = c.send("debug.escape", {})
check("after s + Esc, a bare Esc closes the editors at once", r.get("closed_editors") is True, r)

print(f"\n{ok} OK, {ko} FAILED")
sys.exit(1 if ko else 0)
