#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""What a send follows (M-MIX-14, S-MIX-12, S-MIX-16), measured on exports.

A send at 0 dB to an aux at 0 dB that follows everything adds to the mix EXACTLY what the object's own sound adds: the
same volume, pan, curves, fades and edges, its own and those of its groups. So every expectation is an export of the same
project: the object's direct sound, with the volumes and the pans in place (the send follows) or put back to 0 (it does not).

  T, C — three tap points × follows or not × 0, 1, 2 groups, values then curves; the edges and fades always act;
  L — the same through a group that loops, and an aux held by the outer group (only the inner one acts);
  P — plugins on the send, before the volume;
  M — a muted group, a solo of the aux, both kinds of export, a volume moved by hand;
  O — a project of format 56: what it says at opening, what its sends become, its sound where nothing should move;
  U — random gestures, undone to the end, redone to the end.

    objekat.app/Contents/MacOS/objekat --headless --api --no-recent --language=en --no-audio --socket=/tmp/sf.sock
    ./scenario_send_follow.py /tmp/sf.sock /tmp/trial_send_follow/project.objekat [TCLPMOU]
"""
import json, os, random, sys, time
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from objekat_cli import ObjekatClient, ObjekatError
import bridge_scenario_common as B

SOCK, PROJ = sys.argv[1], sys.argv[2]
ONLY = sys.argv[3] if len(sys.argv) > 3 else "TCLPMOU"
DIR = os.path.dirname(PROJ)
os.makedirs(DIR, exist_ok=True)
T = B.Tally(ObjekatError)
SR, END = B.SR, 4.0
SINE = os.path.join(DIR, "sine.wav")
B.make_sine(SINE)
c = ObjekatClient(SOCK)
c.connect()
n = [0]


def render(background=False):
    c.send("wait_idle")
    time.sleep(0.15)
    n[0] += 1
    path = os.path.join(DIR, "r%03d.wav" % n[0])
    r = c.send("export.run", {"format": "wav", "sample_rate": SR, "bit_depth": 24, "dithering": False, "start": 0.0,
                              "end": END, "path": path, "background": background})
    c.send("job.wait", {"id": r["job_id"], "timeout_ms": 120000})
    out = B.read_wav(path)[:2]
    os.remove(path)
    return out


def minus(a, b):
    return [[x - y for x, y in zip(p, q)] for p, q in zip(a, b)]


def peak(a):
    return B.db(max(max(abs(x) for x in p) for p in a))


def fresh():
    c.send("project.new")


def tree(groups, fades=True):
    """The object at 0.5 s, and `groups` groups around it whose edges cut it."""
    x = c.send("object.add", {"path": SINE, "lane": 0, "start": 0.5})["id"]
    c.send("object.set_duration", {"id": x, "duration": 3.0})
    chain = [x]
    for k in range(groups):
        g = c.send("group.create", {"ids": [chain[-1]]})["id"]
        c.send("object.trim", {"id": g, "start": 0.7 + 0.1 * k, "duration": 2.5 - 0.2 * k})
        chain.append(g)
    if fades:
        for k, i in enumerate(chain):
            c.send("object.set_fade", {"id": i, "in": 0.3 + 0.1 * k, "out": 0.2 + 0.1 * k})
    return chain


MIX = [(-5.0, 0.4), (3.0, -0.3), (-7.0, 0.2)]


def curves(k, on):
    db, pan = MIX[k]
    if not on:
        return [], []
    return ([{"t": 0.0, "v": 0.0}, {"t": 1.0, "v": db}, {"t": 2.0, "v": db - 6, "c": 0.4}],
            [{"t": 0.3, "v": -pan}, {"t": 1.8, "v": pan}])


def mix(chain, on, drawn):
    for k, i in enumerate(chain):
        if drawn:
            for param, pts in zip(("volume", "pan"), curves(k, on)):
                c.send("automation.set_points", {"id": i, "param": param, "points": pts})
        else:
            c.send("object.set_gain", {"ids": [i], "db": MIX[k][0] if on else 0.0})
            c.send("object.set_pan", {"ids": [i], "pan": MIX[k][1] if on else 0.0})


def stage(host, db):
    p = c.send("plugin.add_gain_stage", {"host": host, "face": "gain"})["plugin"]["id"]
    c.send("plugin.set_param", {"plugin": p, "index": 0, "value": db})
    return p


def on(x, a, state):
    c.send("send.enable", {"id": x, "aux": a, "enabled": state})


def sent(x, a, background=False):
    on(x, a, True)
    both = render(background)
    on(x, a, False)
    return minus(both, render(background))


def same(label, got, want, db=0.0, floor=-90.0):
    k = 10 ** (db / 20)
    d = peak(minus(got, [[v * k for v in p] for p in want]))
    T.check(label, d < floor and peak(want) > -60, "difference %.1f dB, level %.1f against %.1f" % (d, peak(got), peak(want)))


def new_send(x, a, **kw):
    c.send("send.create", dict({"id": x, "aux": a}, **kw))
    c.send("send.set_level", {"id": x, "aux": a, "db": 0.0})


def tap(x, a, place, follows):
    where = {"position": "chain", "index": 1} if place == "chain" else {"position": place}
    r = c.send("send.set_position", dict({"id": x, "aux": a, "follows_mix": follows}, **where))
    return r


def taps(drawn, groups):
    fresh()
    chain = tree(groups)
    x = chain[0]
    stage(x, -4.0)
    stage(x, -3.0)
    a = c.send("aux.create", {"start": 0.0, "end": END, "lane": 6})["id"]
    new_send(x, a)
    on(x, a, False)
    mix(chain, False, drawn)
    flat = render()
    mix(chain, True, drawn)
    full = render()
    for place, more in (("input", 7.0), ("chain", 3.0), ("end", 0.0)):
        for follows in (True, False):
            tap(x, a, place, follows)
            same("%d group(s), %s, %s, %s" % (groups, "curves" if drawn else "values", place, "follows" if follows else "cut"),
                 sent(x, a), full if follows else flat, more, -80.0 if drawn else -90.0)


for section, drawn in (("T", False), ("C", True)):
    if section in ONLY:
        print("-- " + section)
        for groups in (0, 1, 2):
            taps(drawn, groups)

if "L" in ONLY:
    print("-- L")
    for drawn in (False, True):
        fresh()
        chain = tree(2)
        x, g1, g2 = chain
        c.send("object.trim", {"id": g1, "start": 0.7, "duration": 2.4})
        c.send("object.set_loop", {"id": g1, "enabled": True})
        c.send("object.set_loop_range", {"id": g1, "start": 0.2, "end": 0.9})
        a = c.send("aux.create", {"start": 0.0, "end": END, "lane": 6})["id"]
        new_send(x, a)
        on(x, a, False)
        mix(chain, False, drawn)
        flat = render()
        mix(chain, True, drawn)
        full = render()
        for place in ("input", "end"):
            for follows in (True, False):
                tap(x, a, place, follows)
                same("looping group, %s, %s, %s" % ("curves" if drawn else "values", place, "follows" if follows else "cut"),
                     sent(x, a), full if follows else flat, 0.0, -80.0 if drawn else -90.0)
    # The aux inside the outer group: the inner group acts on the send, the outer one on the aux, like on the object.
    fresh()
    chain = tree(1)
    x, g1 = chain
    a = c.send("aux.create", {"start": 0.0, "end": END, "lane": 6})["id"]
    new_send(x, a)
    g2 = c.send("group.create", {"ids": [g1, a]})["id"]
    chain.append(g2)
    on(x, a, False)
    mix(chain, True, False)
    same("aux held by the outer group", sent(x, a), render())

if "P" in ONLY:
    print("-- P")
    for groups in (0, 1):
        fresh()
        chain = tree(groups)
        x = chain[0]
        a = c.send("aux.create", {"start": 0.0, "end": END, "lane": 6})["id"]
        new_send(x, a)
        on(x, a, False)
        mix(chain, False, False)
        flat = render()
        mix(chain, True, False)
        full = render()
        host = [s for s in c.send("send.list", {"id": x})["sends"] if s["aux"] == a][0]["chain_host"]
        stage(host, -6.0)
        for place in ("input", "end"):
            for follows in (True, False):
                tap(x, a, place, follows)
                same("plugin on the send, %d group(s), %s, %s" % (groups, place, "follows" if follows else "cut"),
                     sent(x, a), full if follows else flat, -6.0)

if "M" in ONLY:
    print("-- M")
    fresh()
    c.send("project.save_as", {"path": PROJ})
    chain = tree(2)
    x, g1, g2 = chain
    a = c.send("aux.create", {"start": 0.0, "end": END, "lane": 6})["id"]
    new_send(x, a)
    on(x, a, False)
    mix(chain, True, False)
    full = render()
    for place, follows in (("end", True), ("input", True)):
        tap(x, a, place, follows)
        same("export on a copy, %s" % place, sent(x, a, True), full)
        on(x, a, True)
        c.send("debug.export_keeps_solo", {"on": True})
        c.send("solo.set", {"ids": [a], "on": True})
        same("the aux soloed: its sends alone, %s" % place, render(), full)
        c.send("solo.clear")
        c.send("debug.export_keeps_solo", {"on": False})
        c.send("object.set_mute", {"ids": [g1], "muted": True})
        T.check("a muted group silences the send, %s" % place, peak(render()) < -100)
        c.send("object.set_mute", {"ids": [g1], "muted": False})
        on(x, a, False)
    c.send("object.set_gain", {"ids": [g2], "db": -1.0})
    moved = render()
    same("the volume of the outer group moved", sent(x, a), moved)
    for _ in range(3):          # the send's switch, twice, then the volume
        c.send("edit.undo")
    same("and put back by an undo", sent(x, a), full)

if "O" in ONLY:
    print("-- O")
    fresh()
    c.send("project.save_as", {"path": PROJ})
    names = {}
    a = c.send("aux.create", {"start": 0.0, "end": END, "lane": 20})["id"]
    made = {}
    for k, (name, db) in enumerate((("alone", -5.0), ("tapped", -5.0), ("marked", -5.0), ("plugged", -5.0))):
        x = c.send("object.add", {"path": SINE, "lane": k, "start": 0.5})["id"]
        c.send("object.rename", {"id": x, "name": name})
        stage(x, -3.0)
        c.send("object.set_gain", {"ids": [x], "db": db})
        new_send(x, a, **({"position": "chain", "index": 0} if name == "marked" else {}))
        made[name] = x
    stage([s for s in c.send("send.list", {"id": made["plugged"]})["sends"]][0]["chain_host"], -6.0)
    for name, db in (("in a plain group", 0.0), ("in a mixed group", -4.0)):
        x = c.send("object.add", {"path": SINE, "lane": 6 if db else 5, "start": 0.5})["id"]
        c.send("object.rename", {"id": x, "name": name})
        new_send(x, a)
        g = c.send("group.create", {"ids": [x]})["id"]
        c.send("object.set_gain", {"ids": [g], "db": db})
        made[name] = x
    c.send("project.save")
    files = [os.path.join(r, f) for r, _, fs in os.walk(DIR) for f in fs if f.endswith(".objekat.json") or f.endswith(".objekat")]
    path = max((f for f in files if os.path.isfile(f)), key=os.path.getmtime)
    doc = json.load(open(path))

    def walk(items):
        for i in items:
            yield i
            for z in walk((i.get("kind") or {}).get("children") or []):
                yield z
    for i in walk(doc["items"]):
        for s in i.get("sends") or []:
            s.pop("followsMix")
            if i["id"] == made["tapped"]:
                s["tap"] = "preFader"
    key = [k for k in ("formatVersion", "version") if k in doc][0]
    doc[key] = 56
    if "_format" in doc and isinstance(doc["_format"], dict):
        doc["_format"].pop("version", None)
    back = os.path.join(os.path.dirname(path), "old" + os.path.basename(path)[os.path.basename(path).index("."):])
    json.dump(doc, open(back, "w"))
    c.send("project.open", {"path": back})
    c.send("wait_idle")
    told = c.send("project.load_status")
    T.check("opening lists the objects whose send changes", sorted((told["last_load"]).get("sends_heard_differently") or [])
            == ["in a mixed group", "plugged"], json.dumps(told)[:300])
    dialogs = json.dumps(c.send("app.dialogs"))
    T.check("and says it", "in a mixed group" in dialogs and "plugged" in dialogs and "tapped" not in dialogs, dialogs[-300:])
    got = {k: (lambda s: (s["position"], s["follows_mix"]))(c.send("send.list", {"id": x})["sends"][0]) for k, x in made.items()}
    want = {"alone": ("end", True), "tapped": ("end", False), "marked": ("chain", False), "plugged": ("end", True),
            "in a plain group": ("end", True), "in a mixed group": ("end", True)}
    T.check("each send keeps its place", got == want, str(got))
    c.send("project.save")
    c.send("project.open", {"path": back})
    told = c.send("project.load_status")
    T.check("nothing more to say once saved", not (told["last_load"]).get("sends_heard_differently"), json.dumps(told)[:200])

if "U" in ONLY:
    print("-- U")
    for seed in range(4):
        r = random.Random(seed)
        fresh()
        chain = tree(2)
        x = chain[0]
        stage(x, -3.0)
        a = c.send("aux.create", {"start": 0.0, "end": END, "lane": 6})["id"]
        new_send(x, a)

        def state():
            c.send("wait_idle")
            s = c.send("send.list", {"id": x})["sends"]
            return json.dumps([s, c.send("object.list", {"recursive": True})], sort_keys=True)
        depth = lambda: c.send("perf.census")["undo_depth"]
        first, d0 = state(), depth()
        for _ in range(24):
            k = r.randrange(5)
            i = r.choice(chain)
            if k == 0:
                tap(x, a, r.choice(["input", "chain", "end"]), r.random() < .5)
            elif k == 1:
                c.send("object.set_gain", {"ids": [i], "db": r.uniform(-20, 6)})
            elif k == 2:
                c.send("object.set_pan", {"ids": [i], "pan": r.uniform(-1, 1)})
            elif k == 3:
                c.send("send.set_level", {"id": x, "aux": a, "db": r.uniform(-12, 3)})
            else:
                c.send("object.set_fade", {"id": i, "in": r.uniform(0, .5), "out": r.uniform(0, .5)})
        last, sound, steps = state(), render(), depth() - d0
        for _ in range(steps):
            c.send("edit.undo")
        T.check("seed %d: everything undone (%d steps)" % (seed, steps), state() == first)
        for _ in range(steps):
            c.send("edit.redo")
        T.check("seed %d: everything redone" % seed, state() == last)
        same("seed %d: and it sounds the same" % seed, render(), sound, 0.0, -110.0)

sys.exit(T.finish())
