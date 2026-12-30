#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""What hovering says of the latency: a plugin's card (I-PLG-21), an input, a stem (I-AUD-13). A virtual card only; nothing is drawn.

    ./scenario_latency_tip.py /path/to/objekat.app

Exit: 0 if every assertion passes.
"""
import sys

import scenario_complex_latency as s
check = s.check


def tester(a, host, ms):
    return a("debug.add_test_plugin", host=host, type="latencyTester", latency_ms=ms)["plugin"]


def main():
    a = s.app("in:2,out:4,sr:48000,bs:64"); main = s.fresh(a, "tip")
    bus, o = s.stem(a, "S", s.noise("n", 1, 2), 0)
    tip = lambda p, host=o: a("plugin.latency", host=host, plugin=p)
    of = lambda t: ([r["samples"] for r in t["plugins"]], t["plugins_total"], t["buffer"], t["min"], t["total"])
    p, q = tester(a, o, 10), tester(a, o, 20); s.settle(a)

    a("plugin.select", host=o, plugins=[]); t = tip(p)
    check("one plugin, option off", of(t) == ([480], 480, 512, False, 992), t)
    check("its three lines", t["text"].split("\n") == ["Plugin latency: 480 — 10.0 ms", "Buffer latency: 512 — 10.7 ms", "Total latency: 992 — 20.7 ms"], t["text"])
    a("plugin.select", host=o, plugins=[q, p]); t = tip(p)
    check("two selected: in the chain's order, added", of(t) == ([480, 960], 1440, 512, False, 1952), t); check("four lines", len(t["text"].split("\n")) == 4, t["text"])
    a("plugin.toggle", host=o, plugin=q); t = tip(p)
    check("one is off: it counts for nothing, and is said", of(t)[1] == 480 and [r["off"] for r in t["plugins"]] == [False, True] and "0 (off)" in t["text"], t)
    a("plugin.toggle", host=o, plugin=q); a("plugin.select", host=o, plugins=[q]); check("outside the selection: itself alone", of(tip(p))[0] == [480], tip(p))

    x = a("object.add", path=s.noise("m", 2, 2), lane=2, start=0)["id"]; u = tester(a, x, 10); v = tester(a, x, 20)
    a("plugin.select", host=x, plugins=[]); block = a("plugin.branch", host=x, plugin=u)["block"]
    a("plugin.drop_at", **{"from": x, "plugin": v, "host": x, "series": {"voice": block, "index": 1}, "at": 0}); s.settle(a)
    a("plugin.select", host=x, plugins=[u, v]); t = tip(u, x); check("side by side: the slowest counts", of(t)[:2] == ([480, 960], 960), t)

    r = tester(a, main, 5); s.settle(a); st = lambda i: a("stem.latency", stem=i)["latency"]
    a("plugin.select", host=main, plugins=[])
    check("a stem that goes to the Main: the Main's plugins too", (st(bus)["plugins"], st(bus)["buffer"]) == (240, 512), st(bus))
    b = tester(a, bus, 10); s.settle(a)
    check("and its own", st(bus)["plugins"] == 720 and st(main)["plugins"] == 240, (st(bus), st(main))); check("said", st(bus)["text"].startswith("Plugins latency: 720"), st(bus)["text"])

    a("input.enable"); a("input.monitor", first=0, on=True); s.settle(a)
    d = a("audio.monitor_delay", input="1")["delay"]; check("an input: the Main's plugin, the card's buffer, min", "Plugins latency: 240" in d["text"] and "min (64" in d["text"] and "Total latency: 304" in d["text"], d)
    a("audio.set_complex_latency", on=True, input_latency=256); a("stem.set_latency", id=main, frames=2048); s.settle(a)
    d = a("audio.monitor_delay", input="1")["delay"]; check("the option on: the inputs' latency", "Buffer latency: 256" in d["text"], d)
    check("the Main's, for what goes there", (tip(p)["buffer"], st(main)["buffer"], st(bus)["buffer"]) == (2048,) * 3, (tip(p), st(bus)))
    a("stem.set_output", id=bus, output="3-4"); a("stem.set_latency", id=bus, frames=0); s.settle(a); t = tip(p)
    check("a stem on the card: its own, min, without the Main's plugins", (t["buffer"], t["min"], st(bus)["buffer"], st(bus)["plugins"]) == (64, True, 64, 480), (t, st(bus)))
    a("audio.set_complex_latency", on=False)

    group = a("group.create", ids=[o])
    g = group.get("id") or group.get("group"); s.settle(a); check("in a group: the same plugin, the same bus", of(tip(p))[:3] == ([480], 480, 512), tip(p))


main()
print("\n" + ("ALL PASS" if not s.ko else "%d FAILED" % s.ko)); sys.exit(1 if s.ko else 0)
