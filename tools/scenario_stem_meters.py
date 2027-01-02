#!/usr/bin/env python3
"""The meters of the buses, and a stem detached from the Main (`stem.route_to_main`): the Main is read BEFORE its fader, a stem after its own.

    objekat --headless --api --no-recent --virtual-audio --socket=/tmp/sm.sock
    scenario_stem_meters.py /tmp/sm.sock
"""
import math, os, sys, tempfile, time
HERE = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient
from bridge_scenario_common import SR, _write24, read_wav, rms, db
TMP = tempfile.mkdtemp(prefix="stemmeters_"); SRC = os.path.join(TMP, "tone1k.wav"); fails = []; total = 0
tone = [0.5 * math.sin(2 * math.pi * 1000 * i / SR) for i in range(SR * 6)]
_write24(SRC, tone)
def check(name, ok, detail=""):
    global total; total += 1; fails.append(name) if not ok else None; print("%s  %s   %s" % ("ok  " if ok else "FAIL", name, detail))
with ObjekatClient(sys.argv[1]) as c:
    c.send("app.set_dialog_policy", {"policy": "assume_yes"}); c.send("project.new"); idle = lambda: c.send("wait_idle", {"timeout_ms": 60000})
    X = c.send("stem.add", {"name": "X"}); X = X.get("id") or X["stem"]["id"]; main = c.send("stem.list")["main"]
    A = c.send("object.add", {"path": SRC, "lane": 0, "start": 0.0})["id"]; c.send("stem.assign", {"stem": X, "ids": [A]}); idle()
    def levels(play=True):
        c.send("transport.play", {"seconds": 0.0}) if play else None; time.sleep(1.0); c.send("stem.level"); time.sleep(.6); l = c.send("stem.level")["levels"]; c.send("transport.stop") if play else None; time.sleep(.3)
        return l[main] * 60 - 60, l[X] * 60 - 60
    def heard():
        out = os.path.join(TMP, "m%d.wav" % total); r = c.send("export.run", {"format": "wav", "sample_rate": SR, "bit_depth": 24, "dithering": False, "start": 0.0, "end": 3.0, "path": out}); c.send("job.wait", {"id": r["job_id"], "timeout_ms": 60000}); return db(rms(read_wav(out)[0], 1.0, 2.0))
    PEAK = 20 * math.log10(.5); near = lambda a, b: abs(a - b) < .3
    m, x = levels(); check("Main and stem read the tone's peak", near(m, PEAK) and near(x, PEAK), "%.2f %.2f" % (m, x)); full = heard()
    m, x = levels(False); time.sleep(.3); m, x = levels(False); check("stopped, both read nothing", m <= -59 and x <= -59, "%.1f %.1f" % (m, x))
    stage = lambda host: c.send("plugin.add_gain_stage", {"host": host, "face": "gain", "gain_db": -12.0})["plugin"]["id"]
    flat = lambda g: c.send("plugin.set_param", {"plugin": g, "index": 0, "value": 0.0})
    g = stage(X); idle(); m, x = levels(); check("a stem is read after its own chain", near(m, PEAK - 12) and near(x, PEAK - 12), "%.2f %.2f" % (m, x))
    flat(g); g = stage(main); idle(); m, x = levels(); check("the Main too", near(m, PEAK - 12) and near(x, PEAK), "%.2f %.2f" % (m, x))
    h = heard(); check("...which is heard", near(h, full - 12), "%.2f" % (h - full)); flat(g)
    c.send("stem.route_to_main", {"id": X, "on": False}); idle(); m, x = levels(); check("detached: the stem still reads", near(x, PEAK), "%.2f" % x); check("detached: the Main does not get it", m <= -59, "%.2f" % m)
    h = heard(); check("...and an export keeps it", near(h, full), "%.2f" % (h - full))
    c.send("stem.route_to_main", {"id": X, "on": True}); idle(); m, x = levels(); check("attached again", near(m, PEAK) and near(x, PEAK), "%.2f %.2f" % (m, x))
print("\n%d checks, %d failed" % (total, len(fails))); sys.exit(1 if fails else 0)
