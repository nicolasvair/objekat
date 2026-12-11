#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""OSC (external control, step 4). Headless, `--virtual-midi`, real UDP on 127.0.0.1.
(Custom scripts on OSC: scenario_custom_scripts.py.)

  A  OSC off by default; on: the helper process runs and binds the port
  B  a message received: value, sender, on the bus as an `osc` event; an int > 1 read as 0…127; a bundle opened
  C  a mapping on an address drives its target; the learning makes one from an OSC message
  D  feedback: the target's value goes back to the sender on the reply port
  E  osc.send to a named host / port
  F  a malformed packet does not stop anything; a killed helper is relaunched; a taken port is reported, not looped on
  G  saved with the project (format 46), a new project is off, the reopened one listens again

usage: scenario_mapping_osc.py /path/to/objekat.app
"""

import json, os, socket, stat, struct, subprocess, sys, tempfile, time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from mapping_scenario_common import (usage, section, check, refused, add, src_cc, t_param, add_clip, volume, FAILS, TOTAL)
from objekat_cli import ObjekatClient

BIN = usage(__doc__)
WORK = tempfile.mkdtemp(prefix="objk-osc-")


def free_port():
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.bind(("127.0.0.1", 0))
    p = s.getsockname()[1]
    s.close()
    return p


# ── OSC by hand ----------------------------------------------------------------------------------------------------

def pad(b):
    return b + b"\0" * (4 - len(b) % 4)


def osc(address, *args):
    tags, data = ",", b""
    for a in args:
        if isinstance(a, float):
            tags += "f"; data += struct.pack(">f", a)
        elif isinstance(a, int):
            tags += "i"; data += struct.pack(">i", a)
        else:
            tags += "s"; data += pad(a.encode())
    return pad(address.encode()) + pad(tags.encode()) + data


def bundle(*msgs):
    out = pad(b"#bundle") + b"\0" * 8
    for m in msgs:
        out += struct.pack(">i", len(m)) + m
    return out


def parse(data):
    end = data.index(b"\0")
    address = data[:end].decode()
    i = (end + 4) // 4 * 4
    tend = data.index(b"\0", i)
    tags = data[i + 1:tend].decode()
    i = (tend + 4) // 4 * 4
    args = []
    for t in tags:
        if t == "f":
            args.append(struct.unpack(">f", data[i:i + 4])[0]); i += 4
        elif t == "i":
            args.append(struct.unpack(">i", data[i:i + 4])[0]); i += 4
    return address, args


def wait_for(pred, timeout=6.0):
    end = time.time() + timeout
    while time.time() < end:
        v = pred()
        if v:
            return v
        time.sleep(0.05)
    return pred()


def body(c):
    tx = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    reply_port = free_port()
    rx = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    rx.bind(("127.0.0.1", reply_port))
    rx.settimeout(0.2)
    port = free_port()

    def status():
        return c.send("osc.status")

    def emit(data):
        tx.sendto(data, ("127.0.0.1", port))

    def received_after(n):
        return wait_for(lambda: status()["received"] >= n and status(), 3)

    section("A  settings and the helper")
    s = status()
    check("A1 off by default, no helper", not s["enabled"] and not s["running"], s)
    s = c.send("osc.settings", {"enabled": True, "listen_port": port, "reply_port": reply_port})
    s = wait_for(lambda: status()["ready"] and status())
    check("A2 on: the helper runs and binds", s and s["running"] and s["pid"] and s["launches"] == 1, s)
    check("A3 bad port refused", refused(c, "osc.settings", listen_port=70000) == "bad_params")

    section("B  receiving")
    emit(osc("/1/fader1", 0.5))
    s = received_after(1)
    check("B1 value and sender", s and abs(s["recent"].get("/1/fader1", -1) - 0.5) < 1e-6
          and s["last_sender"] == "127.0.0.1", s)
    ev = c.send("mapping.events.tail", {"n": 1})["events"]
    check("B2 on the bus as an osc event", ev and ev[-1]["origin"] == "osc"
          and ev[-1]["source"] == {"type": "osc", "address": "/1/fader1"}, ev)
    emit(osc("/knob", 64))
    s = received_after(2)
    check("B3 an int > 1 is read as 0…127", s and abs(s["recent"].get("/knob", -1) - 64 / 127) < 1e-4, s and s["recent"])
    emit(bundle(osc("/b/one", 0.25), osc("/b/two", 1.0)))
    s = received_after(4)
    check("B4 a bundle is opened", s and "/b/one" in s["recent"] and "/b/two" in s["recent"], s and s["recent"])

    section("C  mapping and learning")
    clip = add_clip(c)
    c.send("transport.seek", {"seconds": 0.1})
    v0 = volume(c, clip)
    m = add(c, {"type": "osc", "address": "/1/fader1"}, t_param(clip, "volume"), takeover="jump", feedback=True)
    emit(osc("/1/fader1", 0.3)); emit(osc("/1/fader1", 0.9))
    check("C1 the mapping drives the volume", wait_for(lambda: volume(c, clip) != v0, 3), volume(c, clip))
    listed = [x for x in c.send("mapping.list")["mappings"] if x["id"] == m]
    check("C2 listed with its OSC source", listed and listed[0]["source"]["address"] == "/1/fader1", listed)
    c.send("mapping.learn.start", {"sources": "osc"})
    c.send("mapping.learn.pick", {"target": t_param(clip, "pan")})
    emit(osc("/learned", 0.7))
    got = wait_for(lambda: [x for x in c.send("mapping.list")["mappings"]
                            if x["source"].get("address") == "/learned"], 3)
    check("C3 the learning made a mapping from an OSC message", got and got[0]["target"]["param"] == "pan", got)
    c.send("mapping.learn.stop")

    section("D  feedback")
    c.send("object.set_gain", {"ids": [clip], "db": -12})
    got = None
    end = time.time() + 3
    while time.time() < end and not got:
        try:
            data, _ = rx.recvfrom(4096)
            a, args = parse(data)
            if a == "/1/fader1":
                got = args
        except socket.timeout:
            pass
    check("D1 the volume goes back to /1/fader1 on the reply port", got and 0 < got[0] < 1, got)

    section("E  osc.send")
    r = c.send("osc.send", {"address": "/hello", "args": [0.5, "x"], "host": "127.0.0.1", "port": reply_port})
    seen = None
    end = time.time() + 2
    while time.time() < end and not seen:
        try:
            data, _ = rx.recvfrom(4096)
            if parse(data)[0] == "/hello":
                seen = data
        except socket.timeout:
            pass
    check("E1 delivered to the named host / port", r["delivered"] and seen is not None, r)

    section("F  faults")
    n = status()["received"]
    emit(b"\x07garbage that is not OSC")
    emit(b"/broken\0,fz\0\0\0")
    emit(osc("/after", 1.0))
    s = received_after(n + 1)
    check("F1 malformed packets are dropped, the next one arrives", s and "/after" in s["recent"] and s["restarts"] == 0, s)
    pid = status()["pid"]
    c.send("osc.helper_kill")
    s = wait_for(lambda: status()["ready"] and status()["pid"] != pid and status())
    check("F2 a killed helper is relaunched", s and s["restarts"] == 1, s)
    n = status()["received"]
    emit(osc("/again", 0.1))
    check("F3 and receives again", received_after(n + 1))
    busy = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    busy_port = free_port()
    busy.bind(("0.0.0.0", busy_port))
    c.send("osc.settings", {"listen_port": busy_port})
    s = wait_for(lambda: status()["error"] and status(), 3)
    time.sleep(1.0)
    s2 = status()
    check("F4 a taken port is reported and not looped on", s and "bind" in s["error"] and not s2["running"]
          and s2["restarts"] == 1, s2)
    busy.close()
    c.send("osc.settings", {"listen_port": port})
    check("F5 back on a free port", wait_for(lambda: status()["ready"]))

    section("G  saved with the project")
    path = os.path.join(WORK, "p.objekat")
    c.send("project.save_as", {"path": path})
    with open(path) as f:
        doc = json.load(f)
    check("G1 format 46+, osc saved", doc.get("version", 0) >= 46 and doc.get("osc", {}).get("listenPort") == port, doc.get("osc"))
    c.send("project.new")
    check("G2 a new project is off", wait_for(lambda: not status()["running"]), status())
    c.send("project.open", {"path": path})
    check("G3 the reopened project listens again", wait_for(lambda: status()["ready"] and status()["enabled"]))
    c.send("project.new")


def main():
    sock = "/tmp/objk-osc-%d.sock" % os.getpid()
    if os.path.exists(sock):
        os.remove(sock)
    proc = subprocess.Popen([BIN, "--headless", "--api", "--no-recent", "--language=en", "--virtual-audio",
                             "--virtual-midi", "--socket=" + sock], stdout=subprocess.DEVNULL,
                            stderr=open(os.path.join(WORK, "app.err"), "w"),
                            env=dict(os.environ, OBJ_SKIP_REAL_CARD="1"))
    helper = None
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
            helper = c.send("osc.status")["pid"]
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
    time.sleep(0.8)
    alive = []
    if helper:
        try:
            os.kill(helper, 0); alive.append(helper)
        except OSError:
            pass
    check("Z  the helper ends with the app", not alive, alive)
    print("\n%d/%d passed" % (TOTAL[0] - len(FAILS), TOTAL[0]))
    if FAILS:
        print("FAILURES:")
        for f in FAILS:
            print(" - " + f)
        sys.exit(1)


main()
