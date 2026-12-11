#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Controller scripts (external control, step 3): a script whose manifest names a MIDI input is launched when that input
is there, stopped when it goes, relaunched when it comes back; it claims controls (consumed by the engine's filter, the
user's mappings on them set aside), reads their events, sends MIDI. Headless, `--virtual-midi`, a plugins folder of the
test's own (OBJEKAT_PLUGINS_DIR) — never the user's scripts.

  A  the supervisor: the probe runs on « OBJ Virtual MIDI », a script for an absent device does not, no menu entry
  B  a claimed CC: consumed by the filter, delivered to the script, the user's mapping on it does nothing
  C  an unclaimed CC still drives its mapping
  D  a claimed key: taken (consumed), delivered as press / release
  E  midi.out.send from the script; bad token → not_found
  F  unplugged: the script is stopped (SIGTERM), its claims released, the mapping works again; replugged: relaunched
  G  a script that dies on its own: reported, not relaunched until a replug

usage: scenario_mapping_scripts.py /path/to/objekat.app
"""

import json, os, stat, subprocess, sys, tempfile, time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from mapping_scenario_common import (usage, section, check, refused, add, src_cc, src_key, t_param, add_clip, volume,
                                     device, FAILS, TOTAL)
from objekat_cli import ObjekatClient

BIN = usage(__doc__)
WORK = tempfile.mkdtemp(prefix="objk-ctlscripts-")
PLUGINS = os.path.join(WORK, "Plugins")
LOG = os.path.join(WORK, "probe.log")
F7 = 98

PROBE = r'''#!/usr/bin/env python3
import json, os, signal, socket, sys
LOG = os.environ["PROBE_LOG"]
def log(**kw):
    with open(LOG, "a") as f: f.write(json.dumps(kw) + "\n")
def term(*_):
    log(what="term"); sys.exit(0)
signal.signal(signal.SIGTERM, term)
s = socket.socket(socket.AF_UNIX); s.connect(os.environ["OBJEKAT_SOCKET"]); buf = b""; n = 0
def send(cmd, p):
    global buf, n
    n += 1; s.sendall((json.dumps({"id": n, "cmd": cmd, "params": p}) + "\n").encode())
    while b"\n" not in buf:
        chunk = s.recv(65536)
        if not chunk: sys.exit(0)          # the app is gone: a controller script ends with its socket
        buf += chunk
    line, buf = buf.split(b"\n", 1); return json.loads(line)
tok = os.environ["OBJEKAT_SCRIPT_TOKEN"]
log(what="start", pid=os.getpid(), controller=os.environ.get("OBJEKAT_CONTROLLER"))
r = send("control.claim", {"token": tok, "sources": [{"type": "midiCC", "channel": 1, "number": 20},
                                                     {"type": "key", "keyCode": 98}]})
log(what="claimed", ok=r["ok"], n=r.get("result", {}).get("claimed"))
since = 0
while True:
    r = send("control.events.wait", {"token": tok, "since": since, "timeout_ms": 300})
    if not r["ok"]: log(what="error", error=r["error"]); sys.exit(1)
    since = r["result"]["last"]
    for e in r["result"]["events"]:
        log(what="event", type=e["type"], raw=e["raw"], source=e["source"]["type"], seq=e["seq"])
        if e["type"] == "value":
            o = send("midi.out.send", {"token": tok, "status": 0xB0, "data1": 20, "data2": e["raw"]})
            log(what="sent", ok=o["ok"])
'''

CRASHER = r'''#!/usr/bin/env python3
import sys, time
time.sleep(0.3)
sys.stderr.write("boom: the crasher fell over\n")
sys.exit(3)
'''


def plugin(folder, manifest, body):
    d = os.path.join(PLUGINS, folder)
    os.makedirs(d)
    with open(os.path.join(d, "manifest.json"), "w") as f:
        json.dump(manifest, f)
    path = os.path.join(d, manifest["executable"])
    with open(path, "w") as f:
        f.write(body)
    os.chmod(path, os.stat(path).st_mode | stat.S_IEXEC)


plugin("probe", {"name": "Probe", "executable": "probe.py", "controller": "OBJ Virtual MIDI"}, PROBE)
plugin("crasher", {"name": "Crasher", "executable": "crasher.py", "controller": "obj virtual midi"}, CRASHER)
plugin("absent", {"name": "Absent", "executable": "probe.py", "controller": "Midi Fighter Nowhere"}, PROBE)
plugin("menu", {"name": "Menu script", "executable": "crasher.py"}, CRASHER)


def log_lines():
    if not os.path.exists(LOG):
        return []
    with open(LOG) as f:
        return [json.loads(l) for l in f if l.strip()]


def wait_for(pred, timeout=8.0):
    end = time.time() + timeout
    while time.time() < end:
        v = pred()
        if v:
            return v
        time.sleep(0.05)
    return pred()


def scripts(c):
    return {s["folder"]: s for s in c.send("controller.scripts")["scripts"]}


def filt(c):
    return c.send("mapping.midi_filter")


def send_cc(c, n, v):
    c.send("midi.virtual.send", {"events": [{"kind": "cc", "note": n, "velocity": v, "delay_ms": 0, "channel": 1}]})


def settle(c):
    wait_for(lambda: c.send("midi.virtual.status")["pending"] == 0 and filt(c)["queued"] == 0, 5)
    time.sleep(0.15)


def events_of(kind):
    return [l for l in log_lines() if l["what"] == "event" and l["source"] == kind]


def body(c):
    section("A  the supervisor")
    s = wait_for(lambda: scripts(c).get("probe", {}).get("running") and scripts(c))
    check("A1 enabled (OBJEKAT_PLUGINS_DIR set)", c.send("controller.scripts")["enabled"])
    check("A2 the probe runs on « OBJ Virtual MIDI »", s and s["probe"]["device"] == "OBJ Virtual MIDI", s)
    check("A3 a script for an absent device does not run", s and not s["absent"]["running"] and s["absent"]["launches"] == 0)
    start = wait_for(lambda: [l for l in log_lines() if l["what"] == "claimed"])
    first = next((l for l in log_lines() if l["what"] == "start"), {})
    check("A4 OBJEKAT_CONTROLLER names the device", first.get("controller") == "OBJ Virtual MIDI", first)
    check("A5 control.claim answered 2 sources", start and start[0]["ok"] and start[0]["n"] == 2, start)
    listed = {p["name"]: p["entries"] for p in c.send("script.list")["scripts"]}
    check("A6 controller scripts have no menu entry, a menu script has",
          listed.get("probe") == [] and listed.get("crasher") == [] and len(listed.get("menu") or []) == 1, listed)

    dev = device(c)
    clip = add_clip(c)
    c.send("transport.seek", {"seconds": 0.1})
    v0 = volume(c, clip)
    add(c, src_cc(dev, 20), t_param(clip, "volume"), takeover="jump")
    m21 = add(c, src_cc(dev, 21), t_param(clip, "pan"), takeover="jump")

    section("B  a claimed CC")
    consumed0 = filt(c)["consumed"]
    send_cc(c, 20, 100)
    settle(c)
    got = wait_for(lambda: [e for e in events_of("midiCC") if e["raw"] == 100])
    check("B1 consumed by the filter", filt(c)["consumed"] > consumed0, filt(c))
    check("B2 delivered to the script (raw 100)", bool(got), log_lines()[-5:])
    check("B3 the user's mapping on it did nothing", volume(c, clip) == v0, (v0, volume(c, clip)))
    check("B4 claims counted", scripts(c)["probe"]["claims"] == 2)

    section("C  an unclaimed CC")
    pan0 = c.send("object.get", {"id": clip})["pan"]
    send_cc(c, 21, 120)       # a knob's first message only places it (takeover): the second one writes
    send_cc(c, 21, 127)
    settle(c)
    check("C1 its mapping drives the pan", wait_for(lambda: c.send("object.get", {"id": clip})["pan"] != pan0, 3),
          c.send("mapping.events.tail", {"n": 2}))
    check("C2 and the script did not see it", not [e for e in events_of("midiCC") if e["raw"] in (120, 127)])

    section("D  a claimed key")
    down = c.send("mapping.key", {"key_code": F7, "down": True})
    up = c.send("mapping.key", {"key_code": F7, "down": False})
    check("D1 the key is taken", down.get("consumed") is True, down)
    keys = wait_for(lambda: len(events_of("key")) >= 2 and events_of("key"))
    check("D2 press then release delivered", keys and [k["type"] for k in keys][:2] == ["press", "release"], keys)

    section("E  midi.out.send")
    sent = wait_for(lambda: [l for l in log_lines() if l["what"] == "sent"])
    check("E1 the script's send answered ok", sent and sent[0]["ok"], sent)
    check("E2 counted", c.send("controller.scripts")["midi_sent"] >= 1)
    check("E3 a bad token is not_found", refused(c, "control.events.wait", token="nope") == "not_found")
    check("E4 status out of range is bad_params",
          refused(c, "midi.out.send", device="X", status=12, data1=0) == "bad_params")

    section("F  unplugged, replugged")
    c.send("midi.virtual.plug", {"device": "OBJ Virtual MIDI", "connected": False})
    s = wait_for(lambda: not scripts(c)["probe"]["running"] and scripts(c))
    check("F1 the probe is stopped", s and not s["probe"]["running"] and s["probe"]["stops"] >= 1, s and s["probe"])
    check("F2 it got SIGTERM", wait_for(lambda: [l for l in log_lines() if l["what"] == "term"]))
    send_cc(c, 20, 80)
    send_cc(c, 20, 90)
    settle(c)
    check("F3 the mapping on the released CC works again", wait_for(lambda: volume(c, clip) != v0, 3), volume(c, clip))
    c.send("midi.virtual.plug", {"device": "OBJ Virtual MIDI", "connected": True})
    s = wait_for(lambda: scripts(c)["probe"]["running"] and scripts(c))
    check("F4 replugged: relaunched", s and s["probe"]["launches"] == 2, s and s["probe"])
    check("F5 and it claims again", wait_for(lambda: len([l for l in log_lines() if l["what"] == "claimed"]) >= 2))

    section("G  a script that dies on its own")
    s = wait_for(lambda: (lambda x: x if x["failures"] >= 2 and not x["running"] else None)(scripts(c)["crasher"]), 5) \
        or scripts(c)["crasher"]
    check("G1 the crasher matched its device ignoring case and was launched", s["launches"] >= 2, s)
    check("G2 its failure was counted", s["failures"] >= 2 and s["last_exit"] == 3, s)
    time.sleep(1.0)
    s2 = scripts(c)["crasher"]
    check("G3 not relaunched without a replug", s2["launches"] == s["launches"] and s2["waits_for_replug"], s2)
    dialogs = json.dumps(c.send("app.dialogs"))
    check("G4 reported (dialogue journaled with its stderr)", "boom" in dialogs, dialogs[-400:])


def main():
    sock = "/tmp/objk-ctlscripts-%d.sock" % os.getpid()
    if os.path.exists(sock):
        os.remove(sock)
    proc = subprocess.Popen([BIN, "--headless", "--api", "--no-recent", "--language=en", "--virtual-audio",
                             "--virtual-midi", "--socket=" + sock], stdout=subprocess.DEVNULL,
                            stderr=open(os.path.join(WORK, "app.err"), "w"),
                            env=dict(os.environ, OBJ_SKIP_REAL_CARD="1", OBJEKAT_PLUGINS_DIR=PLUGINS, PROBE_LOG=LOG))
    try:
        for _ in range(160):
            if os.path.exists(sock):
                break
            time.sleep(0.25)
        with ObjekatClient(sock) as c:
            c.send("app.set_dialog_policy", {"policy": "assume_yes"})
            c.send("project.new")
            c.send("input.enable")
            body(c)
    except Exception as e:  # noqa: BLE001
        import traceback
        traceback.print_exc()
        FAILS.append("exception: %r" % (e,))
    finally:
        proc.terminate()
        try:
            proc.wait(timeout=10)
        except subprocess.TimeoutExpired:
            proc.kill()
        if os.path.exists(sock):
            os.remove(sock)
    time.sleep(0.5)
    leftover = subprocess.run(["pgrep", "-f", PLUGINS], capture_output=True, text=True).stdout.split()
    check("Z  no script left running after the app quit", not leftover, leftover)
    print("\n%d/%d passed" % (TOTAL[0] - len(FAILS), TOTAL[0]))
    if FAILS:
        print("FAILURES:")
        for f in FAILS:
            print(" - " + f)
        sys.exit(1)


main()
