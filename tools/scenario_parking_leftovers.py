#!/usr/bin/env python3
"""An instance taken back from the plugin PARKING arrives bare (2026-12-12).

The parking (OBJEngineCore takeParkedPluginMatching:) hands a removed external plugin back to the
next plugin asking for the same CHUNK — under another key, even another object. Its tree carries
more than the chunk: what the engine laid on the PREVIOUS plugin. This scenario proves none of it
follows the instance:
  1. its SIDECHAIN: P1 has Y's Pro-C 2 keyed by X; P2 is the same file without that key. Opening P2
     right after P1 hands P1's parked (keyed) instance to P2's unkeyed Pro-C 2: it must read no key
     (a reader on Z in debug.bridge_report = a signal of unknown origin);
  2. its AUTOMATION curves: Q1's automated lowpass, Q2 the same file with no curve;
  3. the old key's PROBE (trims): already covered by scenario_mono_parallel.py's live checks.

Own headless instance; needs FabFilter Pro-C 2 (AU, sidechain input) and an audio device (the bridge
report reads the LIVE graph). Usage: scenario_parking_leftovers.py /path/to/objekat.app
"""
import json, os, struct, subprocess, sys, tempfile, time, wave

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient

APP = sys.argv[1] if len(sys.argv) > 1 else ""
EXE = os.path.join(APP, "Contents", "MacOS", "objekat") if APP.endswith(".app") else APP
PROC = "AudioUnit:Effects/aumf,FC2p,FabF"
WORK = tempfile.mkdtemp(prefix="objpark_", dir="/tmp")
ok = ko = 0


def check(label, cond, detail=""):
    global ok, ko
    if cond:
        ok += 1
        print("  OK   " + label)
    else:
        ko += 1
        print("  FAIL %s %s" % (label, detail))


