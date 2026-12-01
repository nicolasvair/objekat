#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""The shortcut catalogue against the REAL key monitor — a scenario that ASSERTS (docs/plan_midi_mapping.md, INC 8).

NOT RUN by the increment's author, and not to be run unattended: it needs the app in UI MODE, in the foreground, and it presses
real keys through the app's event queue (`input.key`). Run it only when the user asks for it, with nobody touching the keyboard
or the mouse over the window meanwhile.

    # 1. launch the app with the API, in UI MODE — NEVER --headless
    objekat.app/Contents/MacOS/objekat --api --no-recent --socket=/tmp/o.sock

    # 2. replay
    ./scenario_shortcut_catalog_ui.py /tmp/o.sock

What it is out to prove (the catalogue is the declaration; the monitor is the truth):

  A  the live main menu holds NOTHING the declaration does not know (`mapping.shortcuts` → `menu_undeclared == []`, with
     `has_menu: true`): a `.keyboardShortcut` added tomorrow without a catalogue entry fails here;
  B  a sweep of the keys `input.key` can press × the modifier sets: every combination the catalogue calls FREE
     (`mapping.key` → decision `none`) is NOT consumed by the monitor (`monitor_outcome: passed`) — otherwise the app has a
     shortcut the catalogue does not know, and a user mapping on that key could never be reached;
  C  the converse on the app's safe keys (the bare tool letters, the arrows, the stem digits): the catalogue calls them taken
     and the monitor does consume them;
  D  a user mapping on a free key is served by the monitor: consumed, `user_mapping` is its id, the mute toggled; a taken key
     refused to a mapping is never served by one; the release of a momentary mapping comes from the real keyUp;
  E  with mapping mode waiting for a key: a taken key is consumed by the LEARNING (refused: the app does not act on it — the
     tool does not change, the transport does not move), Esc cancels, a free key becomes the mapping.

