#!/usr/bin/env python3
"""The rules of docs/spec about the mix, one section per rule.

    ./scenario_spec_mix.py --app=/path/to/objekat.app [--jobs=3] [SECTION ...]

  S-MIX-27  the file sounds like the playback: sends, keys and gain stages included
"""
import json, os, time
from spec_scenario_common import *
import bridge_scenario_common as B


def level_played(c, stem, at=1.0, span=0.8):
    """What comes out of a bus in playback (its meter): the peak over [at, at + span], in dBFS."""
    c("transport.play", seconds=at - 0.6); time.sleep(0.9); got = []
    c("stem.level", id=stem); time.sleep(0.05); c("stem.level", id=stem)   # a meter answers the peak since its last reading
    end = time.time() + span - 0.4
    while time.time() < end: got.append(c("stem.level", id=stem)["level"]); time.sleep(0.03)
    c("transport.stop"); time.sleep(0.2)
    return max(got) * 60 - 60


@section("S-MIX-27")
def file_is_the_playback(t):
    c = t.open(); main = c("stem.list")["main"]
    def both():
        c.idle()
        d, k = (c.export(t.path("x.wav"), background=b, overwrite=True) for b in (False, True))
        top = lambda x: B.db(max(abs(v) for ch in x for v in ch[int(0.9 * SR):int(1.9 * SR)]))
        return top(d), top(k), level_played(c, main), louder(d, k)
    a = add(c, t.sine("a.wav", hz=220, dbfs=-20)); ref = both()
    t.check("a plain sound", abs(ref[0] - ref[1]) < 0.01, ref)
    def same(name, moved=True):
        r = both(); file, copy, heard = (r[i] - ref[i] for i in range(3))
        t.check("%s: the file is what is heard" % name, abs(file - heard) < 0.4 and (not moved or abs(file) > 1), (file, copy, heard))
        t.check("…on a copy as in a direct export", abs(file - copy) < 0.02, (file, copy, r[3]))
    p = c("plugin.add", host=a, identifier="4bandEq")["plugin"]["id"]
    c("plugin.branch", host=a, plugin=p); c("plugin.set_trims", plugin=p, input=-3, output=-9, compensation=4)
    same("a plugin of a parallel branch, with its trims")
    v = next(x for x in c("plugin.list", host=a)["plugins"] if x.get("voices") or x.get("branches"))
    c("plugin.add_gain_stage", host=a, face="gain", series={"voice": v["id"], "index": 1}, gain_db=-7.0)
    same("…and a gain stage in the other branch")
    aux = c("aux.create", start=0.0, end=4.0, lane=4)["id"]
    c("send.create", id=a, aux=aux, position="post_fader"); c("send.set_level", id=a, aux=aux, db=-2)
    c("plugin.add_gain_stage", host=a, face="gain", series={"send": aux}, gain_db=5.0)
    c("plugin.add_gain_stage", host=aux, face="gain", gain_db=3.0)
    same("…a send with a gain stage, to an aux that has one")
    g = c("group.create", ids=[a])["id"]; c("object.set_gain", ids=[g], db=-5); c("object.set_pan", ids=[g], pan=0.3)
    same("…in a group with a level and a pan")
    key = add(c, t.sine("key.wav", hz=110, dbfs=-14), lane=6)
    q = c("plugin.add", host=g, identifier="compressor", format="TracktionInternal")["plugin"]["id"]
    for k in c("plugin.get_params", plugin=q)["params"]:
        want = {"Threshold": 0.1, "Ratio": k["min"], "Sidechain gain": 12.0}.get(k["name"])
        if want is not None: c("plugin.set_param", plugin=q, index=k["index"], value=want)
    before = both()
    c("plugin.set_sidechain", host=g, plugin=q, source=key); after = both()
    t.check("a key ducks the group in the file", after[0] < before[0] - 0.5, (before, after))
    same("…a compressor keyed by another object", moved=False)
    c("plugin.add_gain_stage", host=main, face="gain", gain_db=-6.0)
    same("…and a gain stage on the Main")


if __name__ == "__main__":
    main(__doc__)
