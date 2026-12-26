#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Control mappings, INCREMENT 1 of docs/plan_midi_mapping.md: the CRUD (`mapping.list|add|update|remove`) and what
the project file does with them. Nothing here listens to a device or drives a target — that is increment 2 and 3.

  C1  `mapping.add` of a CC on a volume, a note on a mute, a key on an action, a CC on a plugin parameter, a CC on a
      send and a CC on a bus plugin; the defaults are the plan's (volume -96…0 dB, send -60…0 dB, mode toggle for a button)
  C2  what `add` refuses: `continuous` for a note, an unknown action, an object that is not there, a switch with a
      travel; an end outside the target's limits is brought back to them
  C3  `update` (mode, ends, target moved) and `remove`; a CC moved onto a switch stops being continuous
  C4  an undo of something else leaves the mappings alone; the project IS marked modified
  C5  `project.save_as` writes format 42, a `controlMappings` array, and NOT the defaults
  C6  `project.open` gives back the same list (modulo nothing) and the project is not modified by the load
  C7  a format 39 file (no key) opens with no mapping; a new project forgets them
  C8  a mapping is a FIXED target: `object.duplicate` does not make the copy inherit it
  C9  a plugin id duplicated across two objects, repaired at load (`repair_plugin_ids`): the mapping follows the
      re-keyed plugin and still finds its target

    ./scenario_mapping_persistence.py /path/to/objekat.app

