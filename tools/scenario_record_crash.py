#!/usr/bin/env python3
"""A recording survives the death of the app (M-MID-21): two inputs recorded on the virtual card, one per instance, the
app killed (SIGKILL) in the middle, and the file of the take read again.

    ./scenario_record_crash.py --app=/path/to/objekat.app

The card pulled out during a take is scenario_record.py's.
"""
import os, struct, time
from spec_scenario_common import *
import bridge_scenario_common as B


def takes(folder):
    return [os.path.join(r, f) for r, _, fs in os.walk(folder) for f in fs if f.endswith((".wav", ".w64", ".aif", ".caf"))]


@section("M-MID-21")
def killed_during_a_take(t):
    c = t.open()
    c("project.save_as", path=t.path("p", "p.objekat"))
    c("input.enable")
    c("audio.virtual.set_input", channel=1, signal="sine", freq=440.0, amp=0.5)
    c("rec.drop", inputs=[{"first": 1}], lane=0, time=0.0)
    for z in c("rec.status")["zones"]:
        c("rec.arm", group=z["id"], on=True)
    c("rec.start")
    time.sleep(6.0)
    t.check("it records", c("rec.status")["recording"])
    t.stop(c)                                              # SIGKILL
    files = takes(t.path("p"))
    if not t.check("the take has its file", len(files) == 1, files): return
    raw = open(files[0], "rb").read()
    at = raw.find(b"data")
    announced = struct.unpack("<I", raw[at + 4:at + 8])[0]
    held = len(raw) - at - 8
    fmt = raw.find(b"fmt ")
    ch, sr, _, block = struct.unpack("<HIIH", raw[fmt + 10:fmt + 22])
    t.note("%s: %d Hz, header says %.2f s, the file holds %.2f s" % (raw[:4], sr, announced / block / sr, held / block / sr))
    t.check("its header announces nearly all that was recorded", announced / block / sr > 4.0, (announced, held))
    c = t.open()
    r = c("object.add", path=files[0], lane=0, start=0.0)
    c.idle()
    x = c.export(t.path("read.wav"), end=4.0)
    level = B.rms(x[0], 0.5, 3.5)
    t.check("brought back in a project, it plays", level > 0.1, level)


if __name__ == "__main__":
    main(__doc__)
