#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""⌘Z inside an open consolidated object takes back ONE step and leaves it open; the other instances follow (I-EDI-12).

`edit.undo` / `edit.redo` go through the door of the keyboard and of the Edit menu (`performUndoShortcut`). After every step the
whole project is read (the tree on screen, the definitions, what is open) and compared with what it was when that step was reached
the first time: nothing is left out but the ids of what a mirror holds, which are new each time it is laid. The sound is compared on
exports. The three instances hold the same content four seconds apart: their exports must be the same samples.

    ./scenario_undo_in_consolidate.py /path/to/objekat.app [basic|opening|closing|nested|plugin|outside|empty|many|saved|rendering|anyhow]
                                                                                       (ENGINE=rust for the other engine)

Exit: 0 if every assertion passes.
"""
import atexit, json, os, random, re, shutil, subprocess, sys, tempfile, time, wave

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient, ObjekatError

APP, WANT = sys.argv[1], sys.argv[2:]
BIN = os.path.join(APP, "Contents", "MacOS", "objekat")
SR, ko, serial = 48000, 0, 0
WORK = tempfile.mkdtemp(prefix="objuic-")
ZERO = "00000000-0000-0000-0000-000000000000"


def check(label, cond, detail=""):
    global ko
    print("%s %s%s" % ("ok   " if cond else "FAIL ", label, "" if cond else "   " + str(detail)[:900]), flush=True)
    ko += not cond
    return cond


def app():
    global serial
    serial += 1
    sock = "/tmp/obju%d-%d.sock" % (os.getpid(), serial)
    p = subprocess.Popen([BIN, "--headless", "--api", "--no-recent", "--language=en", "--socket=" + sock,
                          "--virtual-audio=bs:256"] + (["--engine=rust"] if os.environ.get("ENGINE") == "rust" else []),
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, env=dict(os.environ, OBJ_SKIP_REAL_CARD="1"))
    atexit.register(p.kill)
    for _ in range(240):
        if os.path.exists(sock):
            break
        time.sleep(0.25)
    c = ObjekatClient(sock)
    c.connect()
    return lambda m, **k: c.send(m, k or None)


def tone(hz, sec=4.0):
    f = os.path.join(WORK, "t%d-%g.wav" % (hz, sec))
    if not os.path.exists(f):
        v = 0.2 * np.sin(2 * np.pi * hz * np.arange(int(sec * SR)) / SR)
        with wave.open(f, "wb") as w:
            w.setnchannels(1); w.setsampwidth(3); w.setframerate(SR)
            w.writeframes(np.round(v * 8388607).astype("<i4").view(np.uint8).reshape(-1, 4)[:, :3].tobytes())
    return f


# ---- reading ----------------------------------------------------------------------------------------------------------------
def settle(a):
    """The mirrors are laid again 0.6 s after a gesture: once that is past and nothing runs, the project is at rest."""
    time.sleep(0.75)
    a("wait_idle", timeout_ms=60000)


def walk(items, parent=None):
    for o in items:
        yield o, parent
        yield from walk(o["kind"].get("children", []), o["id"])


def tree(a): return a("project.get_state")["items"]
def get(a, oid): return next((o for o, _ in walk(tree(a)) if o["id"] == oid), None)
def kids(o): return o["kind"].get("children", [])


def plain(o, ids=True):
    """An object without what says nothing of the project: the engine's number of a plugin, and in a mirror every id."""
    def clean(v, key=""):
        if isinstance(v, dict):
            return {k: clean(x, k) for k, x in v.items() if ids or k not in ("id", "isExpanded")}
        if isinstance(v, list):
            return [clean(x) for x in v]
        if isinstance(v, str):
            v = re.sub(r'(<PLUGIN\b[^>]*?) id="[^"]*"', r"\1", v)
            v = re.sub(r' \w+Gain\d?="0\.0"', "", v)      # a default an equaliser spells out once it was given its state back
            return v if ids else re.sub(r"[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}", ZERO, v)
        return round(v, 7) if isinstance(v, float) else v
    return clean(o)


def view(a, defs=True):
    """The whole project as it stands, to be compared with itself later."""
    st = a("consolidate.state")
    s = a("project.get_state")

    def shown(items, inside=()):
        out = []
        for o in items:
            mirror = o["kind"]["type"] == "group" and o.get("definitionID") and o["id"] not in opened(a, s["items"], st)
            p = plain(o)
            if mirror:
                p["kind"]["children"] = [plain(k, ids=False) for k in kids(o)]
            elif kids(o):
                p["kind"]["children"] = shown(kids(o))
            out.append(p)
        return out
    out = {"items": shown(s["items"]), "open": [st["definition"], st["placement"], st["content_root_id"], st["depth"]]}
    if defs:
        out["definitions"] = sorted(plain(s.get("objectDefinitions") or []), key=lambda d: d["id"])
    return out


