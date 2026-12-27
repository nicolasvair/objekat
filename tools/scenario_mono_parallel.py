#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""A MONO chain stays mono through a PARALLEL block — the engine and the sound, end to end.

Bug reported 2026-12-12: mono plugin A -> stereo plugin B (the chain is mono up to B). A parallel branch
made beside A, and B received a STEREO signal that sounded DELAYED; it survived a close / reopen and went
away after deleting and re-making the branch a few times.

The source is a MONO wav of single clicks (one sample at full -6 dBFS every 0.25 s), so a channel that is
late, missing or different shows as a click at the wrong place or not at all. The chain:

    clip (mono) -> A = AUPeakLimiter (mono, has a look-ahead latency) -> B = AULowpass in STEREO (2 -> 2,
    cutoff at its max: a transparent stereo plugin, each side its own)

What B is FED is what the export shows (B processes L and R apart): L and R must be the SAME, and the
clicks must sit where the source has them (the PDC compensates A's latency). Every step below re-checks
that: the branch made on A, a plugin in the empty branch, bypasses, a width change upstream, undo / redo,
a save and a reopening in the same process.

    ./scenario_mono_parallel.py /path/to/objekat.app

Headless, `--api --no-recent --language=en`, its own socket. Exit 0 = all pass, 1 = a failure, 2 = usage.
"""

import json, math, os, struct, subprocess, sys, tempfile, time, wave

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient, ObjekatError

if len(sys.argv) != 2:
    print(__doc__)
    sys.exit(2)
APP = sys.argv[1]
EXE = os.path.join(APP, "Contents", "MacOS", "objekat") if APP.endswith(".app") else APP
if not os.path.exists(EXE):
    print("not an app bundle: %s" % APP)
    sys.exit(2)

WORK = tempfile.mkdtemp(prefix="objmp_", dir="/tmp")
SOCK = os.path.join(WORK, "s.sock")
RATE = 48000
SECONDS = 2.0
CLICKS = [int(RATE * (0.25 + 0.25 * k)) for k in range(6)]
AU_LIMITER = "AudioUnit:Effects/aufx,lmtr,appl"
AU_LOWPASS = "AudioUnit:Effects/aufx,lpas,appl"
AU_DELAY = "AudioUnit:Effects/aufx,dely,appl"
ok, ko = 0, 0


def section(t):
    print("\n── %s " % t + "─" * max(4, 74 - len(t)))


def check(label, cond, detail=""):
    global ok, ko
    if cond:
        ok += 1
        print("  OK   %s" % label)
    else:
        ko += 1
        print("  FAIL %s   %s" % (label, detail))


def write_clicks(path, level=0.5):
    amp = int(level * 8388607)
    data = bytearray(3 * int(SECONDS * RATE))
    for c in CLICKS:
        data[3 * c:3 * c + 3] = struct.pack("<i", amp)[:3]
    with wave.open(path, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(3)
        w.setframerate(RATE)
        w.writeframes(bytes(data))


def read_pcm(path):
    with wave.open(path, "rb") as w:
        n_ch, raw = w.getnchannels(), w.readframes(w.getnframes())
    n = len(raw) // (3 * n_ch)
    return [[int.from_bytes(raw[i * 3 * n_ch + c * 3:i * 3 * n_ch + c * 3 + 3], "little", signed=True) / 8388607.0
             for i in range(n)] for c in range(n_ch)]


def peak_index(ch, around, span=4800):
    lo, hi = max(0, around - 200), min(len(ch), around + span)
    best = max(range(lo, hi), key=lambda i: abs(ch[i]))
    return best, abs(ch[best])


MONO = os.path.join(WORK, "clicks_mono.wav")
QUIET = 0.001   # -60 dBFS: the LIVE checks play through the real audio device
write_clicks(MONO, QUIET)


proc = subprocess.Popen([EXE, "--headless", "--api", "--no-recent", "--language=en", "--socket=" + SOCK],
                        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
for _ in range(160):
    if os.path.exists(SOCK):
        break
    time.sleep(0.25)
cli = ObjekatClient(SOCK, timeout=240).__enter__()
send = cli.send
send("app.set_dialog_policy", {"policy": "assume_yes"})
n_export = [0]


def idle():
    send("wait_idle")


def export(tag):
    idle()
    n_export[0] += 1
    path = os.path.join(WORK, "out_%02d_%s.wav" % (n_export[0], tag))
    r = send("export.run", {"format": "wav", "sample_rate": RATE, "bit_depth": 24, "dithering": False,
                            "start": 0.0, "end": SECONDS, "path": path})
    send("job.wait", {"id": r["job_id"], "timeout_ms": 120000})
    return read_pcm(path)


def analyse(tag, expect_level=None):
    """The export of this step: L == R, every click where the source has it (and only there)."""
    out = export(tag)
    L, R = out[0], out[1] if len(out) > 1 else out[0]
    diff = max(abs(a - b) for a, b in zip(L, R))
    posL = [peak_index(L, c) for c in CLICKS[1:-1]]
    posR = [peak_index(R, c) for c in CLICKS[1:-1]]
    offL = sorted(set(p - c for (p, _), c in zip(posL, CLICKS[1:-1])))
    offR = sorted(set(p - c for (p, _), c in zip(posR, CLICKS[1:-1])))
    lvL = max(v for _, v in posL)
    lvR = max(v for _, v in posR)
    print("       [%s] L-R max %.5f  click offset L %s R %s  level L %.3f R %.3f" % (tag, diff, offL, offR, lvL, lvR))
    check("%s: L and R are the same signal" % tag, diff < 2e-6, "max |L-R| = %.5f" % diff)
    check("%s: the clicks are not late (PDC)" % tag, offL == [0] and offR == [0], "L %s R %s" % (offL, offR))
    if expect_level is not None:
        check("%s: level %.4f" % (tag, expect_level), abs(lvL - expect_level) < 0.05, "L %.3f" % lvL)
    return diff, offL, offR


LIVE = {"ran": False}


def live(tag, host, plugin):
    """What really ARRIVES at `plugin` during live playback (debug.plugin_input): the export renders a
    CLONE (fresh instances), so a state held by a live instance can only be seen here."""
    idle()                         # the Rust engine takes a gesture with the next document
    diffs = send("debug.chain_audit", {"host": host})["differences"]
    check("%s: model and engine chains in step" % tag, not diffs, diffs)
    idle()
    for attempt in range(3):
        r = live_once(host, plugin)
        if r.get("blocks"):
            break
        time.sleep(2.0)   # an instance still loading is left out of the graph: wait for it
    return live_report(tag, r)


def live_once(host, plugin):
    if cli.on_rust():              # `plugin` is transparent and last: what comes out is what reached it
        send("perf.audio_probe", {"action": "reset"})
        send("transport.seek", {"seconds": 0.0})
        send("transport.play")
        time.sleep(1.7)
        send("transport.stop")
        left, right, _ = cli.played(os.path.join(WORK, "played.f32"))
        return {"blocks": len(left), "peak_l": max(map(abs, left)), "peak_r": max(map(abs, right)),
                "max_diff": max(abs(x - y) for x, y in zip(left, right))}
    send("transport.seek", {"seconds": 0.0})
    send("debug.plugin_input", {"host": host, "plugin": plugin, "action": "start"})
    send("transport.play")
    pos = []
    for _ in range(5):
        time.sleep(0.34)
        st = send("transport.state")
        pos.append((round(st.get("position", -1), 2), st.get("playing")))
    r = send("debug.plugin_input", {"host": host, "plugin": plugin, "action": "read"})
    if not r.get("blocks"):
        lay = send("plugin.channel_layouts", {"host": host, "plugin": plugin})
        print("       (no block: transport %s, B layout %s loaded %s)" % (pos, lay.get("current"), lay.get("loaded")))
    send("transport.stop")
    send("debug.plugin_input", {"host": host, "plugin": plugin, "action": "stop"})
    return r


def live_report(tag, r):
    print("       [live %s] %s" % (tag, json.dumps({k: (round(v, 7) if isinstance(v, float) else v) for k, v in r.items() if k != "plugin"})))
    if not r.get("blocks"):
        if LIVE["ran"]:
            # The device plays (an earlier step was heard) and B is loaded: its probe follows another key —
            # an instance taken back from the parking kept the previous plugin's probe (fixed 2026-12-12).
            check("live %s: B's probe follows B (a reused instance)" % tag, False, r)
        else:
            print("  SKIP live %s: no block reached the probe (no audio device?)" % tag)
        return r
    LIVE["ran"] = True
    pk = max(r.get("peak_l", 0), r.get("peak_r", 0))
    check("live %s: L == R at B's input" % tag, r.get("max_diff", 1) <= 1e-6 + 1e-3 * pk,
          "max_diff %.7f, peaks L %.7f R %.7f, channels %s..%s, model says %s" % (
              r.get("max_diff", -1), r.get("peak_l", -1), r.get("peak_r", -1),
              r.get("channels_min"), r.get("channels_max"), r.get("model_width_in")))
    check("live %s: signal present on both sides" % tag, r.get("peak_l", 0) > 0.0002 and r.get("peak_r", r.get("peak_l", 0)) > 0.0002, r)
    return r


def engine_chain(host):
    idle()
    return send("debug.engine_chain", {"id": host})["chain"]


def summary(chain, depth=0):
    for e in chain:
        print("       %s%s %s%s" % ("  " * depth, e.get("role"), e.get("type"), "" if e.get("enabled", True) else " (off)"))
        for i, b in enumerate(e.get("branches", [])):
            print("       %s  branche %d" % ("  " * depth, i + 1))
            summary(b, depth + 2)


def layout(host, plugin):
    r = send("plugin.channel_layouts", {"host": host, "plugin": plugin})
    return r.get("current"), r.get("inputs"), r.get("outputs")


try:
    section("setup: mono clicks -> A limiter (mono) -> B lowpass (stereo)")
    send("project.new")
    manifest = os.path.join(WORK, "mono_parallel.objekat")
    send("project.save_as", {"path": manifest})
    o = send("object.add", {"path": MONO, "lane": 0, "start": 0.0})["id"]
    a = send("plugin.add", {"host": o, "identifier": AU_LIMITER})["plugin"]["id"]
    idle()
    b = send("plugin.add", {"host": o, "identifier": AU_LOWPASS})["plugin"]["id"]
    idle()
    print("       A", layout(o, a), " B", layout(o, b))
    send("plugin.set_channel_layout", {"host": o, "plugin": b, "variant": "stereo"})
    idle()
    # B at its widest cutoff: a transparent stereo plugin.
    for i, p in enumerate(send("plugin.get_params", {"plugin": b})["params"]):
        if "cutoff" in p.get("name", "").lower():
            send("plugin.set_param", {"plugin": b, "index": p.get("index", i), "value": p["max"]})
    idle()
    print("       A", layout(o, a), " B", layout(o, b))
    analyse("series")
    live("series", o, b)

    section("a parallel branch made on A (A + an empty branch)")
    r = send("plugin.branch", {"host": o, "plugin": a})
    block = r["block"]
    summary(engine_chain(o))
    analyse("branch on A")
    live("branch on A", o, b)

    section("a plugin in the empty branch")
    c = send("plugin.add", {"host": o, "identifier": AU_LOWPASS})["plugin"]["id"]
    idle()
    send("plugin.drop_at", {"from": o, "plugin": c, "host": o,
                            "series": {"voice": block, "index": 1}, "at": 0})
    idle()
    summary(engine_chain(o))
    print("       C", layout(o, c))
    analyse("C in branch 2")
    live("C in branch 2", o, b)

    section("bypass A, then back")
    send("plugin.toggle", {"host": o, "plugin": a})
    analyse("A bypassed")
    send("plugin.toggle", {"host": o, "plugin": a})
    analyse("A back")

    section("C removed, the branch emptied again")
    send("plugin.remove", {"host": o, "plugin": c})
    analyse("C removed")
    live("C removed", o, b)

    section("undo / redo")
    send("edit.undo")
    analyse("undo (C back)")
    send("edit.redo")
    analyse("redo (C gone)")
    live("redo", o, b)

    section("save, reopen in the same process")
    send("project.save")
    idle()
    send("project.open", {"path": manifest})
    idle()
    summary(engine_chain(o))
    analyse("reopened")
    live("reopened", o, b)

    section("a branch made on a STEREO plugin of the mono chain, then that plugin removed")
    send("project.new")
    m2 = os.path.join(WORK, "mono_parallel_2.objekat")
    send("project.save_as", {"path": m2})
    o = send("object.add", {"path": MONO, "lane": 0, "start": 0.0})["id"]
    a = send("plugin.add", {"host": o, "identifier": AU_LIMITER})["plugin"]["id"]
    idle()
    s2 = send("plugin.add", {"host": o, "identifier": AU_LOWPASS})["plugin"]["id"]
    idle()
    send("plugin.set_channel_layout", {"host": o, "plugin": s2, "variant": "stereo"})
    idle()
    b = send("plugin.add", {"host": o, "identifier": AU_LOWPASS})["plugin"]["id"]
    idle()
    send("plugin.set_channel_layout", {"host": o, "plugin": b, "variant": "stereo"})
    for pid in (s2, b):
        for i, p in enumerate(send("plugin.get_params", {"plugin": pid})["params"]):
            if "cutoff" in p.get("name", "").lower():
                send("plugin.set_param", {"plugin": pid, "index": p.get("index", i), "value": p["max"]})
    idle()
    analyse("A, S (stereo), B")
    send("plugin.branch", {"host": o, "plugin": s2})
    summary(engine_chain(o))
    analyse("branch on S")
    live("branch on S", o, b)
    send("plugin.remove", {"host": o, "plugin": s2})
    summary(engine_chain(o))
    analyse("S removed: two empty branches on a mono signal")
    live("S removed", o, b)
    send("project.save")
    idle()
    send("project.open", {"path": m2})
    analyse("S removed, reopened")
    live("S removed, reopened", o, b)

    section("the parking: an instance laid out STEREO is not taken back under a plugin with no width")
    # P2 first: a lowpass on a mono clip whose width needs no change at insertion (no `layout` in its state).
    send("project.new")
    p2 = os.path.join(WORK, "parking_p2.objekat")
    send("project.save_as", {"path": p2})
    q = send("object.add", {"path": MONO, "lane": 0, "start": 0.0})["id"]
    lq = send("plugin.add", {"host": q, "identifier": AU_LOWPASS})["plugin"]["id"]
    idle()
    send("project.save")
    idle()
    no_layout = ' layout="' not in open(p2).read()
    print("       P2's lowpass saved with no layout: %s, width %s" % (no_layout, layout(q, lq)))
    # P1: the same plugin, same settings, put in MONO — then P2 opened at once (P1's instances are parked).
    send("project.new")
    p1 = os.path.join(WORK, "parking_p1.objekat")
    send("project.save_as", {"path": p1})
    r1 = send("object.add", {"path": MONO, "lane": 0, "start": 0.0})["id"]
    l1 = send("plugin.add", {"host": r1, "identifier": AU_LOWPASS})["plugin"]["id"]
    idle()
    send("plugin.set_channel_layout", {"host": r1, "plugin": l1, "variant": "mono"})
    idle()
    send("project.save")
    idle()
    send("project.open", {"path": p2})
    idle()
    w = layout(q, lq)
    print("       P2 reopened right after: its lowpass is %s" % (w,))
    if no_layout:
        check("parking: P2's lowpass keeps its own width (stereo, the insertion's rule), not the parked mono one's", w[0] == "stereo", w)

    section("gestures of the report: '+' branch beside A, a copy of A in it, deleted and re-made, a new process")
    send("project.new")
    m3 = os.path.join(WORK, "mono_parallel_3.objekat")
    send("project.save_as", {"path": m3})
    o = send("object.add", {"path": MONO, "lane": 0, "start": 0.0})["id"]
    a = send("plugin.add", {"host": o, "identifier": AU_LIMITER})["plugin"]["id"]
    idle()
    b = send("plugin.add", {"host": o, "identifier": AU_LOWPASS})["plugin"]["id"]
    idle()
    send("plugin.set_channel_layout", {"host": o, "plugin": b, "variant": "stereo"})
    for i, p in enumerate(send("plugin.get_params", {"plugin": b})["params"]):
        if "cutoff" in p.get("name", "").lower():
            send("plugin.set_param", {"plugin": b, "index": p.get("index", i), "value": p["max"]})
    idle()
    for round_ in range(3):
        send("plugin.deselect", {"host": o}) if False else None
        r = send("plugin.branch", {"host": o, "plugin": a})
        blk = r["block"]
        live("round %d: branch on A" % (round_ + 1), o, b)
        cp = send("plugin.drop_at", {"from": o, "plugin": a, "host": o, "series": {"voice": blk, "index": 1},
                                     "at": 0, "mode": "copy"})
        idle()
        summary(engine_chain(o))
        analyse("round %d: copy of A in branch 2" % (round_ + 1))
        live("round %d: copy of A in branch 2" % (round_ + 1), o, b)
        # take the block apart again: the copy goes, then A is moved back out to the root, the block removed
        leaves = [x for x in send("plugin.list", {"host": o})["plugins"]]
        send("edit.undo")
        send("edit.undo")
        idle()
        analyse("round %d: undone" % (round_ + 1))
        live("round %d: undone" % (round_ + 1), o, b)
    r = send("plugin.branch", {"host": o, "plugin": a})
    blk = r["block"]
    send("plugin.drop_at", {"from": o, "plugin": a, "host": o, "series": {"voice": blk, "index": 1}, "at": 0, "mode": "copy"})
    idle()
    send("project.save")
    idle()
    cli.__exit__(None, None, None)
    proc.terminate()
    proc.wait(15)
    os.unlink(SOCK) if os.path.exists(SOCK) else None
    proc = subprocess.Popen([EXE, "--headless", "--api", "--no-recent", "--language=en", "--socket=" + SOCK],
                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    for _ in range(160):
        if os.path.exists(SOCK):
            break
        time.sleep(0.25)
    cli = ObjekatClient(SOCK, timeout=240).__enter__()
    send = cli.send
    send("app.set_dialog_policy", {"policy": "assume_yes"})
    send("project.open", {"path": m3})
    idle()
    summary(engine_chain(o))
    analyse("new process, reopened")
    live("new process, reopened", o, b)
finally:
    try:
        cli.__exit__(None, None, None)
    except Exception:
        pass
    proc.terminate()

print("\n%d OK, %d FAIL — %s" % (ok, ko, WORK))
sys.exit(0 if ko == 0 else 1)
