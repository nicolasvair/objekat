#!/usr/bin/env python3
"""The hand acts WHILE a consolidation renders — a scenario that asserts.

A consolidation is asynchronous: `consolidate.make` answers at once, the engine renders the group
into a wave in the background, and the completion swaps the group for an instance. Between the two
the interface stays live. This scenario launches a render long enough to act inside it, then:

  a  moves the object (and, a2, moves a CHILD of the group — an edit of the content)
  b  saves the project (b2: Save As into another folder)
  c  deletes the object
  d  changes project tab / replaces the document (tab.new, tab.select, project.new, project.open)
  e  undoes (⌘Z) during the render

and checks, each time: no crash, a coherent model, the wave written where the project reads it,
a coherent undo, a saved project that reopens.

    objekat.app/Contents/MacOS/objekat --headless --api --no-audio --no-recent --socket=/tmp/ocr.sock
    ./scenario_consolidate_during_render.py /tmp/ocr.sock [--keep]

Exit: 0 if every assertion passes, 1 otherwise.
"""

import json, math, os, shutil, struct, sys, tempfile, time, traceback, wave

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient, ObjekatError

args = [a for a in sys.argv[1:] if not a.startswith("--")]
KEEP = "--keep" in sys.argv
if len(args) != 1:
    print(__doc__)
    sys.exit(2)

SOCK = args[0]
ROOT = os.path.realpath(tempfile.mkdtemp(prefix="objk-ocr-", dir="/tmp"))
LONG_S = float(os.environ.get("OCR_LONG_S", "60"))   # each clip; the render must outlast the action

fails = []


def check(label, ok, detail=""):
    if ok:
        print("ok    " + label)
    else:
        fails.append(label)
        print("FAIL  %s  %s" % (label, detail))


def section(title):
    print("\n── %s " % title + "─" * max(0, 70 - len(title)))


def near(a, b, tol=1e-3):
    return a is not None and b is not None and abs(a - b) <= tol


client = ObjekatClient(SOCK, timeout=900.0)
client.connect()


def cmd(_name, **params):
    return client.send(_name, params or None)


if "OCR_LONG_S" not in os.environ and client.on_rust():
    LONG_S = 900.0                                   # it renders a minute in under half a second


def try_cmd(_name, **params):
    """(answer, None) or (None, error code)."""
    try:
        return cmd(_name, **params), None
    except ObjekatError as e:
        return None, getattr(e, "code", str(e))


def walk(items):
    for o in items:
        yield o
        k = o.get("kind", {})
        if k.get("type") == "group":
            yield from walk(k.get("children", []))


def state():
    return cmd("project.get_state")


def find(oid):
    for o in walk(state()["items"]):
        if o["id"] == oid:
            return o
    return None


def defs():
    return {d["id"]: d for d in cmd("consolidate.list")["definitions"]}


def settle():
    cmd("wait_idle", timeout_ms=120000)


def alive():
    try:
        cmd("app.info")
        return True
    except Exception:
        return False


def rendering():
    s = cmd("consolidate.state")
    return len(s.get("renders", [])) > 0