def opened(a, items, st):
    """The placements open for editing: the one the state names, and the open ones around it."""
    up = {o["id"]: p for o, p in walk(items)}
    out, i = set(), st["placement"]
    while i:
        out.add(i)
        i = up.get(i)
    return out


def differ(x, y, at=""):
    if type(x) != type(y):
        return ["%s: %.80r / %.80r" % (at, x, y)]
    if isinstance(x, dict):
        return [d for k in sorted(set(x) | set(y)) for d in ([] if x.get(k) == y.get(k) else differ(x.get(k), y.get(k), at + "." + k))]
    if isinstance(x, list):
        if len(x) != len(y):
            return ["%s: %d / %d entries" % (at, len(x), len(y))]
        return [d for i, (p, q) in enumerate(zip(x, y)) if p != q for d in differ(p, q, "%s[%d]" % (at, i))]
    if isinstance(x, float) and abs(x - y) < 2e-7:
        return []
    return ["%s: %.120r / %.120r" % (at, x, y)]


def same(label, x, y):
    d = [] if x == y else differ(x, y)
    return check(label, not d, d[:6])


def export(a, end=13.0, start=0):
    path = os.path.join(WORK, "e%d.wav" % random.randrange(10 ** 9))
    j = a("export.run", format="wav", sample_rate=SR, dithering=False, start=start, end=end, path=path)
    a("job.wait", id=j["job_id"], timeout_ms=60000)
    with wave.open(path) as w:
        b = np.frombuffer(w.readframes(w.getnframes()), np.uint8).reshape(-1, w.getnchannels(), w.getsampwidth())[:, :, -3:]
    os.remove(path)
    return (b[:, :, 0].astype(np.int64) | b[:, :, 1].astype(np.int64) << 8 | b[:, :, 2].astype(np.int8).astype(np.int64) << 16) / 8388608


def same_sound(label, x, y, tol=2e-5):
    n = min(len(x), len(y))
    gap = np.abs(x[:n] - y[:n]).max(axis=1)
    return check(label, abs(len(x) - len(y)) < 2 and gap.max() < tol and np.abs(x).max() > 0.01,
                 "worst %.5f at %.3f s, level %.3f" % (gap.max(), gap.argmax() / SR, np.abs(x).max()))


def follow(label, a, ids, open_id):
    """Every other instance holds what the open one holds, at its own place, and is heard so."""
    st = {o["id"]: o for o, _ in walk(tree(a))}
    root, at = plain(kids(st[open_id])[0], ids=False), st[open_id]["startTime"]

    def moved(o, dt):
        o = dict(o, startTime=round(o["startTime"] + dt, 6))
        if o["kind"].get("children") is not None:
            o["kind"] = dict(o["kind"], children=[moved(k, dt) for k in kids(o)])
        return o
    for i in ids:
        if i == open_id:
            continue
        if not check("%s: %s is a mirror" % (label, i[:4]), len(kids(st[i])) == 1, st[i]["kind"]["type"]):
            continue
        same("%s: %s holds the same" % (label, i[:4]), moved(root, 0), moved(plain(kids(st[i])[0], ids=False), at - st[i]["startTime"]))


def thrice(label, a, sound=None):
    """The three instances, four seconds apart, are heard alike."""
    s = export(a) if sound is None else sound
    p = [s[k * 4 * SR:k * 4 * SR + int(3.9 * SR)] for k in range(3)]
    same_sound(label + ": the 2nd is heard as the 1st", p[0], p[1]); same_sound(label + ": the 3rd too", p[0], p[2])
    return s


# ---- the project --------------------------------------------------------------------------------------------------------------
def job(a, m, **q):
    r = a(m, **q)
    a("job.wait", id=r["job_id"], timeout_ms=60000)
    a("wait_idle", timeout_ms=60000)
    return r


def new(a, name):
    a("project.new")
    a("project.save_as", path=os.path.join(WORK, name, "p.objekat"))


def make(a, name, plugin=False):
    """Three instances of a group of two sounds, at 0, 4 and 8 s."""
    new(a, name)
    x = a("object.add", path=tone(220), lane=0, start=0, duration=2.0)["id"]
    y = a("object.add", path=tone(330), lane=1, start=0.5, duration=2.0)["id"]
    eq = None
    if plugin:
        eq = a("plugin.add", host=x, identifier="4bandEq")["plugin"]["id"]
    g = a("group.create", ids=[x, y])["id"]
    job(a, "consolidate.make", id=g)
    ids = [next(o["id"] for o, _ in walk(tree(a)) if o.get("definitionID"))]
    for k in (4.0, 8.0):
        i = a("object.duplicate", ids=[ids[-1]])["ids"][0]
        a("object.move", id=i, lane=0, start=k)
        ids.append(i)
    settle(a)
    return ids


