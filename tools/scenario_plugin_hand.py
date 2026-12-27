#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""A setting made in a plugin's own window is a step of ⌘Z (M-EDI-30, E-EDI-04).

    objekat.app/Contents/MacOS/objekat --headless --api --no-audio --no-recent --socket=/tmp/o.sock
    ./scenario_plugin_hand.py /tmp/o.sock /tmp/trial [NAME ...]

No window opens: `debug.plugin_hand` makes the plugin say what its window makes it say (a gesture begins, a value moves, it
ends, the state changes), at the plugin itself, so the whole path below is the real one.

NAME: other plugins of this machine to go through the same thing, `format:part of the name` ("VST3:FabFilter Pro-Q 4").

Exit: 0 if every assertion passes, 1 otherwise.
"""
import json, os, random, re, shutil, sys, time
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient, ObjekatError

if len(sys.argv) < 3:
    print(__doc__); sys.exit(2)
SOCK, ROOT = sys.argv[1], os.path.join(os.path.realpath(sys.argv[2]), "ph")
NAMES = sys.argv[3:]
shutil.rmtree(ROOT, ignore_errors=True); os.makedirs(ROOT)
BIP = os.path.join(HERE, "fixtures", "bip.wav")
bad = []


def check(label, ok, detail=""):
    print(("ok    " if ok else "FAIL  ") + label + ("" if ok else "   " + str(detail)[:400]), flush=True)
    if not ok: bad.append(label)
    return ok


client = ObjekatClient(SOCK, timeout=300.0); client.connect()
client.send("app.set_dialog_policy", {"policy": "assume_yes"})
def c(_cmd, **p): return client.send(_cmd, p or None)
def refused(_cmd, **p):
    try: c(_cmd, **p)
    except ObjekatError as e: return e.code
def idle(): c("wait_idle", timeout_ms=60000)
def depth(): return c("perf.census")["undo_depth"]
def hand(plugin, action, **p): return c("debug.plugin_hand", plugin=plugin, action=action, **p)
def values(plugin): return [round(p["value"], 5) for p in c("plugin.get_params", plugin=plugin)["params"]]
def rest(): time.sleep(0.6); idle()
def near(a, b): return len(a) == len(b) > 0 and all(abs(x - y) < 2e-3 * max(1.0, abs(x)) for x, y in zip(a, b))


def turn(plugin, index, value, wait=True):
    """A knob: grabbed, turned by degrees, let go."""
    hand(plugin, "begin", index=index)
    for i in range(1, 6): hand(plugin, "set", index=index, value=value * i / 5 + 0.5 * (1 - i / 5))
    hand(plugin, "end", index=index)
    if wait: rest()


def ready(plugin):
    end = time.time() + 60
    while time.time() < end:
        try:
            if values(plugin): break
        except ObjekatError: pass
        time.sleep(0.2)
    last = None                                  # its state is laid, and it no longer moves
    while time.time() < end:
        now = values(plugin)
        if now == last: return now
        last = now; time.sleep(0.7)


def knobs(plugin, want=3):
    """Parameters a hand can turn: read back as they are set, and by degrees (a switch says 0.8 and keeps 1)."""
    out = []

    def at(i, v):
        hand(plugin, "set", index=i, value=v); hand(plugin, "hear"); time.sleep(0.15 if NAMES else 0.05)
        return values(plugin), c("plugin.get_state", plugin=plugin, include_chunk=True)["state"]
    for i in range(60):
        try: seen = [at(i, v) for v in (0.3, 0.55, 0.65, 0.8)]
        except ObjekatError: break
        moved = [k for k, (x, y) in enumerate(zip(seen[0][0], seen[3][0])) if x != y]
        if len(moved) == 1 and moved[0] not in [k for _, k in out] and len({x for _, x in seen}) == 4: out.append((i, moved[0]))
        if len(out) == want: break
    hand(plugin, "hear")
    # What was tried leaves switches at 0.8; its own state, laid again, says what the plugin made of it.
    c("debug.plugin_inject_state", plugin=plugin, state=c("plugin.get_state", plugin=plugin, include_chunk=True)["state"]); ready(plugin)
    return out


def host(identifier, fmt, lane=0):
    o = c("object.add", path=BIP, lane=lane, start=1.0)["id"]
    p = c("plugin.add", host=o, identifier=identifier, format=fmt)["plugin"]["id"]
    idle(); return o, p


def fresh(name):
    c("project.new"); c("project.save_as", path=os.path.join(ROOT, name, name + ".objekat")); idle()


def start(o): return round(c("object.get", id=o)["start"], 4)


def one(label, identifier, fmt):
    print("── " + label, flush=True)
    fresh(label.replace(" ", "_").replace(":", "_"))
    o, p = host(identifier, fmt)
    if not ready(p): return check(label + ": loaded", False)
    ks = knobs(p)
    if len(ks) < 2: return check(label + ": two knobs to turn", False, ks)
    (ka, ia), (kb, ib) = ks[0], ks[1]
    time.sleep(0.5); idle()

    d = depth(); hand(p, "open"); rest()
    check(label + ": opened, untouched: no step", depth() == d)
    v0 = values(p)
    hand(p, "begin", index=ka); hand(p, "end", index=ka); rest()
    check(label + ": a knob grabbed and let go: no step", depth() == d)

    # Three gestures, three ⌘Z.
    turn(p, ka, 0.55); v1 = values(p)
    check(label + ": a knob turned: one step", depth() == d + 1 and v1[ia] != v0[ia], (depth() - d, v0[ia], v1[ia]))
    c("object.move", id=o, start=3.0); rest()
    turn(p, kb, 0.45); v2 = values(p)
    check(label + ": a move then another knob: three steps", depth() == d + 3, depth() - d)
    seen = []
    for _ in range(3): c("edit.undo"); idle(); time.sleep(0.4); seen.append((values(p), start(o)))
    check(label + ": the first ⌘Z gives the second knob back, alone", near(seen[0][0], v1) and seen[0][1] == 3.0, seen[0])
    check(label + ": the second one the move, alone", near(seen[1][0], v1) and seen[1][1] == 1.0)
    check(label + ": the third one the first knob", near(seen[2][0], v0), [x for x in zip(seen[2][0], v0) if x[0] != x[1]][:4])
    for _ in range(3): c("edit.redo"); idle(); time.sleep(0.4)
    check(label + ": redone: as before", near(values(p), v2) and start(o) == 3.0)
    check(label + ": undoing and redoing made no step", depth() == d + 3, depth() - d)

    # ⌘Z before the step had time to be made.
    turn(p, ka, 0.9, wait=False); c("edit.undo"); rest()
    check(label + ": a knob, and ⌘Z at once: that knob, alone", near(values(p), v2) and start(o) == 3.0 and depth() == d + 3, depth() - d)
    turn(p, ka, 0.7, wait=False); c("object.move", id=o, start=5.0); rest()
    check(label + ": a knob, and a move at once: two steps", depth() == d + 5, depth() - d)
    c("edit.undo"); c("edit.undo"); rest(); check(label + ": undone, both", near(values(p), v2) and start(o) == 3.0)

    # A plugin that frames nothing.
    n = depth(); hand(p, "set", index=ka, value=0.2); rest()
    check(label + ": a value that moves by itself: no step", depth() == n, depth() - n)
    v3 = values(p); hand(p, "seen"); hand(p, "set", index=ka, value=0.65); rest()
    check(label + ": the same after a click: one step", depth() == n + 1, depth() - n)
    c("edit.undo"); rest(); check(label + ": undone, what moved by itself stays", near(values(p), v3))

    # Its own preset: a state, no value.
    st = c("plugin.get_state", plugin=p, include_chunk=True)["state"]
    turn(p, kb, 0.15); turn(p, ka, 0.95); v4, n = values(p), depth()
    hand(p, "seen"); c("debug.plugin_inject_state", plugin=p, state=st); hand(p, "state"); rest()
    check(label + ": a preset chosen in its window: one step", depth() == n + 1 and near(values(p), v3), depth() - n)
    c("edit.undo"); rest(); check(label + ": undone", near(values(p), v4))

    # By itself, for ever.
    n = depth()
    for i in range(70):
        hand(p, "set", index=ka, value=0.3 + 0.01 * (i % 7)); time.sleep(0.03)
        if i == 50: hand(p, "seen")      # moving for more than a second
    rest(); check(label + ": a plugin that moves by itself, clicked: no step", depth() == n, depth() - n)

    n = depth(); turn(p, kb, 0.35, wait=False); hand(p, "close"); idle()
    check(label + ": closed right after: the step is made", depth() == n + 1)
    turn(p, kb, 0.75); check(label + ": closed: nothing is watched", depth() == n + 1)
    c("project.save")


def saved(name):
    """The project as a file holds it, without what changes at every save."""
    path = os.path.join(ROOT, name + ".objekat"); c("project.save_as", path=path); idle()
    for root, _, files in os.walk(os.path.join(ROOT)):
        for f in files:
            if f.startswith(name + ".objekat"): path = os.path.join(root, f)
    doc = json.load(open(path))
    return {k: doc.get(k) for k in ("items", "stems", "fxLinks")}


def linked(identifier, fmt, label):
    print("── a bin, " + label, flush=True); fresh("bin_" + label)
    a, p = host(identifier, fmt); b, q = host(identifier, fmt, lane=1)
    ready(p); ready(q)
    ks = knobs(p); time.sleep(0.5)
    link = c("fxlink.create", host=a, plugins=[p], name="B")
    link_id = link.get("id") or link["link"]["id"]
    c("fxlink.attach", link=link_id, host=b); idle(); time.sleep(1)

    def member(o): return [x["id"] for e in c("plugin.list", host=o)["plugins"] if e.get("is_fx_block") for x in e["plugins"]]
    ms = member(a) + member(b)
    if not check("bin %s: two members" % label, len(ms) == 2, ms): return
    if not check("bin %s: a knob to turn" % label, bool(ks)): return
    k, i = ks[0]
    hand(ms[0], "open"); rest(); v0 = [values(m) for m in ms]; d = depth()
    turn(ms[0], k, 0.6); time.sleep(0.6); v1 = [values(m) for m in ms]
    check("bin %s: one step, both follow" % label, depth() == d + 1 and v1[0][i] == v1[1][i] != v0[0][i], (depth() - d, v1[0][i], v1[1][i]))
    c("edit.undo"); rest(); time.sleep(0.6)
    check("bin %s: ⌘Z on both" % label, near(values(ms[0]), v0[0]) and near(values(ms[1]), v0[1]))
    c("edit.redo"); rest(); time.sleep(0.6)
    check("bin %s: redone on both" % label, near(values(ms[0]), v1[0]) and near(values(ms[1]), v1[1]))
    # One more joins while the window is open.
    e = c("object.add", path=BIP, lane=2, start=1.0)["id"]; c("fxlink.attach", link=link_id, host=e); idle(); time.sleep(1.2)
    third = member(e)[0]; ready(third)
    check("bin %s: the newcomer has its settings" % label, near(values(third), v1[0]), (values(third)[i], v1[0][i]))
    d = depth(); turn(ms[0], k, 0.25); time.sleep(0.6); c("edit.undo"); rest(); time.sleep(0.6)
    check("bin %s: ⌘Z with a member come since" % label, depth() == d and near(values(third), v1[0]) and near(values(ms[1]), v1[1]),
          (values(third)[i], v1[0][i]))


def elsewhere(identifier, fmt):
    print("── on a bus, in a group, on an instrument's object, in a consolidated object", flush=True); fresh("where")
    main = c("stem.list")["stems"][0]["id"]
    p = c("plugin.add", host=main, identifier=identifier, format=fmt)["plugin"]["id"]
    o, q = host(identifier, fmt); g = c("group.create", ids=[o])["id"]; idle(); ready(p); ready(q)
    k, i = knobs(p, 1)[0]; knobs(q, 1)
    for label, x in (("Main", p), ("in a group", q)):
        hand(x, "open"); rest(); v0, d = values(x), depth()
        turn(x, k, 0.6); v1 = values(x); c("edit.undo"); rest()
        check(label + ": one step, undone", v1[i] != v0[i] and near(values(x), v0) and depth() == d)
        c("edit.redo"); rest(); check(label + ": redone", near(values(x), v1)); hand(x, "close")
    c("job.wait", id=c("consolidate.make", id=g)["job_id"], timeout_ms=60000); idle()
    c("consolidate.edit_begin", placement=g); idle(); time.sleep(1)

    def leaf(items):
        for it in items:
            for pl in it.get("plugins", []):
                if not pl.get("rack"): return pl["id"]
            if it["kind"]["type"] == "group":
                r = leaf(it["kind"]["children"])
                if r: return r
    x = leaf(c("project.get_state")["items"]); ready(x)
    hand(x, "open"); rest(); v0, d = values(x), depth(); turn(x, k, 0.2); v1 = values(x)
    check("open for editing: one step inside", depth() == d + 1 and v1[i] != v0[i], depth() - d)
    c("edit.undo"); rest(); check("open for editing: undone, still open", near(values(x), v0) and c("consolidate.state")["editing"])
    c("edit.redo"); rest(); hand(x, "close")
    c("job.wait", id=c("consolidate.edit_commit", mode="propagate")["job_id"], timeout_ms=60000); idle()
    c("consolidate.edit_begin", placement=g); idle(); time.sleep(1); y = leaf(c("project.get_state")["items"]); ready(y)
    check("open for editing: kept by the closing", near(values(y), v1)); c("consolidate.edit_cancel")


def randomly(seed, kinds):
    rnd = random.Random(seed); fresh("rnd%d" % seed); ps = []
    for n, (ident, fmt) in enumerate(kinds):
        o, p = host(ident, fmt, lane=n); ready(p); ks = knobs(p); ps.append((o, p, ks))
    time.sleep(0.6); idle()
    for _, p, _ in ps: hand(p, "open")
    rest()
    def look(): return [(start(o), values(p)) for o, p, _ in ps]
    first, d0, states = saved("rnd%d_first" % seed), depth(), [look()]
    for step in range(22):
        o, p, ks = ps[rnd.randrange(len(ps))]; what = rnd.random()
        if what < 0.6:
            k, i = rnd.choice(ks); was = values(p)[i]
            turn(p, k, rnd.uniform(0.02, 0.98))
            if values(p)[i] != was: states.append(look())
        elif what < 0.85:
            c("object.move", id=o, start=round(rnd.uniform(0, 9), 2)); rest(); states.append(look())
        elif len(states) > 1:
            c("edit.undo"); rest(); states.pop()
            ok = all(a[0] == b[0] and near(a[1], b[1]) for a, b in zip(look(), states[-1]))
            if not ok: return check("random %d: ⌘Z at gesture %d" % (seed, step), False)
    check("random %d: one step per gesture" % seed, depth() - d0 == len(states) - 1, (depth() - d0, len(states) - 1))
    last, n = saved("rnd%d_last" % seed), depth() - d0
    wrong = []
    for back in range(n):
        c("edit.undo"); idle(); time.sleep(0.35)
        if not all(a[0] == b[0] and near(a[1], b[1]) for a, b in zip(look(), states[-2 - back])): wrong.append(back)
    check("random %d: ⌘Z ×%d, each gives back the state before its gesture" % (seed, n), not wrong, wrong)
    check("random %d: all undone, the project of the start" % seed, same_doc(saved("rnd%d_undone" % seed), first))
    for _ in range(n): c("edit.redo"); idle(); time.sleep(0.35)
    check("random %d: all redone, the project of the end" % seed, same_doc(saved("rnd%d_redone" % seed), last))


NOISY = []


def same_doc(a, b):
    """Equal, or different only by the states of plugins that never write the same one twice (`NOISY`), whose values were read."""
    def strip(x):
        if isinstance(x, dict): return {k: strip(v) for k, v in x.items() if not (k == "stateXML" and NOISY) and k not in ("automationTouch", "automationTouchOrder")}
        if isinstance(x, str): return re.sub(r'programNum="[^"]*"', "", x)      # Apple's reverb names its factory preset only once one was laid
        return [strip(v) for v in x] if isinstance(x, list) else x
    a, b = strip(a), strip(b)

    def around(x, y):
        at = next((i for i, (p, q) in enumerate(zip(x, y)) if p != q), min(len(x), len(y)))
        return at, x[max(0, at - 60):at + 60], y[max(0, at - 60):at + 60]

    def where(x, y, path=""):
        if type(x) != type(y): return [(path, x, y)]
        if isinstance(x, dict): return [d for k in sorted(set(x) | set(y)) for d in where(x.get(k), y.get(k), path + "/" + k)]
        if isinstance(x, list) and len(x) == len(y): return [d for i, (p, q) in enumerate(zip(x, y)) for d in where(p, q, "%s/%d" % (path, i))]
        return [] if x == y else [(path, *around(str(x), str(y)))]
    for d in where(a, b)[:3]: print("      ", d)
    return a == b


apple = [("AudioUnit:Effects/aufx,lpas,appl", "AudioUnit"), ("AudioUnit:Effects/aufx,dely,appl", "AudioUnit"),
         ("AudioUnit:Effects/aufx,mrev,appl", "AudioUnit")]
found = []
for name in NAMES:
    fmt, _, part = name.partition(":")
    hit = [x for x in c("plugin.list_available")["plugins"] if x["format"] == fmt and x["name"] == part]
    if check("installed: " + name, bool(hit)): found.append((hit[0]["identifier"], fmt, name))
try:
    if NAMES:
        for ident, fmt, name in found: one(name, ident, fmt)
        if len(found) > 1:
            NOISY = found
            randomly(9, [(i, f) for i, f, _ in found[:4]])
        for ident, fmt, name in found[:2]: linked(ident, fmt, name.replace(" ", "_").replace(":", "_"))
    else:
        for i, f in apple[:2]: one(i.split(",")[1], i, f)
        linked(*apple[0], "lpas"); elsewhere(*apple[0])
        for seed in (1, 2, 3): randomly(seed, apple)
except Exception as e:
    import traceback; traceback.print_exc(file=sys.stdout); check("no error", False, repr(e))
print("\n%s" % ("ALL PASS" if not bad else "%d FAILED:\n  " % len(bad) + "\n  ".join(bad)))
sys.exit(1 if bad else 0)
