#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Custom scripts (2026-12-11): a folder of their own (`Custom Scripts/`, with the app's README), switched on PER PROJECT,
named controls learnt and bound in the project, whole MIDI devices and OSC prefixes bound raw, one stream of events,
`control.send` back to a named control, launched while an input is there, a log, a serial port. Headless, `--virtual-midi`,
real UDP on 127.0.0.1, a pseudo-terminal for the serial port; folders of the test's own (OBJEKAT_CUSTOM_SCRIPTS_DIR,
OBJEKAT_EXTENSIONS_DIR, OBJEKAT_SERIAL_DIR) — never the user's.

  A  the folder: README written, scripts listed apart from the extensions, all off in a new project
  B  switched on with nothing bound: waits, not launched
  C  learn a named control from a CC: bound, project modified, the script starts (its input is there)
  D  the named control: consumed, delivered with its name and a 0…1 value, the user's mapping on it set aside
  E  a whole device: every CC goes to the script (control null), mappings on it set aside
  F  OSC: a prefix bound raw, an OSC named control (bind), control.send back to OSC and to MIDI
  G  inputs come and go: a device event, stopped when the last goes, relaunched when one comes back
  H  saved with the project (format 48), a new project stops everything, reopening starts it again
  I  switched off / on: stopped / relaunched
  J  a script that dies: reported with its output, not relaunched, switching it off and on relaunches it
  K  serial: launched with OBJEKAT_SERIAL_PORT when the port is there (and switched on), stopped when it goes
  L  custom_script.new from the template; the log keeps what a script prints
  Z  every script ends with the app
  N  the app killed (-9): a custom script and an extension that ignore SIGTERM and never read their socket die anyway,
     their grandchildren with them (the guardian, @see ChildReaper.swift)