def begin(a, i):
    a("consolidate.edit_begin", placement=i)
    settle(a)
    return a("consolidate.state")["content_root_id"]


def inside(a):
    st = a("consolidate.state")
    return kids(get(a, st["content_root_id"])) if st["editing"] else []


def undo(a, n=1):
    for _ in range(n):
        a("edit.undo")


def redo(a, n=1):
    for _ in range(n):
        a("edit.redo")


def five(a):
    """Five gestures inside, each at rest before the next; what the project was before each one and after the last."""
    def x(k=0): return inside(a)[k]
    out = [view(a)]
    for g in (lambda: a("object.set_gain", ids=[x()["id"]], db=-6),
              lambda: a("object.move", id=x(1)["id"], start=x(1)["startTime"] + 0.3),
              lambda: a("object.split_at", ids=[x()["id"]], seconds=x()["startTime"] + 1.0),
              lambda: a("object.set_mute", ids=[x()["id"]], muted=True),
              lambda: a("object.remove", ids=[x(1)["id"]])):
        g(); settle(a)
        out.append(view(a))
    return out


# ---- the cases -----------------------------------------------------------------------------------------------------------------
def basic():
    a = app()
    ids = make(a, "basic")
    closed, quiet = view(a), export(a)
    begin(a, ids[1])
    steps = five(a)
    sounds = [thrice("5 gestures", a)]
    undo(a, 2); settle(a)
    same("2 undos: the project after the third gesture", view(a), steps[3])
    follow("2 undos", a, ids, ids[1])
    thrice("2 undos", a)
    redo(a, 2); settle(a)
    same("2 redos: the project after the fifth", view(a), steps[5])
    same_sound("2 redos: the sound after the fifth", export(a), sounds[0])
    follow("2 redos", a, ids, ids[1])
    for k in range(4, -1, -1):
        undo(a); settle(a)
        same("undo down to %d" % k, view(a), steps[k])
    follow("all undone, still open", a, ids, ids[1])
    same_sound("all undone, still open: the sound of the closed object", export(a), quiet, 2e-3)
    undo(a); settle(a)
    same("one more: the project before the opening", view(a), closed)
    same_sound("one more: its sound", export(a), quiet)
    for k in range(6):
        redo(a); settle(a)
        same("redo up to %d" % k, view(a), steps[k])
    same_sound("all redone: the sound after the fifth", export(a), sounds[0])


def opening():
    """Nothing done inside: one undo closes, the next goes on with what came before; redo opens again."""
    a = app()
    ids = make(a, "opening")
    before = view(a)
    a("object.set_gain", ids=[ids[2]], db=-4); settle(a)
    closed = view(a)
    begin(a, ids[0])
    live = view(a)
    undo(a); settle(a)
    same("opened, undo: closed, as before", view(a), closed)
    undo(a); settle(a)
    same("undo again: the gesture before the opening", view(a), before)
    redo(a, 2); settle(a)
    same("2 redos: open again", view(a), live)
    a("object.set_gain", ids=[inside(a)[0]["id"]], db=-9); settle(a)
    follow("a gesture after the object was opened by a redo", a, ids, ids[0])
    thrice_gain(a, ids)
    job(a, "consolidate.edit_commit", mode="propagate")
    check("it closes", not a("consolidate.state")["editing"])
    undo(a); settle(a)
    same("undo of the closing: closed, as it was", view(a), closed)
    begin(a, ids[0]); undo(a); redo(a); undo(a); settle(a)
    same("opened, undo, redo, undo in a row", view(a), closed)
    begin(a, ids[0]); undo(a); redo(a); settle(a)
    check("Esc on an object a redo opened asks nothing", not a("consolidate.edit_cancel")["editing"])
    settle(a)
    same("and gives the project back", view(a), closed)


def thrice_gain(a, ids):
    """The third instance has 4 dB less: heard alike once that is given back."""
    s = export(a)
    p = [s[k * 4 * SR:k * 4 * SR + int(3.9 * SR)] for k in range(3)]
    same_sound("the 2nd is heard as the 1st", p[0], p[1]); same_sound("the 3rd too, 4 dB lower", p[0], p[2] * 10 ** (4 / 20), 1e-4)


