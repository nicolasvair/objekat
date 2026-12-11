#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""The first block of a RENDER is at the CURVE's level — for every automated level, not only the object's fader.

The trap (fixed for ObjGainPlugin by d8b55c5c): a plugin's `initialise` seeds its smoothing with the parameter's CURRENT
value, which at that moment is the STATIC one — the automation only sets the parameter at the first block. A render (an
export, direct or on a copy; a bake) therefore starts on the static value and glides ~50 ms to the curve: the first
peak is wrong whenever the static value differs from the curve (a controller moved it, a hand set it before drawing).

For each automated level below, two renders of the same 0.7 s: a CONTROL (static value = the curve's) and a TEST (static
value 24 dB or more away from the curve). The ratio « peak of the first 40 ms / steady peak » of the test must match the
control's: a glide shows as a first 40 ms several dB louder.

  S  a send's level (ObjBridgeSendPlugin), direct and background
  G  a gain stage's gain (ObjGainStagePlugin), direct and background
  X  an EXTERNAL plugin (Apple's AUNBandEQ, its global gain): measured and REPORTED, not asserted (a third-party
     plugin's own smoothing is not ours to fix; the line says whether it glides)

    ./scenario_render_smoothing.py /path/to/objekat.app

Headless only (`--virtual-audio --virtual-midi`, never a window). Exit: 0 if every assertion passes, 1 otherwise, 2 on bad usage.
"""
import array, math, os, tempfile, wave
from mapping_scenario_common import *

BIN = usage(__doc__)


def wav_peak(path, skip=0.0, until=None):
    with wave.open(path, "rb") as w:
        sw, ch, sr, raw = w.getsampwidth(), w.getnchannels(), w.getframerate(), w.readframes(w.getnframes())
    raw = raw[int(skip * sr) * ch * sw:(int(until * sr) * ch * sw if until is not None else None)]
    if sw == 2:
        a = array.array("h"); a.frombytes(raw)
        return max(abs(v) for v in a) / 32768.0 if len(a) else 0.0
    peak = 0
    for i in range(0, len(raw) - 2, 3):
        peak = max(peak, abs(int.from_bytes(raw[i:i + 3], "little", signed=True)))
    return peak / 8388608.0


def db(x):
    return 20.0 * math.log10(x) if x > 0 else -999.0


def body(c):
    tmp = tempfile.mkdtemp(prefix="objk-smoothing-")
    c.send("project.save_as", {"path": os.path.join(tmp, "p", "p.objekat.json")})

    def render(name, background):
        path = os.path.join(tmp, name)
        r = c.send("export.run", {"format": "wav", "sample_rate": 44100, "bit_depth": 24, "dithering": False,
                                  "start": 0.0, "end": 0.7, "path": path, "background": background})
        c.send("job.wait", {"id": r["job_id"], "timeout_ms": 120000})
        early, steady = wav_peak(path, until=0.04), wav_peak(path, skip=0.25)
        return db(early) - db(steady)              # how much louder the first 40 ms are than the steady level

    def compare(label, set_control, set_test, assert_it=True):
        for bg in (False, True):
            kind = "background" if bg else "direct"
            set_control()
            ctl = render("%s_ctl_%s.wav" % (label, kind), bg)
            set_test()
            tst = render("%s_tst_%s.wav" % (label, kind), bg)
            line = "%s, %s render: first 40 ms vs steady, test %+.1f dB / control %+.1f dB" % (label, kind, tst, ctl)
            if assert_it:
                check(line + " (no glide from the static value)", abs(tst - ctl) <= 1.0, (tst, ctl))
            else:
                print(("  info " if abs(tst - ctl) <= 1.0 else "  GLIDE ") + line)

    # A looped clip, the only matter of the project.
    a = add_clip(c, lane=0, start=0)
    c.send("object.set_loop", {"id": a, "enabled": True})
    c.send("object.set_duration", {"id": a, "duration": 8.0})

    # ── S ---------------------------------------------------------------------------------------------------
    section("S  a send's level")
    aux = c.send("aux.create", {"start": 0, "end": 8, "lane": 2})["id"]
    c.send("automation.set_points", {"id": a, "param": "send:" + aux,
                                     "points": [{"t": 0, "v": -40.0}, {"t": 8, "v": -40.0}]})
    c.send("wait_idle", {"timeout_ms": 8000})
    compare("send",
            lambda: c.send("send.set_level", {"id": a, "aux": aux, "db": -40.0}),
            lambda: c.send("send.set_level", {"id": a, "aux": aux, "db": 0.0}))
    c.send("automation.set_points", {"id": a, "param": "send:" + aux, "points": []})
    c.send("object.remove", {"id": aux})
    c.send("wait_idle", {"timeout_ms": 8000})

    # ── G ---------------------------------------------------------------------------------------------------
    section("G  a gain stage's gain")
    stage = c.send("plugin.add_gain_stage", {"host": a, "face": "gain", "gain_db": -24.0})["plugin"]
    stage = stage["id"] if isinstance(stage, dict) else stage
    params = c.send("plugin.get_params", {"plugin": stage})["params"]
    gi = next(p["index"] for p in params if p["name"].lower().startswith("gain"))
    c.send("automation.set_points", {"id": a, "param": "plugin:%s:gain" % stage,
                                     "points": [{"t": 0, "v": 0.0}, {"t": 8, "v": 0.0}]})   # normalised 0 = −24 dB
    c.send("wait_idle", {"timeout_ms": 8000})
    compare("gain stage",
            lambda: c.send("plugin.set_param", {"plugin": stage, "index": gi, "value": -24.0}),
            lambda: c.send("plugin.set_param", {"plugin": stage, "index": gi, "value": 24.0}))
    c.send("automation.set_points", {"id": a, "param": "plugin:%s:gain" % stage, "points": []})

    # ── X ---------------------------------------------------------------------------------------------------
    section("X  an external plugin (reported, not asserted)")
    cat = c.send("plugin.list_available", {"filter": "AUNBandEQ"})["plugins"]
    if not cat:
        print("  info AUNBandEQ not available here: X skipped")
        return
    eq = c.send("plugin.add", {"host": a, "identifier": cat[0]["identifier"]})["plugin"]["id"]
    params = c.send("plugin.get_params", {"plugin": eq})["params"]
    g = next((p for p in params if "global" in p["name"].lower() and "gain" in p["name"].lower()), None)
    if g is None:
        print("  info no global gain on AUNBandEQ (%s): X skipped" % [p["name"] for p in params][:8])
        return
    full = g["max"] - g["min"]
    target = -24.0 if g["min"] <= -24.0 else g["min"]
    v = (target - g["min"]) / full
    pid = g.get("id") or g.get("param_id") or str(g["index"])
    c.send("automation.set_points", {"id": a, "param": "plugin:%s:%s" % (eq, pid),
                                     "points": [{"t": 0, "v": v}, {"t": 8, "v": v}]})
    c.send("wait_idle", {"timeout_ms": 8000})
    compare("AUNBandEQ global gain",
            lambda: c.send("plugin.set_param", {"plugin": eq, "index": g["index"], "value": target}),
            lambda: c.send("plugin.set_param", {"plugin": eq, "index": g["index"], "value": min(g["max"], 0.0)}),
            assert_it=False)


run(BIN, "render-smoothing", body)
