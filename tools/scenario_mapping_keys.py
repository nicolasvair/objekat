#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Control mappings, INCREMENT 8 of docs/plan_midi_mapping.md: the USER's KEYS. A key of the computer keyboard as a controller,
through `mapping.key` (the very decisions of the key monitor — `UserKeyRouter`, `UserKeyState` — without a window), headless,
`--virtual-audio --virtual-midi`. What needs the interface (the monitor's early exits, the app's own shortcut running) is NOT
here: `input.key` and `scenario_shortcut_catalog_ui.py` are that test.

  A  the catalogue of what the app already uses (`mapping.shortcuts`), the Computer Keyboard's reserved keys
  B  `mapping.add` / `mapping.update` refuse a taken key (invalid_state + details), accept a free one, ⌥ frees a letter
  C  a key is a button: toggle on a mute, the auto-repeat swallowed, the release found by key code, momentary press/release
  D  a lost keyUp (a fresh press of a key still held), the modifier let go before the key, two keys at once, counters
  E  a key that is nobody's (passed), a taken key (the app's — not run from here), a reserved note letter
  F  a project file that carries a key mapping on a taken key: loaded, flagged `conflict`, inert, kept in the file
  G  learning: a taken key is refused (and the key is consumed), Esc cancels, a free key becomes the mapping, the filter
  H  expert mode on a key: toggle between two values of a parameter, momentary, invert
  I  persistence: the key chord survives save / reopen; an undo of what it did leaves the key mapping alone

    ./scenario_mapping_keys.py /path/to/objekat.app