def closing():
    for mode in ("propagate", "variant"):
        a = app()
        ids = make(a, "closing-" + mode)
        before, first = view(a), export(a)
        begin(a, ids[0])
        five(a)
        undo(a, 2); settle(a)
        inner = export(a)
        job(a, "consolidate.edit_commit", mode=mode); settle(a)
        after, second = view(a), export(a)
        what = "closed (%s)" % mode
        one = int(3.9 * SR)
        same_sound(what + ": the open object's sound, after its 2 undos", second[:one], inner[:one], 2e-3)
        if mode == "propagate":
            thrice(what, a, second)
            check(what + ": one object", len(after["definitions"]) == 1)
        else:
            same_sound(what + ": the others unchanged", second[4 * SR:], first[4 * SR:])
            check(what + ": two objects", len(after["definitions"]) == 2)
        undo(a); settle(a)
        same(what + ", undo: the project before the opening", view(a), before)
        same_sound(what + ", undo: its sound", export(a), first)
        redo(a); settle(a)
        same(what + ", redo: closed again", view(a), after)
        same_sound(what + ", redo: its sound", export(a), second)
        # Another edit from the same point: it writes a wave of the same revision.
        undo(a); settle(a)
        begin(a, ids[0])
        a("object.set_gain", ids=[inside(a)[1]["id"]], db=-20); settle(a)
        inner = export(a)
        job(a, "consolidate.edit_commit", mode=mode); settle(a)
        same_sound(what + ", undone, edited otherwise: the new sound", export(a)[:one], inner[:one], 2e-3)
        path = os.path.join(WORK, "closing-" + mode, "p.objekat")
        last, file = export(a), view(a)
        reopen(a, path)
        same_sound(what + ", saved, reopened: the same sound", export(a), last)
        same(what + ", saved, reopened: the same project", view(a), file)


def reopen(a, path):
    a("project.save")
    a("project.new")
    a("project.open", path=path)
    a("wait_idle", timeout_ms=60000)
    settle(a)


def nested():
    """X inside Y, Y twice, X also on its own: edits at each level, undone at each level."""
    a = app()
    new(a, "nested")
    x = a("group.create", ids=[a("object.add", path=tone(220), lane=0, start=0, duration=1.5)["id"],
                               a("object.add", path=tone(330), lane=1, start=0.5, duration=1.0)["id"]])["id"]
    job(a, "consolidate.make", id=x)
    alone = a("object.duplicate", ids=[x])["ids"][0]
    a("object.move", id=alone, lane=0, start=9.0)
    y = a("group.create", ids=[x, a("object.add", path=tone(500), lane=2, start=1.0, duration=1.5)["id"]])["id"]
    job(a, "consolidate.make", id=y)
    y2 = a("object.duplicate", ids=[y])["ids"][0]
    a("object.move", id=y2, lane=0, start=4.0)
    settle(a)
    seen, sounds = [view(a)], [export(a)]

    def note(what):
        settle(a); seen.append(view(a)); sounds.append(export(a)); names.append(what)
    names = ["before"]
    begin(a, y); note("Y open")
    a("object.set_gain", ids=[next(o["id"] for o in inside(a) if not o.get("definitionID"))], db=-5); note("a gesture in Y")
    inner = next(o["id"] for o in inside(a) if o.get("definitionID"))
    begin(a, inner); note("X open in Y")
    check("two objects are open", a("consolidate.state")["depth"] == 2, a("consolidate.state"))
    a("object.set_gain", ids=[inside(a)[0]["id"]], db=-8); note("a gesture in X")
    a("object.remove", ids=[inside(a)[1]["id"]]); note("another in X")
    for k in range(len(seen) - 2, -1, -1):
        undo(a); settle(a)
        same("undo: " + names[k], view(a), seen[k])
        same_sound("undo: %s, the sound" % names[k], export(a), sounds[k])
    for k in range(1, len(seen)):
        redo(a); settle(a)
        same("redo: " + names[k], view(a), seen[k])
    same_sound("redone: the sound", export(a), sounds[-1])
    # The deepest is closed: one step in the object around it, which stays open.
    job(a, "consolidate.edit_commit", mode="propagate"); note("X closed in Y")
    check("Y is still open", a("consolidate.state")["placement"] == y and a("consolidate.state")["depth"] == 1)
    a("object.set_gain", ids=[next(o["id"] for o in inside(a) if not o.get("definitionID"))], db=-1); note("a gesture in Y again")
    undo(a); settle(a)
    same("undo in Y: X closed", view(a), seen[-2])
    undo(a); settle(a)
    same("undo of X's closing: Y as it was when X was opened", view(a), seen[2])
    same_sound("undo of X's closing: the sound", export(a), sounds[2])
    undo(a, 2); settle(a)
    same("undone to the start", view(a), seen[0])
    same_sound("undone to the start: the sound", export(a), sounds[0])
    redo(a, 4); settle(a)
    same("redone to the end", view(a), seen[-1])
    same_sound("redone to the end: the sound", export(a), sounds[-1])
    job(a, "consolidate.edit_commit", mode="propagate"); settle(a)
    s = export(a)
    same_sound("Y closed: its two instances alike", s[:int(3.9 * SR)], s[4 * SR:4 * SR + int(3.9 * SR)])
    undo(a); settle(a)
    v = view(a)
    check("undo of Y's closing: Y closed, on its first wave", not a("consolidate.state")["editing"] and v["items"] == seen[0]["items"],
          differ(v["items"], seen[0]["items"])[:5])