def make_long_wav(path, seconds, freq):
    sr = 48000
    n = int(seconds * sr)
    one = b"".join(struct.pack("<h", int(12000 * math.sin(2 * math.pi * freq * i / sr))) for i in range(sr))
    with wave.open(path, "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(sr)
        full, rest = divmod(n, sr)
        for _ in range(full):
            w.writeframes(one)
        w.writeframes(one[:rest * 2])


SRC_A = os.path.join(ROOT, "long_a.wav")
SRC_B = os.path.join(ROOT, "long_b.wav")


def is_instance(o):
    return o is not None and o.get("definitionID") is not None


def wav_files(proj):
    folder = os.path.join(proj, "samples", "consolidate")
    if not os.path.isdir(folder):
        return []
    return sorted(f for f in os.listdir(folder) if f.endswith(".wav"))


def build(tag):
    """A fresh project in ROOT/tag: two long clips (lanes 0/1) grouped, saved. Returns (proj, group, c1, c2)."""
    proj = os.path.join(ROOT, tag)
    os.makedirs(proj, exist_ok=True)
    cmd("project.new")
    c1 = cmd("object.add", path=SRC_A, lane=0, start=0.0)["id"]
    c2 = cmd("object.add", path=SRC_B, lane=1, start=0.0)["id"]
    g = cmd("group.create", ids=[c1, c2])["id"]
    cmd("plugin.add_gain_stage", host=g, face="gain", gain_db=-1.0)
    cmd("project.save_as", path=os.path.join(proj, "p.objekat"))
    settle()
    return proj, g, c1, c2


def launch(g):
    r = cmd("consolidate.make", id=g)
    t0 = time.time()
    # the lock arms on a round trip through the engine
    for _ in range(40):
        if rendering():
            break
        time.sleep(0.02)
    return r["job_id"], t0


RENDER_S = [30.0]   # measured by the calibration


def stops_quickly(label):
    """After a gesture that must stop the render: no render running within ~2 s."""
    t0 = time.time()
    while time.time() - t0 < 3.0:
        if not rendering():
            break
        time.sleep(0.05)
    dt = time.time() - t0
    check(label + ": the render stops at once (%.2f s, full render ≈ %.0f s)" % (dt, RENDER_S[0]),
          dt < 2.0 and dt < RENDER_S[0] / 3, "%.2f" % dt)


def finish(job):
    try:
        cmd("job.wait", id=job, timeout_ms=600000)
    except ObjekatError as e:
        print("      job ended with", e)
    settle()


def reopen_check(proj, label, expect_instance_id=None):
    """Opens proj/p.objekat afresh and checks the instance (if expected) resolves its wave."""
    path = os.path.join(proj, "p.objekat")
    r, err = try_cmd("project.open", path=path)
    check(label + ": the saved project reopens", err is None, err)
    if err is None and expect_instance_id:
        o = find(expect_instance_id)
        check(label + ": the instance is there after reopening", is_instance(o), o and o.get("kind", {}).get("type"))
        mf = cmd("project.missing_files")
        check(label + ": no missing file after reopening", not mf.get("missing"), json.dumps(mf)[:300])


def main():
    section("fixtures")
    make_long_wav(SRC_A, LONG_S, 220)
    make_long_wav(SRC_B, LONG_S, 330)

    # ── calibration: how long does one render take? ─────────────────────────────────────
    section("calibration")
    proj, g, c1, c2 = build("calib")
    job, t0 = launch(g)
    check("calibration: a render is running right after consolidate.make", rendering())
    finish(job)
    dt = time.time() - t0
    print("      render took %.2f s for 2 × %.0f s" % (dt, LONG_S))
    RENDER_S[0] = dt
    check("calibration: the render lasts long enough to act inside it (> 1.5 s)", dt > 1.5, "%.2f" % dt)
    check("calibration: the group became an instance", is_instance(find(g)))

    # ── a: move the object ─────────────────────────────────────────────────────────────
    section("a: move the object during the render")
    proj, g, c1, c2 = build("a")
    job, _ = launch(g)
    r, err = try_cmd("object.move", id=g, start=5.0, lane=3)
    moved = err is None
    try_cmd("object.rename", id=g, name="renamed")
    try_cmd("object.set_gain", ids=[g], db=-6.0)   # the instance's own fader: not content
    print("      object.move during render →", "accepted" if moved else "refused (%s)" % err)
    still = rendering()
    finish(job)
    check("a: app alive", alive())
    o = find(g)
    check("a: the object became an instance", is_instance(o))
    if o:
        exp = 5.0 if moved else 0.0
        check("a: the instance sits where the object is (%.1f)" % exp, near(o["startTime"], exp), o["startTime"])
        check("a: on the lane it was moved to", o["lane"] == (3 if moved else 0), o["lane"])
        check("a: its own fader (-6 dB set during the render) kept", near(o.get("volume"), -6.0, 0.05), o.get("volume"))
        check("a: instance duration = group duration", near(o["duration"], LONG_S, 0.01), o["duration"])
        so = o["kind"].get("sourceOffset")
        check("a: instance reads its wave from 0", near(so, 0.0, 1e-3), so)
    check("a: one wave written in samples/consolidate", len(wav_files(proj)) == 1, wav_files(proj))
    # undo: back to the group (at the position it had right before the consolidation's undo point)
    cmd("edit.undo")
    o = find(g)
    check("a: undo gives the plain group back", o is not None and o["kind"]["type"] == "group",
          o and o["kind"]["type"])
    if o:
        print("      after undo: start=%.3f" % o["startTime"])
        ch = o["kind"]["children"]
        check("a: undo → the children travelled with the group", all(near(c["startTime"], o["startTime"], 1e-3) for c in ch),
              [(c["startTime"]) for c in ch])
    cmd("edit.redo")
    check("a: redo gives the instance back", is_instance(find(g)))
    cmd("project.save")
    reopen_check(proj, "a", g)

    # ── a2: move a CHILD (content edit) during the render ──────────────────────────────
    section("a2: move a child of the group during the render")
    proj, g, c1, c2 = build("a2")
    job, _ = launch(g)
    r, err = try_cmd("object.move", id=c2, start=3.0)
    print("      child move during render →", "accepted" if err is None else "refused (%s)" % err)
    stops_quickly("a2")
    finish(job)
    check("a2: app alive", alive())
    o = find(g)
    check("a2: the consolidation is CANCELLED (the object stays a group)", o is not None and not is_instance(o)
          and o["kind"]["type"] == "group", o and o.get("definitionID"))
    kids = {c["id"]: c for c in (o["kind"].get("children", []) if o else [])}
    check("a2: the child keeps the edit made during the render", c2 in kids and near(kids[c2]["startTime"], 3.0),
          kids.get(c2, {}).get("startTime"))
    check("a2: no definition, no wave left", len(defs()) == 0 and len(wav_files(proj)) == 0, (defs(), wav_files(proj)))
    dl = cmd("app.dialogs", clear=True).get("dialogs", [])
    check("a2: the user is told", any("annul" in d.get("title", "").lower() or "cancel" in d.get("title", "").lower()
                                       for d in dl), dl)
    cmd("edit.undo")
    o = find(g)
    kids = {c["id"]: c for c in (o["kind"].get("children", []) if o else [])}
    check("a2: one undo takes the child move back (no stray undo point)", c2 in kids and near(kids[c2]["startTime"], 0.0),
          kids.get(c2, {}).get("startTime"))
    cmd("edit.redo")
    cmd("project.save")
    reopen_check(proj, "a2")

    # ── a3: volume of a CHILD (content) during the render ──────────────────────────────
    section("a3: change a child's gain during the render")
    proj, g, c1, c2 = build("a3")
    job, _ = launch(g)
    r, err = try_cmd("object.set_gain", ids=[c1], db=-12.0)
    stops_quickly("a3")
    finish(job)
    check("a3: app alive", alive())
    o = find(g)
    check("a3: the consolidation is cancelled", o is not None and not is_instance(o))
    check("a3: no wave left", len(wav_files(proj)) == 0, wav_files(proj))
    cmd("app.dialogs", clear=True)

    # ── b: save during the render ─────────────────────────────────────────────────────
    section("b: save during the render")
    proj, g, c1, c2 = build("b")
    job, _ = launch(g)
    r, err = try_cmd("project.save")
    print("      project.save during render →", "ok" if err is None else err)
    check("b: save answered during the render", err is None, err)
    check("b: still rendering after the save", rendering())
    finish(job)
    check("b: app alive", alive())
    info = cmd("app.info")
    check("b: project is modified after the render (the swap came after the save)",
          info.get("dirty", info.get("is_dirty")) in (True, None), info)
    # the saved file holds the group (pre-consolidation) and must reopen
    saved = json.load(open(os.path.join(proj, "p.objekat")))
    # now save the consolidated state and reopen
    cmd("project.save")
    reopen_check(proj, "b", g)

    # ── b2: save as into another folder during the render ─────────────────────────────
    section("b2: Save As during the render (another folder: refused; same folder: fine)")
    proj, g, c1, c2 = build("b2")
    proj2 = os.path.join(ROOT, "b2_copy")
    os.makedirs(proj2, exist_ok=True)
    job, _ = launch(g)
    r, err = try_cmd("project.save_as", path=os.path.join(proj2, "p.objekat"))
    print("      project.save_as (other folder) during render →", "ok" if err is None else err)
    check("b2: Save As into another folder refused during the render", err is not None)
    check("b2: the project did not move", not os.path.exists(os.path.join(proj2, "p.objekat")))
    dl = cmd("app.dialogs", clear=True).get("dialogs", [])
    check("b2: the user is told", len(dl) >= 1, dl)
    check("b2: the render goes on", rendering())
    r, err = try_cmd("project.save_as", path=os.path.join(proj, "p_v2.objekat"))
    print("      project.save_as (same folder) during render →", "ok" if err is None else err)
    check("b2: Save As into the same folder accepted", err is None, err)
    finish(job)
    check("b2: app alive", alive())
    o = find(g)
    check("b2: the object became an instance", is_instance(o))
    check("b2: one wave, in the project folder", len(wav_files(proj)) == 1, wav_files(proj))
    cmd("project.save")
    r, err = try_cmd("project.save_as", path=os.path.join(proj2, "p.objekat"))
    check("b2: after the render, Save As into another folder works", err is None, err)
    reopen_check(proj2, "b2", g)

    # ── c: delete during the render ───────────────────────────────────────────────────
    section("c: delete the object during the render")
    proj, g, c1, c2 = build("c")
    job, _ = launch(g)
    cmd("app.dialogs", clear=True)
    r, err = try_cmd("object.remove", ids=[g])
    deleted = err is None
    print("      object.remove during render →", "accepted" if deleted else "refused (%s)" % err)
    if deleted:
        stops_quickly("c")
    finish(job)
    check("c: app alive", alive())
    o = find(g)
    if deleted:
        check("c: the object is gone", o is None)
        check("c: no definition left", len(defs()) == 0, defs())
        check("c: no orphan wave left", len(wav_files(proj)) == 0, wav_files(proj))
        dl = cmd("app.dialogs", clear=True).get("dialogs", [])
        check("c: deleting is silent (no 'render failed', no 'cancelled')", len(dl) == 0, dl)
        cmd("edit.undo")
        o = find(g)
        check("c: undo gives the plain group back", o is not None and o["kind"]["type"] == "group")
    else:
        check("c: refused → the object became an instance", is_instance(o))
        check("c: one wave", len(wav_files(proj)) == 1, wav_files(proj))
    cmd("project.save")
    reopen_check(proj, "c", None if deleted else g)

    # ── d: tabs and document replacement ───────────────────────────────────────────────
    section("d: tab.new during the render")
    proj, g, c1, c2 = build("d")
    job, _ = launch(g)
    r, err = try_cmd("tab.new")
    print("      tab.new during render →", "ok" if err is None else err)
    check("d: tab.new refused during the render", err is not None, r)
    finish(job)
    check("d: app alive", alive())
    check("d: the instance is in the project in front", is_instance(find(g)))
    if err is None:
        # it opened anyway: go back to the first tab
        tabs = cmd("tab.list")
        print("      tabs:", tabs)

    section("d2: tab.select during the render")
    t = cmd("tab.new")
    proj, g, c1, c2 = build("d2")
    tabs = cmd("tab.list")["tabs"]
    other = [x for x in tabs if not x.get("active")][0]["id"]
    job, _ = launch(g)
    r, err = try_cmd("tab.select", id=other)
    print("      tab.select during render →", "ok" if err is None else err)
    check("d2: tab.select refused during the render", err is not None, r)
    finish(job)
    check("d2: app alive", alive())
    check("d2: the instance is in the project in front", is_instance(find(g)))
    # close the extra tabs (keep the active one)
    for x in cmd("tab.list")["tabs"]:
        if not x.get("active"):
            try_cmd("tab.close", id=x["id"], discard=True)

    section("d3: project.new during the render")
    proj, g, c1, c2 = build("d3")
    job, _ = launch(g)
    r, err = try_cmd("project.new")
    print("      project.new during render →", "ok" if err is None else err)
    check("d3: project.new refused during the render", err is not None)
    finish(job)
    check("d3: app alive", alive())
    if err is None:
        check("d3: no orphan wave left in the old folder", len(wav_files(proj)) == 0, wav_files(proj))
        check("d3: the new project carries no definition", len(defs()) == 0, defs())
    else:
        check("d3: the instance is in the project in front", is_instance(find(g)))

    section("d4: project.open of a V2 (same UUIDs) during the render")
    proj, g, c1, c2 = build("d4")
    v2 = os.path.join(ROOT, "d4_v2")
    os.makedirs(v2, exist_ok=True)
    cmd("project.save_as", path=os.path.join(v2, "p.objekat"))   # V2 = same ids, other folder
    cmd("project.open", path=os.path.join(proj, "p.objekat"))     # back on V1
    settle()
    job, _ = launch(g)
    r, err = try_cmd("project.open", path=os.path.join(v2, "p.objekat"))
    print("      project.open V2 during render →", "ok" if err is None else err)
    check("d4: project.open refused during the render", err is not None)
    finish(job)
    check("d4: app alive", alive())
    if err is None:
        o = find(g)
        check("d4: V2's group was NOT consolidated by V1's render", o is not None and not is_instance(o),
              o and o.get("definitionID"))
        check("d4: V2 carries no definition", len(defs()) == 0, defs())
    else:
        check("d4: the instance is in V1", is_instance(find(g)))

    # ── e: undo during the render ─────────────────────────────────────────────────────
    section("e: undo during the render (it removes the group's plugin = a content edit)")
    proj, g, c1, c2 = build("e")
    job, _ = launch(g)
    r, err = try_cmd("edit.undo")
    print("      edit.undo during render →", "ok" if err is None else err)
    if err is None:
        stops_quickly("e")
    finish(job)
    check("e: app alive", alive())
    o = find(g)
    if err is None:
        check("e: not consolidated (the undone state stays)", o is not None and not is_instance(o)
              and not o.get("plugins"), o and (o.get("definitionID"), o.get("plugins")))
        check("e: no orphan wave", len(wav_files(proj)) == 0, wav_files(proj))
        check("e: no definition", len(defs()) == 0, defs())
        r, err2 = try_cmd("edit.undo")   # the grouping now
        check("e: the next undo ungroups", err2 is None and find(g) is None)
    else:
        check("e: the instance", is_instance(o))

try:
    main()
except Exception:
    traceback.print_exc()
    fails.append("exception")
finally:
    if not KEEP:
        shutil.rmtree(ROOT, ignore_errors=True)
    else:
        print("work folder kept:", ROOT)

print("\n%s — %d failure(s)" % ("ALL PASS" if not fails else "FAILURES", len(fails)))
for f in fails:
    print("  - " + f)
sys.exit(1 if fails else 0)