Headless only, no window. Exit: 0 if every assertion passes, 1 otherwise, 2 on bad usage.
"""

import copy, json, os, subprocess, sys, tempfile, time, traceback

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient, ObjekatError

if len(sys.argv) < 2:
    print(__doc__)
    sys.exit(2)

APP = sys.argv[1]
BIN = os.path.join(APP, "Contents", "MacOS", "objekat")
if not os.path.exists(BIN):
    print("not an app bundle: %s" % APP)
    sys.exit(2)

BIP = os.path.join(HERE, "fixtures", "bip.wav")
WORK = tempfile.mkdtemp(prefix="objk-mapping-")
FAILS = []
TOTAL = [0]

DEVICE = {"id": "midiin_test", "name": "Test Controller"}


def check(label, ok, detail=""):
    TOTAL[0] += 1
    print(("ok    " if ok else "FAIL  ") + label + ("" if ok else "   " + str(detail)))
    if not ok:
        FAILS.append(label)


def near(a, b, eps=0.01):
    return a is not None and abs(a - b) <= eps


def refused(c, cmd, **params):
    try:
        c.send(cmd, params or None)
        return None
    except ObjekatError as e:
        return e.code


def cc(number, channel=1):
    return {"type": "midiCC", "device": DEVICE, "channel": channel, "number": number}


def listing(c):
    return c.send("mapping.list")["mappings"]


def by_id(lst, mid):
    return next((m for m in lst if m["id"] == mid), None)


def stable(m):
    """A mapping as `mapping.list` shows it, with nothing that depends on the moment."""
    return json.dumps(m, sort_keys=True)


def read_json(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)


def write_json(path, doc):
    with open(path, "w", encoding="utf-8") as f:
        json.dump(doc, f, ensure_ascii=False)


def open_project(c, path, **kw):
    c.send("project.open", dict({"path": path}, **kw))
    c.send("wait_idle", {"timeout_ms": 20000})


def run(c):
    c.send("app.set_dialog_policy", {"policy": "assume_yes"})
    c.send("project.new")
    a = c.send("object.add", {"path": BIP, "lane": 0, "start": 0})["id"]
    b = c.send("object.add", {"path": BIP, "lane": 1, "start": 0})["id"]
    aux = c.send("aux.create", {"start": 0, "end": 4, "lane": 3})["id"]
    c.send("send.set_level", {"id": a, "aux": aux, "db": -3})
    plug_a = c.send("plugin.add", {"host": a, "identifier": "lowpass"})["plugin"]["id"]
    main = c.send("stem.list")["main"]
    plug_main = c.send("plugin.add", {"host": main, "identifier": "lowpass"})["plugin"]["id"]
    check("C0 a new project has no mapping", listing(c) == [])

    # ── C1: add
    r = c.send("mapping.add", {"source": cc(20), "target": {"type": "param", "object_id": a, "param": "volume"}})
    m_vol = r["mapping"]
    check("C1 CC on a volume: continuous, scaled, travel -96…0 dB",
          m_vol["mode"] == "continuous" and m_vol["takeover"] == "scaled" and m_vol["invert"] is False
          and m_vol["min"] is None and m_vol["max"] is None
          and near(m_vol["range"]["min"], -96) and near(m_vol["range"]["max"], 0), m_vol)
    check("C1 ... its target is found", m_vol["target_found"] is True and r["count"] == 1)

    m_send = c.send("mapping.add", {"source": cc(21),
                                    "target": {"type": "param", "object_id": a, "param": "send:" + aux}})["mapping"]
    check("C1 CC on a send: the send's default travel is -60…0 dB (N1 revised)",
          near(m_send["range"]["min"], -60) and near(m_send["range"]["max"], 0), m_send)

    m_note = c.send("mapping.add", {"source": {"type": "midiNote", "device": DEVICE, "channel": 1, "note": 60},
                                    "target": {"type": "objectSwitch", "object_id": b, "kind": "mute"}})["mapping"]
    check("C1 a note on a mute: toggle by default, no travel",
          m_note["mode"] == "toggle" and m_note["range"] is None, m_note)

    m_key = c.send("mapping.add", {"source": {"type": "key", "keyCode": 96, "modifiers": ["alt"], "display": "⌥F5"},
                                   "target": {"type": "action", "action": "transport.playStop"}})["mapping"]
    check("C1 a key on an action: toggle, the chord is kept as it was given",
          m_key["mode"] == "toggle" and m_key["source"]["keyCode"] == 96
          and m_key["source"]["modifiers"] == ["alt"] and m_key["source"]["display"] == "⌥F5", m_key)

    m_plug = c.send("mapping.add", {"source": cc(22), "min": 0.2, "max": 0.8,
                                    "target": {"type": "param", "object_id": a, "param": "plugin:%s:cutoff" % plug_a}})["mapping"]
    check("C1 CC on a plugin parameter: its own ends, travel 0.2…0.8",
          near(m_plug["min"], 0.2) and near(m_plug["max"], 0.8) and m_plug["target_found"] is True, m_plug)

    m_stem = c.send("mapping.add", {"source": cc(23),
                                    "target": {"type": "stemPlugin", "stem_id": "main", "plugin_key": plug_main,
                                               "param_id": "cutoff"}})["mapping"]
    check("C1 CC on a plugin of the Main bus (`stem_id: main`): found, travel 0…1",
          m_stem["target_found"] is True and near(m_stem["range"]["min"], 0) and near(m_stem["range"]["max"], 1)
          and m_stem["target"]["stem_id"] == main, m_stem)

    lst = listing(c)
    check("C1 `mapping.list` keeps the order they were made in",
          [m["id"] for m in lst] == [m_vol["id"], m_send["id"], m_note["id"], m_key["id"], m_plug["id"], m_stem["id"]])
    check("C1 `source` filter: midi / key",
          len(c.send("mapping.list", {"source": "key"})["mappings"]) == 1
          and len(c.send("mapping.list", {"source": "midi"})["mappings"]) == 5)

    # ── C2: refusals
    vol_target = {"type": "param", "object_id": a, "param": "volume"}
    check("C2 continuous for a note is refused",
          refused(c, "mapping.add", source={"type": "midiNote", "device": DEVICE, "channel": 1, "note": 61},
                  target=vol_target, mode="continuous") == "bad_params")
    check("C2 continuous for a switch is refused",
          refused(c, "mapping.add", source=cc(30), target={"type": "objectSwitch", "object_id": b, "kind": "mute"},
                  mode="continuous") == "bad_params")
    check("C2 an action the catalogue does not know is refused",
          refused(c, "mapping.add", source=cc(30), target={"type": "action", "action": "edit.cut"}) == "bad_params")
    check("C2 an object that is not there is not_found",
          refused(c, "mapping.add", source=cc(30),
                  target={"type": "param", "object_id": "11111111-1111-1111-1111-111111111111",
                          "param": "volume"}) == "not_found")
    r = c.send("mapping.add", {"source": cc(30), "target": vol_target, "min": -120})
    check("C2 a volume end outside -96…+40 is brought back to it, and said so (M-APP-06)",
          r.get("limited") == {"min": -96} and r["mapping"]["min"] == -96, r)
    c.send("edit.undo")
    check("C2 an end for a switch (no travel) is refused",
          refused(c, "mapping.add", source={"type": "key", "keyCode": 1},
                  target={"type": "objectSwitch", "object_id": b, "kind": "mute"}, max=1) == "bad_params")
    check("C2 a CC channel out of 1…16 is refused", refused(c, "mapping.add", source=cc(30, channel=17), target=vol_target) == "bad_params")
    check("C2 an unknown source type is refused",
          refused(c, "mapping.add", source={"type": "serial", "address": "/a"}, target=vol_target) == "bad_params")
    check("C2 nothing refused was stored", len(listing(c)) == 6)

    # ── C3: update, remove
    u = c.send("mapping.update", {"id": m_vol["id"], "min": -24, "max": 0, "invert": True})["mapping"]
    check("C3 update: ends and invert", near(u["min"], -24) and near(u["max"], 0) and u["invert"] is True
          and near(u["range"]["min"], -24), u)
    u = c.send("mapping.update", {"id": m_vol["id"], "min": None, "max": None, "invert": False})["mapping"]
    check("C3 update: null brings the ends back to the target's default",
          u["min"] is None and u["max"] is None and near(u["range"]["min"], -96))
    u = c.send("mapping.update", {"id": m_vol["id"],
                                  "target": {"type": "objectSwitch", "object_id": b, "kind": "mute"}})["mapping"]
    check("C3 a CC moved onto a switch stops being continuous", u["mode"] == "toggle" and u["range"] is None, u)
    check("C3 update of a mapping that is not there is not_found",
          refused(c, "mapping.update", id="22222222-2222-2222-2222-222222222222", invert=True) == "not_found")
    rm = c.send("mapping.remove", {"id": m_send["id"]})
    check("C3 remove", rm["count"] == 5 and by_id(listing(c), m_send["id"]) is None)
    check("C3 remove of the same one again is not_found", refused(c, "mapping.remove", id=m_send["id"]) == "not_found")
    # Put the volume mapping back on its volume for what follows.
    c.send("mapping.update", {"id": m_vol["id"], "target": vol_target, "mode": "continuous"})

    # ── C4: an undo of something else leaves the mappings alone
    n = len(listing(c))
    extra = c.send("object.add", {"path": BIP, "lane": 4, "start": 0})["id"]
    c.send("mapping.add", {"source": cc(40), "target": {"type": "param", "object_id": extra, "param": "pan"}})
    c.send("object.remove", {"ids": [extra]})
    check("C4 a mapping outlives its object: an ORPHAN, kept, inert", len(listing(c)) == n + 1
          and by_id(listing(c), listing(c)[-1]["id"])["target_found"] is False, listing(c)[-1])
    c.send("edit.undo")
    orphan = [m for m in listing(c) if m["target"].get("object_id") == extra]
    check("C4 the undo of the removal gives the object back and leaves the mapping alone: it works again",
          len(orphan) == 1 and orphan[0]["target_found"] is True, orphan)
    c.send("mapping.remove", {"id": orphan[0]["id"]})

    # ── C5: the file
    path = os.path.join(WORK, "p1", "p1.objekat.json")
    c.send("project.save_as", {"path": path})
    check("C4 saved: the project is no longer modified", c.send("app.info").get("dirty") is False)
    c.send("mapping.update", {"id": m_key["id"], "mode": "momentary"})
    check("C4 a mapping update marks the project modified", c.send("app.info").get("dirty") is True)
    c.send("mapping.update", {"id": m_key["id"], "mode": "momentary"})
    c.send("project.save")
    check("C4 saved again: clean", c.send("app.info").get("dirty") is False)
    c.send("mapping.update", {"id": m_key["id"], "mode": "momentary"})
    check("C4 an update that changes nothing does NOT mark the project modified", c.send("app.info").get("dirty") is False)

    doc = read_json(path)
    check("C5 the file is format 42", doc.get("version", 0) >= 42, doc.get("version"))
    maps = doc.get("controlMappings")
    check("C5 `controlMappings` holds the five mappings, in order", isinstance(maps, list) and len(maps) == 5, maps)
    if isinstance(maps, list) and len(maps) == 5:
        mvol, mnote, mkey, mplug, mstem = maps
        check("C5 a plain mapping writes id, source, target and NOTHING else (the defaults are not written)",
              set(mvol.keys()) == {"id", "source", "target"}, mvol)
        check("C5 the volume is written as { type: param, objectID, param: { type: volume } }",
              mvol["target"]["type"] == "param" and mvol["target"]["objectID"].upper() == a.upper()
              and mvol["target"]["param"]["type"] == "volume", mvol["target"])
        check("C5 the key mapping carries its chord, its mode and its action id",
              mkey["source"] == {"type": "key", "keyCode": 96, "modifiers": ["alt"], "display": "⌥F5"}
              and mkey["target"] == {"type": "action", "action": "transport.playStop"} and mkey["mode"] == "momentary", mkey)
        check("C5 the plugin ends are written as `min` / `max`", near(mplug.get("min"), 0.2) and near(mplug.get("max"), 0.8), mplug)
        check("C5 the bus plugin is written { type: stemPlugin, stemID, pluginKey, paramID }",
              mstem["target"]["type"] == "stemPlugin" and mstem["target"]["paramID"] == "cutoff", mstem["target"])
        check("C5 a note on a switch writes the kind", mnote["target"].get("kind") == "mute", mnote)

    before = [stable(m) for m in listing(c)]

    # ── C6: reopen
    c.send("project.new")
    check("C7 a new project forgets the mappings", listing(c) == [])
    open_project(c, path)
    after = [stable(m) for m in listing(c)]
    check("C6 reopened: the same list, same order, same options", after == before, (before, after))
    check("C6 reopened: every target is still found", all(m["target_found"] for m in listing(c)))
    check("C6 the load did not mark the project modified", c.send("app.info").get("dirty") is False)

    # ── C7: a file of format 39 has no key
    old = copy.deepcopy(doc)
    old["version"] = 39
    old.pop("controlMappings", None)
    path39 = os.path.join(WORK, "p39", "p39.objekat.json")
    os.makedirs(os.path.dirname(path39), exist_ok=True)
    write_json(path39, old)
    open_project(c, path39)
    check("C7 a format 39 file opens with no mapping", listing(c) == [])

    # ── C8: fixed targets
    open_project(c, path)
    n = len(listing(c))
    dup = c.send("object.duplicate", {"ids": [a]})["ids"]
    check("C8 `object.duplicate` makes a copy", len(dup) == 1 and dup[0] != a)
    lst = listing(c)
    check("C8 no mapping was added, and none aims at the copy",
          len(lst) == n and not any(m["target"].get("object_id") == dup[0] for m in lst))

    # ── C9: a plugin id held by two objects, repaired at load; the mapping follows the plugin that was re-keyed
    c.send("project.new")
    x = c.send("object.add", {"path": BIP, "lane": 0, "start": 0})["id"]
    y = c.send("object.add", {"path": BIP, "lane": 1, "start": 0})["id"]
    px = c.send("plugin.add", {"host": x, "identifier": "lowpass"})["plugin"]["id"]
    py = c.send("plugin.add", {"host": y, "identifier": "lowpass"})["plugin"]["id"]
    c.send("mapping.add", {"source": cc(50), "target": {"type": "param", "object_id": x, "param": "plugin:%s:cutoff" % px}})
    c.send("mapping.add", {"source": cc(51), "target": {"type": "param", "object_id": y, "param": "plugin:%s:cutoff" % py}})
    path_dup = os.path.join(WORK, "pdup", "pdup.objekat.json")
    c.send("project.save_as", {"path": path_dup})
    dd = read_json(path_dup)

    def set_plugin_id(node, host_id, old, new):
        """Rewrites a plugin id inside the host `host_id` of the file (and nowhere else)."""
        for it in dd["items"]:
            if it.get("id", "").upper() == host_id.upper():
                for pl in it.get("plugins", []):
                    if pl.get("id", "").upper() == old.upper():
                        pl["id"] = new
                        return True
        return False

    ok_swap = set_plugin_id(dd, y, py, px)
    for m in dd.get("controlMappings", []):
        t = m["target"]
        if t.get("objectID", "").upper() == y.upper():
            t["param"]["pluginKey"] = px
    write_json(path_dup, dd)
    check("C9 the fixture file holds ONE plugin id on TWO objects", ok_swap)
    open_project(c, path_dup, repair_plugin_ids=True)
    lst = listing(c)
    check("C9 both mappings survived the repair", len(lst) == 2, lst)
    plugin_of = {h.upper(): c.send("plugin.list", {"host": h})["plugins"][0]["id"] for h in (x, y)}
    check("C9 the two plugins now have DIFFERENT ids (the repair ran)", plugin_of[x.upper()].upper() != plugin_of[y.upper()].upper(), plugin_of)
    check("C9 every mapping still finds its target", all(m["target_found"] for m in lst), lst)
    follows = True
    for m in lst:
        host = m["target"]["object_id"]
        key = m["target"]["param"].split(":")[1]
        follows = follows and key.upper() == plugin_of[host.upper()].upper()
    check("C9 each mapping names the plugin of ITS OWN object (the re-keyed one was followed)", follows, (lst, plugin_of))


def main():
    sock = "/tmp/objk-map-%d.sock" % os.getpid()
    if os.path.exists(sock):
        os.remove(sock)
    proc = subprocess.Popen([BIN, "--headless", "--api", "--no-recent", "--language=en", "--virtual-audio",
                             "--virtual-midi", "--socket=" + sock],
                            stdout=subprocess.DEVNULL, stderr=open(os.path.join(WORK, "app.err"), "w"),
                            env=dict(os.environ, OBJ_SKIP_REAL_CARD="1"))
    try:
        for _ in range(240):
            if os.path.exists(sock):
                break
            time.sleep(0.25)
        c = ObjekatClient(sock).connect()
        run(c)
    except Exception:
        traceback.print_exc()
        FAILS.append("exception")
    finally:
        proc.terminate()
        try:
            proc.wait(timeout=10)
        except Exception:
            proc.kill()
    print("\n%d/%d passed" % (TOTAL[0] - len(FAILS), TOTAL[0]))
    if FAILS:
        print("FAILURES:")
        for f in FAILS:
            print(" - " + f)
        sys.exit(1)
    print("ALL PASS")


main()
