#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""The input groups (E-MID-07): several inputs taken together, through `input.group.*` and `rec.drop {input_group}`.

  A  making one: at least two inputs, a copy of their names, pairs and effects, the inputs still in the list, one undo point
  B  independence: names and pairs of the group and of the list do not follow each other; one pair per input in each place
  C  hearing: nothing by default; each input through its own effects then the group's; levels; MIDI through its instrument
  D  the file: names, pairs, groups and effects come back, neither the listening nor the levels
  E  on the timeline: a group of the same name with the group's effects, one zone per input with the input's own; the
     group's [ o ] arms them all; one take per input, taken before any effect; one undo step
  F  an input of a group dropped alone; a drop onto an existing group refused
  G  ungrouping, undo, a new project

    ./scenario_input_groups.py /path/to/objekat.app

Exit: 0 if every assertion passes, 1 otherwise, 2 on bad usage.
"""

import json, math, os, struct, subprocess, sys, tempfile, time, traceback

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient, ObjekatError

if len(sys.argv) < 2:
    print(__doc__)
    sys.exit(2)
BIN = os.path.join(sys.argv[1], "Contents", "MacOS", "objekat")
if not os.path.exists(BIN):
    print("not an app bundle: %s" % sys.argv[1])
    sys.exit(2)

WORK = tempfile.mkdtemp(prefix="objk-ingr-")
LPF = {"identifier": "aufx,lpas,appl"}
FAILS, TOTAL = [], [0]


def check(label, ok, detail=""):
    TOTAL[0] += 1
    if ok:
        print("ok    " + label)
    else:
        FAILS.append(label)
        print("FAIL  %s  %s" % (label, detail))


def read_wav_float(path):
    raw = open(path, "rb").read()
    pos, ch, data = 12, 1, b""
    while pos + 8 <= len(raw):
        cid, size = raw[pos:pos + 4], struct.unpack("<I", raw[pos + 4:pos + 8])[0]
        body = raw[pos + 8:pos + 8 + size]
        if cid == b"fmt ":
            ch = struct.unpack("<H", body[2:4])[0]
        elif cid == b"data":
            data = body
        pos += 8 + size + (size & 1)
    x = struct.unpack("<%df" % (len(data) // 4), data[:len(data) // 4 * 4])
    return [x[i::ch] for i in range(ch)]


def rms(x):
    return math.sqrt(sum(v * v for v in x) / max(1, len(x)))


def run(c):
    def refused(cmd, **params):
        try:
            c.send(cmd, params)
            return None
        except ObjekatError as e:
            return e.code

    def groups():
        return c.send("input.group.list")["groups"]

    def rows():
        return [(r["first"], r["count"], r["name"]) for r in c.send("input.list")["record_inputs"]]

    def members(g):
        return [(i.get("first"), i.get("count"), i["name"]) for i in g["inputs"]]

    def depth():
        return c.send("perf.census")["undo_depth"]

    def level():
        main = c.send("stem.list")["main"]
        time.sleep(0.5)
        c.send("stem.level", {"id": main})
        time.sleep(0.5)
        return c.send("stem.level", {"id": main})["level"]

    def plugins(host):
        return c.send("plugin.list", {"host": host})["plugins"]

    def dark(pid):
        """A lowpass closed down: what goes through it is well under what does not."""
        for _ in range(60):
            try:
                if c.send("debug.plugin_buses", {"plugin": pid}).get("loaded", True) is not False:
                    break
            except ObjekatError:
                pass
            time.sleep(0.25)
        k = next(p["index"] for p in c.send("plugin.get_params", {"plugin": pid})["params"] if any(w in p["name"].lower() for w in ("cutoff", "coupure")))
        c.send("plugin.set_param", {"plugin": pid, "index": k, "value": 0.003})

    path = os.path.join(WORK, "p", "p.objekat.json")
    c.send("project.new")
    c.send("project.save_as", {"path": path})
    for ch in range(4):
        c.send("audio.virtual.set_input", {"channel": ch, "signal": "silence"})
    c.send("audio.virtual.set_input", {"channel": 0, "signal": "sine", "frequency": 440, "amplitude": 0.5})
    c.send("audio.virtual.set_input", {"channel": 2, "signal": "sine", "frequency": 440, "amplitude": 0.25})
    c.send("input.enable")

    print("\n-- A  making one")
    c.send("input.set_name", {"first": 0, "name": "Kick"})
    host = c.send("input.host", {"first": 0})["host_id"]
    c.send("plugin.add", {"host": host, **LPF})
    c.send("input.host", {"first": 0, "open": False})
    before = rows()
    check("A one input is not a group", refused("input.group.create", inputs=[{"first": 0}]) == "bad_params")
    check("A nor the same one twice", refused("input.group.create", inputs=[{"first": 0}, {"first": 0}]) == "bad_params")
    d0 = depth()
    r = c.send("input.group.create", {"inputs": [{"first": k} for k in range(4)], "name": "Drums"})
    gid, g = r["group"], r["groups"][0]
    check("A four inputs, in order, with their names", g["name"] == "Drums" and
          members(g) == [(0, 1, "Kick"), (1, 1, "In 2"), (2, 1, "In 3"), (3, 1, "In 4")], g)
    check("A the effects are copied: one, under another host", g["inputs"][0]["fx_count"] == 1
          and g["inputs"][0]["host_id"] not in (None, host), g["inputs"][0])
    check("A ... and another plugin id", plugins(g["inputs"][0]["host_id"])[0]["id"] != plugins(host)[0]["id"])
    check("A the inputs stay in the list", rows() == before, rows())
    check("A nothing is heard", not g["heard"] and not any(i["heard"] for i in g["inputs"]))
    check("A one undo point", depth() == d0 + 1, (d0, depth()))
    c.send("edit.undo", {})
    check("A undone: no group", groups() == [])
    c.send("edit.redo", {})
    check("A redone: the same", [x["id"] for x in groups()] == [gid])
    c.send("input.select", {"inputs": [{"first": 1}, {"first": 2}]})
    r = c.send("input.group.selected")
    check("A the selection of the list makes one (⌘G), with a name of its own", len(r["groups"]) == 2
          and members(r["groups"][1])[0][0] == 1 and r["groups"][1]["name"] == "Group 1", r["groups"][-1])
    c.send("edit.undo", {})

    print("\n-- B  independence")
    r = c.send("input.group.pair", {"group": gid, "first": 1})
    check("B 2-3 in the group, in the place of the two", [m[:2] for m in members(r["groups"][0])] == [(0, 1), (1, 2), (3, 1)], r)
    check("B the list is as it was", rows() == before, rows())
    c.send("input.pair", {"first": 0})
    check("B 1-2 in the list at the same time", [x[:2] for x in rows()] == [(0, 2), (2, 1), (3, 1)]
          and [m[:2] for m in members(groups()[0])] == [(0, 1), (1, 2), (3, 1)], (rows(), groups()[0]["inputs"]))
    check("B the pair shows both names", rows()[0][2] == "Kick + In 2", rows()[0])
    check("B 1-2 in the group is refused: 2 is in a pair", refused("input.group.pair", group=gid, first=0) == "invalid_state")
    r = c.send("input.group.rename", {"group": gid, "first": 0, "name": "Boom"})
    c.send("input.unpair", {"first": 0})
    check("B a name in the group is the group's", members(r["groups"][0])[0][2] == "Boom" and rows()[0][2] == "Kick", rows())
    r = c.send("input.group.unpair", {"group": gid, "first": 1})
    check("B unpaired in the group", [m[:2] for m in members(r["groups"][0])] == [(k, 1) for k in range(4)])
    r = c.send("input.group.rename", {"group": gid, "name": "Batterie"})
    check("B the group renamed", r["groups"][0]["name"] == "Batterie")

    print("\n-- C  hearing")
    ghost = c.send("input.group.host", {"group": gid, "open": False})["host_id"]
    check("C silent until it is asked for", level() < 0.05)
    r = c.send("input.group.monitor", {"group": gid, "first": 2, "on": True})
    check("C one input heard: it, not the group", [i["heard"] for i in r["groups"][0]["inputs"]] == [False, False, True, False]
          and not r["groups"][0]["heard"])
    check("C ... and the list's own is not", not any(x["monitored"] for x in c.send("input.list")["record_inputs"]))
    bare = level()
    check("C input 3 is heard (%.3f)" % bare, bare > 0.6, bare)
    c.send("input.group.set_monitor_gain", {"group": gid, "first": 2, "db": -20})
    low = level()
    check("C its level (%.3f < %.3f)" % (low, bare), 0.05 < low < bare - 0.2, (low, bare))
    c.send("input.group.set_monitor_gain", {"group": gid, "first": 2, "db": 0})
    c.send("input.group.set_monitor_gain", {"group": gid, "db": -20})
    glow = level()
    check("C the group's level does the same (%.3f ~ %.3f)" % (glow, low), abs(glow - low) < 0.05, (glow, low))
    c.send("input.group.set_monitor_gain", {"group": gid, "db": 0})
    gfx = c.send("plugin.add", {"host": ghost, **LPF})["plugin"]["id"]
    dark(gfx)
    through = level()
    check("C through the group's effects (%.3f < %.3f)" % (through, bare), through < bare - 0.15, (through, bare))
    # The list's input 3 is heard bare at the same time: nothing of the group's touches it.
    c.send("input.group.monitor", {"group": gid, "on": False})
    c.send("input.monitor", {"first": 2, "on": True})
    listed = level()
    check("C the list's input 3 does not go through the group (%.3f ~ %.3f)" % (listed, bare), abs(listed - bare) < 0.05, listed)
    c.send("input.monitor", {"first": 2, "on": False})
    r = c.send("input.group.monitor", {"group": gid, "on": True})
    check("C the group's speaker: all of them", r["groups"][0]["heard"] and all(i["heard"] for i in r["groups"][0]["inputs"]))
    c.send("input.group.monitor", {"group": gid, "on": False})
    check("C off: silence", level() < 0.05)

    c.send("input.list.midi_inputs")
    dev = c.send("midi.virtual.status")["device_id"]
    inst = next(p for p in c.send("plugin.list_available", {"instruments_only": True})["plugins"] if p["name"] == "DLSMusicDevice")
    r = c.send("input.group.create", {"inputs": [{"midi": dev}, {"first": 3}], "name": "Keys"})
    kid = r["group"]
    check("C a MIDI input with no instrument is refused", refused("input.group.monitor", group=kid, midi=dev, on=True) == "invalid_state")
    khost = c.send("input.group.host", {"group": kid, "midi": dev})["host_id"]
    c.send("instrument.set", {"id": khost, "identifier": inst["identifier"], "format": inst["format"]})
    row = c.send("input.group.monitor", {"group": kid, "midi": dev, "on": True})["groups"][1]["inputs"][0]
    check("C its instrument, heard", row["instrument"] == "DLSMusicDevice" and row["heard"], row)
    listed = next(d for d in c.send("input.list.midi_inputs")["midi_inputs"] if d["id"] == dev)
    check("C ... the list's MIDI input has none", listed["instrument"] is None and not listed["heard"], listed)
    time.sleep(2)
    c.send("midi.virtual.send", {"events": [{"kind": "on", "note": 60, "velocity": 120}]})
    note = level()
    c.send("midi.virtual.send", {"events": [{"kind": "off", "note": 60}]})
    check("C a note is heard through it (%.3f)" % note, note > 0.02, note)
    c.send("input.group.monitor", {"group": kid, "on": False})

    print("\n-- D  the file")
    c.send("input.group.pair", {"group": gid, "first": 1})
    c.send("input.group.monitor", {"group": gid, "on": True})
    c.send("project.save")
    doc = json.load(open(path))
    saved = doc["inputChains"]["groups"]
    check("D format 62, two groups", doc["version"] == 62 and [x["name"] for x in saved] == ["Batterie", "Keys"], saved)
    kept = [(x["name"], members(x), x["fx_count"], [i["fx_count"] for i in x["inputs"]], [i["instrument"] for i in x["inputs"]]) for x in groups()]
    c.send("project.new")
    check("D a new project has none", groups() == [])
    check("D ... and nothing is heard", level() < 0.05)
    c.send("project.open", {"path": path})
    back = [(x["name"], members(x), x["fx_count"], [i["fx_count"] for i in x["inputs"]], [i["instrument"] for i in x["inputs"]]) for x in groups()]
    check("D reopened: names, pairs, inputs, effects, instrument", back == kept, (back, kept))
    check("D ... silent", not any(i["heard"] for x in groups() for i in x["inputs"]) and level() < 0.05)
    c.send("input.group.unpair", {"group": gid, "first": 1})

    print("\n-- E  on the timeline")
    c.send("input.group.host", {"group": gid})
    d0 = depth()
    dry = c.send("rec.drop", {"input_group": gid, "lane": 0, "time": 0, "visible_secs": 20, "dry_run": True})
    check("E dry run: a new group, nothing changed", dry["outcome"] == "create" and dry["group"] is None and depth() == d0, dry)
    r = c.send("rec.drop", {"input_group": gid, "lane": 0, "time": 0, "visible_secs": 20})
    tid = r["group"]
    check("E dropped", r["applied"] and tid is not None, r)
    check("E one undo point", depth() == d0 + 1, (d0, depth()))
    objs = {o["id"]: o for o in c.send("object.list")["objects"]}
    zones = [z for z in c.send("rec.status")["zones"]]
    check("E a group of the same name", objs[tid].get("name") == "Batterie" or objs[tid].get("label") == "Batterie", objs[tid])
    check("E four zones, in the order of the inputs", len(zones) == 4
          and [z["input"]["first"] for z in sorted(zones, key=lambda z: z.get("lane", z["input"]["first"]))] == [0, 1, 2, 3], zones)
    by = {z["input"]["first"]: z["id"] for z in zones}
    check("E the input's effects on its zone, the group's on the group", len(plugins(by[0])) == 1 and len(plugins(by[2])) == 0
          and len(plugins(tid)) == 1, [len(plugins(x)) for x in (by[0], by[2], tid)])
    check("E ... as copies", plugins(tid)[0]["id"] != gfx)
    c.send("rec.arm", {"group": tid, "on": True})
    check("E the group's [ o ] arms them all", all(z["armed"] for z in c.send("rec.status")["zones"]), c.send("rec.status")["zones"])
    c.send("rec.arm", {"group": tid, "on": False})
    check("E ... and off", not any(z["armed"] for z in c.send("rec.status")["zones"]))
    c.send("transport.seek", {"seconds": 1})
    c.send("rec.monitor", {"group": tid, "on": True})
    heard = level()
    c.send("rec.monitor", {"group": tid, "on": False})
    check("E the group's speaker makes them heard, then not (%.3f)" % heard, heard > 0.1 and level() < 0.05, heard)
    c.send("rec.arm", {"group": tid, "on": True})
    c.send("transport.seek", {"seconds": 0})
    d0 = depth()
    c.send("rec.start")
    check("E no pairing nor grouping during a take", refused("input.group.pair", group=gid, first=1) == "invalid_state"
          and refused("input.group.create", inputs=[{"first": 0}, {"first": 1}]) == "invalid_state")
    end = time.time() + 20
    while time.time() < end and c.send("transport.state")["position"] < 2.5:
        time.sleep(0.05)
    takes = c.send("rec.stop")["last_takes"]
    check("E four takes", len(takes) == 4, takes)
    levels = sorted(round(rms(read_wav_float(t["path"])[0][24000:96000]), 3) for t in takes)
    check("E taken before any effect: %s" % levels, len(levels) == 4 and max(levels[:2]) < 1e-3
          and abs(levels[2] - 0.177) < 0.004 and abs(levels[3] - 0.354) < 0.006, levels)
    check("E one take of them all = one undo step", depth() == d0 + 1, (d0, depth()))
    c.send("rec.arm", {"group": tid, "on": False})
    c.send("edit.undo", {})

    print("\n-- F  parts of it")
    r = c.send("rec.drop", {"input_group": kid, "lane": 0, "time": 1, "visible_secs": 20})
    check("F onto an existing group: refused, with its reason", r["outcome"] == "refuse" and r["reason"] == "inputGroupOnGroup", r)
    r = c.send("rec.drop", {"input_group": gid, "inputs": [{"first": 0}], "lane": 12, "time": 0, "visible_secs": 20})
    one = r["drops"][0]["group"]
    check("F one input alone: a zone with its effects", r["applied"] and len(plugins(one)) == 1, r)
    label = next(o for o in c.send("object.list")["objects"] if o["id"] == one)
    check("F ... and the name it has in the group", "Boom" in (label.get("name"), label.get("label")), label)
    r = c.send("rec.drop", {"input_group": kid, "lane": 16, "time": 0, "visible_secs": 20})
    kz = [z for z in c.send("input.list.midi_inputs")["zones"] if z["instrument"] == "DLSMusicDevice"]
    check("F the MIDI input's zone has its instrument", r["applied"] and len(kz) == 1, c.send("input.list.midi_inputs")["zones"])

    print("\n-- G  ungrouping")
    before = rows()
    r = c.send("input.group.ungroup", {"group": gid})
    check("G one group left, the list as it was", [x["id"] for x in r["groups"]] == [kid] and rows() == before, r)
    c.send("edit.undo", {})
    check("G undone: back with its effects", [x["fx_count"] for x in groups()] == [1, 0], groups())
    check("G an unknown group is not_found", refused("input.group.ungroup", group="00000000-0000-0000-0000-000000000000") == "not_found")
    check("G no two plugins under one id", c.send("debug.plugin_id_audit").get("duplicates") in ([], 0, {}), c.send("debug.plugin_id_audit"))
    c.send("project.new")
    check("G a new project: no group", groups() == [])


def main():
    sock = "/tmp/objk-ingr-%d.sock" % os.getpid()
    proc = subprocess.Popen([BIN, "--headless", "--api", "--no-recent", "--language=en", "--virtual-audio", "--virtual-midi",
                             "--socket=" + sock], stdout=subprocess.DEVNULL, stderr=open(os.path.join(WORK, "app.err"), "w"),
                            env=dict(os.environ, OBJ_SKIP_REAL_CARD="1"))
    try:
        for _ in range(240):
            if os.path.exists(sock):
                break
            time.sleep(0.25)
        run(ObjekatClient(sock).connect())
    except Exception:
        traceback.print_exc()
        FAILS.append("exception")
    finally:
        proc.terminate()
        try:
            proc.wait(10)
        except subprocess.TimeoutExpired:
            proc.kill()
    print("\n%d assertions, %d failed" % (TOTAL[0], len(FAILS)))
    for f in FAILS:
        print("  - " + f)
    sys.exit(1 if FAILS else 0)


main()