def tone(path, level):
    with wave.open(path, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(44100)
        w.writeframes(b"".join(struct.pack("<h", int(level * 32767 * (1 if (i // 50) % 2 else -1)))
                               for i in range(44100 * 2)))


SRC = os.path.join(WORK, "src.wav")
tone(SRC, 0.001)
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


def readers():
    send("transport.play", {})
    time.sleep(0.8)
    send("transport.stop")
    idle()
    rep = send("debug.bridge_report") or {}
    if os.environ.get("DBG"): print(rep)
    return [r.get("plugin") for r in (rep.get("engine") or {}).get("readers", [])]


def flat(host):
    return send("plugin.list", {"host": host})["plugins"]


try:
    send("app.set_dialog_policy", {"policy": "assume_yes"})
    send("project.new")
    send("project.save_as", {"path": os.path.join(WORK, "p.objekat")})
    x = send("object.add", {"path": SRC, "lane": 0, "start": 0.0})["id"]
    y = send("object.add", {"path": SRC, "lane": 1, "start": 0.0})["id"]
    w = send("object.add", {"path": SRC, "lane": 2, "start": 0.0})["id"]
    z = send("object.add", {"path": SRC, "lane": 3, "start": 0.0})["id"]
    py = send("plugin.add", {"host": y, "identifier": PROC})["plugin"]["id"]
    # W keeps X's tap alive once Y's key is gone (an internal compressor: never parked).
    pw = send("plugin.add", {"host": w, "identifier": "compressor", "format": "TracktionInternal"})["plugin"]["id"]
    idle()
    send("plugin.set_sidechain", {"host": y, "plugin": py, "source": x})
    send("plugin.set_sidechain", {"host": w, "plugin": pw, "source": x})
    idle()
    r = readers()
    if not cli.on_rust(): check("setup: Y's Pro-C 2 reads X's key", py.upper() in [str(k).upper() for k in r], r)
    send("project.save")
    idle()
    # P2: the SAME file with Y's key taken away (what a version saved before the key, or a Save As whose
    # key was then cleared, looks like). Opening it right after P1 parks P1's Pro-C 2 — keyed — and P2's
    # Pro-C 2 asks the same chunk with no key: it takes the parked instance.
    p1 = os.path.join(WORK, "p.objekat")
    doc = json.load(open(p1))

    def unkey(n):
        if isinstance(n, dict):
            if str(n.get("id", "")).upper() == py.upper() and "sidechain" in n:
                del n["sidechain"]
            for v in n.values():
                unkey(v)
        elif isinstance(n, list):
            for v in n:
                unkey(v)
    unkey(doc)
    p2 = os.path.join(WORK, "p2.objekat")
    json.dump(doc, open(p2, "w"))
    send("project.open", {"path": p2})
    idle()
    sc = [p for p in flat(y) if p["id"].upper() == py.upper()]
    check("P2: Y's Pro-C 2 has no key in the model", sc and not sc[0].get("sidechain"), sc)
    log = open(os.path.join(WORK, "out.log")).read()
    reused = "repris de la consigne" in log or "d'état différent" not in log
    print("       parking: %s" % ("taken back" if reused else "NOT taken back (full load) — the check below proves nothing"))
    r = readers()
    print("       readers in P2: %s" % r)
    check("engine: P2's Pro-C 2 reads NO key (no leftover sidechain from P1)",
          py.upper() not in [str(k).upper() for k in r], r)
    if not cli.on_rust(): check("engine: W still reads X", pw.upper() in [str(k).upper() for k in r], r)

    # ── 2. the AUTOMATION curves. Q1: a lowpass whose cutoff is automated down to its minimum; Q2: the
    # same file with the curve deleted. Opening Q2 right after Q1 hands Q1's parked instance — curve in
    # its tree — to Q2's lowpass, whose model has no curve, so pushAutomation lays none.
    LP = "AudioUnit:Effects/aufx,lpas,appl"
    send("project.new")
    q1 = os.path.join(WORK, "q1.objekat")
    send("project.save_as", {"path": q1})
    o = send("object.add", {"path": SRC, "lane": 0, "start": 0.0})["id"]
    lp = send("plugin.add", {"host": o, "identifier": LP})["plugin"]["id"]
    idle()
    params = send("plugin.get_params", {"plugin": lp})["params"]
    cut = params[0]
    pid = cut.get("param_id", "0")
    send("automation.set_points", {"id": o, "param": "plugin:%s:%s" % (lp, pid),
                                   "points": [{"t": 0.0, "v": 0.0}, {"t": 2.0, "v": 1.0}]})
    idle()

    def at(t):
        send("transport.seek", {"seconds": t})
        send("transport.play", {})
        time.sleep(0.15)
        send("transport.stop")
        idle()
        c0 = send("plugin.get_params", {"plugin": lp})["params"][0]
        return c0["value"], c0.get("curve_points")

    def cutoff():
        """(value at 0.3 s, value at 1.6 s, engine curve points): a ramp moves the value, none does not."""
        a, b = at(0.3), at(1.6)
        return a[0], b[0], b[1]
    v1 = cutoff()
    print("       Q1 cutoff at 0.3 s / 1.6 s, engine curve points: %s" % (v1,))
    check("setup: Q1's curve is played by the engine", abs(v1[1] - v1[0]) > 0.2, v1)
    send("project.save")
    idle()
    doc = json.load(open(q1))

    def strip_curves(n):
        if isinstance(n, dict):
            if "automation" in n and isinstance(n["automation"], list):
                n["automation"] = []
            for v in n.values():
                strip_curves(v)
        elif isinstance(n, list):
            for v in n:
                strip_curves(v)
    strip_curves(doc)
    q2 = os.path.join(WORK, "q2.objekat")
    json.dump(doc, open(q2, "w"))
    send("project.open", {"path": q2})
    idle()
    v2 = cutoff()
    print("       Q2 cutoff while playing: %s" % (v2,))
    check("engine: Q2's lowpass plays NO curve (no leftover automation from Q1)",
          abs(v2[1] - v2[0]) < 0.05 and not v2[2], v2)
finally:
    try:
        cli.__exit__(None, None, None)
    except Exception:
        pass
    proc.terminate()
print("\n%d OK, %d FAIL — %s" % (ok, ko, WORK))
sys.exit(1 if ko else 0)
