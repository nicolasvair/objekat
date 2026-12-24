#!/usr/bin/env python3
"""A fader re-reads its input width when the graph is rebuilt live (2026-12-12).

ObjGainPlugin / ObjGainStagePlugin copy left to right when their input is mono. That answer used to
be taken in `initialise` only — which a LIVE rebuild skips (Plugin::baseClassInitialise calls
`initialiseWithoutStopping` on an instance already initialised). So a plugin upstream switched from
mono to stereo while the context lives left the fader folding the new stereo onto its left side.

Chain: mono clip → R (AUMatrixReverb mono→stereo, decorrelated) → S (AULowpass) → G (gain stage) →
B (AULowpass, stereo, cutoff at max; its probe watches what G hands it).
  1. control: S born stereo → B's input must be stereo (L ≠ R);
  2. S born MONO (it takes R's left only), played, then S switched to stereo while playing → stereo at
     B (this one re-initialises G anyway: it passed with the old fader too);
  3. G alone on the mono clip, played, then a mono→stereo reverb moved in FRONT of G while playing →
     stereo at B. With the old fader: L == R (proven by an A/B build, 2026-12-12).

Own headless instance, needs an audio device (live probe). Usage: scenario_fader_width.py /path/objekat.app
"""
import os, struct, subprocess, sys, tempfile, time, wave, random

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient

APP = sys.argv[1] if len(sys.argv) > 1 else ""
EXE = os.path.join(APP, "Contents", "MacOS", "objekat") if APP.endswith(".app") else APP
REVERB = "AudioUnit:Effects/aufx,mrev,appl"
LOWPASS = "AudioUnit:Effects/aufx,lpas,appl"
WORK = tempfile.mkdtemp(prefix="objfw_", dir="/tmp")
ok = ko = 0


def check(label, cond, detail=""):
    global ok, ko
    if cond:
        ok += 1
        print("  OK   " + label)
    else:
        ko += 1
        print("  FAIL %s %s" % (label, detail))