def plugin():
    a = app()
    ids = make(a, "plugin", plugin=True)
    closed, quiet = view(a), export(a)
    begin(a, ids[0])
    eq = next(p["id"] for o in inside(a) for p in o.get("plugins", []))

    def params(): return [round(p["value"], 5) for p in a("plugin.get_params", plugin=eq)["params"]]
    first, live = params(), view(a)
    lo = a("plugin.get_params", plugin=eq)["params"]
    k = next(i for i, p in enumerate(lo) if "gain" in p["name"].lower())
    # A knob is not a step by itself (E-EDI-04): it goes back with the gesture before it. Should it be one, one undo more.
    def back():
        undo(a); settle(a)
        if inside(a) and inside(a)[1].get("volumeDb") == -6:
            undo(a); settle(a)
    a("object.set_gain", ids=[inside(a)[1]["id"]], db=-6); settle(a)
    a("plugin.set_param", plugin=eq, index=k, value=lo[k]["min"]); settle(a)
    turned, both, heard = params(), view(a), thrice("a knob turned inside", a)
    check("the knob turned is heard", np.abs(heard[:len(quiet)] - quiet[:len(heard)]).max() > 0.02)
    a("object.move", id=inside(a)[1]["id"], start=0.7); settle(a)
    undo(a); settle(a)
    check("a gesture after it undone: the knob stays", params() == turned, (params(), turned))
    same("a gesture after it undone: the project", view(a), both)
    same_sound("a gesture after it undone: the sound", export(a), heard)
    back()
    check("the knob undone", params() == first, (params(), first))
    same("the knob undone: the project", view(a), live)
    thrice("the knob undone", a)
    while a("app.info") and params() != turned:
        redo(a); settle(a)
    same("the knob redone: the project", view(a), both)
    same_sound("the knob redone: the sound", export(a), heard)
    back()
    check("nothing left to ask about", not a("consolidate.edit_cancel")["editing"])
    settle(a)
    same("closed: as before", view(a), closed)
    same_sound("closed: the sound", export(a), quiet)
    # A knob turned on a plugin put in, taken out, and the listening after a rebuild: the others still follow.
    begin(a, ids[0])
    b = a("plugin.add", host=inside(a)[1]["id"], identifier="4bandEq")["plugin"]["id"]; settle(a)
    undo(a); redo(a); settle(a)
    a("plugin.set_param", plugin=b, index=k, value=lo[k]["min"]); settle(a)
    follow("a plugin added, undone, redone, turned", a, ids, ids[0])
    thrice("a plugin added, undone, redone, turned", a)


def outside():
    """Gestures around the open object, on the instance's own side, and on a mirror."""
    a = app()
    ids = make(a, "outside")
    lone = a("object.add", path=tone(700), lane=5, start=1.0, duration=1.0)["id"]; settle(a)
    seen, names = [view(a)], ["before"]

    def step(what, m, **k):
        a(m, **k); settle(a); seen.append(view(a)); names.append(what)
    begin(a, ids[0]); seen.append(view(a)); names.append("open")
    step("a sound outside moved", "object.move", id=lone, start=2.0)
    step("a gesture inside", "object.set_gain", ids=[inside(a)[0]["id"]], db=-7)
    step("a mirror moved", "object.move", id=ids[2], start=8.5)
    step("the instance's own gain", "object.set_gain", ids=[ids[0]], db=-3)
    step("a mirror's own gain", "object.set_gain", ids=[ids[1]], db=-2)
    step("a sound taken in", "group.reparent", ids=[lone], group=ids[0])
    step("a sound taken out", "group.eject", ids=[inside(a)[0]["id"]])
    step("another instance pasted", "object.duplicate", ids=[ids[1]])
    step("a mirror removed", "object.remove", ids=[ids[2]])
    end = export(a, 16)
    for k in range(len(seen) - 2, -1, -1):
        undo(a); settle(a)
        same("undo: " + names[k], view(a), seen[k])
    for k in range(1, len(seen)):
        redo(a); settle(a)
        same("redo: " + names[k], view(a), seen[k])
    same_sound("redone: the sound", export(a, 16), end)


