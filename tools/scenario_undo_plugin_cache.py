#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""The undo snapshot reads plugin states through a cache (audit perf, item 2).

The snapshot used to re-read EVERY plugin of the project on every undoable gesture. It now
re-reads only those that may have changed; the others come from the engine's cache. What can go
wrong is one thing only: a change the cache did not see, so a snapshot freezes a STALE state and
the undo of an unrelated gesture puts it back. Every door is driven the same way:

    door sets V1             → the plugin's state moves
    object.move (gesture G)  → the snapshot is taken HERE and must hold V1
    plugin.set_param V2      → moves again, outside the snapshot
    edit.undo                → undoes G: the plugin must read V1 — a stale cache gives V0

Plus the counters (`perf.undo_state_cache`): a gesture touching no plugin re-reads none, a
plugin touched is re-read alone, and the switch turned off gives the old full re-read back.

    objekat.app/Contents/MacOS/objekat --headless --api --no-audio --no-recent --socket=/tmp/o.sock
    ./scenario_undo_plugin_cache.py /tmp/o.sock /tmp/trial/project.objekat [--external=aumf,FQ4p,FabF] [--ext-index=5] [--cache-off]

Needs the audio (no --no-audio): an AU is initialised by the playback graph only

Exit: 0 if every assertion passes, 1 otherwise.
"""

import sys, os, time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient, ObjekatError

if len(sys.argv) < 3:
    print(__doc__)
    sys.exit(2)
SOCK, PROJ = sys.argv[1], sys.argv[2]
EXTERNAL = "aumf,FQ4p,FabF"
EXT_INDEX = 5
CACHE_OFF = False          # --cache-off: the same doors with the old full re-read (the reference)
for a in sys.argv[3:]:
    if a.startswith("--external="):
        EXTERNAL = a.split("=", 1)[1] or None
    elif a.startswith("--ext-index="):
        EXT_INDEX = int(a.split("=", 1)[1])
    elif a == "--cache-off":
        CACHE_OFF = True

BIP = os.path.join(HERE, "fixtures", "bip.wav")
FILLERS = 8
fails = []
total = 0


def check(label, ok, detail=""):
    global total
    total += 1
    print(("ok    " if ok else "FAIL  ") + label + ("" if ok else "   " + str(detail)))
    if not ok:
        fails.append(label)


os.makedirs(os.path.dirname(PROJ) or ".", exist_ok=True)
c = ObjekatClient(SOCK, timeout=180)
c.__enter__()


def cmd(command, **kw):
    return c.send(command, kw)


def idle():
    cmd("wait_idle", timeout_ms=30000)


def params(plugin, want=1, timeout=30.0):
    deadline = time.time() + timeout
    while time.time() < deadline:
        try:
            ps = cmd("plugin.get_params", plugin=plugin)["params"]
        except ObjekatError:
            ps = []
        if len(ps) >= want:
            return ps
        time.sleep(0.25)
    return []


def value(plugin, index):
    return params(plugin, index + 1)[index]["value"]


def at(plugin, index, frac):
    p = params(plugin, index + 1)[index]
    return p["min"] + (p["max"] - p["min"]) * frac


def cache():
    return cmd("perf.undo_state_cache")


def gesture(obj):
    """An undoable gesture with nothing to do with plugins: the snapshot is taken here. Always a
    REAL move (an object moved onto its own place pushes no undo point)."""
    start = cmd("object.get", id=obj)["start"]
    cmd("object.move", id=obj, start=5.0 if abs(start - 4.0) < 1e-6 else 4.0)
    idle()


def tol(plugin, index):
    p = params(plugin, index + 1)[index]
    return 2e-3 * max(1.0, abs(p["max"] - p["min"]))


def round_trip(label, obj, plugin, index, door, check_on=None):
    """`door` lays V1 on `plugin`; the snapshot of an unrelated gesture must hold V1."""
    check_on = check_on or plugin
    v1 = door()
    idle()
    time.sleep(0.2)
    got1 = value(check_on, index)
    gesture(obj)
    cmd("plugin.set_param", plugin=check_on, index=index, value=at(check_on, index, 0.5))
    idle()
    cmd("edit.undo")
    idle()
    # An external plugin's parameters catch up with a state laid on it asynchronously.
    deadline = time.time() + 3.0
    back = value(check_on, index)
    while abs(back - got1) >= tol(check_on, index) and time.time() < deadline:
        time.sleep(0.2)
        back = value(check_on, index)
    check("%s: the undo gives V1 back" % label, abs(back - got1) < tol(check_on, index),
          "V1 read %s (laid %s), after undo %s" % (got1, v1, back))


cmd("app.set_dialog_policy", policy="assume_yes")
cmd("project.new")
cmd("project.save_as", path=PROJ)

# A host to gesture with, and fillers carrying plugins nobody touches.
mover = cmd("object.add", path=BIP, lane=0, start=0)["id"]
fill = []
for i in range(FILLERS):
    o = cmd("object.add", path=BIP, lane=1 + i, start=0)["id"]
    fill.append(cmd("plugin.add", host=o, identifier="4bandEq", format="TracktionInternal")["plugin"]["id"])
a = cmd("object.add", path=BIP, lane=20, start=0)["id"]
eq = cmd("plugin.add", host=a, identifier="4bandEq", format="TracktionInternal")["plugin"]["id"]
idle()
params(eq)

print("-- counters")
check("the cache is on by default", cache()["enabled"] is True)
gesture(mover)                 # first snapshot after the adds: fills what is missing
gesture(mover)
c1 = cache()
check("a gesture touching no plugin re-reads none", c1["misses"] == 0 and c1["hits"] >= FILLERS + 1, c1)
cmd("plugin.set_param", plugin=fill[0], index=0, value=at(fill[0], 0, 0.8))
gesture(mover)
c2 = cache()
check("one plugin touched → it alone is re-read", c2["misses"] == 1, c2)
cmd("perf.undo_state_cache", enabled=False)
gesture(mover)
c3 = cache()
check("switched off: every plugin re-read", c3["enabled"] is False and c3["hits"] == 0
      and c3["misses"] >= FILLERS + 1, c3)
cmd("perf.undo_state_cache", enabled=True)
gesture(mover)
check("switched back on: warm (a full read refills the cache)", cache()["misses"] == 0, cache())
if CACHE_OFF:
    cmd("perf.undo_state_cache", enabled=False)

print("-- built-in doors")
round_trip("built-in, plugin.set_param", mover, eq, 0,
           lambda: cmd("plugin.set_param", plugin=eq, index=0, value=at(eq, 0, 0.2)))
round_trip("built-in, set twice before the gesture", mover, eq, 0,
           lambda: (cmd("plugin.set_param", plugin=eq, index=0, value=at(eq, 0, 0.9)),
                    cmd("plugin.set_param", plugin=eq, index=0, value=at(eq, 0, 0.65)))[-1])
try:
    tr = cmd("plugin.set_trims", plugin=eq, input=-4.0, output=3.0)
    t0 = cmd("plugin.trims", plugin=eq)
    gesture(mover)
    cmd("plugin.set_trims", plugin=eq, input=0.0, output=0.0)
    idle()
    cmd("edit.undo")
    idle()
    t1 = cmd("plugin.trims", plugin=eq)
    check("built-in, trims: the undo gives them back", t1 == t0, "before %s, after undo %s" % (t0, t1))
except ObjekatError as e:
    print("      (trims not available here: %s)" % e)


def undo_restore_door(plugin, index):
    """The state is laid by an UNDO (applyPluginStateXML), not by a parameter write."""
    cmd("plugin.set_param", plugin=plugin, index=index, value=at(plugin, index, 0.3))
    idle()
    gesture(mover)                                               # snapshot S holds 0.3
    cmd("plugin.set_param", plugin=plugin, index=index, value=at(plugin, index, 0.7))
    idle()
    gesture(mover)                                               # the cache now holds 0.7
    cmd("edit.undo")                                             # back to ≈ S… (redo snapshot: 0.7)
    cmd("edit.undo")                                             # …and S: 0.3 laid by applyPluginStateXML
    idle()
    return at(plugin, index, 0.3)


round_trip("built-in, state laid by an undo", mover, eq, 2, lambda: undo_restore_door(eq, 2))

print("-- a linked pair (built-in)")
l1 = cmd("object.add", path=BIP, lane=21, start=0)["id"]
l2 = cmd("object.add", path=BIP, lane=22, start=0)["id"]
leq = cmd("plugin.add", host=l1, identifier="4bandEq", format="TracktionInternal")["plugin"]["id"]
cmd("fxlink.create", objects=[l1, l2], name="cache")
idle()


def instance(host):
    """The (first) plugin instance of a host, inside its FX-link block or not."""
    for p in cmd("plugin.list", host=host)["plugins"]:
        if p.get("is_fx_block"):
            return p["plugins"][0]["id"]
    return None


m1, m2 = instance(l1), instance(l2)
if m1 and m2 and m1 != m2:
    params(m2)
    round_trip("linked member written by its peer", mover, m1, 0,
               lambda: cmd("plugin.set_param", plugin=m1, index=0, value=at(m1, 0, 0.85)),
               check_on=m2)
else:
    check("the linked pair has two instances", False, cmd("plugin.list", host=l2))

if EXTERNAL:
    print("-- external (%s)" % EXTERNAL)
    x = cmd("object.add", path=BIP, lane=23, start=0)["id"]
    try:
        ext = cmd("plugin.add", host=x, identifier=EXTERNAL, format="AudioUnit")["plugin"]["id"]
    except ObjekatError as e:
        ext = None
        check("the external plugin loads", False, e)
    if ext and params(ext):
        idle()
        # An AU is initialised only by the playback graph's prepareToPlay; until then its state cannot
        # be read (objCanFlushPluginState) and no snapshot sees it move, cache or not.
        cmd("transport.play")
        time.sleep(0.8)
        cmd("transport.stop")
        idle()
        # Index 5: on Pro-Q 4, some parameters (0, 2) do not come back on an undo even on `main`,
        # with no cache at all (pre-existing, measured 2026-12-12) — not what this scenario is about.
        X = EXT_INDEX
        round_trip("external, plugin.set_param", mover, ext, X,
                   lambda: cmd("plugin.set_param", plugin=ext, index=X, value=at(ext, X, 0.25)))
        round_trip("external, state laid by an undo", mover, ext, X, lambda: undo_restore_door(ext, X))
        gesture(mover)
        gesture(mover)
        if not CACHE_OFF:
            check("external untouched: nothing re-read", cache()["misses"] == 0, cache())
else:
    print("      (no --external : the external half is not run)")

c.__exit__(None, None, None)
print("\n%d assertion(s), %s" % (total,
                                 "ALL PASS" if not fails else "%d FAILED: %s" % (len(fails), fails)))
sys.exit(1 if fails else 0)