usage: scenario_custom_scripts.py /path/to/objekat.app
"""

import json, os, py_compile, socket, stat, struct, subprocess, sys, tempfile, time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from mapping_scenario_common import (usage, section, check, refused, add, src_cc, t_param, add_clip, volume, device,
                                     FAILS, TOTAL)
from objekat_cli import ObjekatClient

BIN = usage(__doc__)
WORK = tempfile.mkdtemp(prefix="objk-custom-")
SCRIPTS = os.path.join(WORK, "Custom Scripts")
EXTENSIONS = os.path.join(WORK, "Extensions")
SERIAL = os.path.join(WORK, "serial")
for d in (SCRIPTS, EXTENSIONS, SERIAL):
    os.makedirs(d)
LOG = os.path.join(WORK, "probe.log")

CLIENT = r'''#!/usr/bin/env python3
import json, os, signal, socket, sys
LOG = os.environ["TEST_LOG"]
WHO = os.path.basename(os.environ["OBJEKAT_SCRIPT_DIR"])
def log(**kw):
    kw["who"] = WHO
    with open(LOG, "a") as f: f.write(json.dumps(kw) + "\n")
signal.signal(signal.SIGTERM, lambda *_: (log(what="term"), sys.exit(0)))
s = socket.socket(socket.AF_UNIX); s.connect(os.environ["OBJEKAT_SOCKET"]); buf = b""; n = 0
def send(cmd, p):
    global buf, n
    n += 1; s.sendall((json.dumps({"id": n, "cmd": cmd, "params": p}) + "\n").encode())
    while b"\n" not in buf:
        chunk = s.recv(65536)
        if not chunk: sys.exit(0)
        buf += chunk
    line, buf = buf.split(b"\n", 1); return json.loads(line)
tok = os.environ["OBJEKAT_SCRIPT_TOKEN"]
'''

PROBE = CLIENT + r'''
log(what="start", pid=os.getpid())
print("probe started")
since = 0
while True:
    r = send("control.events.wait", {"token": tok, "since": since, "timeout_ms": 300})
    if not r["ok"]: sys.exit(1)
    since = r["result"]["last"]
    for e in r["result"]["events"]:
        log(what="event", **{k: e.get(k) for k in ("type", "control", "value", "raw", "source", "device", "present")})
        if e.get("control") == "volume" and e["type"] == "value":
            o = send("control.send", {"token": tok, "control": "volume", "value": e["value"]})
            log(what="sent", result=o.get("result"))
        src = e.get("source") or {}
        if e.get("control") is None and src.get("number") == 41 and e["type"] == "value":
            target = open(os.environ["TEST_LOG"] + ".target").read().strip()
            o = send("object.set_gain", {"ids": [target], "db": round(-40 * e["value"], 1)})
            log(what="gain", ok=o["ok"])
        if e.get("control") == "pan" and e["type"] == "value":
            o = send("control.send", {"token": tok, "control": "pan", "value": 0.25})
            log(what="sent_osc", result=o.get("result"))
'''

CRASHER = r'''#!/usr/bin/env python3
import sys, time
print("crasher says hello")
time.sleep(0.3)
sys.stderr.write("boom: the crasher fell over\n")
sys.exit(3)
'''

SERIAL_PROBE = CLIENT + r'''
import tty
port = os.environ["OBJEKAT_SERIAL_PORT"]
fd = os.open(port, os.O_RDWR | os.O_NOCTTY)
tty.setraw(fd)
log(what="start", port=port)
line = b""
while True:
    ch = os.read(fd, 1)
    if not ch: break
    if ch != b"\n": line += ch; continue
    log(what="read", text=line.decode()); os.write(fd, b"ack " + line + b"\n"); line = b""
'''


def script(folder, manifest, body):
    d = os.path.join(SCRIPTS, folder)
    os.makedirs(d)
    with open(os.path.join(d, "manifest.json"), "w") as f:
        json.dump(manifest, f)
    path = os.path.join(d, manifest["executable"])
    with open(path, "w") as f:
        f.write(body)
    os.chmod(path, os.stat(path).st_mode | stat.S_IEXEC)


script("probe", {"name": "Probe", "executable": "probe.py", "controls": ["volume", "pan"]}, PROBE)
script("crasher", {"name": "Crasher", "executable": "crasher.py"}, CRASHER)
script("serialprobe", {"name": "Serial probe", "executable": "probe.py", "serial": "usbmodem"}, SERIAL_PROBE)


# ── helpers ---------------------------------------------------------------------------------------------------------

def pad(b):
    return b + b"\0" * (4 - len(b) % 4)


def osc(address, *args):
    tags, data = ",", b""
    for a in args:
        tags += "f"; data += struct.pack(">f", a)
    return pad(address.encode()) + pad(tags.encode()) + data


def osc_parse(data):
    end = data.index(b"\0")
    address = data[:end].decode()
    i = (end + 4) // 4 * 4
    tend = data.index(b"\0", i)
    tags = data[i + 1:tend].decode()
    i = (tend + 4) // 4 * 4
    return address, [struct.unpack(">f", data[i + 4 * k:i + 4 * k + 4])[0] for k, t in enumerate(tags) if t == "f"]


def free_port():
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.bind(("127.0.0.1", 0))
    p = s.getsockname()[1]
    s.close()
    return p


def log_lines(who=None, what=None):
    if not os.path.exists(LOG):
        return []
    with open(LOG) as f:
        out = [json.loads(l) for l in f if l.strip()]
    return [l for l in out if (who is None or l["who"] == who) and (what is None or l["what"] == what)]


def wait_for(pred, timeout=8.0):
    end = time.time() + timeout
    while time.time() < end:
        v = pred()
        if v:
            return v
        time.sleep(0.05)
    return pred()


def scripts(c):
    return {s["folder"]: s for s in c.send("custom_script.list")["scripts"]}


def filt(c):
    return c.send("mapping.midi_filter")


def send_cc(c, n, v):
    c.send("midi.virtual.send", {"events": [{"kind": "cc", "note": n, "velocity": v, "delay_ms": 0, "channel": 1}]})


def settle(c):
    wait_for(lambda: c.send("midi.virtual.status")["pending"] == 0 and filt(c)["queued"] == 0, 5)
    time.sleep(0.15)


def events(who="probe", **match):
    return [e for e in log_lines(who, "event") if all(e.get(k) == v for k, v in match.items())]


def body(c):
    section("A  the folder")
    readme = os.path.join(SCRIPTS, "README.md")
    check("A1 README written", os.path.exists(readme) and "control.events.wait" in open(readme).read())
    lst = c.send("custom_script.list")
    s = scripts(c)
    check("A2 enabled (OBJEKAT_CUSTOM_SCRIPTS_DIR set)", lst["enabled"])
    check("A3 the three scripts listed, all off", sorted(s) == ["crasher", "probe", "serialprobe"]
          and all(x["status"] == "off" and not x["running"] for x in s.values()), s)
    check("A4 declared controls", s["probe"]["declared_controls"] == ["volume", "pan"]
          and s["probe"]["controls"] == {"volume": None, "pan": None}, s["probe"])
    ext = c.send("extension.list")["scripts"]
    check("A5 not among the extensions", ext == [], ext)
    check("A6 the old command names still answer", c.send("script.list")["scripts"] == [])

    section("B  on, nothing bound")
    st = c.send("custom_script.set_enabled", {"script": "probe", "enabled": True})
    time.sleep(0.5)
    check("B1 waits for an input, not launched", st["status"] == "waiting" and not scripts(c)["probe"]["running"]
          and scripts(c)["probe"]["launches"] == 0, st)

    dev = device(c)
    clip = add_clip(c)
    c.send("transport.seek", {"seconds": 0.1})
    v0 = volume(c, clip)
    add(c, src_cc(dev, 20), t_param(clip, "volume"), takeover="jump")
    add(c, src_cc(dev, 33), t_param(clip, "pan"), takeover="jump")

    section("C  learn a named control")
    c.send("project.save_as", {"path": os.path.join(WORK, "learn.objekat")})
    r = c.send("custom_script.learn", {"script": "probe", "control": "volume"})
    check("C1 learning", r["learning"] == {"script": "probe", "control": "volume"}, r)
    check("C2 everything consumed while learning", filt(c)["learning"] is True, filt(c))
    send_cc(c, 20, 64)
    settle(c)
    s = wait_for(lambda: scripts(c)["probe"]["controls"]["volume"] and scripts(c))
    bound = s and s["probe"]["controls"]["volume"]
    check("C3 bound to CC 20 of the device", bound and bound["type"] == "midiCC" and bound["number"] == 20
          and bound["channel"] == 1, bound)
    check("C4 learning over", c.send("custom_script.list")["learning"] is None)
    check("C5 the project is modified", c.send("app.info").get("dirty") is True, c.send("app.info").get("dirty"))
    s = wait_for(lambda: scripts(c)["probe"]["running"] and scripts(c))
    check("C6 its input is there: launched", s and s["probe"]["status"] == "running"
          and s["probe"]["inputs"] == ["OBJ Virtual MIDI"], s and s["probe"])
    check("C7 the learnt message drove nothing", volume(c, clip) == v0)

    section("D  the named control")
    wait_for(lambda: log_lines("probe", "start"))
    consumed0 = filt(c)["consumed"]
    send_cc(c, 20, 100)
    send_cc(c, 20, 127)
    settle(c)
    got = wait_for(lambda: events(control="volume", raw=127))
    check("D1 consumed by the filter", filt(c)["consumed"] >= consumed0 + 2, filt(c))
    check("D2 delivered with its name and value 1", got and abs(got[0]["value"] - 1) < 1e-6 and got[0]["type"] == "value",
          log_lines("probe")[-4:])
    check("D3 the user's mapping on it did nothing", volume(c, clip) == v0, (v0, volume(c, clip)))
    sent = wait_for(lambda: log_lines("probe", "sent"))
    check("D4 control.send answered", sent and "delivered" in (sent[-1]["result"] or {}), sent)

    section("E  a whole device")
    c.send("custom_script.set_devices", {"script": "probe", "devices": ["OBJ Virtual MIDI"]})
    pan0 = c.send("object.get", {"id": clip})["pan"]
    send_cc(c, 33, 10)
    send_cc(c, 33, 120)
    settle(c)
    got = wait_for(lambda: events(control=None, raw=120))
    check("E1 an unbound CC of the device goes to the script, control null", got and got[0]["source"]["number"] == 33, got)
    check("E2 the mapping on it set aside", c.send("object.get", {"id": clip})["pan"] == pan0)
    c.send("custom_script.set_devices", {"script": "probe", "devices": []})
    send_cc(c, 33, 10)
    send_cc(c, 33, 127)
    settle(c)
    check("E3 unbound again: the mapping works", wait_for(lambda: c.send("object.get", {"id": clip})["pan"] != pan0, 3))

    section("F  OSC")
    port, reply = free_port(), free_port()
    rx = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    rx.bind(("127.0.0.1", reply))
    rx.settimeout(0.2)
    tx = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    c.send("osc.settings", {"enabled": True, "listen_port": port, "reply_port": reply})
    wait_for(lambda: c.send("osc.status")["ready"])
    c.send("custom_script.set_osc", {"script": "probe", "prefixes": ["/tw/*"]})
    tx.sendto(osc("/tw/3", 0.5), ("127.0.0.1", port))
    got = wait_for(lambda: events(control=None, value=0.5))
    check("F1 an address under the prefix: delivered raw",
          got and got[0]["source"] == {"type": "osc", "address": "/tw/3"}, log_lines("probe")[-3:])
    tx.sendto(osc("/other", 0.5), ("127.0.0.1", port))
    time.sleep(0.4)
    check("F2 another address is not", not [e for e in events() if (e.get("source") or {}).get("address") == "/other"])
    check("F3 refused: an address without /", refused(c, "custom_script.set_osc", script="probe", prefixes=["x"]) == "bad_params")
    c.send("custom_script.bind", {"script": "probe", "control": "pan", "source": {"type": "osc", "address": "/pan"}})
    tx.sendto(osc("/pan", 0.75), ("127.0.0.1", port))
    got = wait_for(lambda: events(control="pan"))
    check("F4 an OSC named control", got and abs(got[0]["value"] - 0.75) < 1e-6, got)
    back = None
    end = time.time() + 3
    while time.time() < end and back is None:
        try:
            data, _ = rx.recvfrom(4096)
            a, args = osc_parse(data)
            if a == "/pan":
                back = args
        except socket.timeout:
            pass
    check("F5 control.send goes back to the OSC address", back and abs(back[0] - 0.25) < 1e-6, back)
    check("F6 a key is refused as a binding", refused(c, "custom_script.bind", script="probe", control="x",
                                                       source={"type": "key", "keyCode": 98}) == "bad_params")

    section("G  inputs come and go")
    launches = scripts(c)["probe"]["launches"]
    c.send("midi.virtual.plug", {"device": "OBJ Virtual MIDI", "connected": False})
    got = wait_for(lambda: events(type="device", device="OBJ Virtual MIDI", present=False))
    check("G1 the device went: told, not stopped (OSC is still there)", got and scripts(c)["probe"]["running"]
          and scripts(c)["probe"]["inputs"] == ["OSC"], scripts(c)["probe"])
    c.send("osc.settings", {"enabled": False})
    s = wait_for(lambda: not scripts(c)["probe"]["running"] and scripts(c))
    check("G2 the last input went: stopped", s and s["probe"]["status"] == "waiting", s and s["probe"])
    check("G3 it got SIGTERM", wait_for(lambda: log_lines("probe", "term")))
    c.send("midi.virtual.plug", {"device": "OBJ Virtual MIDI", "connected": True})
    s = wait_for(lambda: scripts(c)["probe"]["running"] and scripts(c))
    check("G4 one came back: relaunched", s and s["probe"]["launches"] == launches + 1, s and s["probe"])

    section("H  saved with the project")
    path = os.path.join(WORK, "p.objekat")
    c.send("project.save_as", {"path": path})
    with open(path) as f:
        doc = json.load(f)
    cs = doc.get("customScripts", {}).get("probe", {})
    check("H1 format 56, the binding saved", doc.get("version") == 56 and cs.get("enabled") is True
          and cs.get("controls", {}).get("volume", {}).get("number") == 20
          and cs.get("controls", {}).get("pan", {}).get("address") == "/pan" and cs.get("oscPrefixes") == ["/tw/*"], cs)
    c.send("project.new")
    s = wait_for(lambda: not scripts(c)["probe"]["running"] and scripts(c))
    check("H2 a new project: stopped, off", s and s["probe"]["status"] == "off" and s["probe"]["controls"]["volume"] is None,
          s and s["probe"])
    c.send("project.open", {"path": path})
    s = wait_for(lambda: scripts(c)["probe"]["running"] and scripts(c))
    check("H3 reopened: running again", s and s["probe"]["enabled"], s and s["probe"])

    section("I  off / on")
    launches = scripts(c)["probe"]["launches"]
    c.send("custom_script.set_enabled", {"script": "probe", "enabled": False})
    s = wait_for(lambda: not scripts(c)["probe"]["running"] and scripts(c))
    check("I1 off: stopped", s and s["probe"]["status"] == "off")
    c.send("custom_script.set_enabled", {"script": "probe", "enabled": True})
    s = wait_for(lambda: scripts(c)["probe"]["running"] and scripts(c))
    check("I2 on: relaunched", s and s["probe"]["launches"] == launches + 1, s and s["probe"])

    section("J  a script that dies")
    c.send("custom_script.set_devices", {"script": "crasher", "devices": ["OBJ Virtual MIDI"]})
    c.send("custom_script.set_enabled", {"script": "crasher", "enabled": True})
    s = wait_for(lambda: (lambda x: x if x["failures"] >= 1 and not x["running"] else None)(scripts(c)["crasher"]))
    check("J1 its failure counted", s and s["last_exit"] == 3 and s["status"] == "crashed", s)
    time.sleep(1.0)
    s2 = scripts(c)["crasher"]
    check("J2 not relaunched", s and s2["launches"] == s["launches"], s2)
    dialogs = json.dumps(c.send("app.dialogs"))
    check("J3 reported with its output", "boom" in dialogs, dialogs[-300:])
    c.send("custom_script.set_enabled", {"script": "crasher", "enabled": False})
    c.send("custom_script.set_enabled", {"script": "crasher", "enabled": True})
    s3 = wait_for(lambda: scripts(c)["crasher"]["launches"] > s2["launches"] and scripts(c)["crasher"])
    check("J4 off and on: relaunched", s3, scripts(c)["crasher"])
    c.send("custom_script.set_enabled", {"script": "crasher", "enabled": False})

    section("K  serial")
    master, slave = os.openpty()
    link = os.path.join(SERIAL, "cu.usbmodemTEST1")
    os.symlink(os.ttyname(slave), link)
    time.sleep(1.5)
    check("K1 the port alone does not launch a script that is off", not scripts(c)["serialprobe"]["running"])
    c.send("custom_script.set_enabled", {"script": "serialprobe", "enabled": True})
    start = wait_for(lambda: log_lines("serialprobe", "start"), 5)
    check("K2 on, port there: launched with its path", start and start[0]["port"] == link, start)
    os.write(master, b"knob 0.42\n")
    got = wait_for(lambda: log_lines("serialprobe", "read"))
    check("K3 it reads its own format", got and got[0]["text"] == "knob 0.42", got)
    os.remove(link)
    check("K4 the port went: stopped", wait_for(lambda: not scripts(c)["serialprobe"]["running"], 4))

    section("L  new script, log")
    r = c.send("custom_script.new", {"name": "Mon script"})
    folder = os.path.join(SCRIPTS, r["folder"])
    exe = os.path.join(folder, "script.py")
    check("L1 a folder from the template", os.path.exists(os.path.join(folder, "manifest.json"))
          and os.access(exe, os.X_OK), r)
    try:
        py_compile.compile(exe, doraise=True)
        ok = True
    except Exception as e:  # noqa: BLE001
        ok = e
    check("L2 the template compiles", ok is True, ok)
    s = scripts(c)
    check("L3 listed, off, with the template's controls", r["folder"] in s and s[r["folder"]]["status"] == "off"
          and s[r["folder"]]["declared_controls"] == ["knob", "button"], s.get(r["folder"]))
    log = c.send("custom_script.log", {"script": "probe"})["lines"]
    check("L4 the log keeps what the probe printed", "probe started" in log and any("launched" in l for l in log), log[-5:])
    log = c.send("custom_script.log", {"script": "crasher"})["lines"]
    check("L5 and the crasher's stdout and stderr", "crasher says hello" in log and any("boom" in l for l in log), log)


def section_m(c):
    section("M  a script's knob burst is ONE undo point")
    clip = add_clip(c, lane=5)
    with open(LOG + ".target", "w") as f:
        f.write(clip)
    c.send("custom_script.set_devices", {"script": "probe", "devices": ["OBJ Virtual MIDI"]})
    wait_for(lambda: scripts(c)["probe"]["running"])
    depth0 = c.send("perf.census")["undo_depth"]
    n0 = len(log_lines("probe", "gain"))
    for v in (10, 30, 50, 70, 90):
        send_cc(c, 41, v)
        time.sleep(0.05)
    settle(c)
    wait_for(lambda: len(log_lines("probe", "gain")) >= n0 + 5)
    gains = log_lines("probe", "gain")[n0:]
    check("M1 the five writes went through", len(gains) == 5 and all(g["ok"] for g in gains), gains)
    v = c.send("object.get", {"id": clip})["volume_db"]
    check("M2 the last value is the one kept", abs(v - round(-40 * 90 / 127, 1)) < 0.05, v)
    depth1 = c.send("perf.census")["undo_depth"]
    check("M3 one undo point for the burst", depth1 == depth0 + 1, (depth0, depth1))
    c.send("edit.undo")
    check("M4 one ⌘Z gives the volume back", abs(c.send("object.get", {"id": clip})["volume_db"]) < 0.05,
          c.send("object.get", {"id": clip})["volume_db"])
    time.sleep(0.7)                                   # a pause: the next turn is a new gesture
    send_cc(c, 41, 20)
    settle(c)
    wait_for(lambda: len(log_lines("probe", "gain")) >= n0 + 6)
    time.sleep(0.6)
    send_cc(c, 41, 40)
    settle(c)
    wait_for(lambda: len(log_lines("probe", "gain")) >= n0 + 7)
    depth2 = c.send("perf.census")["undo_depth"]
    check("M5 after a pause, a new point each", depth2 == depth0 + 2, (depth0, depth2))
    c.send("object.set_gain", {"ids": [clip], "db": -3})
    check("M6 the test's own connection is not coalesced", c.send("perf.census")["undo_depth"] == depth0 + 3)
    c.send("custom_script.set_devices", {"script": "probe", "devices": []})


STUBBORN = r"""#!/usr/bin/env python3
import json, os, signal, subprocess, sys, time
signal.signal(signal.SIGTERM, signal.SIG_IGN)            # deaf to SIGTERM: only the guardian's SIGKILL ends it
child = subprocess.Popen(["/bin/sleep", "300"])          # a grandchild, in the same process group
with open(os.environ["TEST_LOG"], "a") as f:
    f.write(json.dumps({"who": WHO, "what": "start", "pid": os.getpid(), "child": child.pid}) + "\n")
