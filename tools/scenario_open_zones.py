#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""The thirds of a double click (`OpenZone`): left = content, centre = the usual gesture, right =
the automation band — asserted through `selection.click` with `open_zone`, which runs the very code
of the hand (`EditViewModel.handleLaneClick`). The geometry itself (30 / 40 / 30 of the visible
part, 90 px) is `tools/test_open_zone.swift`; the hover icons only the screen shows.

    objekat.app/Contents/MacOS/objekat --headless --api --no-audio --no-recent --socket=/tmp/o.sock
    ./scenario_open_zones.py /tmp/o.sock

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

    def dbl(oid, zone=None, half="body", **kw):
        if zone:
            kw["open_zone"] = zone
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
    check("group: folded to start", state(g) == (False, False), str(state(g)))
    dbl(g, "automation")
    check("group right: the automation band", state(g)[1] is True, str(state(g)))
    dbl(g, "automation")
    check("… again: closed", state(g) == (False, False), str(state(g)))
    dbl(g, "objects")
    check("group left: the content", state(g) == (True, False), str(state(g)))
    dbl(g, "objects")
    check("… again: folded", state(g) == (False, False), str(state(g)))
    dbl(g, "automation")
    dbl(g, "objects")
    check("group left over an open band: the content", state(g) == (True, False), str(state(g)))
    dbl(g, "automation")
    check("group right over the open content: the band", state(g)[1] is True, str(state(g)))
    dbl(g, "current")
    check("group centre with the band open: folds everything", state(g) == (False, False), str(state(g)))
    dbl(g, "current")
    check("… and reopens on the curves (memory kept)", state(g)[1] is True, str(state(g)))
    dbl(g, "objects")
    check("… while the left still gives the content", state(g) == (True, False), str(state(g)))
    dbl(g, "current")
    check("group centre = the usual fold", state(g) == (False, False), str(state(g)))
    dbl(g)
    check("no open_zone = the usual double click", state(g) == (True, False), str(state(g)))
    dbl(g)
    dbl(g, "automation", half="time")
    check("group, upper half: still a click of time", state(g) == (False, False), str(state(g)))
    dbl(g, "objects", option=True)
    check("⌥ double click: the band, whatever the zone", state(g)[1] is True, str(state(g)))

    # ── a MIDI clip ─────────────────────────────────────────────────────────────────────────
    cmd("project.new")
    m = cmd("midi.create_clip", start=1.0, end=3.0, lane=0)["id"]
    check("midi: closed to start", state(m) == (False, False), str(state(m)))
    dbl(m, "objects")
    check("midi left: the piano roll", state(m) == (True, False), str(state(m)))
    dbl(m, "objects")
    check("… again: closed", state(m) == (False, False), str(state(m)))
    dbl(m, "automation", half="time")
    check("midi right (either half): the band", state(m)[1] is True, str(state(m)))
    dbl(m, "objects")
    check("midi left over the band: the piano roll", state(m) == (True, False), str(state(m)))
    dbl(m, "current")
    check("midi centre = the usual toggle", state(m) == (False, False), str(state(m)))

    # ── an audio clip: no zones ─────────────────────────────────────────────────────────────
    cmd("project.new")
    a, b = clips()
    for z in ("objects", "current", "automation"):
        dbl(a, z)
        check("audio %s: the band, as ever" % z, state(a) == (False, True), str(state(a)))
        dbl(a, z)
        check("audio %s again: closed" % z, state(a) == (False, False), str(state(a)))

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

    dbl(p, "automation")
    check("consolidated right: the band, the object stays closed",
          state(p)[1] is True and not editing(), "%s %s" % (state(p), editing()))
    dbl(p, "objects")
    check("consolidated left: opened, on its content", editing() and state(p)[1] is False,
          "%s %s" % (state(p), editing()))
    dbl(p, "automation")
    check("open consolidated right: the band, still open", editing() and state(p)[1] is True,
          "%s %s" % (state(p), editing()))
    dbl(p, "automation")
    dbl(p, "objects")
    for _ in range(300):
        if not editing() and not cmd("consolidate.state").get("renders"):
            break
        time.sleep(0.1)
    check("open consolidated left: closed", not editing(), str(cmd("consolidate.state")))
    dbl(p, "current")
    check("consolidated centre: opens, as ever", editing(), str(cmd("consolidate.state")))
    cmd("consolidate.edit_cancel")

print("ALL PASS" if not fails else "%d FAIL(S)" % len(fails))
sys.exit(1 if fails else 0)
