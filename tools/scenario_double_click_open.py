#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""The double click on a block: the view shown before comes back; ⌥ + double click goes to the
automation band. Asserted through `selection.click`, which runs the very code of the hand
(`EditViewModel.handleLaneClick`).

    objekat.app/Contents/MacOS/objekat --headless --api --no-audio --no-recent --socket=/tmp/o.sock
    ./scenario_double_click_open.py /tmp/o.sock

Exit: 0 if every assertion passes, 1 otherwise.
"""

import os, sys, tempfile, time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient

if len(sys.argv) != 2:
    print(__doc__)
    sys.exit(2)

BIP = os.path.join(HERE, "fixtures", "bip.wav")
fails = []


def check(label, ok, detail=""):
    if ok:
        print("ok    " + label)
    else:
        fails.append(label)
        print("FAIL  %s  %s" % (label, detail))


with ObjekatClient(sys.argv[1]) as c:
    def cmd(name, **params):
        return c.send(name, params or None)

    def state(oid):
        o = cmd("object.get", id=oid)
        return (o["content_open"], o["automation_open"])

    def dbl(oid, half="body", **kw):
        cmd("selection.click", id=oid, zone=half, double=True, **kw)

    def clips():
        a = cmd("object.add", path=BIP, lane=0, start=1.0)["id"]
        b = cmd("object.add", path=BIP, lane=1, start=1.0)["id"]
        return a, b

    # ── a group ─────────────────────────────────────────────────────────────────────────────
    cmd("project.new")
    a, b = clips()
    g = cmd("group.create", ids=[a, b])["id"]
    cmd("group.expand", id=g, expanded=False)
    dbl(g)
    check("group: the content", state(g) == (True, False), str(state(g)))
    dbl(g)
    check("… again: folded", state(g) == (False, False), str(state(g)))
    dbl(g, option=True)
    check("group ⌥: the band", state(g)[1] is True, str(state(g)))
    dbl(g)
    check("band open: folds everything", state(g) == (False, False), str(state(g)))
    dbl(g)
    check("… and reopens on the curves", state(g)[1] is True, str(state(g)))
    dbl(g, option=True)
    check("group ⌥ again: band closed", state(g)[1] is False, str(state(g)))

    cmd("group.expand", id=g, expanded=False)
    dbl(g, half="time")
    check("the upper half does the same", state(g) == (True, False), str(state(g)))
    dbl(g, half="time")
    check("… and folds", state(g) == (False, False), str(state(g)))

    # ── a MIDI clip ─────────────────────────────────────────────────────────────────────────
    cmd("project.new")
    m = cmd("midi.create_clip", start=1.0, end=3.0, lane=0)["id"]
    dbl(m)
    check("midi: the piano roll", state(m) == (True, False), str(state(m)))
    dbl(m)
    check("… again: closed", state(m) == (False, False), str(state(m)))
    dbl(m, option=True)
    check("midi ⌥: the band", state(m)[1] is True, str(state(m)))
    dbl(m, option=True)
    check("… again: closed", state(m)[1] is False, str(state(m)))

    # ── an audio clip ───────────────────────────────────────────────────────────────────────
    cmd("project.new")
    a, b = clips()
    dbl(a)
    check("audio: the band, as ever", state(a) == (False, True), str(state(a)))
    dbl(a)
    check("… again: closed", state(a) == (False, False), str(state(a)))

    x = cmd("aux.create", start=5.0, end=7.0, lane=2)["id"]
    for i, name in ((a, "audio"), (x, "aux")):
        dbl(i, half="time")
        check("%s: the upper half does the same" % name, state(i) == (False, True), str(state(i)))
        dbl(i, half="time")
        check("… and closes", state(i) == (False, False), str(state(i)))

    # ── a consolidated object ───────────────────────────────────────────────────────────────
    cmd("project.new")
    folder = tempfile.mkdtemp(prefix="objzones-")
    a, b = clips()
    cmd("project.save_as", path=os.path.join(folder, "zones.objekat"))
    g = cmd("group.create", ids=[a, b])["id"]
    cmd("consolidate.make", id=g)
    for _ in range(300):
        o = cmd("object.list")["objects"]
        inst = [x for x in o if x.get("definition")]
        if inst and not cmd("consolidate.state").get("renders"):
            break
        time.sleep(0.1)
    p = inst[0]["id"]

    def editing():
        return cmd("consolidate.state")["editing"]

    dbl(p)
    check("consolidated: opens", editing(), str(cmd("consolidate.state")))
    dbl(p, option=True)
    check("open consolidated ⌥: the band, still open", editing() and state(p)[1] is True,
          "%s %s" % (state(p), editing()))
    dbl(p, option=True)
    dbl(p)
    for _ in range(300):
        if not editing() and not cmd("consolidate.state").get("renders"):
            break
        time.sleep(0.1)
    check("open consolidated: closed", not editing(), str(cmd("consolidate.state")))
    dbl(p, option=True)
    check("closed consolidated ⌥: the band, stays closed", state(p)[1] is True and not editing(),
          "%s %s" % (state(p), editing()))

print("ALL PASS" if not fails else "%d FAIL(S)" % len(fails))
sys.exit(1 if fails else 0)
