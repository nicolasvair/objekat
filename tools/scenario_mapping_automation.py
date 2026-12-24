#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Control mappings, INCREMENT 4 of docs/plan_midi_mapping.md: a controller WINS over an automation curve, until the
transport next STARTS rolling. The curve's own `bypass` flag does it (no engine patch); the engine remembers what it holds
because the flag does not survive a chain recompilation.

  A  after a stop: the controller's value, `bypassed`, the override listed; the transport's start gives the curve back;
     a parameter with no curve is never held; the controller wrote NO point
  B  while rolling: a hold, kept across the stop, lifted by the next play
  C  pause / resume: the hold survives the pause, the resume lifts it
  D  recording from stop and from pause lifts it; a refused recording does not
  E  a loop: laps do not lift
  F  a plugin parameter (built-in), curve 0→1 over [0, 8 s]
  G  a recompilation and an undo during a hold: still held
  H  an export (direct and on a copy) lifts every hold at its start and renders the CURVE; during a render the controllers
     drive nothing (`ignored_render`: no write, no hold, no undo point, an action neither)
  I  a project load lets go

    ./scenario_mapping_automation.py /path/to/objekat.app

Headless only (`--virtual-audio --virtual-midi`, never a window). Exit: 0 if every assertion passes, 1 otherwise, 2 on bad usage.
"""
import array, os, tempfile, time, wave
from mapping_scenario_common import *

BIN = usage(__doc__)
CURVE_DB = -24.0


def wait_for(pred, timeout=8.0, step=0.05):
    end = time.time() + timeout
    while time.time() < end:
        v = pred()
        if v:
            return v
        time.sleep(step)
    return pred()


def probe(c, oid, param):
    # The Rust engine reads the document a moment after the gesture: what it plays is asked once it has it (free under Tracktion;
    # during a recording `wait_idle` never comes back quiet, hence the short budget).
    try:
        c.send("wait_idle", {"timeout_ms": 400})
    except ObjekatError:
        pass
    return c.send("mapping.debug.param_value", {"object_id": oid, "param": param})


def held(c):
    return c.send("mapping.overrides")


def wav_peak(path, skip=0.0, until=None):
    """The loudest sample of a WAV after `skip` seconds, 0…1 (16 or 24 bits, read by hand: `wave` hands the bytes over as they are)."""
    with wave.open(path, "rb") as w:
        sw, ch, sr, raw = w.getsampwidth(), w.getnchannels(), w.getframerate(), w.readframes(w.getnframes())
    raw = raw[int(skip * sr) * ch * sw:(int(until * sr) * ch * sw if until is not None else None)]
    if sw == 2:
        a = array.array("h"); a.frombytes(raw)
        return max(abs(v) for v in a) / 32768.0 if len(a) else 0.0
    if sw == 3:
        peak = 0
        for i in range(0, len(raw) - 2, 3):
            peak = max(peak, abs(int.from_bytes(raw[i:i + 3], "little", signed=True)))
        return peak / 8388608.0
    raise RuntimeError("unexpected sample width %d" % sw)


def body(c):
    tmp = tempfile.mkdtemp(prefix="objk-automation-")
    dev = device(c)
    c.send("project.save_as", {"path": os.path.join(tmp, "p", "p.objekat.json")})

    # A: an audio clip looped to 8 s (volume curve, constant −24 dB, static 0 dB) ; B: the same at 20 s, with a built-in lowpass
    # whose cutoff curve rises 0 → 1 over its 8 s ; C: a plain clip at 50 s, the reference of the export.
    a = add_clip(c, lane=0, start=0)
    b = add_clip(c, lane=1, start=20)
    ref = add_clip(c, lane=2, start=50)
    for o in (a, b):
        c.send("object.set_loop", {"id": o, "enabled": True})
        c.send("object.set_duration", {"id": o, "duration": 8.0})
    plug = c.send("plugin.add", {"host": b, "identifier": "lowpass"})["plugin"]["id"]
    c.send("automation.set_points", {"id": a, "param": "volume",
                                     "points": [{"t": 0, "v": CURVE_DB}, {"t": 8, "v": CURVE_DB}]})
    c.send("automation.set_points", {"id": b, "param": "plugin:%s:frequency" % plug,
                                     "points": [{"t": 0, "v": 0.0}, {"t": 8, "v": 1.0}]})
    c.send("wait_idle", {"timeout_ms": 8000})
    FREQ = "plugin:%s:frequency" % plug

    m_vol = add(c, src_cc(dev, 20), t_param(a, "volume"), takeover="jump")
    m_pan = add(c, src_cc(dev, 21), t_param(a, "pan"), takeover="jump")
    m_frq = add(c, src_cc(dev, 22), t_param(b, FREQ), takeover="jump")
    m_pse = add(c, src_note(dev, 90), t_action("transport.pause"))
    reset(c)
    seek(c, 0.1)

    curve_before = c.send("automation.list", {"id": a})
    pt0 = probe(c, a, "volume")
    check("the engine carries the 2-point curve, not bypassed", pt0["points"] == 2 and pt0["bypassed"] is False, pt0)
    check("nothing is held", held(c)["count"] == 0 and held(c)["engine_count"] == 0, held(c))

    # ── A ---------------------------------------------------------------------------------------------------
    section("A  after a stop: the controller wins; the transport's start gives the curve back")
    cc(c, dev, 20, 0.5)                                    # the first message of a source is absorbed
    o = outcome_for(cc(c, dev, 20, 0.9), m_vol)
    check("CC 0.9 lays −9.6 dB on the automated volume", o and o["ran"] and near(o["value"], -9.6, 0.2), o)
    p = probe(c, a, "volume")
    check("the ENGINE holds the controller's value and the curve is bypassed",
          p["bypassed"] is True and near(p["value"], -9.6, 0.2) and p["held_by_controller"] is True, p)
    h = held(c)
    check("`mapping.overrides` lists it, automated and bypassed on the engine's side",
          h["count"] == 1 and h["engine_count"] == 1 and h["overrides"][0]["object_id"] == a
          and h["overrides"][0]["param"] == "volume" and h["overrides"][0]["automated"] is True
          and h["overrides"][0]["engine_bypassed"] is True, h)
    check("the model's volume is the controller's too (one writer)", near(volume(c, a), -9.6, 0.2), volume(c, a))
    cc(c, dev, 20, 0.95)
    check("a second write of the same parameter holds it once", held(c)["count"] == 1, held(c))
    cc(c, dev, 21, 0.5)
    o = outcome_for(cc(c, dev, 21, 0.75), m_pan)
    check("the pan has no curve: written, and never held",
          o and o["ran"] and held(c)["count"] == 1 and probe(c, a, "pan")["bypassed"] is False, (o, held(c)))
    check("the controller wrote NO point (the object's automation is identical)",
          c.send("automation.list", {"id": a}) == curve_before)

    lifted = held(c)["lifted"]
    c.send("transport.play")
    check("the first play lifts the hold at once", held(c)["count"] == 0 and held(c)["engine_count"] == 0, held(c))
    check("... and counts the lift", held(c)["lifted"] == lifted + 1, held(c)["lifted"])
    check("the curve rules again (not bypassed)", probe(c, a, "volume")["bypassed"] is False)
    check("the engine value follows the curve (−24 dB) while rolling",
          wait_for(lambda: near(probe(c, a, "volume")["value"], CURVE_DB, 0.5)), probe(c, a, "volume"))
    c.send("transport.stop")
    seek(c, 0.1)

    # ── B ---------------------------------------------------------------------------------------------------
    section("B  while rolling: a hold, kept across the stop, lifted by the next play")
    c.send("transport.play")
    time.sleep(0.15)
    o = outcome_for(cc(c, dev, 20, 0.7), m_vol)
    check("a controller moves the volume while it rolls", o and o["ran"] and near(o["value"], -28.8, 0.2), o)
    time.sleep(0.2)
    p = probe(c, a, "volume")
    check("rolling, the engine value stays the controller's (the curve would say −24)",
          p["bypassed"] is True and near(p["value"], -28.8, 0.3), p)
    c.send("transport.stop")
    check("a STOP does not lift the hold", held(c)["count"] == 1 and probe(c, a, "volume")["bypassed"] is True, held(c))
    seek(c, 0.1)
    c.send("transport.play")
    check("the next play does", held(c)["count"] == 0 and probe(c, a, "volume")["bypassed"] is False, held(c))
    c.send("transport.stop")
    seek(c, 0.1)

    # ── C ---------------------------------------------------------------------------------------------------
    section("C  pause / resume")
    c.send("transport.play")
    time.sleep(0.15)
    cc(c, dev, 20, 0.9)
    check("held while rolling", held(c)["count"] == 1, held(c))
    press(c, src_note(dev, 90)); release(c, src_note(dev, 90))
    ts = c.send("transport.state")
    check("paused", ts["playing"] is False and ts["paused_at"] is not None, ts)
    check("a PAUSE does not lift the hold", held(c)["count"] == 1 and probe(c, a, "volume")["bypassed"] is True, held(c))
    cc(c, dev, 20, 0.6)
    check("a controller can still move it while paused (stays one hold)", held(c)["count"] == 1)
    press(c, src_note(dev, 90)); release(c, src_note(dev, 90))
    check("resumed", c.send("transport.state")["playing"] is True)
    check("the RESUME lifts it: the curve again", held(c)["count"] == 0 and probe(c, a, "volume")["bypassed"] is False, held(c))
    check("... and the engine reads the curve",
          wait_for(lambda: near(probe(c, a, "volume")["value"], CURVE_DB, 0.5)), probe(c, a, "volume"))
    c.send("transport.stop")
    seek(c, 0.1)

    # ── D ---------------------------------------------------------------------------------------------------
    section("D  a recording lifts it, from stop and from pause; a refused one does not")
    zone = c.send("rec.drop", {"first": 0, "lane": 30, "time": 0.0})["group"]
    cc(c, dev, 20, 0.2)
    cc(c, dev, 20, 0.9)
    check("held, stopped", held(c)["count"] == 1, held(c))
    check("a recording that is REFUSED (nothing armed) lifts nothing",
          refused(c, "rec.start") == "invalid_state" and held(c)["count"] == 1, held(c))
    c.send("rec.arm", {"group": zone, "on": True})
    c.send("rec.start")
    check("a recording begun from STOP lifts it", held(c)["count"] == 0 and probe(c, a, "volume")["bypassed"] is False, held(c))
    time.sleep(0.2)
    cc(c, dev, 20, 0.3)
    check("while recording, a controller still takes hold", held(c)["count"] == 1, held(c))
    c.send("rec.stop")
    check("the end of a recording is not a start", held(c)["count"] == 1, held(c))
    seek(c, 0.1)
    c.send("transport.play")
    time.sleep(0.15)
    press(c, src_note(dev, 90)); release(c, src_note(dev, 90))
    check("paused", c.send("transport.state")["playing"] is False)
    cc(c, dev, 20, 0.9)
    check("a hold taken while paused", held(c)["count"] == 1, held(c))
    c.send("rec.start")
    check("a recording begun from PAUSE lifts it", held(c)["count"] == 0 and probe(c, a, "volume")["bypassed"] is False, held(c))
    c.send("rec.stop")
    c.send("rec.arm", {"group": zone, "on": False})
    seek(c, 0.1)

    # ── E ---------------------------------------------------------------------------------------------------
    section("E  a loop: laps do not lift")
    c.send("debug.transport_loop", {"start": 0.0, "end": 0.5, "enabled": True})
    seek(c, 0.0)
    c.send("transport.play")
    time.sleep(0.1)
    cc(c, dev, 20, 0.65)
    check("a hold inside the loop", held(c)["count"] == 1, held(c))
    seen = set()
    end = time.time() + 1.5                      # three laps of 0.5 s
    while time.time() < end:
        seen.add(c.send("transport.state")["position"] < 0.2)
        time.sleep(0.05)
    p = probe(c, a, "volume")
    check("the head went round (it was seen near the start and further on)", seen == {True, False}, seen)
    check("two laps later the controller's value is still there",
          held(c)["count"] == 1 and p["bypassed"] is True and near(p["value"], -33.6, 0.4), (p, held(c)))
    c.send("transport.stop")
    c.send("debug.transport_loop", {"enabled": False})
    seek(c, 0.1)
    c.send("transport.play")
    check("stop + play: the curve", held(c)["count"] == 0 and probe(c, a, "volume")["bypassed"] is False, held(c))
    c.send("transport.stop")

    # ── F ---------------------------------------------------------------------------------------------------
    section("F  a built-in's parameter, curve 0 → 1 over [0, 8 s]")
    seek(c, 24.0)                                # B starts at 20: the curve reads 0.5
    cc(c, dev, 22, 0.2)
    o = outcome_for(cc(c, dev, 22, 1.0), m_frq)
    check("CC 1.0 puts the cutoff at the top of its range", o and o["ran"], o)
    p = probe(c, b, FREQ)
    check("the engine holds the controller's 22 kHz, bypassed", p["bypassed"] is True and near(p["value"], 22000, 50), p)
    check("`mapping.overrides` names the plugin parameter",
          any(x["param"] == FREQ and x["engine_bypassed"] for x in held(c)["overrides"]), held(c))
    c.send("transport.play")
    check("play lifts it", held(c)["count"] == 0 and probe(c, b, FREQ)["bypassed"] is False, held(c))
    v1 = wait_for(lambda: probe(c, b, FREQ)["value"] < 21000 and probe(c, b, FREQ)["value"]) or probe(c, b, FREQ)["value"]
    time.sleep(0.5)
    v2 = probe(c, b, FREQ)["value"]
    check("the cutoff FOLLOWS THE CURVE while rolling (rising, not the controller's 22 kHz)", v1 < 21000 and v2 > v1, (v1, v2))
    c.send("transport.stop")
    seek(c, 24.0)

    # ── G ---------------------------------------------------------------------------------------------------
    section("G  a recompilation and an undo during a hold")
    cc(c, dev, 22, 0.4)
    cc(c, dev, 22, 0.8)
    check("held", held(c)["count"] == 1 and probe(c, b, FREQ)["bypassed"] is True, held(c))
    plug2 = c.send("plugin.add", {"host": b, "identifier": "lowpass"})["plugin"]["id"]
    c.send("wait_idle", {"timeout_ms": 8000})
    check("another plugin added to the chain (a recompilation): still held, still the controller's value",
          probe(c, b, FREQ)["bypassed"] is True and held(c)["count"] == 1, (probe(c, b, FREQ), held(c)))
    c.send("edit.undo")
    c.send("wait_idle", {"timeout_ms": 8000})
    check("the undo of that gesture: still held",
          probe(c, b, FREQ)["bypassed"] is True and held(c)["count"] == 1, (probe(c, b, FREQ), held(c)))
    check("the undo is not made unrecoverable by it: the object and its plugin are there",
          c.send("object.get", {"id": b})["id"] == b
          and any(x["id"] == plug for x in c.send("plugin.list", {"host": b})["plugins"]), c.send("plugin.list", {"host": b}))
    c.send("transport.play")
    c.send("transport.stop")
    check("the next start lifts it all the same", held(c)["count"] == 0 and probe(c, b, FREQ)["bypassed"] is False, held(c))

    # ── H ---------------------------------------------------------------------------------------------------
    section("H  an export lifts every hold, renders the curve, and the controllers are inert for its whole length")
    OUT = lambda n: os.path.join(tmp, n)
    import math

    def export_args(name, start, end, background=False):
        return {"format": "wav", "sample_rate": 44100, "bit_depth": 24, "dithering": False,
                "start": start, "end": end, "path": OUT(name), "background": background}

    def render_peak(name, start, end, background=False):
        r = c.send("export.run", export_args(name, start, end, background))
        c.send("job.wait", {"id": r["job_id"], "timeout_ms": 120000})
        return wav_peak(OUT(name))

    def db(p, ref):
        return 20.0 * math.log10(p / ref) if p > 0 and ref > 0 else None

    c.send("object.set_pan", {"ids": [a], "pan": 0})     # the pan CC of section A left it off centre
    p_ref = render_peak("ref.wav", 50.0, 50.7)          # the clip at 0 dB, no curve
    check("the reference clip is audible", p_ref > 0.05, p_ref)
    seek(c, 0.1)

    # H1  a DIRECT export (the live Edit) during a hold: the hold is lifted at its start, the curve is rendered.
    cc(c, dev, 20, 0.2)
    cc(c, dev, 20, 0.9)                                  # −9.6 dB held; the curve says −24
    check("held before the export", held(c)["count"] == 1 and probe(c, a, "volume")["bypassed"] is True, held(c))
    lifted = held(c)["lifted"]
    p_hold = render_peak("hold.wav", 0.0, 0.7)
    d = db(p_hold, p_ref)
    check("a DIRECT export renders the CURVE (−24 dB under the reference), not the controller's −9.6",
          d is not None and near(d, CURVE_DB, 1.5), d)
    # The FIRST block of a render is already at the curve's level: the gain smoothing starts from the curve at the start time,
    # not from the controller's static value (ObjGainPlugin, snapped at the first block). 0.1139 vs 0.0347 before the fix.
    early, steady = wav_peak(OUT("hold.wav"), until=0.04), wav_peak(OUT("hold.wav"), skip=0.25)
    check("the first 40 ms of the direct render are not louder than the steady level (no glide from the static value)",
          steady > 0 and early <= steady * 1.05, (early, steady))
    check("the export lifted the hold at its start, and does not give it back",
          held(c)["count"] == 0 and held(c)["engine_count"] == 0 and held(c)["lifted"] == lifted + 1
          and probe(c, a, "volume")["bypassed"] is False, (held(c), probe(c, a, "volume")))

    # H2  the same on a COPY of the Edit (background).
    cc(c, dev, 20, 0.2)
    cc(c, dev, 20, 0.9)
    check("held again", held(c)["count"] == 1, held(c))
    p_bg = render_peak("hold_bg.wav", 0.0, 0.7, background=True)
    d = db(p_bg, p_ref)
    check("a render on a COPY (background) renders the CURVE too", d is not None and near(d, CURVE_DB, 1.5), d)
    early, steady = wav_peak(OUT("hold_bg.wav"), until=0.04), wav_peak(OUT("hold_bg.wav"), skip=0.25)
    check("... from its very first block (the clone's gain does not glide from the static −9.6 dB)",
          steady > 0 and early <= steady * 1.05, (early, steady))
    check("... and the hold was lifted at its start there as well", held(c)["count"] == 0, held(c))

    # H3  a message arriving DURING a render drives nothing: no write, no hold, no undo point, outcome `ignored_render`.
    cc(c, dev, 20, 0.3)                                  # (not rendering: absorbed as the first message of the knob)
    vol_before = volume(c, a)
    reset(c)
    ign = held(c)["ignored_render"]
    r = c.send("export.run", export_args("during.wav", 0.0, 60.0))          # long enough to be still running below
    inside = c.send("export.status")
    seen_running = inside.get("phase") in ("preparing", "rendering", "encoding")
    out = cc(c, dev, 20, 0.95)
    o = outcome_for(out, m_vol)
    mid = held(c)
    check("a render is under way when the message arrives", seen_running and mid["rendering"] is True, (inside.get("phase"), mid))
    check("the message is heard and not obeyed: outcome `ignored_render`, nothing ran",
          o is not None and o["ran"] is False and o["reason"] == "ignored_render", (o, out))
    check("no hold was raised, no write applied, no undo point opened",
          mid["count"] == 0 and router(c)["writes_applied"] == 0 and router(c)["undo_points_opened"] == 0,
          (mid, router(c)))
    check("the ignored message is counted", held(c)["ignored_render"] == ign + 1, held(c))
    o2 = outcome_for(press(c, src_note(dev, 90)), m_pse)
    check("an ACTION is ignored during a render as well (pause)",
          o2 is not None and o2["ran"] is False and o2["reason"] == "ignored_render", o2)
    c.send("job.wait", {"id": r["job_id"], "timeout_ms": 120000})
    check("after the render: nothing changed — value, hold, and the knob answers again",
          held(c)["count"] == 0 and near(volume(c, a), vol_before, 0.05), (held(c), volume(c, a), vol_before))
    cc(c, dev, 20, 0.5)
    o = outcome_for(cc(c, dev, 20, 0.9), m_vol)
    check("once the render is over the controller drives again (and holds)",
          o is not None and o["ran"] and held(c)["count"] == 1, (o, held(c)))
    c.send("mapping.overrides", {"clear": True})
    p_during = wav_peak(OUT("during.wav"))
    p_clean = render_peak("during_clean.wav", 0.0, 60.0)    # the same span, with no message during it
    dd = db(p_during, p_clean)
    check("the render the messages were sent DURING is the one an undisturbed render gives (peak within 0.3 dB)",
          dd is not None and abs(dd) < 0.3, (p_during, p_clean, dd))
    c.send("mapping.overrides", {"clear": True})
    check("`clear` lets go", held(c)["count"] == 0 and probe(c, a, "volume")["bypassed"] is False, held(c))

    # ── I ---------------------------------------------------------------------------------------------------
    section("I  a project load lets go")
    cc(c, dev, 20, 0.2)
    cc(c, dev, 20, 0.9)
    check("held", held(c)["count"] == 1, held(c))
    c.send("project.new")
    check("a new project: nothing held, on the engine's side either", held(c)["count"] == 0 and held(c)["engine_count"] == 0, held(c))


run(BIN, "automation", body)
