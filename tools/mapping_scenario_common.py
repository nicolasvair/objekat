# -*- coding: utf-8 -*-
"""What the `scenario_mapping_*.py` of increment 3 (docs/plan_midi_mapping.md) have in common: boot a headless
OBJEKAT with a virtual audio card and a virtual MIDI device, speak to it, assert, and tear it down. Not a scenario.

Headless only (no window, never the foreground): `--headless --virtual-audio --virtual-midi`.
"""

import os, subprocess, sys, tempfile, time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient, ObjekatError

BIP = os.path.join(HERE, "fixtures", "bip.wav")
FAILS = []
TOTAL = [0]


def usage(doc):
    if len(sys.argv) != 2:
        print(doc)
        sys.exit(2)
    binary = os.path.join(sys.argv[1], "Contents", "MacOS", "objekat")
    if not os.path.exists(binary):
        print("not an app bundle: %s" % sys.argv[1])
        sys.exit(2)
    return binary


def section(title):
    print("\n── %s " % title + "─" * max(4, 74 - len(title)))


def check(label, ok, detail=""):
    TOTAL[0] += 1
    print(("  ok   " if ok else "  FAIL ") + label + ("" if ok else "   " + str(detail)))
    if not ok:
        FAILS.append(label)


def near(a, b, tol=0.15):
    return a is not None and abs(a - b) <= tol


def refused(c, cmd, **params):
    try:
        c.send(cmd, params or None)
        return None
    except ObjekatError as e:
        return e.code


def run(binary, tag, body):
    """Boots the app, calls `body(client)`, tears down, prints the verdict and exits with it."""
    sock = "/tmp/objk-%s-%d.sock" % (tag, os.getpid())
    if os.path.exists(sock):
        os.remove(sock)
    tmp = tempfile.mkdtemp(prefix="objk-%s-" % tag)
    proc = subprocess.Popen([binary, "--headless", "--api", "--no-recent", "--language=en", "--virtual-audio",
                             "--virtual-midi", "--socket=" + sock], stdout=subprocess.DEVNULL,
                            stderr=open(os.path.join(tmp, "app.err"), "w"),
                            env=dict(os.environ, OBJ_SKIP_REAL_CARD="1"))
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
    except Exception as e:  # noqa: BLE001 — a scenario that raises has failed, loudly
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
    print("\n%d/%d passed" % (TOTAL[0] - len(FAILS), TOTAL[0]))
    if FAILS:
        print("FAILURES:")
        for f in FAILS:
            print(" - " + f)
        sys.exit(1)
    sys.exit(0)


# ── sources and targets ------------------------------------------------------------------------------------------

def device(c):
    return c.send("midi.virtual.status")["device_id"]


def src_cc(dev, n, ch=1):
    return {"type": "midiCC", "device": {"id": dev, "name": "OBJ Virtual MIDI"}, "channel": ch, "number": n}


def src_note(dev, n, ch=1):
    return {"type": "midiNote", "device": {"id": dev, "name": "OBJ Virtual MIDI"}, "channel": ch, "note": n}


def src_key(code, mods=None):
    d = {"type": "key", "keyCode": code}
    if mods:
        d["modifiers"] = mods
    return d


def t_param(obj, param):
    return {"type": "param", "object_id": obj, "param": param}


def t_mute(obj):
    return {"type": "objectSwitch", "object_id": obj, "kind": "mute"}


def t_stem_plugin(stem, plugin, param_id):
    return {"type": "stemPlugin", "stem_id": stem, "plugin_key": plugin, "param_id": param_id}


def t_action(name):
    return {"type": "action", "action": name}


def add(c, source, target, **kw):
    return c.send("mapping.add", dict({"source": source, "target": target}, **kw))["mapping"]["id"]


# ── events and what they did ------------------------------------------------------------------------------------

def tail(c, n=512, clear=False):
    return c.send("mapping.events.tail", {"n": n, "clear": clear})["events"]


def inject(c, source, **payload):
    """Injects one event and answers the OUTCOMES it came to (a list, empty when it wrote nothing)."""
    c.send("mapping.inject", dict({"source": source}, **payload))
    ev = tail(c, 1)
    return ev[-1].get("outcomes", []) if ev else []


def cc(c, dev, n, v, ch=1):
    return inject(c, src_cc(dev, n, ch), value=v)


def press(c, source):
    return inject(c, source, press=True)


def release(c, source):
    return inject(c, source, release=True)


def reset(c):
    """Forgets the router's memory (knobs' positions, edges) and zeroes its counters."""
    return c.send("mapping.state", {"reset": True})


def state(c, **kw):
    return c.send("mapping.state", kw or None)


def mstate(c, mapping_id):
    return next(m for m in state(c)["mappings"] if m["id"] == mapping_id)


def router(c):
    return state(c)["router"]


def outcome_for(outcomes, mapping_id):
    return next((o for o in outcomes if o["mapping_id"] == mapping_id), None)


# ── the project ------------------------------------------------------------------------------------------------

def obj(c, oid):
    return c.send("object.get", {"id": oid})


def volume(c, oid):
    return obj(c, oid)["volume_db"]


def add_clip(c, lane=0, start=0.0):
    return c.send("object.add", {"path": BIP, "lane": lane, "start": start})["id"]


def seek(c, t):
    c.send("transport.seek", {"seconds": t})