def empty():
    """A gesture that changes nothing is no step; Esc asks only when something is left."""
    a = app()
    ids = make(a, "empty")
    begin(a, ids[0])
    live = view(a)

    def refused():
        try:
            a("consolidate.edit_cancel"); return False
        except ObjekatError:
            return True
    x = inside(a)[0]["id"]
    a("object.set_gain", ids=[x], db=-6); settle(a)
    one = view(a)
    a("object.set_gain", ids=[x], db=-6); a("object.move", id=x, start=inside(a)[0]["startTime"]); settle(a)
    undo(a); settle(a)
    same("a gesture, two that change nothing, one undo: the start", view(a), live)
    redo(a); settle(a)
    same("one redo: the gesture", view(a), one)
    check("Esc asks: something was changed", refused())
    undo(a)
    a("object.move", id=x, start=inside(a)[0]["startTime"]); settle(a)
    redo(a); settle(a)
    same("a gesture that changes nothing keeps the redo", view(a), one)
    undo(a); settle(a)
    check("Esc after the undos asks nothing", not refused())
    check("and it is closed", not a("consolidate.state")["editing"])


def many():
    """More gestures than the 50 steps kept: the opening's own step has gone."""
    a = app()
    ids = make(a, "many")
    closed, quiet = view(a), export(a)
    begin(a, ids[0])
    x, seen = inside(a)[0]["id"], []
    for k in range(60):
        a("object.set_gain", ids=[x], db=-0.1 * (k + 1))
        if k == 9:
            settle(a); tenth = view(a)
    settle(a)
    n = 0
    try:
        while a("edit.undo")["can_undo"]:
            n += 1
    except ObjekatError as e:
        print("      ", e)
    settle(a)
    check("50 steps back, the object still open", n + 1 == 50 and a("consolidate.state")["editing"], n + 1)
    same("the project after the tenth gesture", view(a), tenth)
    redo(a, 50); settle(a)
    job(a, "consolidate.edit_commit", mode="propagate"); settle(a)
    undo(a); settle(a)
    same("closed, then undone: the project before the opening", view(a), closed)
    same_sound("closed, then undone: its sound", export(a), quiet)


def saved():
    a = app()
    ids = make(a, "saved")
    path = os.path.join(WORK, "saved", "p.objekat")
    begin(a, ids[0])
    five(a)
    undo(a, 2); settle(a)
    inner = export(a)
    a("project.save")
    check("saved while open", not a("app.info")["dirty"])
    undo(a)
    check("an undo after a save: the project is modified", a("app.info")["dirty"])
    redo(a); settle(a)
    # What a file holds of an open object: the instance as it was closed (the content is not baked yet).
    b = app()
    b("project.open", path=path); settle(b)
    items = tree(b)
    check("the file saved while open: three closed instances",
          sorted(o["id"] for o in items if o.get("definitionID") and o["kind"]["type"] == "clip") == sorted(ids) and len(items) == 3, items)
    job(a, "consolidate.edit_commit", mode="propagate"); settle(a)
    v, s = view(a), thrice("closed", a)
    same_sound("closed: the sound it had open", s, inner, 2e-3)
    reopen(a, path)
    same("reopened: the same project", view(a), v)
    same_sound("reopened: the same sound", export(a), s)
    # Everything undone, saved, reopened.
    ids = make(a, "saved2")
    v, s = view(a), export(a)
    begin(a, ids[2])
    five(a)
    undo(a, 6); settle(a)
    reopen(a, os.path.join(WORK, "saved2", "p.objekat"))
    same("everything undone, saved, reopened: the project before the opening", view(a), v)
    same_sound("everything undone, saved, reopened: its sound", export(a), s)


def rendering():
    """⌘Z while the closing is being rendered: the closing is what goes back, the object stays open."""
    a = app()
    new(a, "rendering")
    long = 3000 if os.environ.get("ENGINE") == "rust" else 200
    x = a("object.add", path=tone(220, long), lane=0, start=0)["id"]
    y = a("object.add", path=tone(330, long), lane=1, start=0)["id"]
    i = a("group.create", ids=[x, y])["id"]
    job(a, "consolidate.make", id=i)
    begin(a, i)
    live = view(a)
    a("object.set_gain", ids=[inside(a)[0]["id"]], db=-6); settle(a)
    one = view(a)
    for what, act, want in (("undo", lambda: undo(a), one), ("undo twice", lambda: undo(a, 2), live)):
        a("consolidate.edit_commit", mode="propagate")
        check("%s: the closing is being rendered" % what, a("consolidate.state")["renders"], a("consolidate.state"))
        act()
        settle(a)
        check("%s: the render has stopped" % what, not a("consolidate.state")["renders"])
        same("%s during it" % what, view(a), want)
        if what == "undo twice":
            redo(a); settle(a)
            same("redo after it", view(a), one)
    a("consolidate.edit_commit", mode="propagate")
    a("consolidate.edit_cancel", discard=True); settle(a)
    v = view(a)
    check("Esc during it: closed, on its first wave", not a("consolidate.state")["editing"] and v["definitions"][0]["revision"] == 0, v["definitions"])
    check("nothing was said to have failed", not [d for d in a("app.dialogs")["dialogs"] if "fail" in d["title"].lower()], a("app.dialogs"))
    begin(a, i)
    a("object.set_gain", ids=[inside(a)[0]["id"]], db=-12); settle(a)
    inner = export(a, 5)
    job(a, "consolidate.edit_commit", mode="propagate"); settle(a)
    same_sound("closed for good: the sound it had open", export(a, 5), inner, 2e-3)


