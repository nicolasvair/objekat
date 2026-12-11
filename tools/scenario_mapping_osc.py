#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""OSC and serial (external control, step 4). Headless, `--virtual-midi`, real UDP on 127.0.0.1, a pseudo-terminal for the
serial port. A plugins folder and a serial folder of the test's own (OBJEKAT_PLUGINS_DIR, OBJEKAT_SERIAL_DIR).

  A  OSC off by default; on: the helper process runs and binds the port
  B  a message received: value, sender, on the bus as an `osc` event; an int > 1 read as 0…127; a bundle opened
  C  a mapping on an address drives its target; the learning makes one from an OSC message
  D  feedback: the target's value goes back to the sender on the reply port
  E  osc.send to a named host / port
  F  a malformed packet does not stop anything; a killed helper is relaunched; a taken port is reported, not looped on
  G  saved with the project (format 46), a new project is off, the reopened one listens again
  H  a controller script claims an OSC address: delivered to it, the mapping on it set aside
  I  a serial script: launched when its port appears (OBJEKAT_SERIAL_PORT), speaks its own format both ways, stopped
     when the port goes, relaunched when it comes back

usage: scenario_mapping_osc.py /path/to/objekat.app
"""

import json, os, socket, stat, struct, subprocess, sys, tempfile, time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from mapping_scenario_common import (usage, section, check, refused, add, src_cc, t_param, add_clip, volume, FAILS, TOTAL)
from objekat_cli import ObjekatClient

BIN = usage(__doc__)
WORK = tempfile.mkdtemp(prefix="objk-osc-")
PLUGINS = os.path.join(WORK, "Plugins")
SERIAL = os.path.join(WORK, "serial")
os.makedirs(SERIAL)
LOG = os.path.join(WORK, "scripts.log")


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


# ── scripts ---------------------------------------------------------------------------------------------------------

CLIENT = r'''
import json, os, signal, socket, sys
LOG = os.environ["TEST_LOG"]
def log(**kw):
    with open(LOG, "a") as f: f.write(json.dumps(kw) + "\n")
signal.signal(signal.SIGTERM, lambda *_: (log(who=WHO, what="term"), sys.exit(0)))
s = socket.socket(socket.AF_UNIX); s.connect(os.environ["OBJEKAT_SOCKET"]); buf = b""; n = 0
def send(cmd, p):
    global buf, n
    n += 1; s.sendall((json.dumps({"id": n, "cmd": cmd, "params": p}) + "\n").encode())
    while b"\n" not in buf:
        chunk = s.recv(65536)
        if not chunk: sys.exit(0)
        buf += chunk
    line, buf = buf.split(b"\n", 1); return json.loads(line)
'''

OSC_PROBE = "#!/usr/bin/env python3\nWHO = 'osc'\n" + CLIENT + r'''
tok = os.environ["OBJEKAT_SCRIPT_TOKEN"]
r = send("control.claim", {"token": tok, "sources": [{"type": "osc", "address": "/claimed"}]})
log(who=WHO, what="claimed", ok=r["ok"])
since = 0
while True:
    r = send("control.events.wait", {"token": tok, "since": since, "timeout_ms": 300})
    if not r["ok"]: sys.exit(1)
    since = r["result"]["last"]
    for e in r["result"]["events"]:
        log(who=WHO, what="event", source=e["source"], value=e.get("value"))
'''

SERIAL_PROBE = "#!/usr/bin/env python3\nWHO = 'serial'\n" + CLIENT + r'''
import termios, tty
port = os.environ["OBJEKAT_SERIAL_PORT"]
fd = os.open(port, os.O_RDWR | os.O_NOCTTY)
tty.setraw(fd)
log(who=WHO, what="start", port=port, controller=os.environ.get("OBJEKAT_CONTROLLER"))
line = b""
while True:
    ch = os.read(fd, 1)
    if not ch: break
    if ch != b"\n": line += ch; continue
    name, value = line.decode().split()
    line = b""
    log(who=WHO, what="read", name=name, value=float(value))
    os.write(fd, ("ack %s %s\n" % (name, value)).encode())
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


plugin("oscprobe", {"name": "OSC probe", "executable": "probe.py", "controller": "OBJ Virtual MIDI"}, OSC_PROBE)
plugin("serialprobe", {"name": "Serial probe", "executable": "probe.py", "serial": "usbmodem"}, SERIAL_PROBE)


def log_lines(who=None):
    if not os.path.exists(LOG):
        return []
    with open(LOG) as f:
        out = [json.loads(l) for l in f if l.strip()]
    return [l for l in out if who is None or l["who"] == who]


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

    section("H  a controller script claims an OSC address")
    c.send("osc.settings", {"enabled": True, "listen_port": port, "reply_port": reply_port})
    wait_for(lambda: status()["ready"])
    clip = add_clip(c)
    c.send("transport.seek", {"seconds": 0.1})
    v0 = volume(c, clip)
    add(c, {"type": "osc", "address": "/claimed"}, t_param(clip, "volume"), takeover="jump")
    check("H1 the script claimed it", wait_for(lambda: [l for l in log_lines("osc") if l["what"] == "claimed"]))
    emit(osc("/claimed", 0.2)); emit(osc("/claimed", 0.8))
    got = wait_for(lambda: len([l for l in log_lines("osc") if l["what"] == "event"]) >= 2
                   and [l for l in log_lines("osc") if l["what"] == "event"])
    check("H2 delivered to the script", got and got[-1]["source"] == {"type": "osc", "address": "/claimed"}
          and abs(got[-1]["value"] - 0.8) < 1e-4, got)
    check("H3 the mapping on it did nothing", volume(c, clip) == v0, volume(c, clip))

    section("I  a serial script")
    master, slave = os.openpty()
    link = os.path.join(SERIAL, "cu.usbmodemTEST1")
    os.symlink(os.ttyname(slave), link)
    start = wait_for(lambda: [l for l in log_lines("serial") if l["what"] == "start"], 5)
    check("I1 launched when the port appears, with its path", start and start[0]["port"] == link
          and start[0]["controller"] == "cu.usbmodemTEST1", start)
    os.write(master, b"knob 0.42\n")
    got = wait_for(lambda: [l for l in log_lines("serial") if l["what"] == "read"])
    check("I2 the script reads its own format", got and got[0]["name"] == "knob" and abs(got[0]["value"] - 0.42) < 1e-6, got)
    buf = b""
    end = time.time() + 3
    os.set_blocking(master, False)
    while time.time() < end and b"\n" not in buf:
        try:
            buf += os.read(master, 100)
        except BlockingIOError:
            time.sleep(0.05)
    check("I3 and writes back", buf.startswith(b"ack knob 0.42"), buf)
    os.remove(link)
    st = wait_for(lambda: not {s["folder"]: s for s in c.send("controller.scripts")["scripts"]}["serialprobe"]["running"]
                  and c.send("controller.scripts"), 4)
    check("I4 stopped when the port goes", st, st)
    os.symlink(os.ttyname(slave), link)
    st = wait_for(lambda: (lambda s: s if s["running"] and s["launches"] == 2 else None)(
        {s["folder"]: s for s in c.send("controller.scripts")["scripts"]}["serialprobe"]), 4)
    check("I5 relaunched when it comes back", st, st)
    sl = c.send("script.list")["scripts"]
    check("I6 no menu entry", [s["entries"] for s in sl if s["name"] == "serialprobe"] == [[]], sl)


def main():
    sock = "/tmp/objk-osc-%d.sock" % os.getpid()
    if os.path.exists(sock):
        os.remove(sock)
    proc = subprocess.Popen([BIN, "--headless", "--api", "--no-recent", "--language=en", "--virtual-audio",
                             "--virtual-midi", "--socket=" + sock], stdout=subprocess.DEVNULL,
                            stderr=open(os.path.join(WORK, "app.err"), "w"),
                            env=dict(os.environ, OBJ_SKIP_REAL_CARD="1", OBJEKAT_PLUGINS_DIR=PLUGINS,
                                     OBJEKAT_SERIAL_DIR=SERIAL, TEST_LOG=LOG))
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
    alive += subprocess.run(["pgrep", "-f", PLUGINS], capture_output=True, text=True).stdout.split()
    check("Z  the helper and the scripts end with the app", not alive, alive)
    print("\n%d/%d passed" % (TOTAL[0] - len(FAILS), TOTAL[0]))
    if FAILS:
        print("FAILURES:")
        for f in FAILS:
            print(" - " + f)
        sys.exit(1)


main()