SRC = os.path.join(WORK, "noise.wav")
random.seed(1)
with wave.open(SRC, "wb") as w:   # mono noise bursts, -60 dBFS: quiet on the real device
    w.setnchannels(1)
    w.setsampwidth(2)
    w.setframerate(44100)
    w.writeframes(b"".join(struct.pack("<h", int(32767 * 0.001 * random.uniform(-1, 1)) if (i // 4410) % 2 == 0 else 0)
                           for i in range(44100 * 4)))

sock = os.path.join(WORK, "s.sock")
proc = subprocess.Popen([EXE, "--headless", "--api", "--no-recent", "--language=en", "--socket=" + sock],
                        stdout=open(os.path.join(WORK, "out.log"), "w"), stderr=subprocess.STDOUT)
for _ in range(200):
    if os.path.exists(sock):
        break
    time.sleep(0.2)
cli = ObjekatClient(sock, timeout=240).__enter__()
send = cli.send


def idle():
    send("wait_idle")


def build(lane, middle_width):
    """R (reverb, stereo out) → M (AULowpass, `middle_width`: mono takes R's left only) → G → B."""
    o = send("object.add", {"path": SRC, "lane": lane, "start": 0.0})["id"]
    r = send("plugin.add", {"host": o, "identifier": REVERB})["plugin"]["id"]
    idle()
    send("plugin.set_channel_layout", {"host": o, "plugin": r, "variant": "mono_stereo"})
    s = send("plugin.add", {"host": o, "identifier": LOWPASS})["plugin"]["id"]
    idle()
    for q in send("plugin.get_params", {"plugin": s})["params"]:
        if "cutoff" in q["name"].lower():
            send("plugin.set_param", {"plugin": s, "index": q["index"], "value": q["max"]})
    send("plugin.set_channel_layout", {"host": o, "plugin": s, "variant": middle_width})
    idle()
    send("plugin.add_gain_stage", {"host": o, "face": "gain"})
    b = send("plugin.add", {"host": o, "identifier": LOWPASS})["plugin"]["id"]
    idle()
    send("plugin.set_channel_layout", {"host": o, "plugin": b, "variant": "stereo"})
    for q in send("plugin.get_params", {"plugin": b})["params"]:
        if "cutoff" in q["name"].lower():
            send("plugin.set_param", {"plugin": b, "index": q["index"], "value": q["max"]})
    idle()
    return o, s, b


RUST = cli.on_rust()


def heard(seconds):
    """The Rust engine has no probe inside a chain yet: B is transparent and last, so what comes OUT is what it was handed."""
    if not send("transport.state").get("playing"):
        send("perf.audio_probe", {"action": "reset"})
        send("transport.seek", {"seconds": 0.0})
        send("transport.play")
    time.sleep(seconds)
    left, right, rate = cli.played(os.path.join(WORK, "out.f32"))
    n = int(rate * (seconds - 0.3))
    left, right = left[-n:], right[-n:]
    return {"blocks": len(left), "peak_l": max(map(abs, left)), "peak_r": max(map(abs, right)),
            "max_diff": max(abs(a - b) for a, b in zip(left, right))}


def watch(o, b, seconds=1.5):
    if RUST:
        return heard(seconds)
    send("debug.plugin_input", {"host": o, "plugin": b, "action": "start"})
    if not send("transport.state").get("playing"):
        send("transport.seek", {"seconds": 0.0})
        send("transport.play")
    time.sleep(seconds)
    r = send("debug.plugin_input", {"host": o, "plugin": b, "action": "read"})
    send("debug.plugin_input", {"host": o, "plugin": b, "action": "stop"})
    return r


def show(tag, r):
    print("       [%s] blocks %s ch %s..%s peaks L %.6f R %.6f max|L-R| %.6f" % (
        tag, r.get("blocks"), r.get("channels_min"), r.get("channels_max"),
        r.get("peak_l", 0), r.get("peak_r", 0), r.get("max_diff", 0)))


def stereo(r):
    pk = max(r.get("peak_l", 0), r.get("peak_r", 0))
    return r.get("blocks", 0) > 0 and pk > 0 and r.get("max_diff", 0) > 0.05 * pk


try:
    send("app.set_dialog_policy", {"policy": "assume_yes"})
    send("project.new")
    send("project.save_as", {"path": os.path.join(WORK, "p.objekat")})

    # 1. control: the reverb born stereo.
    o1, s1, b1 = build(0, "stereo")
    print("       S layout: %s" % send("plugin.channel_layouts", {"host": o1, "plugin": s1}).get("current"))
    r = watch(o1, b1)
    send("transport.stop")
    show("control", r)
    check("control: a stereo S hands B a STEREO signal through the gain stage", stereo(r), r)
    send("object.remove", {"ids": [o1]})
    idle()

    # 2. the reverb born mono, played, then switched to stereo while the context lives.
    o2, s2, b2 = build(0, "mono")
    print("       S layout: %s" % send("plugin.channel_layouts", {"host": o2, "plugin": s2}).get("current"))
    r = watch(o2, b2)
    show("mono S", r)
    check("mono S: B gets L == R (dual mono)", r.get("blocks", 0) > 0 and r.get("max_diff", 1) <= 1e-6, r)
    send("plugin.set_channel_layout", {"host": o2, "plugin": s2, "variant": "stereo"})   # still playing
    idle()
    print("       S layout: %s" % send("plugin.channel_layouts", {"host": o2, "plugin": s2}).get("current"))
    time.sleep(0.5)
    r = watch(o2, b2)
    send("transport.stop")
    show("switched to stereo", r)
    check("switched live: the gain stage passes the STEREO on (no stale « mono input »)", stereo(r), r)

    # 3. nothing before G, played (G initialised on the mono clip), then a mono→stereo reverb MOVED in
    # front of G while the context lives — G is not touched, only its input changes width.
    send("object.remove", {"ids": [o2]})
    idle()
    o3 = send("object.add", {"path": SRC, "lane": 0, "start": 0.0})["id"]
    send("plugin.add_gain_stage", {"host": o3, "face": "gain"})
    b3 = send("plugin.add", {"host": o3, "identifier": LOWPASS})["plugin"]["id"]
    idle()
    send("plugin.set_channel_layout", {"host": o3, "plugin": b3, "variant": "stereo"})
    for q in send("plugin.get_params", {"plugin": b3})["params"]:
        if "cutoff" in q["name"].lower():
            send("plugin.set_param", {"plugin": b3, "index": q["index"], "value": q["max"]})
    idle()
    # The reverb is laid AFTER B first (B's input untouched), then dragged to the head while playing.
    rv = send("plugin.add", {"host": o3, "identifier": REVERB})["plugin"]["id"]
    idle()
    send("plugin.set_channel_layout", {"host": o3, "plugin": rv, "variant": "mono_stereo"})
    idle()
    r = watch(o3, b3)
    show("reverb after B", r)
    if not RUST:                 # what comes out there is the reverb's
        check("reverb after B: B gets L == R (dual mono)", r.get("blocks", 0) > 0 and r.get("max_diff", 1) <= 1e-6, r)
    send("plugin.drop_at", {"from": o3, "plugin": rv, "host": o3, "series": "root", "at": 0})   # still playing
    idle()
    print("       chain: %s" % [p.get("name") for p in send("plugin.list", {"host": o3})["plugins"]])
    time.sleep(0.5)
    r = watch(o3, b3)
    send("transport.stop")
    show("reverb moved to the head", r)
    check("moved live: the gain stage passes the reverb's STEREO on", stereo(r), r)
finally:
    try:
        cli.__exit__(None, None, None)
    except Exception:
        pass
    proc.terminate()
print("\n%d OK, %d FAIL — %s" % (ok, ko, WORK))
sys.exit(1 if ko else 0)
