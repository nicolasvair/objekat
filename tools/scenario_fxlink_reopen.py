#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""A setting made in the window of a plugin of an FX link is the bin's: written, reopened, played.

    objekat.app/Contents/MacOS/objekat --headless --api --no-audio --no-recent --socket=/tmp/o.sock
    ./scenario_fxlink_reopen.py /tmp/o.sock /tmp/trial [NAME ...]

THE BUG (28 December 2026). A bin with ONE member: nobody to carry the change to, so the engine never said who had made it,
and the save kept the old state as the bin's definition. The project reopened on "FX link members do not agree".

What is asked of the FILE: the definition holds the settings of a member, and they are the ones just made. Of the project
reopened: no divergence, every member on the setting. Of an exported file: that setting is heard on every object.

NAME: `format:name` of the plugins to go through it, a minute or two each. Default: Apple's low-pass. Worth it when installed:
"AudioUnit:Pro-Q 4", "VST3:FabFilter Pro-Q 4", "AudioUnit:UADx dbx 160 Compressor" (one instance of the app for each).
Exit: 0 if every assertion passes, 1 otherwise.
"""
import json, math, os, re, shutil, sys, time, wave
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient, ObjekatError

if len(sys.argv) < 3:
    print(__doc__); sys.exit(2)
SOCK, ROOT = sys.argv[1], os.path.join(os.path.realpath(sys.argv[2]), "reopen")
LPAS = "AudioUnit:AULowpass"
shutil.rmtree(ROOT, ignore_errors=True); os.makedirs(ROOT)
BIP = os.path.join(HERE, "fixtures", "bip.wav")
bad = []


def check(label, ok, detail=""):
    print(("ok    " if ok else "FAIL  ") + label + ("" if ok else "   " + str(detail)[:300]), flush=True)
    if not ok: bad.append(label)
    return ok


client = ObjekatClient(SOCK, timeout=300.0); client.connect()
client.send("app.set_dialog_policy", {"policy": "assume_yes"})
def c(_cmd, **p): return client.send(_cmd, p or None)
def idle(): c("wait_idle", timeout_ms=60000)
def hand(plugin, action, **p): return c("debug.plugin_hand", plugin=plugin, action=action, **p)
def params(plugin): return c("plugin.get_params", plugin=plugin)["params"]
# What the plugin only SHOWS (Pro-Q's analyser) is a preference of its own, in no state: left out.
def values(plugin): return [p["value"] for p in params(plugin) if not p["name"].startswith("Analyzer")]
def near(a, b): return len(a) == len(b) > 0 and all(abs(x - y) < 2e-3 * max(1.0, abs(x)) for x, y in zip(a, b))


def ready(plugin):
    """Its state is laid, and it no longer moves."""
    end, last = time.time() + 60, None
    while time.time() < end:
        try: now = values(plugin)
        except ObjekatError: now = None
        if now and now == last: return now
        last = now; time.sleep(0.4)


# What the hand turns, by the plugin's own words: (parameter, 0…1). `other` is a second setting, heard as much as the first.
def moves(plugin, other=False):
    names = [p["name"] for p in params(plugin)]
    if "Band 1 Used" in names: want = [("Band 1 Used", 1.0), ("Band 1 Frequency", 0.57), ("Band 1 Gain", 0.15 if other else 0.9)]
    else: want = [(next((n for n in names if "thresh" in n.lower()), names[2]), 0.02 if other else 0.004)]      # the first one: a cutoff
    return [(names.index(n) - 2, v) for n, v in want]      # dry and wet are Objekat's, before the plugin's own


def turn(plugin, other=False):
    hand(plugin, "open"); time.sleep(0.5)
    for i, v in moves(plugin, other):
        hand(plugin, "begin", index=i)
        for k in (0.5, 1.0): hand(plugin, "set", index=i, value=v * k + 0.5 * (1 - k))
        hand(plugin, "end", index=i)
    time.sleep(0.7); idle()


def member(o): return [x["id"] for l in c("fxlink.list")["links"] for m in l["members"] if m["host"] == o for x in leaves(m["instances"])]
def leaves(entries):
    for e in entries:
        inner = [x for v in e.get("voices", []) for x in (v if isinstance(v, list) else v.get("plugins", []))]
        if inner: yield from leaves(inner)
        elif not e.get("voices"): yield e


def written(path):
    """The file: {definition: (its state, the states of its members)}."""
    doc, defs, inst = json.load(open(path)), {}, {}

    def walk(x, into_defs):
        if isinstance(x, dict):
            m = re.search(r'\sstate="([^"]*)"', x.get("stateXML") or "")
            if m and into_defs: defs[x["id"]] = m.group(1)
            elif m and x.get("linkGroupID"): inst.setdefault(x["linkGroupID"], []).append(m.group(1))
            for v in x.values(): walk(v, into_defs)
        elif isinstance(x, list):
            for v in x: walk(v, into_defs)
    walk(doc.get("fxLinks", []), True); walk({k: v for k, v in doc.items() if k != "fxLinks"}, False)
    return {d: (s, inst.get(d, [])) for d, s in defs.items()}


def rms(o, name):
    path = os.path.join(ROOT, name + ".wav")
    c("job.wait", id=c("object.render_isolated", id=o, path=path, bit_depth=24)["job_id"], timeout_ms=60000)
    with wave.open(path) as w:
        raw = w.readframes(w.getnframes()); assert w.getsampwidth() == 3
    x = [int.from_bytes(raw[i:i + 3], "little", signed=True) for i in range(0, len(raw) - 2, 3)]
    return 20 * math.log10(max(1e-9, math.sqrt(sum(v * v for v in x) / max(1, len(x))) / 2 ** 23))


def project(name, ident, fmt, members=1, branch=False):
    c("project.new"); path = os.path.join(ROOT, name, name + ".objekat"); c("project.save_as", path=path)
    objs = [c("object.add", path=BIP, lane=n, start=1.0)["id"] for n in range(members)]
    p = c("plugin.add", host=objs[0], identifier=ident, format=fmt)["plugin"]["id"]; idle(); ready(p)
    link = c("fxlink.create", host=objs[0], plugins=[p], name="B"); link = link.get("id") or link["link"]["id"]
    if branch:
        block = next(m["block"] for l in c("fxlink.list")["links"] for m in l["members"])
        c("plugin.branch", host=objs[0], series={"block": block}, at=0)
    for o in objs[1:]: c("fxlink.attach", link=link, host=o)
    idle(); [ready(m) for o in objs for m in member(o)]
    c("project.save"); idle(); return path, link, objs


def saved(label, path, was=None):
    """Saved: the definition is what a member holds, and it is no longer `was`. Gives back the definitions' states."""
    c("project.save"); idle(); now = written(path)
    for d, (state, states) in now.items():
        check(label + ": the definition is written as a member has it", state in states, "definition ≠ its %d member(s)" % len(states))
    if was: check(label + ": the definition has changed", all(now[d][0] != was[d][0] for d in was if d in now))
    return now


