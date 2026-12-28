#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""A work under way goes on in its own tab while another one is in front (M-PRJ-17, M-PRJ-20, E-PRJ-06).

    objekat.app/Contents/MacOS/objekat --headless --api --no-recent --no-audio --socket=/tmp/t.sock
    ./scenario_tab_work.py /tmp/t.sock /path/to/scratch [SECTION ...]

bake     a consolidation, the tab left until the render is over, or come back to before its end
edit     a consolidated object open for editing, changed, left, found again; closed or abandoned after
deep     the same with an object open inside an open one
commit   the tab left while the closing renders, and during the re-bakes that follow
video    a video being imported
close    closing the tab, or reading its file again, during all that: refused, nothing lost
twin     two tabs, two versions of the SAME project
random   the same gestures on two projects, with and without leaving the tabs during the renders: same projects

Each time: the result is in its project, the sound is the one of the same gestures with no switch, and the file of the other
project, saved again, is the same byte for byte.

Exit: 0 if every assertion passes, 1 otherwise.
"""
import hashlib, json, os, random, shutil, sys, threading, time, wave
import numpy as np
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient, ObjekatError
import bridge_scenario_common as B
from video_scenario_common import make_fixtures

if len(sys.argv) < 3:
    print(__doc__); sys.exit(2)
SOCK, ROOT, ONLY = sys.argv[1], os.path.join(os.path.realpath(sys.argv[2]), "tw"), sys.argv[3:]
shutil.rmtree(ROOT, ignore_errors=True); os.makedirs(ROOT)
SR = 48000
bad = []


def check(label, ok, detail=""):
    print(("ok    " if ok else "FAIL  ") + label + ("" if ok else "   " + str(detail)[:500]), flush=True)
    if not ok: bad.append(label)
    return ok


client = ObjekatClient(SOCK, timeout=600.0); client.connect()
LONG = 600.0 if client.on_rust() else 45.0      # the renders must outlast the switch


def c(_cmd, **params): return client.send(_cmd, params or None)


def refused(_cmd, **params):
    try: c(_cmd, **params)
    except ObjekatError as e: return e.code
    return None


def idle(): c("wait_idle", timeout_ms=180000)


def job(r): return c("job.wait", id=r["job_id"], timeout_ms=300000)


def tone(name, seconds, freq):
    path = os.path.join(ROOT, name)
    if not os.path.exists(path):
        t = np.arange(int(seconds * SR)) / SR
        x = 0.15 * np.sin(2 * np.pi * (freq * t + 3 * np.sin(t))) * (0.6 + 0.4 * np.sin(2 * np.pi * 0.7 * t))
        with wave.open(path, "wb") as w:
            w.setnchannels(2); w.setsampwidth(2); w.setframerate(SR)
            w.writeframes(np.repeat((x * 32767).astype("<i2"), 2).tobytes())
    return path


def walk(items):
    for o in items:
        yield o
        if o["kind"]["type"] == "group": yield from walk(o["kind"]["children"])


def state(): return c("project.get_state")
def find(oid): return next((o for o in walk(state()["items"]) if o["id"] == oid), None)
def is_instance(o): return bool(o) and o.get("definitionID") is not None and o["kind"]["type"] == "clip"
def path_of(name): return os.path.join(ROOT, name, name + ".objekat.json")
def digest(path): return hashlib.sha256(open(path, "rb").read()).hexdigest()
def tabs(): return c("tab.list")["tabs"]
def active(): return next(t for t in tabs() if t["active"])["id"]
def tab(i): return next(t for t in tabs() if t["id"] == i)
def go(i): return c("tab.select", id=i)


def new_project(name):
    """A tab of its own, saved."""
    c("tab.new"); os.makedirs(os.path.dirname(path_of(name)), exist_ok=True)
    c("project.save_as", path=path_of(name)); idle()
    return active()


def close_all():
    """Back to one empty tab."""
    idle()
    if refused("tab.new"): return
    keep = active()
    for t in tabs():
        if t["id"] != keep: c("tab.close", id=t["id"], discard=True)
    idle()


def add(path, lane, start, dur=None):
    o = c("object.add", path=path, lane=lane, start=start)["id"]
    if dur: c("object.set_duration", id=o, duration=dur)
    return o


def waves(name):
    d = os.path.join(ROOT, name, "samples", "consolidate")
    return sorted(f for f in (os.listdir(d) if os.path.isdir(d) else []) if f.endswith(".wav"))


def written(name, count, timeout=120):
    """Until `count` waves are on the disk and no longer grow."""
    d, last, still, end = os.path.join(ROOT, name, "samples", "consolidate"), None, 0, time.time() + timeout
    while time.time() < end:
        now = [os.path.getsize(os.path.join(d, f)) for f in waves(name)]
        still = still + 1 if now == last and len(now) >= count and min(now) > 1000 else 0
        if still >= 8: return True
        last = now; time.sleep(0.15)
    return False


def sound(label, start=0.0, end=5.0):
    p = os.path.join(ROOT, label + ".wav"); idle()
    job(c("export.run", format="wav", sample_rate=SR, dithering=False, start=start, end=end, path=p))
    return np.array(B.read_wav(p))


def peak_diff(a, b):
    if a.shape != b.shape: return "%s vs %s" % (a.shape, b.shape)
    d = float(np.max(np.abs(a - b))) if a.size else 1.0
    return 20 * np.log10(max(d, 1e-9))


def same(label, a, b, floor=-100.0):
    d = peak_diff(a, b)
    check(label, not isinstance(d, str) and d < floor and float(np.max(np.abs(a))) > 0.01, d)


def two_projects(tag, build):
    """The witness project, saved, then the one that works, in front."""
    close_all()
    other = new_project(tag + "_b")
    add(tone("short.wav", 6, 330), 0, 0.5); c("object.set_gain", ids=[add(tone("short.wav", 6, 330), 1, 2.0)], db=-4)
    c("project.save"); c("project.save"); idle()
    before = digest(path_of(tag + "_b"))
    mine = new_project(tag + "_a")
    return mine, other, before, build()


def untouched(label, tag, other, before):
    """Must be in front."""
    check(label + ": the other project is in front, not modified", active() == other and not tab(other)["dirty"], tab(other))
    c("project.save"); idle()
    check(label + ": its file, saved again, is the same byte for byte", digest(path_of(tag + "_b")) == before)
    check(label + ": it holds no consolidated object", not c("consolidate.list")["definitions"] and not waves(tag + "_b"))


def long_group():
    a, b = add(tone("la.wav", LONG, 220), 0, 0.0), add(tone("lb.wav", LONG, 277), 1, 0.25)
    c("object.set_gain", ids=[b], db=-3)
    g = c("group.create", ids=[a, b])["id"]; idle()
    return g, a, b


# ── sections ──────────────────────────────────────────────────────────────────────────────────────

def s_bake():
    ref = None
    for how in ("stay", "away", "early"):
        tag = "bake_" + how
        mine, other, before, (g, a, b) = two_projects(tag, long_group)
        extra = add(tone("short.wav", 6, 330), 4, 1.0)     # another object, to undo afterwards
        r = c("consolidate.make", id=g)
        if how != "stay":
            go(other)
            check(tag + ": the tab can be left during the render", tab(mine)["work"] == "render", tab(mine))
            check(tag + ": `wait_idle` does not wait for the tab that is away", refused("wait_idle", timeout_ms=15000) is None)
            if how == "away": check(tag + ": the render ends without its tab", written(tag + "_a", 1))
            untouched(tag, tag, other, before)
            x = c("object.list")["objects"][0]["id"]       # working here meanwhile
            c("object.set_gain", ids=[x], db=-7); c("edit.undo")
            go(mine)
        job(r); idle()
        check(tag + ": consolidated in its own project", is_instance(find(g)), find(g) and find(g)["kind"]["type"])
        check(tag + ": the other object is still there", find(extra) is not None)
        s = sound(tag)
        if how == "stay": ref = s
        else: same(tag + ": the sound of the same gestures with no switch", s, ref)
        c("edit.undo"); idle()
        o = find(g)
        check(tag + ": one ⌘Z gives the group back", bool(o) and o["kind"]["type"] == "group", o and o["kind"]["type"])
        c("edit.redo"); idle(); check(tag + ": redo", is_instance(find(g)))
        check(tag + ": modified, nothing left under way", tab(mine)["dirty"] and tab(mine)["work"] is None, tab(mine))


def consolidated(count=3, plugin=True):
    """`count` instances of a short group, the first one with a filter in its content."""
    a, b = add(tone("short.wav", 6, 330), 0, 0.0, 1.5), add(tone("deep.wav", 6, 165), 1, 0.2, 1.0)
    if plugin: c("plugin.add", host=a, identifier="aufx,lpas,appl", format="AudioUnit")
    g = c("group.create", ids=[a, b])["id"]; idle()
    job(c("consolidate.make", id=g)); idle()
    ids = [g]
    for i in range(1, count):
        c("selection.set", ids=[g]); c("clipboard.copy")
        c("transport.seek", seconds=1.7 * i); c("clipboard.paste"); idle()
        ids = [o["id"] for o in sorted(state()["items"], key=lambda o: o["startTime"]) if is_instance(o)]
    c("project.save"); idle()
    return ids


def content():
    """The clips of the content open for editing."""
    s = c("consolidate.state"); stage = find(s["placement"]) if s.get("placement") else None
    if stage is None:
        stage = next(o for o in walk(state()["items"]) if o["kind"]["type"] == "group" and o.get("definitionID")
                     and o["kind"].get("isExpanded"))
    return [o for o in walk(stage["kind"]["children"]) if o["kind"]["type"] == "clip"]


def editing(): return bool(c("consolidate.state").get("editing"))


def s_edit():
    sounds = {}
    for how in ("commit", "cancel"):
        for leave in (False, True):
            tag = "edit_%s%d" % (how, leave)
            mine, other, before, ids = two_projects(tag, consolidated)
            closed = sound(tag + "_closed")
            c("consolidate.edit_begin", placement=ids[0]); idle()
            clips = content()
            c("object.set_gain", ids=[clips[0]["id"]], db=-9); c("object.set_gain", ids=[clips[1]["id"]], db=3)
            if leave:
                file_before = digest(path_of(tag + "_a"))
                go(other); check(tag + ": left while open", tab(mine)["work"] == "consolidateEdit", tab(mine))
                untouched(tag, tag, other, before)
                go(mine); idle()
                now = {o["id"]: round(o.get("volume", 0), 3) for o in content()}
                check(tag + ": found open, with its changes",
                      editing() and now == {clips[0]["id"]: -9.0, clips[1]["id"]: 3.0}, now)
                check(tag + ": its file was not touched", digest(path_of(tag + "_a")) == file_before)
                c("project.save"); idle()
                doc = json.load(open(path_of(tag + "_a")))
                check(tag + ": saved, the file holds it closed",
                      all(is_instance(o) for o in walk(doc["items"]) if o.get("definitionID")))
                check(tag + ": still open after the save", editing())
            time.sleep(0.8); idle()                                   # the mirrors are laid again
            sounds[tag, "open"] = sound(tag + "_open")
            c("edit.undo"); c("edit.redo"); idle()
            check(tag + ": ⌘Z then redo inside, still open", editing())
            if how == "commit":
                job(c("consolidate.edit_commit", mode="propagate"))
            else:
                check(tag + ": abandoning asks first", refused("consolidate.edit_cancel") == "invalid_state")
                c("consolidate.edit_cancel", discard=True)
            idle()
            check(tag + ": closed", not editing() and sum(is_instance(o) for o in state()["items"]) == 3)
            sounds[tag] = sound(tag + "_end")
            if how == "cancel": same(tag + ": the sound of before", sounds[tag], closed)
            if leave:
                ref = "edit_%s0" % how
                same(tag + ": while open, the sound of the same gestures with no switch", sounds[tag, "open"], sounds[ref, "open"])
                same(tag + ": closed, idem", sounds[tag], sounds[ref])
        if how == "commit":
            c("edit.undo"); idle()
            same(tag + ": ⌘Z of the closing gives the sound of before", sound(tag + "_undone"), closed)


def s_deep():
    """An object open inside an open one: both found open again."""
    mine, other, before, (outer, alone) = two_projects("deep", nested)
    closed = sound("deep_closed")
    c("consolidate.edit_begin", placement=outer); idle()
    inner = next(o["id"] for o in walk(find(outer)["kind"]["children"]) if is_instance(o))
    c("consolidate.edit_begin", placement=inner); idle()
    clip = next(o["id"] for o in walk(find(inner)["kind"]["children"]) if o["kind"]["type"] == "clip")
    c("object.set_gain", ids=[clip], db=-20); idle()
    go(other); untouched("deep", "deep", other, before); go(mine); idle()
    s = c("consolidate.state")
    check("deep: two objects open, one in the other", s["depth"] == 2 and s["placement"] == inner, s)
    check("deep: with the change", round(find(clip)["volume"], 2) == -20)
    job(c("consolidate.edit_commit", mode="propagate")); idle()
    check("deep: the inner one closes, the outer one is still open", c("consolidate.state")["depth"] == 1)
    go(other); go(mine); idle()
    check("deep: idem after leaving again", c("consolidate.state")["placement"] == outer)
    c("consolidate.edit_cancel", discard=True); idle()
    check("deep: all closed", not editing() and is_instance(find(outer)))
    n = 0
    while refused("edit.undo") is None and n < 60: n += 1
    idle(); check("deep: all undone, no object left", not state()["items"], len(state()["items"]))
    for _ in range(n): c("edit.redo")
    idle(); check("deep: all redone", is_instance(find(outer)) and is_instance(find(alone)))


def nested():
    """An object inside another: closing the inner one re-bakes the outer."""
    ids = consolidated(1, plugin=False)
    long = add(tone("la.wav", LONG, 220), 2, 0.0)
    outer = c("group.create", ids=[ids[0], long])["id"]; idle()
    job(c("consolidate.make", id=outer)); idle()
    # An instance of the inner one, by itself.
    c("consolidate.edit_begin", placement=outer); idle()
    inner = next(o["id"] for o in walk(state()["items"]) if is_instance(o))
    c("selection.set", ids=[inner]); c("clipboard.copy"); c("consolidate.edit_cancel", discard=True); idle()
    c("transport.seek", seconds=LONG + 2); c("clipboard.paste"); idle()
    alone = next(o["id"] for o in state()["items"] if is_instance(o) and o["id"] != outer)
    c("project.save"); idle()
    return outer, alone


def s_commit():
    # The closing of an edit, the tab away until its end.
    ref = None
    for leave in (False, True):
        tag = "commit%d" % leave
        mine, other, before, (g, a, b) = two_projects(tag, long_group)
        job(c("consolidate.make", id=g)); idle()
        c("consolidate.edit_begin", placement=g); idle()
        c("object.set_gain", ids=[content()[0]["id"]], db=-8)
        r = c("consolidate.edit_commit", mode="propagate")
        if leave:
            go(other); check(tag + ": left while it closes", tab(mine)["work"] == "render", tab(mine))
            check(tag + ": the render ends without its tab", written(tag + "_a", 2))
            untouched(tag, tag, other, before); go(mine)
        job(r); idle()
        check(tag + ": closed on the new wave", not editing() and is_instance(find(g))
              and c("consolidate.list")["definitions"][0]["revision"] == 1, c("consolidate.list"))
        s = sound(tag)
        if leave: same(tag + ": same sound as with no switch", s, ref)
        ref = s
    # The re-bakes that follow a closing.
    docs = {}
    for leave in (False, True):
        tag = "cascade%d" % leave
        mine, other, before, (outer, alone) = two_projects(tag, nested)
        c("consolidate.edit_begin", placement=alone); idle()
        c("object.set_gain", ids=[content()[0]["id"]], db=-20)
        r = c("consolidate.edit_commit", mode="propagate")
        if leave:
            end = time.time() + 60
            while time.time() < end and not c("consolidate.state").get("renders"): time.sleep(0.02)
            while time.time() < end and editing(): time.sleep(0.02)      # closed: the outer one is being re-baked
            go(other); check(tag + ": left during the re-bake", tab(mine)["work"] == "render", tab(mine))
            time.sleep(1.0); untouched(tag, tag, other, before); go(mine)
        job(r); idle()
        revs = sorted(d["revision"] for d in c("consolidate.list")["definitions"])
        check(tag + ": both at their new revision", revs == [1, 1], revs)
        docs[leave] = sound(tag)
    same("cascade: same sound with and without leaving", docs[True], docs[False])


def s_video():
    fx = make_fixtures(os.path.join(ROOT, "fx"))
    movie = max((os.path.join(fx, f) for f in os.listdir(fx) if f.endswith((".mp4", ".mov"))), key=os.path.getsize)
    mine, other, before, _ = two_projects("video", lambda: add(tone("short.wav", 6, 330), 5, 0.0))
    c("project.save"); idle()
    got = {}

    def launch(key):
        def run():
            with ObjekatClient(SOCK, timeout=300) as k:
                try: got[key] = k.send("video.import", {"path": movie, "lane": 0, "start": 1.0})
                except ObjekatError as e: got[key] = e
        t = threading.Thread(target=run); t.start()
        end = time.time() + 10
        while time.time() < end and t.is_alive() and tab(mine)["work"] != "videoImport": time.sleep(0.001)
        return t
    left = False
    for attempt in range(8):                              # short films: the import may be over before the switch
        key = "in%d" % attempt
        t = launch(key); go(other)
        left = tab(mine)["work"] == "videoImport"
        if left: break
        t.join(); go(mine); c("edit.undo"); idle()
    if check("video: the tab can be left during the import", left):
        time.sleep(3)
        check("video: it waits for its tab", t.is_alive() and tab(mine)["work"] == "videoImport", got)
        untouched("video", "video", other, before)
        go(mine); t.join(60); idle()
        r = got.get(key)
        check("video: laid in its own project", isinstance(r, dict) and find(r["id"]) is not None, r)
        check("video: nothing under way", tab(mine)["work"] is None)
        c("edit.undo"); idle(); check("video: one ⌘Z takes it back", find(r["id"]) is None)
        c("edit.redo"); idle()
        # Cancelled at the return.
        for attempt in range(8):
            key = "no%d" % attempt; files = set(os.listdir(os.path.join(ROOT, "video_a", "samples", "video")))
            t = launch(key); go(other); left = tab(mine)["work"] == "videoImport"
            if left: break
            t.join(); go(mine); c("edit.undo"); idle()
        if left:
            check("video: its tab is not closed under it", refused("tab.close", id=mine, discard=True) == "invalid_state")
            check("video: a second tab cannot read the file again under it",
                  refused("tab.open", path=path_of("video_a"), discard=True) == "invalid_state")
            go(mine); t.join(60); idle()


def s_close():
    mine, other, before, (g, a, b) = two_projects("close", long_group)
    c("project.save"); idle()
    r = c("consolidate.make", id=g)
    check("close: refused in front", refused("tab.close", id=mine, discard=True) == "invalid_state")
    go(other)
    check("close: refused while away", refused("tab.close", id=mine, discard=True) == "invalid_state")
    check("close: reading its file again is refused", refused("tab.open", path=path_of("close_a"), discard=True) == "invalid_state")
    check("close: nothing moved", active() == other and len([t for t in tabs() if t["id"] == mine]) == 1)
    written("close_a", 1)
    check("close: refused while the result waits", refused("tab.close", id=mine, discard=True) == "invalid_state")
    check("close: the tab in front, it, can close", refused("tab.close", id=other, discard=True) is None and active() == mine)
    job(r); idle()
    check("close: the result is laid", is_instance(find(g)))
    c("consolidate.edit_begin", placement=g); idle()
    check("close: refused with an object open, in front", refused("tab.close", id=mine, discard=True) == "invalid_state")
    t = new_project("close_c")
    check("close: idem while away", refused("tab.close", id=mine, discard=True) == "invalid_state")
    go(mine); check("close: still open", editing()); c("consolidate.edit_cancel", discard=True); idle()
    go(t); check("close: then it closes", refused("tab.close", id=mine, discard=True) is None)


def s_twin():
    close_all(); v1 = new_project("twin"); g, a, b = long_group()
    c("project.save"); idle()
    second = os.path.join(ROOT, "twin", "twin_v2.objekat.json"); shutil.copy(path_of("twin"), second)
    c("tab.open", path=second); idle(); v2 = active(); c("project.save"); idle(); ref = sound("twin_ref")
    before = digest(second); go(v1)
    r = c("consolidate.make", id=g); go(v2)
    check("twin: the object of the same id is still a group in the other version", find(g)["kind"]["type"] == "group")
    check("twin: the same object is not rendered twice at once", refused("consolidate.make", id=g) == "invalid_state")
    written("twin", 1); c("project.save"); idle()
    check("twin: the other version's file is untouched", digest(second) == before)
    go(v1); job(r); idle()
    check("twin: consolidated in the first one", is_instance(find(g)))
    c("project.save"); idle(); go(v2)
    job(c("consolidate.make", id=g)); idle()
    check("twin: then in the second", is_instance(find(g))); same("twin: its sound", sound("twin_2"), ref, -60)
    # The same definition in two versions: each closing writes a wave of its own.
    third = os.path.join(ROOT, "twin", "twin_v3.objekat.json"); c("project.save"); idle(); shutil.copy(second, third)
    c("tab.open", path=third); idle(); v3 = active()
    sounds = {}
    for t, db in ((v2, -12), (v3, -2)):
        go(t); c("consolidate.edit_begin", placement=g); idle()
        for o in content(): c("object.set_gain", ids=[o["id"]], db=db)
    n = len(waves("twin")); jobs = []
    go(v2); jobs.append(c("consolidate.edit_commit", mode="propagate")); go(v3)
    check("twin: its closing waits for the other version's", refused("consolidate.edit_commit", mode="propagate") == "invalid_state")
    go(v2); job(jobs[0]); idle(); sounds[v2] = sound("twin_v2s")
    go(v3); job(c("consolidate.edit_commit", mode="propagate")); idle(); sounds[v3] = sound("twin_v3s")
    go(v2); idle(); same("twin: the first closing keeps its sound", sound("twin_v2t"), sounds[v2])
    ratio = float(np.max(np.abs(sounds[v3])) / np.max(np.abs(sounds[v2])))
    check("twin: two waves, two sounds", len(waves("twin")) == n + 2 and abs(20 * np.log10(ratio) - 10) < 0.2, (waves("twin"), ratio))


def shape(items):
    """A project without its ids and file names."""
    out = []
    for o in items:
        k = o["kind"]
        out.append([round(o["startTime"], 6), round(o["duration"], 6), o.get("lane", 0), round(o.get("volume", 0), 4),
                    k["type"], o.get("definitionID") is not None, shape(k["children"]) if k["type"] == "group" else None])
    return sorted(out, key=json.dumps)


def s_random():
    def run(seed, leave):
        rnd = random.Random(seed); close_all(); ts, jobs = [], {}
        for p in "ab":
            name = "rnd%d_%d%s" % (seed, leave, p); ts.append(new_project(name))
            for i in range(5): add(tone(("short.wav", "deep.wav")[i % 2], 6, (330, 165)[i % 2]), i, 0.6 * i, 1.2)
            if p == "b": add(tone("la.wav", LONG, 220), 8, 0.0)
            c("project.save"); idle()
        for step in range(26):
            if rnd.random() < 0.45:
                t = ts[rnd.randrange(2)]
                if active() != t: go(t)
            t = active()
            free = [o for o in sorted(state()["items"], key=lambda o: (o["startTime"], o.get("lane", 0), o["duration"]))
                    if o["id"] not in jobs.get(t, {})]
            what, i = rnd.choice(["gain", "move", "bake", "bake", "undo"]), rnd.random()
            dt, db = rnd.choice([-0.3, 0.2, 0.5]), rnd.choice([-6, -1, 2])
            if not free: continue
            o = free[int(i * len(free))]
            if what == "undo": refused("edit.undo")
            elif what == "gain": c("object.set_gain", ids=[o["id"]], db=db)
            elif what == "move": c("object.move", id=o["id"], start=max(0, o["startTime"] + dt), lane=o.get("lane", 0))
            elif what == "bake" and not is_instance(o):
                r = c("consolidate.make", id=o["id"])
                if leave:                                  # away at once, and gestures over there
                    jobs.setdefault(t, {})[o["id"]] = r
                    go(ts[1 - ts.index(t)])
                    for _ in range(2):
                        x = sorted(state()["items"], key=lambda o: (o["startTime"], o.get("lane", 0), o["duration"]))[0]["id"]
                        c("object.set_gain", ids=[x], db=-2); c("edit.undo")
                    go(t)
                job(r); jobs.pop(t, None); idle()
        end = []
        for t in ts:
            go(t); idle(); end.append((shape(state()["items"]), sound("rnd%d_%d%d" % (seed, leave, ts.index(t)))))
            n = 0
            while refused("edit.undo") is None and n < 60: n += 1
            m = 0
            while m < n and refused("edit.redo") is None: m += 1
            idle(); check("random %d%s: ⌘Z ×%d then redo ×%d, same project" % (seed, " (left)" * leave, n, m),
                          n == m and shape(state()["items"]) == end[-1][0])
        return end
    for seed in (1, 2, 3):
        a, b = run(seed, False), run(seed, True)
        for i in range(2):
            check("random %d, project %d: same project with and without leaving" % (seed, i), a[i][0] == b[i][0], (a[i][0], b[i][0]))
            same("random %d, project %d: same sound" % (seed, i), a[i][1], b[i][1])


for name in ("bake", "edit", "deep", "commit", "video", "close", "twin", "random"):
    if ONLY and name not in ONLY: continue
    print("── " + name, flush=True); t0 = time.time()
    try: globals()["s_" + name]()
    except Exception as e:
        import traceback; traceback.print_exc(file=sys.stdout); check(name + ": no error", False, repr(e))
        if editing(): c("consolidate.edit_cancel", discard=True)
    print("   %.0f s" % (time.time() - t0), flush=True)
print("\n%s" % ("ALL PASS" if not bad else "%d FAILED:\n  " % len(bad) + "\n  ".join(bad)))
sys.exit(1 if bad else 0)