Headless only (never a window). Exit: 0 if every assertion passes, 1 otherwise, 2 on bad usage.
"""
import copy, json, os
from mapping_scenario_common import *

BIN = usage(__doc__)
WORK = tempfile.mkdtemp(prefix="objk-keys-")

F5, F6, F7, F8, F9 = 96, 97, 98, 100, 101
SPACE, ESC, RETURN, DELETE, ARROW_LEFT = 49, 53, 36, 51, 123
KEY_C, KEY_S, KEY_H, KEY_K, KEY_1, KEY_TAB = 8, 1, 4, 40, 18, 48   # letters shared by QWERTY and AZERTY


def key(c, code, mods=None, down=True, repeat=False):
    p = {"key_code": code, "down": down}
    if mods:
        p["modifiers"] = mods
    if repeat:
        p["repeat"] = True
    return c.send("mapping.key", p)


def listing(c, **kw):
    return c.send("mapping.list", kw or None)["mappings"]


def by_id(c, mid):
    return next((m for m in listing(c) if m["id"] == mid), None)


def muted(c, oid):
    return obj(c, oid)["muted"]


def keys_state(c):
    return state(c)["keys"]


def learn(c):
    return c.send("mapping.learn.status")


def read_json(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)


def write_json(path, doc):
    with open(path, "w", encoding="utf-8") as f:
        json.dump(doc, f, ensure_ascii=False)


def detail(c, cmd, **params):
    """The `details` of a refused command (None if it was accepted)."""
    try:
        c.send(cmd, params)
        return None
    except ObjekatError as e:
        return getattr(e, "details", None) or {}


def body(c):
    a = add_clip(c, lane=0, start=0)
    b = add_clip(c, lane=1, start=0)
    seek(c, 0.1)

    # ── A ---------------------------------------------------------------------------------------------------
    section("A  the catalogue")
    sc = c.send("mapping.shortcuts")
    ids = {s["id"] for s in sc["shortcuts"]}
    check("A1 the catalogue lists the app's keys", sc["count"] == len(sc["shortcuts"]) and sc["count"] > 60, sc["count"])
    check("A2 headless there is no main menu: the declaration stands alone", sc["has_menu"] is False
          and sc["menu_undeclared"] == [], (sc["has_menu"], sc["menu_undeclared"]))
    check("A3 the transport, edit, tool, navigation and menu keys are all there",
          {"transport.playStop", "transport.pause", "edit.delete", "edit.undo", "tool.cut", "nav.zoomIn", "menu.save",
           "system.quit"} <= ids, sorted(ids)[:10])
    space = next(s for s in sc["shortcuts"] if s["id"] == "transport.playStop")
    check("A4 space is named by its key code, `without ⌥`; the label is the English one",
          space["key"] == {"key_code": SPACE} and space["modifiers"]["rule"] == "without"
          and space["modifiers"]["modifiers"] == ["alt"] and space["label"] and space["kind"] == "app", space)
    cut = next(s for s in sc["shortcuts"] if s["id"] == "tool.cut")
    check("A5 a letter is named by what it types, without ⌘", cut["key"] == {"char": "c"}
          and cut["modifiers"] == {"rule": "without", "modifiers": ["cmd"]}, cut)
    quit_ = next(s for s in sc["shortcuts"] if s["id"] == "system.quit")
    check("A6 the system's keys are `system`", quit_["kind"] == "system", quit_)
    nomenu = c.send("mapping.shortcuts", {"include_menu": False})
    check("A7 `include_menu: false` leaves the menu's entries out",
          all(s["kind"] != "menu" for s in nomenu["shortcuts"]) and nomenu["count"] < sc["count"], nomenu["count"])
    check("A8 the Computer Keyboard's keys are listed (notes + octaves), once", len(sc["reserved_computer_keyboard"]) >= 18
          and len(set(sc["reserved_computer_keyboard"])) == len(sc["reserved_computer_keyboard"])
          and 6 in sc["reserved_computer_keyboard"] and 7 in sc["reserved_computer_keyboard"], sc["reserved_computer_keyboard"])
    check("A9 the layout in force is named (or null)", sc["layout"] is None or isinstance(sc["layout"], str), sc["layout"])

    # ── B ---------------------------------------------------------------------------------------------------
    section("B  a taken key is refused, a free one accepted")
    tgt = t_action("transport.loop")
    for label, code, mods in (("space", SPACE, None), ("⌥space (pause)", SPACE, ["alt"]), ("⌘S", KEY_S, ["cmd"]),
                              ("⌘H (the system's)", KEY_H, ["cmd"]), ("⌫", DELETE, None), ("Esc", ESC, None),
                              ("← with ⇧", ARROW_LEFT, ["shift"]), ("return", RETURN, None), ("a bare digit", KEY_1, None),
                              ("⌘1 (go to tab)", KEY_1, ["cmd"]), ("⌃⇥", KEY_TAB, ["ctrl"])):
        d = detail(c, "mapping.add", source=src_key(code, mods), target=tgt)
        check("B1 %s is refused with `taken_by`" % label, d is not None and "taken_by" in d and d["taken_by"]["id"]
              and d["taken_by"]["label"] and d["taken_by"]["kind"] in ("app", "menu", "system"), d)
        check("B1 ... code invalid_state", refused(c, "mapping.add", source=src_key(code, mods), target=tgt) == "invalid_state")
    check("B2 nothing was added by the refusals", listing(c) == [], listing(c))
    d = detail(c, "mapping.add", source=src_key(KEY_K), target=tgt)
    check("B3 a bare Computer Keyboard note letter is refused as `reserved`", d is not None and "reserved" in d, d)
    m_ok = add(c, src_key(KEY_K, ["alt"]), tgt)
    check("B4 the same letter with ⌥ is accepted (the app does not use ⌥K)", by_id(c, m_ok) is not None)
    m_f5 = add(c, src_key(F5), t_mute(a), mode="momentary")
    m_digit = add(c, src_key(KEY_1, ["alt"]), t_mute(b))
    check("B5 a function key and ⌥1 are free", by_id(c, m_f5) is not None and by_id(c, m_digit) is not None)
    check("B6 `mapping.list` flags no conflict on them", by_id(c, m_f5)["conflict"] is None
          and by_id(c, m_ok)["conflict"] is None)
    check("B7 `mapping.update` of a mode on a key mapping needs no source: accepted",
          c.send("mapping.update", {"id": m_f5, "mode": "toggle"})["mapping"]["mode"] == "toggle")
    check("B8 `mapping.update` moving a mapping onto a taken key is refused",
          refused(c, "mapping.update", id=m_f5, source=src_key(SPACE)) == "invalid_state")
    check("B9 ... and the mapping is still on F5", by_id(c, m_f5)["source"]["keyCode"] == F5)
    check("B10 moving it onto another free key is accepted",
          c.send("mapping.update", {"id": m_f5, "source": src_key(F6)})["mapping"]["source"]["keyCode"] == F6)
    c.send("mapping.update", {"id": m_f5, "source": src_key(F5), "mode": "momentary"})
    for mid in (m_ok, m_digit):
        c.send("mapping.remove", {"id": mid})

    # ── C ---------------------------------------------------------------------------------------------------
    section("C  a key is a button")
    m_tog = add(c, src_key(F7), t_mute(a))
    reset(c)
    r = key(c, F7)
    check("C1 F7 pressed: a mapping took it, the key is consumed", r["outcome"] == "user" and r["consumed"] is True
          and r["decision"] == "user" and r["mapping_ids"] == [m_tog] and r["taken_by"] is None, r)
    check("C2 ... the mute toggled ON", muted(c, a) is True)
    check("C3 ... the key is held", [h["keyCode"] for h in r["held"]] == [F7], r["held"])
    rep = key(c, F7, repeat=True)
    check("C4 the auto-repeat is swallowed, nothing happens", rep["outcome"] == "repeat" and rep["consumed"] is True
          and muted(c, a) is True, rep)
    for _ in range(20):
        key(c, F7, repeat=True)
    check("C5 ... as often as it comes (still muted: a toggle is not flipped thirty times a second)", muted(c, a) is True)
    up = key(c, F7, down=False)
    check("C6 the release is found by key code and published (a toggle ignores it)",
          up["outcome"] == "released" and up["consumed"] is True and up["held"] == [] and muted(c, a) is True, up)
    key(c, F7)
    check("C7 the next press toggles OFF", muted(c, a) is False)
    key(c, F7, down=False)
    st = keys_state(c)
    check("C8 counters: 2 presses, 20+1 repeats swallowed, 2 releases, nothing held",
          st["presses"] == 2 and st["repeats_swallowed"] == 21 and st["releases"] == 2 and st["held"] == 0, st)
    check("C9 a release of a key nobody holds is `no_hold`, not consumed",
          key(c, F7, down=False)["outcome"] == "no_hold" and key(c, F7, down=False)["consumed"] is False)

    c.send("mapping.update", {"id": m_tog, "mode": "momentary"})
    key(c, F7)
    check("C10 momentary: held = muted", muted(c, a) is True)
    key(c, F7, repeat=True)
    check("C11 ... a repeat does not release it", muted(c, a) is True)
    key(c, F7, down=False)
    check("C12 ... released = unmuted", muted(c, a) is False)
    ev = tail(c, 8)
    check("C13 the events carry the origin « key » on the bus",
          any(e.get("origin") == "key" for e in ev), [e.get("origin") for e in ev])

    # ── D ---------------------------------------------------------------------------------------------------
    section("D  a lost keyUp, a modifier let go before the key, two keys at once")
    reset(c)
    key(c, F7)
    check("D1 momentary engaged", muted(c, a) is True)
    r = key(c, F7)       # a fresh press: the keyUp never came
    check("D2 a fresh press of a key still held: released then pressed again — consumed, one mapping",
          r["outcome"] == "user" and r["consumed"] is True and muted(c, a) is True, r)
    st = keys_state(c)
    check("D3 ... counted as a forced release", st["forced_releases"] == 1 and st["presses"] == 2 and st["held"] == 1, st)
    key(c, F7, down=False)
    check("D4 ... and the last release unmutes: nothing stays stuck", muted(c, a) is False and keys_state(c)["held"] == 0)

    m_alt = add(c, src_key(F8, ["alt"]), t_mute(b), mode="momentary")
    r = key(c, F8, ["alt"])
    check("D5 ⌥F8 engages", r["outcome"] == "user" and muted(c, b) is True, r)
    r = key(c, F8, down=False)     # the ⌥ is let go before the F8: the keyUp has no modifier
    check("D6 the release comes by key code, whatever is held then: the chord pressed is the chord released",
          r["outcome"] == "released" and muted(c, b) is False, r)
    r = key(c, F8)
    check("D7 F8 alone is ANOTHER key: nobody's, passed, not consumed", r["outcome"] == "passed" and r["consumed"] is False
          and r["decision"] == "none" and muted(c, b) is False, r)
    r = key(c, F8, ["alt", "shift"])
    check("D8 ⌥⇧F8 is another one again", r["outcome"] == "passed", r)
    c.send("mapping.remove", {"id": m_alt})

    c.send("mapping.update", {"id": m_f5, "mode": "momentary"})
    key(c, F5); key(c, F7)
    check("D9 two keys held at once: both held, both muted",
          sorted(h["keyCode"] for h in key(c, F5, repeat=True)["held"]) == [F5, F7] and muted(c, a) is True)
    key(c, F5, down=False)
    check("D10 releasing one leaves the other held", [h["keyCode"] for h in key(c, F7, repeat=True)["held"]] == [F7])
    key(c, F7, down=False)
    check("D11 nothing is held at the end", keys_state(c)["held"] == 0 and muted(c, a) is False)
    c.send("mapping.remove", {"id": m_tog})
    c.send("mapping.remove", {"id": m_f5})

    two = [add(c, src_key(F8), t_mute(o)) for o in (a, b)]
    was = (muted(c, a), muted(c, b))
    key(c, F8); key(c, F8, down=False)
    check("D12 one key, two targets: both move (I-CTL-05)", (muted(c, a), muted(c, b)) == (not was[0], not was[1]), (was, muted(c, a), muted(c, b)))
    key(c, F8); key(c, F8, down=False)
    check("D13 pressed again, both come back", (muted(c, a), muted(c, b)) == was, (muted(c, a), muted(c, b)))
    for i in two: c.send("mapping.remove", {"id": i})

    # ── E ---------------------------------------------------------------------------------------------------
    section("E  who has a key")
    reset(c)
    r = key(c, F9)
    check("E1 a free key nobody mapped: passed, not consumed", r["outcome"] == "passed" and r["consumed"] is False
          and r["decision"] == "none", r)
    r = key(c, SPACE)
    check("E2 space is the app's: the answer says so and is NOT consumed (the app runs it, not this API)",
          r["outcome"] == "app" and r["consumed"] is False and r["taken_by"]["id"] == "transport.playStop"
          and r["decision"] == "app", r)
    check("E3 ... and the transport did not move", c.send("transport.state")["playing"] is False)
    r = key(c, KEY_H, ["cmd"])
    check("E4 ⌘H is the system's", r["outcome"] == "system" and r["taken_by"]["kind"] == "system", r)
    r = key(c, KEY_K)
    check("E5 a bare note letter is the Computer Keyboard's", r["outcome"] == "reserved" and r["consumed"] is False
          and r["taken_by"] is None, r)
    r = key(c, KEY_K, ["alt"])
    check("E6 ... free with ⌥", r["outcome"] == "passed" and r["decision"] == "none", r)
    check("E7 an app key's release is `no_hold` (we never held it)", key(c, SPACE, down=False)["outcome"] == "no_hold")
    check("E8 nothing was published for any of these", router(c)["events_routed"] == 0 and keys_state(c)["presses"] == 0,
          (router(c), keys_state(c)))
    check("E9 `key_code` out of range is bad_params", refused(c, "mapping.key", key_code=70000) == "bad_params")
    check("E10 a bad modifier is bad_params", refused(c, "mapping.key", key_code=F5, modifiers=["hyper"]) == "bad_params")

    # ── F ---------------------------------------------------------------------------------------------------
    section("F  a file with a key mapping on a taken key")
    m_a = add(c, src_key(F5, ["alt"]), t_action("transport.loop"))
    m_b = add(c, src_cc(device(c), 20), t_param(a, "volume"), takeover="jump")
    path = os.path.join(WORK, "p1", "p1.objekat.json")
    c.send("project.save_as", {"path": path})
    doc = read_json(path)
    ours = next(m for m in doc["controlMappings"] if m["source"]["type"] == "key")
    ours["source"] = {"type": "key", "keyCode": SPACE, "display": "Space"}
    ours["target"] = {"type": "action", "action": "transport.loop"}
    reserved = copy.deepcopy(ours)
    reserved["id"] = "7B2E3F10-0000-4000-8000-000000000001"
    reserved["source"] = {"type": "key", "keyCode": KEY_K, "display": "K"}
    free = copy.deepcopy(ours)
    free["id"] = "7B2E3F10-0000-4000-8000-000000000002"
    free["source"] = {"type": "key", "keyCode": F9, "display": "F9"}
    doc["controlMappings"] += [reserved, free]
    write_json(path, doc)
    c.send("project.new")
    c.send("project.open", {"path": path})
    c.send("wait_idle", {"timeout_ms": 20000})
    ms = {m["id"].upper(): m for m in listing(c)}
    cf = ms.get(ours["id"].upper())
    check("F1 the file loads with its three key mappings kept", len([m for m in ms.values() if m["source"]["type"] == "key"]) == 3, list(ms))
    check("F2 the mapping on space is flagged `conflict` with the app's shortcut",
          cf and cf["conflict"] and cf["conflict"]["kind"] == "app" and cf["conflict"]["shortcut_id"] == "transport.playStop"
          and cf["active_now"] is False, cf and (cf["conflict"], cf["active_now"]))
    cr = ms.get(reserved["id"].upper())
    check("F3 the bare K is flagged `reserved`", cr and cr["conflict"] and cr["conflict"]["kind"] == "reserved", cr and cr["conflict"])
    cfree = ms.get(free["id"].upper())
    check("F4 F9 is free: no conflict", cfree and cfree["conflict"] is None, cfree and cfree["conflict"])
    check("F5 the file is NOT rewritten by the load (conflicts stay in the file)", c.send("app.info").get("dirty") is False)
    reset(c)
    r = key(c, SPACE)
    check("F6 space reaches no mapping: the app answers", r["outcome"] == "app" and "mapping_ids" not in r, r)
    check("F7 ... nothing routed, the loop untouched", router(c)["events_routed"] == 0 and keys_state(c)["presses"] == 0)
    r = key(c, F9)
    check("F8 the free F9 of the same file works", r["outcome"] == "user" and r["consumed"] is True, r)
    key(c, F9, down=False)
    st_ = state(c)["keys"]
    check("F9 `mapping.state` counts the conflicts", st_["conflicts"] == 2, st_)
    check("F10 the conflicting mapping is still in the list, orders intact",
          [m["id"].upper() for m in listing(c) if m["source"]["type"] == "key"][0] == ours["id"].upper())
    for mid in (reserved["id"], free["id"], ours["id"]):
        c.send("mapping.remove", {"id": mid})

    # ── G ---------------------------------------------------------------------------------------------------
    section("G  learning")
    for m in listing(c):
        c.send("mapping.remove", {"id": m["id"]})
    b = next(o for o in [add_clip(c, lane=2, start=0)])
    st = c.send("mapping.learn.start", {"sources": "all"})
    check("G1 learning on, every source", st["active"] is True and st["source_filter"] == "all")
    r = key(c, F5)
    check("G2 a key with nothing pending is not learning's: passed (mapping mode serves none)",
          r["outcome"] == "passed" and listing(c) == [], r)
    c.send("mapping.learn.pick", {"target": t_action("transport.loop")})
    r = key(c, SPACE)
    check("G3 a taken key while a function is pending: refused, CONSUMED (the app does not act)",
          r["outcome"] == "learn_refused" and r["consumed"] is True and r["decision"] == "app", r)
    st = learn(c)
    check("G4 ... the status says why, the function is still pending, nothing was made",
          st["key_refusal"] and st["key_refusal"]["kind"] == "app" and st["key_refusal"]["shortcut_id"] == "transport.playStop"
          and st["key_refusals"] == 1 and st["pending"] is not None and listing(c) == [], st)
    check("G5 ... and the transport did not move", c.send("transport.state")["playing"] is False)
    r = key(c, SPACE, repeat=True)
    check("G6 the auto-repeat of the refused key counts once, not thirty times", learn(c)["key_refusals"] == 1, learn(c))
    r = key(c, KEY_K)
    check("G7 a bare note letter is refused as the Computer Keyboard's", r["outcome"] == "learn_refused"
          and learn(c)["key_refusal"]["kind"] == "reserved", r)
    r = key(c, ESC, ["shift"])
    check("G8 Esc with a modifier is the app's key: refused", r["outcome"] == "learn_refused", r)
    r = key(c, ESC)
    check("G9 a bare Esc cancels the wait, consumed", r["outcome"] == "learn_cancel" and r["consumed"] is True
          and learn(c)["pending"] is None and learn(c)["key_refusal"] is None, (r, learn(c)))
    r = key(c, F5)
    check("G10 with nothing pending a free key makes nothing", r["outcome"] == "passed" and listing(c) == [], r)
    c.send("mapping.learn.pick", {"target": t_action("transport.loop")})
    r = key(c, F6, ["alt"])
    check("G11 a free key becomes the mapping, consumed", r["outcome"] == "learn_accepted" and r["consumed"] is True, r)
    ms = listing(c)
    check("G12 ... one mapping, the key ⌥F6, on the loop action", len(ms) == 1 and ms[0]["source"]["type"] == "key"
          and ms[0]["source"]["keyCode"] == F6 and ms[0]["source"]["modifiers"] == ["alt"]
          and ms[0]["target"]["action"] == "transport.loop", ms)
    check("G13 ... the status says created, the key is held until its release",
          learn(c)["last"]["kind"] == "created" and keys_state(c)["held"] == 1, (learn(c)["last"], keys_state(c)))
    key(c, F6, down=False)
    check("G14 the release is found again (nothing stays held)", keys_state(c)["held"] == 0)
    r = key(c, F7, ["alt"])
    check("G15 another free key while still bound REPLACES the source", r["outcome"] == "learn_accepted"
          and len(listing(c)) == 1 and listing(c)[0]["source"]["keyCode"] == F7, listing(c))
    key(c, F7, down=False)
    c.send("mapping.learn.stop")

    c.send("mapping.learn.start", {"sources": "midi"})
    c.send("mapping.learn.pick", {"target": t_action("transport.playStop")})
    n = len(listing(c))
    r = key(c, F8)
    check("G16 the filter « midi » leaves the keys alone", r["outcome"] == "passed" and len(listing(c)) == n, r)
    r = key(c, SPACE)
    check("G17 ... even a taken one: the app keeps it (not consumed)", r["outcome"] in ("app", "passed") and r["consumed"] is False, r)
    c.send("mapping.learn.stop")
    c.send("mapping.learn.start", {"sources": "key"})
    c.send("mapping.learn.pick", {"target": t_action("transport.playStop")})
    r = key(c, F8)
    check("G18 the filter « key » takes it", r["outcome"] == "learn_accepted", r)
    key(c, F8, down=False)
    c.send("mapping.learn.stop")
    check("G19 learning stopped: a mapped key serves again (no longer swallowed by the learning)",
          key(c, F8)["outcome"] == "user")
    key(c, F8, down=False)
    c.send("transport.stop")
    for m in listing(c):
        c.send("mapping.remove", {"id": m["id"]})

    # ── H ---------------------------------------------------------------------------------------------------
    section("H  expert mode on a key")
    k = src_key(F9)
    c.send("object.set_gain", {"ids": [a], "db": -24})
    mt = add(c, k, t_param(a, "volume"), mode="toggle", min=-24, max=0)
    reset(c)
    key(c, F9); key(c, F9, down=False)
    check("H1 a toggle: the first press goes to max", near(volume(c, a), 0.0, 0.1), volume(c, a))
    key(c, F9); key(c, F9, down=False)
    check("H2 the next press goes to min", near(volume(c, a), -24.0, 0.1), volume(c, a))
    c.send("mapping.update", {"id": mt, "mode": "momentary"})
    key(c, F9)
    check("H3 momentary: held = max", near(volume(c, a), 0.0, 0.1), volume(c, a))
    key(c, F9, down=False)
    check("H4 ... released = min", near(volume(c, a), -24.0, 0.1), volume(c, a))
    c.send("mapping.update", {"id": mt, "invert": True})
    key(c, F9)
    check("H5 invert swaps the ends: held = min", near(volume(c, a), -24.0, 0.1), volume(c, a))
    key(c, F9, down=False)
    check("H6 ... released = max", near(volume(c, a), 0.0, 0.1), volume(c, a))
    check("H7 `continuous` on a key is refused",
          refused(c, "mapping.update", id=mt, mode="continuous") == "bad_params")
    c.send("mapping.remove", {"id": mt})

    # ── I ---------------------------------------------------------------------------------------------------
    section("I  persistence and undo")
    mk = add(c, src_key(F6, ["alt", "shift"]), t_mute(a), mode="momentary")
    path2 = os.path.join(WORK, "p2", "p2.objekat.json")
    c.send("project.save_as", {"path": path2})
    doc = read_json(path2)
    kk = next(m for m in doc["controlMappings"] if m["source"]["type"] == "key")
    check("I1 the file keeps the chord (physical key code + modifiers), not a character",
          kk["source"]["keyCode"] == F6 and sorted(kk["source"]["modifiers"]) == ["alt", "shift"], kk["source"])
    check("I2 the file is still format 41", doc.get("version", 0) >= 41, doc.get("version"))
    c.send("project.new")
    c.send("project.open", {"path": path2})
    c.send("wait_idle", {"timeout_ms": 20000})
    ms = [m for m in listing(c) if m["source"]["type"] == "key"]
    check("I3 reopened: the same chord, same mode, no conflict", len(ms) == 1 and ms[0]["source"]["keyCode"] == F6
          and sorted(ms[0]["source"]["modifiers"]) == ["alt", "shift"] and ms[0]["mode"] == "momentary"
          and ms[0]["conflict"] is None, ms)
    a2 = ms[0]["target"]["object_id"]
    r = key(c, F6, ["alt", "shift"])
    check("I4 ... and it serves", r["outcome"] == "user" and muted(c, a2) is True, r)
    key(c, F6, ["alt", "shift"], down=False)
    refused(c, "edit.undo")                                   # the release brought everything back: that step is gone (M-APP-07)
    check("I5 pressed then released: un-muted, and an undo has nothing of it to take back", muted(c, a2) is False)
    check("I6 an undo does not take the key mapping away", len([m for m in listing(c) if m["source"]["type"] == "key"]) == 1)


run(BIN, "keys", body)