def anyhow():
    """Gestures at random inside, around, on the instances, at two levels; then every step back and every step again."""
    lo, hi = map(int, os.environ.get("SEEDS", "0-6").split("-"))
    for seed in range(lo, hi):
        a, rnd = app(), random.Random(seed)
        new(a, "any%d" % seed)
        x = a("group.create", ids=[a("object.add", path=tone(220), lane=0, start=0, duration=1.5)["id"],
                                   a("object.add", path=tone(330), lane=1, start=0.5, duration=1.0)["id"]])["id"]
        job(a, "consolidate.make", id=x)
        x2 = a("object.duplicate", ids=[x])["ids"][0]
        a("object.move", id=x2, lane=0, start=12.0)
        y = a("group.create", ids=[x, a("object.add", path=tone(500), lane=2, start=1.0, duration=1.5)["id"]])["id"]
        job(a, "consolidate.make", id=y)
        ys = [y]
        for at in (4.0, 8.0):
            i = a("object.duplicate", ids=[ys[-1]])["ids"][0]
            a("object.move", id=i, lane=0, start=at)
            ys.append(i)
        lone = a("object.add", path=tone(700), lane=6, start=3.0, duration=1.0)["id"]
        settle(a)
        start = view(a)
        if seed % 2:                                     # an instance that is fast, one turned round
            a("object.set_speed", id=ys[1], ratio=1.25); a("object.set_reversed", id=ys[2], reversed=True); settle(a)
            start = view(a)
        sounds = {0: export(a, 16)}
        begin(a, rnd.choice(ys))
        seen, said = [start, view(a)], ["open"]

        def whole(a):
            """The instances on the timeline, and how many of them have an open object where it should be."""
            st = a("consolidate.state")
            return sorted(o["id"] for o in tree(a) if o.get("definitionID")), get(a, st["content_root_id"]) is not None
        parts = [whole(a)]

        def gesture():
            st = a("consolidate.state")
            root = get(a, st["content_root_id"])
            if root is None or whole(a) != parts[0]:
                # Set aside: a sound taken out and laid over a mirror cuts it, over the open object erases it (without any undo too).
                undo(a); settle(a)
                return check("seed %d: what a sound taken out had covered is back" % seed, whole(a) == parts[0], (whole(a), parts[0])) and None
            deep = [o for o, _ in walk(kids(root)) if not o.get("definitionID")]
            inst = [o for o in kids(root) if o.get("definitionID") and o["kind"]["type"] == "clip"]
            o = rnd.choice(deep) if deep else None
            kind = rnd.choice(["gain", "gain", "move", "trim", "cut", "fade", "mute", "add", "remove", "group", "root", "plugin", "stage", "mirror",
                               "lone", "in", "out", "open", "close"])
            s = lambda v: round(v, 3)
            if kind == "gain" and o: a("object.set_gain", ids=[o["id"]], db=s(rnd.uniform(-20, 0)))
            elif kind == "move" and o: a("object.move", id=o["id"], start=s(max(0, o["startTime"] + rnd.uniform(-0.5, 0.5))))
            elif kind == "trim" and o: a("object.trim", id=o["id"], start=s(o["startTime"] + 0.1 * o["duration"]), duration=s(0.7 * o["duration"]))
            elif kind == "cut" and o: a("object.split_at", ids=[o["id"]], seconds=s(o["startTime"] + rnd.uniform(0.2, 0.8) * o["duration"]))
            elif kind == "fade" and o: a("object.set_fade", id=o["id"], **{"in": s(rnd.uniform(0, 0.3)), "out": s(rnd.uniform(0, 0.3))})
            elif kind == "mute" and o: a("object.set_mute", ids=[o["id"]], muted=not o.get("isMuted", False))
            elif kind == "add": a("object.add", path=tone(rnd.choice([260, 410, 610])), start=s(root["startTime"] + rnd.uniform(0, 1.5)), duration=0.6, group=root["id"])
            elif kind == "remove" and len(deep) > 1: a("object.remove", ids=[o["id"]])
            elif kind == "group" and o:
                try: a("group.create", ids=[o["id"]])
                except ObjekatError as e:                 # made in a folded group, it is not found among the lanes shown, yet it is there
                    if "no group created" not in str(e): raise
            elif kind == "root": a("object.set_gain", ids=[root["id"]], db=s(rnd.uniform(-9, 0)))
            elif kind == "plugin" and o: a("plugin.add_gain_stage", host=o["id"], face="gain", gain_db=s(rnd.uniform(-9, 0)))
            elif kind == "stage": a("object.set_gain", ids=[st["placement"]], db=s(rnd.uniform(-9, 0)))
            elif kind == "mirror": a("object.set_gain", ids=[rnd.choice(ys + [x2])], db=s(rnd.uniform(-9, 0)))
            elif kind == "lone": a("object.move", id=lone, start=s(rnd.uniform(0, 8)))
            elif kind == "in": a("group.reparent", ids=[lone], group=st["placement"])
            elif kind == "out" and o: a("group.eject", ids=[o["id"]])
            elif kind == "open" and inst: a("consolidate.edit_begin", placement=inst[0]["id"])
            elif kind == "close" and st["depth"] == 2:
                job(a, "consolidate.edit_commit", mode=rnd.choice(["propagate", "variant"]))
                return "close"
            else: return None
            return kind

        def try_gesture():
            """One gesture, taken back at once when it broke an instance (see `gesture`)."""
            g = gesture()
            if g and whole(a) != parts[0]:
                gesture()
                return None
            return g

        calm = seed % 3 != 2                             # one seed in three: gestures faster than the mirrors
        while len(said) < (22 if calm else 28):
            try:
                g = try_gesture()
            except ObjekatError as e:
                continue
            if g is None:
                continue
            if calm or g == "close": settle(a)
            v = view(a) if calm or len(said) % 10 == 0 else None
            if g == "close":                              # the steps made inside became one
                while seen and (seen[-1] is None or seen[-1]["open"][3] == 2):
                    seen.pop(); said.pop()
            if v is not None and seen[-1] == v:
                continue
            seen.append(v); said.append(g)
        settle(a)
        seen[-1] = view(a)
        what, last = "seed %d (%s)" % (seed, " ".join(said)), len(seen) - 1
        sounds[last] = export(a, 16)
        good = True
        depth_end = a("perf.census")["undo_depth"]
        for k in range(last - 1, -1, -1) if calm else ():
            undo(a); settle(a)
            if view(a) != seen[k]:
                good = good and check("%s: undone to step %d" % (what, k), False, differ(view(a), seen[k])[:5])
        while not calm and a("consolidate.state")["editing"]:       # as fast as they come, down to the opening included
            undo(a)
        settle(a)
        if calm:
            check("%s: every undo gives the step before" % what, good)
        same("%s: all undone, the project before the opening" % what, view(a), start)
        same_sound("%s: all undone, its sound" % what, export(a, 16), sounds[0])
        for k in range(1, last + 1) if calm else ():
            redo(a); settle(a)
            if view(a) != seen[k]:
                good = good and check("%s: redone to step %d" % (what, k), False, differ(view(a), seen[k])[:5])
        if calm:
            check("%s: every redo gives the step after" % what, good)
        try:
            while a("edit.redo")["can_redo"]: pass
        except ObjekatError:
            pass
        settle(a)
        same("%s: all redone, the project at the end" % what, view(a), seen[last])
        same_sound("%s: all redone, its sound" % what, export(a, 16), sounds[last])
        check("%s: as many steps kept" % what, a("perf.census")["undo_depth"] == depth_end, (a("perf.census")["undo_depth"], depth_end))
        # Two levels open, or an instance turned round: what is heard open is not what is heard closed, undo or not.
        alike = not seed % 2 and a("consolidate.state")["depth"] == 1
        while a("consolidate.state")["editing"]:
            job(a, "consolidate.edit_commit", mode="propagate")
        settle(a)
        v, s = view(a), export(a, 16)
        same_sound("%s: closed, the sound it had open" % what, s, sounds[last], 5e-3) if alike else None
        undo(a); settle(a)
        same("%s: closed, undone: the project before the opening" % what, view(a)["items"], start["items"])
        redo(a); settle(a)
        same("%s: closed again by a redo" % what, view(a), v)
        reopen(a, os.path.join(WORK, "any%d" % seed, "p.objekat"))
        same("%s: saved, reopened: the same project" % what, view(a), v)
        same_sound("%s: saved, reopened: the same sound" % what, export(a, 16), s)


if __name__ == "__main__":
    todo = {"basic": basic, "opening": opening, "closing": closing, "nested": nested, "plugin": plugin, "outside": outside, "empty": empty,
            "many": many, "saved": saved, "rendering": rendering, "anyhow": anyhow}
    for k, f in todo.items():
        if not WANT or k in WANT:
            print("— " + k)
            try:
                f()
            except ObjekatError as e:
                check("%s: a command failed" % k, False, "%s (line %d)" % (e, e.__traceback__.tb_next.tb_lineno))
    shutil.rmtree(WORK, ignore_errors=True)
    print("\n" + ("ALL PASS" if not ko else "%d FAILED" % ko))
    sys.exit(1 if ko else 0)
