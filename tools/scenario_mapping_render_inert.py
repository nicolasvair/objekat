#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Control mappings stay INERT while a render reads the live project (`scenario_mapping_automation.py` H covers the direct
export), and only then (M-CTL-14):

  A  a consolidation (`consolidate.make`, the bake: `bakingIDs`)
  B  the re-bake of a commit (`consolidate.edit_commit`: `recomputingConsolidateIDs` / the cascade)
  C  an export in the background and an element of the export queue: the controllers work, in this tab and in another,
     and the file is what it would have been

A and B: a CC arriving while the render runs is heard and not obeyed (`ignored_render`, counted), writes nothing, holds
nothing, lays no undo point; once the render is over the same CC drives its target again.

    ./scenario_mapping_render_inert.py /path/to/objekat.app

Headless only (`--virtual-audio --virtual-midi`, never a window). Exit: 0 if every assertion passes, 1 otherwise, 2 on bad usage.
"""
import os, tempfile, time
from mapping_scenario_common import *

BIN = usage(__doc__)


def held(c):
    return c.send("mapping.overrides")


def sound(path):
    """The sound of a WAV file, its header left out: it carries the date of the export."""
    d = open(path, "rb").read()
    return d[d.index(b"data") + 8:]


def renders(c):
    s = c.send("consolidate.state")
    return s.get("renders", [])


def body(c):
    tmp = tempfile.mkdtemp(prefix="objk-render-inert-")
    c.send("project.save_as", {"path": os.path.join(tmp, "p", "p.objekat.json")})
    dev = device(c)

    # A long looped clip to bake (long enough for a message to land DURING the render), and a target B that no render
    # touches: what the controller would move.
    a = add_clip(c, lane=0, start=0)
    c.send("object.set_loop", {"id": a, "enabled": True})
    c.send("object.set_duration", {"id": a, "duration": 600.0})
    b = add_clip(c, lane=1, start=0)
    c.send("wait_idle", {"timeout_ms": 8000})
    m = add(c, src_cc(dev, 20), t_param(b, "volume"), takeover="jump")
    seek(c, 0.1)
    reset(c)
    cc(c, dev, 20, 0.5)                                    # the first message of a source is absorbed
    cc(c, dev, 20, 0.5)                                    # B at −48 dB
    check("before any render the CC drives B (−48 dB)", near(volume(c, b), -48.0), volume(c, b))

    def during(label, start_render, wait_render):
        """Starts a render, sends one CC while it runs, then waits for its end and checks the CC works again."""
        vol = volume(c, b)
        ign = held(c)["ignored_render"]
        handle = start_render()
        rendering = held(c)["rendering"]
        out = cc(c, dev, 20, 1.0)
        o = outcome_for(out, m)
        check("%s: a render is under way when the message arrives" % label, rendering is True, held(c))
        check("%s: the message is heard and not obeyed (`ignored_render`)" % label,
              o is not None and o["ran"] is False and o["reason"] == "ignored_render", out)
        check("%s: ... counted" % label, held(c)["ignored_render"] == ign + 1, held(c))
        check("%s: ... B's volume did not move" % label, near(volume(c, b), vol, 0.01), (vol, volume(c, b)))
        check("%s: ... nothing is held" % label, held(c)["count"] == 0, held(c))
        wait_render(handle)
        c.send("wait_idle", {"timeout_ms": 30000})
        check("%s: the render is over" % label, held(c)["rendering"] is False, held(c))
        reset(c)
        cc(c, dev, 20, 0.25)                               # absorbed (the router was reset)
        o = outcome_for(cc(c, dev, 20, 0.25), m)
        check("%s: afterwards the same CC drives B again (−72 dB)" % label,
              o and o["ran"] and near(volume(c, b), -72.0), (o, volume(c, b)))
        cc(c, dev, 20, 0.5)                                # back to −48 for the next block

    # ── A ---------------------------------------------------------------------------------------------------
    section("A  a consolidation (the bake)")
    during("bake",
           lambda: c.send("consolidate.make", {"id": a})["job_id"],
           lambda j: c.send("job.wait", {"id": j, "timeout_ms": 180000}))
    defs = c.send("consolidate.list")
    check("the bake made a consolidated object", len(defs.get("definitions", defs.get("items", []))) == 1, defs)

    # ── B ---------------------------------------------------------------------------------------------------
    section("B  the re-bake of a commit")
    st = c.send("consolidate.edit_begin", {"placement": a})
    root = st.get("content_root_id") or c.send("consolidate.state")["content_root_id"]
    kid = next((o["id"] for o in c.send("object.list")["objects"]
                if o.get("parent") == root or o.get("parent_id") == root), root)
    c.send("object.set_gain", {"ids": [kid], "db": -3.0})
    during("re-bake",
           lambda: c.send("consolidate.edit_commit")["job_id"],
           lambda j: c.send("job.wait", {"id": j, "timeout_ms": 180000}))

    # ── C ---------------------------------------------------------------------------------------------------
    section("C  an element of the export queue")
    c.send("object.set_gain", {"ids": [b], "db": -6.0})
    fmt = {"format": "wav", "sample_rate": 44100, "bit_depth": 24, "dithering": False, "start": 0.0, "end": 600.0}
    out = lambda n: os.path.join(tmp, n)
    job = lambda r: c.send("job.wait", {"id": r["job_id"], "timeout_ms": 180000})
    wait_queue = lambda i: c.send("export.queue.wait", {"id": i, "timeout_ms": 180000})
    ways = [("background", lambda p: c.send("export.run", dict(fmt, path=p, background=True)), job),
            ("queue", lambda p: c.send("export.queue.add", dict(fmt, path=p))["item_id"], wait_queue)]
    for name, start, wait in ways:
        wait(start(out(name + "_ref.wav")))                    # nobody touches anything: what the file must be
        reset(c)
        cc(c, dev, 20, 0.5)
        at = -6.0                                              # taken or absorbed, B leaves from the reference's level
        c.send("object.set_gain", {"ids": [b], "db": at})
        c.send("wait_idle", {"timeout_ms": 30000})
        h = start(out(name + ".wav"))
        for _ in range(200):
            if c.send("export.status").get("phase") not in (None, "preparing"): break
            time.sleep(0.02)
        ign = held(c)["ignored_render"]
        o = outcome_for(cc(c, dev, 20, 0.25), m)
        st = c.send("export.status")
        check("%s: the export is still running" % name, st.get("phase") == "rendering", st)
        check("%s: the controllers are not blocked" % name, held(c)["rendering"] is False and held(c)["ignored_render"] == ign, held(c))
        check("%s: ... the CC drives B (−72 dB)" % name, o and o["ran"] and near(volume(c, b), -72.0), (o, volume(c, b)))
        c.send("object.set_gain", {"ids": [b], "db": at})
        wait(h)
        c.send("wait_idle", {"timeout_ms": 30000})
        same = sound(out(name + ".wav")) == sound(out(name + "_ref.wav"))
        check("%s: the file is the one of an export nobody touched" % name, same)

    # In another tab: its own mappings work while the first one's project is being exported.
    h = c.send("export.run", dict(fmt, path=out("tab.wav"), background=True))
    for _ in range(200):
        if c.send("export.status").get("phase") not in (None, "preparing"): break
        time.sleep(0.02)
    c.send("tab.new")
    b2 = add_clip(c, lane=0, start=0)
    m2 = add(c, src_cc(dev, 21), t_param(b2, "volume"), takeover="jump")
    seek(c, 0.1)
    reset(c)
    cc(c, dev, 21, 0.5)
    o = outcome_for(cc(c, dev, 21, 0.25), m2)
    st = c.send("export.status")
    check("another tab: the export is still running", st.get("phase") == "rendering", st)
    check("another tab: the controller works", o and o["ran"] and near(volume(c, b2), -72.0), (o, volume(c, b2)))
    job(h)


run(BIN, "mapping-render-inert", body)