while True:                                              # busy elsewhere: never reads its socket
    time.sleep(0.2)
"""


def section_n():
    """Its own app, killed with -9 at the end: nothing it launched may survive."""
    section("N  the app killed (-9): nothing it launched survives")
    work = tempfile.mkdtemp(prefix="objk-reaper-")
    sdir, edir = os.path.join(work, "Custom Scripts"), os.path.join(work, "Extensions")
    nlog = os.path.join(work, "n.log")
    for d, name, who in ((sdir, "stubborn", "script"), (edir, "busy", "extension")):
        f = os.path.join(d, name)
        os.makedirs(f)
        manifest = {"name": name, "executable": name + ".py"}
        if who == "extension":
            manifest["menu"] = [{"title": "Busy"}]
        with open(os.path.join(f, "manifest.json"), "w") as m:
            json.dump(manifest, m)
        exe = os.path.join(f, name + ".py")
        with open(exe, "w") as m:
            m.write(STUBBORN.replace("WHO", repr(who)))
        os.chmod(exe, 0o755)
    sock = "/tmp/objk-reaper-%d.sock" % os.getpid()
    if os.path.exists(sock):
        os.remove(sock)
    proc = subprocess.Popen([BIN, "--headless", "--api", "--no-recent", "--language=en", "--virtual-audio",
                             "--virtual-midi", "--socket=" + sock], stdout=subprocess.DEVNULL,
                            stderr=open(os.path.join(work, "app.err"), "w"),
                            env=dict(os.environ, OBJ_SKIP_REAL_CARD="1", OBJEKAT_CUSTOM_SCRIPTS_DIR=sdir,
                                     OBJEKAT_EXTENSIONS_DIR=edir, OBJEKAT_SERIAL_DIR=os.path.join(work, "serial"),
                                     TEST_LOG=nlog))
    pids = []
    try:
        for _ in range(160):
            if os.path.exists(sock):
                break
            time.sleep(0.25)
        with ObjekatClient(sock) as c:
            c.send("app.set_dialog_policy", {"policy": "assume_yes"})
            c.send("project.new")
            c.send("custom_script.set_enabled", {"script": "stubborn", "enabled": True})
            c.send("custom_script.set_devices", {"script": "stubborn", "devices": ["OBJ Virtual MIDI"]})
            c.send("extension.run", {"script": "busy"})

            def started():
                try:
                    return [json.loads(l) for l in open(nlog)]
                except OSError:
                    return []
            wait_for(lambda: len(started()) >= 2)
            lines = started()
            check("N1 the custom script and the extension both run", sorted(l["who"] for l in lines) ==
                  ["extension", "script"], lines)
            for l in lines:
                pids += [l["pid"], l["child"]]
        guardian = subprocess.run(["pgrep", "-P", str(proc.pid), "sh"], capture_output=True, text=True).stdout.split()
        check("N2 a guardian runs beside them", len(guardian) == 1, guardian)
        os.kill(proc.pid, 9)
        proc.wait(timeout=5)
        t0 = time.time()
        def alive():
            return [p for p in pids if subprocess.run(["kill", "-0", str(p)], capture_output=True).returncode == 0]
        while alive() and time.time() - t0 < 6:
            time.sleep(0.2)
        left = alive()
        check("N3 all dead within 6 s of the kill, grandchildren included", not left and len(pids) == 4,
              (pids, left, round(time.time() - t0, 1)))
        check("N4 the guardian is gone too", not any(subprocess.run(["kill", "-0", g], capture_output=True)
                                                    .returncode == 0 for g in guardian), guardian)
    finally:
        if proc.poll() is None:
            proc.kill()
        for p in pids:                                   # whatever the result, the test leaves nothing behind
            try:
                os.kill(p, 9)
            except OSError:
                pass
        if os.path.exists(sock):
            os.remove(sock)


def main():
    sock = "/tmp/objk-custom-%d.sock" % os.getpid()
    if os.path.exists(sock):
        os.remove(sock)
    proc = subprocess.Popen([BIN, "--headless", "--api", "--no-recent", "--language=en", "--virtual-audio",
                             "--virtual-midi", "--socket=" + sock], stdout=subprocess.DEVNULL,
                            stderr=open(os.path.join(WORK, "app.err"), "w"),
                            env=dict(os.environ, OBJ_SKIP_REAL_CARD="1", OBJEKAT_CUSTOM_SCRIPTS_DIR=SCRIPTS,
                                     OBJEKAT_EXTENSIONS_DIR=EXTENSIONS, OBJEKAT_SERIAL_DIR=SERIAL, TEST_LOG=LOG))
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
            section_m(c)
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
    alive = subprocess.run(["pgrep", "-f", WORK], capture_output=True, text=True).stdout.split()
    check("Z  every script ends with the app", not alive, alive)
    for p in alive:                                      # never leave an orphan behind (incident 2026-12-11)
        subprocess.run(["kill", "-9", p])
    try:
        section_n()
    except Exception as e:  # noqa: BLE001
        import traceback
        traceback.print_exc()
        FAILS.append("exception: %r" % (e,))
    print("\n%d/%d passed" % (TOTAL[0] - len(FAILS), TOTAL[0]))
    if FAILS:
        print("FAILURES:")
        for f in FAILS:
            print(" - " + f)
        sys.exit(1)


main()