Exit: 0 if every assertion passes, 1 otherwise.
"""

import os, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient, ObjekatError

if len(sys.argv) != 2:
    print(__doc__)
    sys.exit(2)

fails = []
count = 0


def check(cond, label, detail=""):
    global count
    count += 1
    print(("  OK   " if cond else "  FAIL ") + label + ("" if cond else "   " + str(detail)))
    if not cond:
        fails.append(label)


c = ObjekatClient(sys.argv[1])
c.connect()
BIP = os.path.join(HERE, "fixtures", "bip.wav")

# `input.key`'s names → the physical key code it presses (the table of `InputSynth.keyCode`).
NAMED = {"left": 123, "right": 124, "down": 125, "up": 126, "space": 49, "return": 36, "escape": 53, "delete": 51,
         "tab": 48, "home": 115, "end": 119, "pageup": 116, "pagedown": 121}
LETTERS = {"a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13,
           "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25,
           "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38,
           "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "`": 50}
MOD_SETS = [[], ["shift"], ["alt"], ["cmd"], ["ctrl"], ["alt", "shift"], ["cmd", "shift"], ["cmd", "alt"]]
# Pressing these would leave the app or close what the sweep needs: the catalogue says they are taken, and that is tested
# by `mapping.key`, not by pressing them.
NEVER_PRESS = {("q", ("cmd",)), ("h", ("cmd",)), ("m", ("cmd",)), ("w", ("cmd",))}


def mapping_key(code, mods):
    return c.send("mapping.key", {"key_code": code, "modifiers": mods})


def press(name, mods=None, **kw):
    return c.send("input.key", dict({"key": name, "modifiers": mods or []}, **kw))


def reset_project():
    c.send("app.set_dialog_policy", {"policy": "assume_yes"})
    c.send("project.new")
    a = c.send("object.add", {"path": BIP, "lane": 0, "start": 0})["id"]
    b = c.send("object.add", {"path": BIP, "lane": 1, "start": 0})["id"]
    return a, b


a, b = reset_project()
c.send("view.set", {"pps": 100, "scroll_x": 0, "scroll_y": 0})

# ── A ----------------------------------------------------------------------------------------------------------
print("\nA  the live menu against the declaration")
sc = c.send("mapping.shortcuts")
check(sc["has_menu"] is True, "the app has a main menu (UI mode): the scan reads it", sc["has_menu"])
check(sc["menu_undeclared"] == [], "no menu item the catalogue does not declare", sc["menu_undeclared"])
check(any(s["live"] for s in sc["shortcuts"]), "the live menu's items are merged into the catalogue")

# ── B ----------------------------------------------------------------------------------------------------------
print("\nB  the keys the catalogue calls free are not consumed by the app")
gaps = []
swept = 0
for name, code in list(NAMED.items()) + list(LETTERS.items()):
    for mods in MOD_SETS:
        if (name, tuple(mods)) in NEVER_PRESS:
            continue
        d = mapping_key(code, mods)
        if d["decision"] != "none":
            continue                         # taken (or the Computer Keyboard's): section C
        swept += 1
        r = press(name, mods)
        if r["claimed"]:
            continue                         # a text field holds the keyboard: not the monitor's business
        if r["monitor_outcome"] == "consumed":
            gaps.append("%s+%s" % ("+".join(mods) or "bare", name))
        c.send("transport.stop") if c.send("transport.state")["playing"] else None
check(swept > 150, "the sweep covered the free keys (%d pressed)" % swept, swept)
check(not gaps, "no free key is consumed by the app (a gap = a shortcut missing from the catalogue)", gaps)

# ── C ----------------------------------------------------------------------------------------------------------
print("\nC  the app's safe keys are consumed")
taken = []
for name, mods in (("e", []), ("c", []), ("v", []), ("p", []), ("f", []), ("l", []), ("t", []), ("r", []),
                   ("left", []), ("right", []), ("up", []), ("down", []), ("1", []), ("2", [])):
    code = NAMED.get(name, LETTERS.get(name))
    d = mapping_key(code, mods)
    r = press(name, mods)
    if d["decision"] == "app" and r["monitor_outcome"] != "consumed" and not r["claimed"]:
        taken.append(name)
    if c.send("transport.state")["playing"]:
        c.send("transport.stop")
check(not taken, "every bare key the catalogue declares for these is consumed by the monitor", taken)

# ── D ----------------------------------------------------------------------------------------------------------
print("\nD  a user mapping on a free key")
J = LETTERS["j"]
free = mapping_key(J, ["alt"])
check(free["decision"] == "none", "⌥J is free", free)
m = c.send("mapping.add", {"source": {"type": "key", "keyCode": J, "modifiers": ["alt"]},
                           "target": {"type": "objectSwitch", "object_id": a, "kind": "mute"}})["mapping"]["id"]
r = press("j", ["alt"])
check(r["monitor_outcome"] == "consumed" and r["user_mapping"] == m, "the monitor serves ⌥J to the mapping", r)
check(c.send("object.get", {"id": a})["muted"] is True, "... the object is muted")
r = press("j", ["alt"])
check(c.send("object.get", {"id": a})["muted"] is False, "... the next press toggles it back")
c.send("mapping.update", {"id": m, "mode": "momentary"})
r = press("j", ["alt"], hold_ms=400)
check(r["user_mapping"] == m and c.send("object.get", {"id": a})["muted"] is False,
      "momentary: down then up through the real events leaves nothing engaged", r)
st = c.send("mapping.state")["keys"]
check(st["held"] == 0 and st["presses"] >= 3 and st["releases"] >= 3, "nothing stays held; presses and releases are balanced", st)
r = press("j", ["alt"], repeat=5, interval_ms=40, hold_ms=10)
check(c.send("object.get", {"id": a})["muted"] is False and c.send("mapping.state")["keys"]["held"] == 0,
      "five quick presses leave it released", r)
check(press("j", ["alt", "shift"])["user_mapping"] is None, "⌥⇧J is another key: no mapping serves it")
check(press("j")["user_mapping"] is None, "J alone is not ⌥J")
try:
    c.send("mapping.add", {"source": {"type": "key", "keyCode": LETTERS["c"]},
                           "target": {"type": "objectSwitch", "object_id": b, "kind": "mute"}})
    refused = False
except ObjekatError as e:
    refused = e.code == "invalid_state"
check(refused, "a mapping on C (the Cut tool) is refused, so no mapping can steal it")
c.send("mapping.remove", {"id": m})

# ── E ----------------------------------------------------------------------------------------------------------
print("\nE  learning a key")
tool0 = c.send("tool.get")["tool"]
c.send("mapping.learn.start", {"sources": "key"})
c.send("mapping.learn.pick", {"target": {"type": "action", "action": "transport.loop"}})
r = press("space")
check(r["monitor_outcome"] == "consumed", "space is consumed by the learning", r)
check(c.send("transport.state")["playing"] is False, "... the transport did NOT move: the app did not act on it")
st = c.send("mapping.learn.status")
check(st["key_refusal"] and st["key_refusal"]["shortcut_id"] == "transport.playStop" and st["pending"] is not None,
      "... the refusal names the shortcut, the function is still pending", st)
r = press("c")
check(r["monitor_outcome"] == "consumed" and c.send("tool.get")["tool"] == tool0,
      "C is refused too, and the Cut tool did not come up", (r, tool0))
r = press("escape")
check(c.send("mapping.learn.status")["pending"] is None and r["monitor_outcome"] == "consumed",
      "a bare Esc forgets the function")
c.send("mapping.learn.pick", {"target": {"type": "action", "action": "transport.loop"}})
r = press("j", ["alt"])
ms = c.send("mapping.list")["mappings"]
check(r["monitor_outcome"] == "consumed" and len(ms) == 1 and ms[0]["source"]["keyCode"] == J,
      "a free key (⌥J) becomes the mapping", (r, ms))
c.send("mapping.learn.stop")
time.sleep(0.2)
check(press("space")["monitor_outcome"] == "consumed" and c.send("transport.state")["playing"] is True,
      "learning stopped: space plays again")
c.send("transport.stop")

c.send("project.new")
print("\n%d/%d passed" % (count - len(fails), count))
if fails:
    print("FAILURES:")
    for f in fails:
        print(" - " + f)
sys.exit(1 if fails else 0)