def reopened(label, path, objs, want):
    for o in objs:
        for m in member(o): hand(m, "close")                        # a window goes with its project
    c("project.new"); c("project.open", path=path); idle()
    last = c("project.load_status").get("last_load") or {}
    check(label + ": reopened, nothing at odds", not last.get("fx_link_divergences"), last.get("fx_link_divergences"))
    got = [ready(m) for o in objs for m in member(o)]
    check(label + ": reopened, the setting on every member", bool(got) and all(near(g, want) for g in got),
          [(i, x, y) for g in got if g for i, (x, y) in enumerate(zip(g, want)) if abs(x - y) > 2e-3][:4])


def go(name):
    fmt, _, part = name.partition(":"); label = fmt[:4] + " " + part.split()[-2 if part[-1].isdigit() else -1]
    hit = [x for x in c("plugin.list_available")["plugins"] if x["format"] == fmt and x["name"] == part]
    if not hit: return print("skip  not installed: " + name)
    ident = hit[0]["identifier"]; tag = re.sub(r"\W+", "_", name)
    print("── " + name, flush=True)

    for n, branch in ((1, False), (3, False), (1, True), (2, True)):
        t = "%s, %d member%s%s" % (label, n, "s" * (n > 1), ", in parallel" * branch)
        path, link, objs = project("%s_%d%s" % (tag, n, "p" * branch), ident, fmt, n, branch)
        before, base = written(path), rms(objs[0], "a")
        for turnings in range(3):                                   # saved and reopened again and again
            m = member(objs[-1])[0]; ready(m); turn(m, other=turnings % 2 == 1); want = values(m)
            before = saved("%s, time %d" % (t, turnings + 1), path, before)
            heard = rms(objs[-1], "b")
            reopened("%s, time %d" % (t, turnings + 1), path, objs, want)
        after = [rms(o, "c%d" % i) for i, o in enumerate(objs)]
        check(t + ": heard on every object, as before the reopening", all(abs(x - heard) < 0.05 for x in after) and abs(heard - base) > 0.5, (base, heard, after))

    # Somebody joins a bin of one, after the setting and before any save.
    path, link, objs = project(tag + "_join", ident, fmt)
    m = member(objs[0])[0]; turn(m); want = values(m)
    e = c("object.add", path=BIP, lane=4, start=1.0)["id"]; c("fxlink.attach", link=link, host=e); idle()
    check(label + ": the newcomer has the setting", near(ready(member(e)[0]), want))

    # The one that was set goes; the others hold its setting.
    path, link, objs = project(tag + "_gone", ident, fmt, 3); before = written(path)
    m = member(objs[1])[0]; turn(m); want = values(m); c("object.remove", ids=[objs[1]]); idle()
    saved(label + ", the one that was set is deleted", path, before)
    reopened(label + ", the one that was set is deleted", path, [objs[0], objs[2]], want)

    # Undone, redone.
    path, link, objs = project(tag + "_undo", ident, fmt)
    m = member(objs[0])[0]; was = values(m); turn(m); want = values(m)
    while not near(values(m), was) and c("perf.census")["undo_depth"] > 0: c("edit.undo"); idle(); time.sleep(0.5)
    saved(label + ", undone", path); reopened(label + ", undone", path, objs, was)
    m = member(objs[0])[0]; turn(m); n = c("perf.census")["undo_depth"]
    for _ in range(n): c("edit.undo"); idle()
    for _ in range(n): c("edit.redo"); idle()
    time.sleep(0.5); saved(label + ", redone", path); reopened(label + ", redone", path, objs, want)

    # What the host does not see (a switch, a preset): only the state says it.
    path, link, objs = project(tag + "_state", ident, fmt)
    m = member(objs[0])[0]; st = c("plugin.get_state", plugin=m, include_chunk=True)["state"]
    turn(m); saved(label + ", a preset", path); mid = written(path)
    hand(m, "seen"); c("debug.plugin_inject_state", plugin=m, state=st); hand(m, "state"); time.sleep(0.8)
    c("debug.link_state_tick", plugin=m, force=True); want = ready(m)
    saved(label + ", a preset", path, mid); reopened(label + ", a preset", path, objs, want)


try:
    for name in sys.argv[3:] or [LPAS]: go(name)
except Exception as e:
    import traceback; traceback.print_exc(file=sys.stdout); check("no error", False, repr(e))
print("\n%s" % ("ALL PASS" if not bad else "%d FAILED:\n  " % len(bad) + "\n  ".join(bad)))
sys.exit(1 if bad else 0)
