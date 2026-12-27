#!/usr/bin/env python3
"""Nested groups × consolidated objects × drags — a FUZZ that checks invariants after every step.

The bug that started it (build 2143): objects drawn SUPERPOSED, an object in a group in a group
holding consolidated stages, after dragging a group INTO a group while a consolidated object was
open. This script builds nested trees (depth 2-3) holding consolidated instances, then plays, from a
seed, the real gestures the hand makes — the RELEASE of a move (`debug.move_drop`, the very function
the drag handler calls), ⌥ copies, insertions between lanes, opening / committing / cancelling a
consolidated object (nested sessions included), folding a group, undo / redo, save and reopen — and
after EVERY step checks:

  I1  display: no two entries of `object.list` on the same display row overlap in time
      (what the eye sees as two objects on top of each other);
  I2  model: no two SIBLINGS on the same lane overlap in time;
  I3  laneEntries = the model: the same objects, parents, depths and display rows as an
      independent recomputation from `project.get_state` (a stale cache shows up here);
  I4  model ↔ engine: every audible model object has exactly one engine clip, under the
      container of its model parent, at the model's start / end; nothing in the engine the model
      does not hold.

    # 1. a DEBUG build (debug.move_drop / debug.engine_layout), headless, SHORT socket path
    objekat.app/Contents/MacOS/objekat --headless --api --no-audio --no-recent --socket=/tmp/nco.sock
    # 2. replay
    ./scenario_nested_consolidate_overlap.py /tmp/nco.sock [--seeds=1-40] [--steps=30] [--case=name] [-v]

The minimal reproductions of the bugs found (section `CASES`) run first; `--case=name` replays only
that one, `--cases-only` all of them and no fuzz. `--variant` sets every consolidated object to
"Variante" (no live mirror), `--tree` dumps the model on a failure. Exit 0 when
every invariant holds everywhere, 1 otherwise; the first failure of each seed prints the trace that
leads to it.
"""

import json, math, os, random, shutil, struct, sys, tempfile, traceback, wave

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient, ObjekatError

ARGS = [a for a in sys.argv[1:] if not a.startswith("-")]
OPTS = dict(a.lstrip("-").split("=", 1) if "=" in a else (a.lstrip("-"), "1")
            for a in sys.argv[1:] if a.startswith("-"))
if len(ARGS) != 1:
    print(__doc__)
    sys.exit(2)
SOCK = ARGS[0]
VERBOSE = "v" in OPTS
ROOT = os.path.realpath(tempfile.mkdtemp(prefix="objk-nco-", dir="/tmp"))
EPS = 1e-4

client = ObjekatClient(SOCK, timeout=180)
client.connect()


def cmd(name, **params):
    return client.send(name, params or None)


def settle():
    cmd("wait_idle", timeout_ms=30000)


# ── fixtures ─────────────────────────────────────────────────────────────────────────────────

def make_tone(path, dur, freq):
    sr = 48000
    w = wave.open(path, "wb")
    w.setnchannels(1); w.setsampwidth(2); w.setframerate(sr)
    w.writeframes(b"".join(struct.pack("<h", int(9000 * math.sin(2 * math.pi * freq * i / sr)))
                           for i in range(int(dur * sr))))
    w.close()
    return path


TONE = make_tone(os.path.join(ROOT, "tone4.wav"), 4.0, 220.0)


# ── reading ──────────────────────────────────────────────────────────────────────────────────

def kind_of(o):
    return o.get("kind", {}).get("type")


def children(o):
    return o.get("kind", {}).get("children", []) if kind_of(o) == "group" else []


def walk(items, parent=None, depth=0):
    for o in items:
        yield o, parent, depth
        yield from walk(children(o), o["id"], depth + 1)


def model():
    return cmd("project.get_state")["items"]


def entries():
    return cmd("object.list")["objects"]


def end_of(o):
    return o["startTime"] + o["duration"]


def is_infinite(o):
    return bool(o.get("isInfinite") or o.get("infinite"))


# ── the independent recomputation of laneEntries (I3) ───────────────────────────────────────

def expanded_span(o):
    if o.get("automationOpen"):
        return max(1, len(o.get("automationRows") or [None]))
    if kind_of(o) == "group" and o["kind"].get("isExpanded"):
        return max(1, occupied_lanes(children(o))) + 1      # + the drop lane (childLaneCount)
    return 0


def occupied_lanes(kids):
    span_of_lane = {}
    spans = [expanded_span(c) for c in kids]
    for c, s in zip(kids, spans):
        span_of_lane[c["lane"]] = span_of_lane.get(c["lane"], 0) + s
    above, run = {}, 0
    for lane in sorted(span_of_lane):
        above[lane] = run
        run += span_of_lane[lane]
    bottom = 0
    for c, s in zip(kids, spans):
        bottom = max(bottom, c["lane"] + above[c["lane"]] + 1 + s)
    return bottom


def expected_entries(items, parent=None, depth=0, offset=0):
    spans = [expanded_span(o) for o in items]
    by_lane = {}
    for o, s in zip(items, spans):
        by_lane[o["lane"]] = by_lane.get(o["lane"], 0) + s
    prefix, run = {}, 0
    for lane in sorted(by_lane):
        prefix[lane] = run
        run += by_lane[lane]
    out = []
    for o in items:
        dl = offset + o["lane"] + prefix[o["lane"]]
        out.append({"id": o["id"], "display_lane": dl, "depth": depth, "parent": parent})
        shows = kind_of(o) == "group" and o["kind"].get("isExpanded") and not o.get("automationOpen")
        if shows:
            out += expected_entries(children(o), o["id"], depth + 1, dl + 1)
    return out


# ── invariants ───────────────────────────────────────────────────────────────────────────────

def overlap(a0, a1, b0, b1):
    return min(a1, b1) - max(a0, b0) > EPS


def check_invariants():
    """Returns a list of violation strings (empty = all good)."""
    bad = []
    # An open consolidated object lays its mirrors 0.6 s after a gesture, with fresh ids: the three readings below
    # must be of ONE document. A pass falling between two of them is read again; a lasting gap is still a violation.
    for _ in range(5):
        items = model()
        ents = entries()
        settle()
        try:
            eng = cmd("debug.engine_layout")["entries"]
        except ObjekatError as e:
            return ["I4 engine layout unavailable: %s" % e]
        if [o["id"] for o, _, _ in walk(model())] == [o["id"] for o, _, _ in walk(items)]:
            break
        settle()
    names = {e["id"]: e["name"] for e in ents}
    for o, _, _ in walk(items):
        names.setdefault(o["id"], o.get("label") or o["id"][:8])

    def nm(i):
        return "%s(%s)" % (names.get(i, "?"), i[:4])

    # I1 — display rows
    rows = {}
    for e in ents:
        rows.setdefault(e["display_lane"], []).append(e)
    for row, es in rows.items():
        for i in range(len(es)):
            for j in range(i + 1, len(es)):
                a, b = es[i], es[j]
                if a.get("kind") == "aux" and b.get("kind") == "aux":
                    pass
                if overlap(a["start"], a["start"] + a["duration"], b["start"], b["start"] + b["duration"]):
                    bad.append("I1 row %d: %s [%.3f,%.3f] over %s [%.3f,%.3f]" % (
                        row, nm(a["id"]), a["start"], a["start"] + a["duration"],
                        nm(b["id"]), b["start"], b["start"] + b["duration"]))

    # I2 — siblings
    def siblings(lst, where):
        for i in range(len(lst)):
            for j in range(i + 1, len(lst)):
                a, b = lst[i], lst[j]
                if a["lane"] == b["lane"] and overlap(a["startTime"], end_of(a), b["startTime"], end_of(b)):
                    bad.append("I2 in %s lane %d: %s over %s" % (where, a["lane"], nm(a["id"]), nm(b["id"])))
        for o in lst:
            if kind_of(o) == "group":
                siblings(children(o), nm(o["id"]))
    siblings(items, "root")

    # I5 — one group showing its children per lane of a container (decision Q4, 2026-12-12)
    def one_open(lst, where):
        seen = {}
        for o in lst:
            if kind_of(o) == "group" and o["kind"].get("isExpanded") and not o.get("automationOpen"):
                if o["lane"] in seen:
                    bad.append("I5 in %s lane %d: %s and %s both open" % (where, o["lane"], nm(seen[o["lane"]]), nm(o["id"])))
                seen[o["lane"]] = o["id"]
            if kind_of(o) == "group":
                one_open(children(o), nm(o["id"]))
    one_open(items, "root")

    # I3 — laneEntries against the model
    exp = {e["id"]: e for e in expected_entries(items)}
    got = {e["id"]: e for e in ents}
    for i in set(exp) - set(got):
        bad.append("I3 missing from laneEntries: %s" % nm(i))
    for i in set(got) - set(exp):
        bad.append("I3 laneEntries holds an object the model does not show: %s" % nm(i))
    for i in set(exp) & set(got):
        for k in ("display_lane", "depth", "parent"):
            if exp[i][k] != got[i][k]:
                bad.append("I3 %s: %s laneEntries=%s model=%s" % (nm(i), k, got[i][k], exp[i][k]))
    m_by_id = {o["id"]: o for o, _, _ in walk(items)}
    for i in set(exp) & set(got):
        o = m_by_id[i]
        if abs(got[i]["start"] - o["startTime"]) > EPS or abs(got[i]["duration"] - o["duration"]) > EPS:
            bad.append("I3 %s: laneEntries [%.3f+%.3f] model [%.3f+%.3f]" % (
                nm(i), got[i]["start"], got[i]["duration"], o["startTime"], o["duration"]))

    # I4 — the engine
    e_by_id = {}
    for e in eng:
        if not e["id"]:
            bad.append("I4 engine clip unknown to the bridge (%s, parent %s)" % (e["kind"], e["parent"]))
            continue
        if e["id"] in e_by_id:
            bad.append("I4 engine holds %s twice" % nm(e["id"]))
        e_by_id[e["id"]] = e
    for o, parent, _ in walk(items):
        k = kind_of(o)
        if k == "clip" and o.get("isPicture"):
            continue
        e = e_by_id.get(o["id"])
        if e is None:
            if k in ("clip", "midiClip", "group"):
                bad.append("I4 %s (%s) absent from the engine" % (nm(o["id"]), k))
            continue
        if (e["parent"] or None) != parent:
            bad.append("I4 %s: engine parent %s, model parent %s" % (
                nm(o["id"]), nm(e["parent"]) if e["parent"] else "root", nm(parent) if parent else "root"))
        if k == "clip":
            s = o["startTime"]
            if s + o["duration"] <= 0:
                continue
            if abs(e["start"] - s) > 2e-3 or abs(e["end"] - end_of(o)) > 2e-3:
                bad.append("I4 %s: engine [%.3f,%.3f] model [%.3f,%.3f]" % (
                    nm(o["id"]), e["start"], e["end"], s, end_of(o)))
    for i in set(e_by_id) - set(m_by_id):
        bad.append("I4 engine holds %s (%s) the model does not" % (i[:8], e_by_id[i]["kind"]))
    return bad


# ── building a nested tree ───────────────────────────────────────────────────────────────────

def add(lane, start, dur=None, group=None):
    p = {"path": TONE, "lane": lane, "start": start}
    if dur is not None:
        p["duration"] = dur
    if group is not None:
        p["group"] = group
    return cmd("object.add", **p)["id"]


def group_of(ids):
    return cmd("group.create", ids=ids)["id"]


def consolidate(gid):
    r = cmd("consolidate.make", id=gid)
    cmd("job.wait", id=r["job_id"], timeout_ms=60000)
    settle()


def defs():
    return cmd("consolidate.list")["definitions"]


PROJECT = {}


def build(rng, tag):
    """A project holding: root clips, an outer group G1 ⊃ sub-group G2 ⊃ an instance of X,
    instances of X elsewhere, and (half the time) a consolidated Y whose content holds an instance
    of X (consolidated in consolidated). Positions drawn from `rng`, some children below 0."""
    proj = os.path.join(ROOT, tag)
    os.makedirs(proj, exist_ok=True)
    cmd("project.new")
    PROJECT["path"] = os.path.join(proj, "p.objekat")
    cmd("project.save_as", path=PROJECT["path"])
    # X: a consolidated group of two clips
    x1 = add(0, 0.0, 1.0)
    x2 = add(1, 0.5, 1.0)
    consolidate(group_of([x1, x2]))
    ix = [o for o in defs()][0]["placements"][0]
    # the other instances, made while everything is still at the root
    ix2 = cmd("object.duplicate", ids=[ix])["ids"][0]
    ix3 = cmd("object.duplicate", ids=[ix2])["ids"][0]
    assert len({ix, ix2, ix3}) == 3, "duplicate gave no new instance"
    # the nested tree
    a = add(4, rng.choice([0.0, 0.5, 1.5]), rng.choice([1.0, 2.0]))
    b = add(5, rng.choice([1.0, 2.5]), 1.0)
    c = add(6, rng.choice([0.0, 3.0]), 1.5)
    cmd("object.move", id=ix, lane=7, start=rng.choice([0.5, 2.0]))
    g2 = group_of([c, ix])
    g1 = group_of([a, b, g2])
    cmd("object.move", id=ix2, lane=12, start=rng.choice([0.0, 4.0]))
    d = add(13, 1.0, 2.0)
    h = group_of([d, ix2])            # a second group H, sibling of G1 at the root
    out = {"G1": g1, "G2": g2, "H": h, "IX": ix, "IX2": ix2}
    if rng.random() >= 0.5:
        cmd("object.remove", ids=[ix3])
    else:
        # Y: consolidated, its content holding an instance of X
        cmd("object.move", id=ix3, lane=16, start=0.0)
        e = add(17, 0.5, 1.0)
        gy = group_of([ix3, e])
        consolidate(gy)
        out["IY"] = [dd for dd in defs() if ix not in dd["placements"]][0]["placements"][0]
    # crop a group so that children sit outside its window / below zero
    if rng.random() < 0.5:
        g = cmd("object.get", id=g1)
        cmd("object.trim", id=g1, start=g["start"] + 0.4, duration=g["duration"] - 0.4)
        cmd("object.move", id=g1, start=0.0)
    if "variant" in OPTS:     # no live mirror at all (the others stay on the baked wave)
        for dd in defs():
            cmd("consolidate.set_close_mode", id=dd["id"], mode="variant")
    for gid in (g1, g2, h):
        cmd("group.expand", id=gid, expanded=True)
    settle()
    return out


# ── the moves ────────────────────────────────────────────────────────────────────────────────

def stages():
    st = cmd("consolidate.state")
    return st


def open_ids():
    st = cmd("consolidate.state")
    return [st["placement"]] if st.get("editing") else []


def closed_instances():
    out = []
    for e in entries():
        if e.get("definition") and e["kind"] == "clip":
            out.append(e["id"])
    return out


def step(rng):
    """One random gesture. Returns its description (replayable), or None when nothing applied."""
    ents = entries()
    r = rng.random()
    if r < 0.50 and ents:
        e = rng.choice(ents)
        dl = rng.choice([-6, -4, -3, -2, -1, 0, 1, 2, 3, 4, 6])
        dt = rng.choice([0.0, 0.0, -0.7, -2.0, 0.6, 1.5])
        alt = rng.random() < 0.15
        p = {"id": e["id"], "dl": dl, "dt": dt}
        if alt:
            p["alt"] = True
        if rng.random() < 0.15:
            p["insert_row"] = rng.randrange(0, max(1, max(x["display_lane"] for x in ents) + 2))
        return ("debug.move_drop", p)
    if r < 0.62:
        inst = closed_instances()
        if inst:
            return ("consolidate.edit_begin", {"placement": rng.choice(inst)})
    if r < 0.70 and open_ids():
        return ("consolidate.edit_commit", {"mode": rng.choice(["propagate", "variant"])})
    if r < 0.74 and open_ids():
        return ("consolidate.edit_cancel", {"discard": True})
    if r < 0.80:
        gs = [e for e in ents if e["kind"] == "group"]
        if gs:
            g = rng.choice(gs)
            return ("group.expand", {"id": g["id"]})
    if r < 0.88:
        if open_ids():
            return ("consolidate.edit_cancel", {"discard": True})     # what ⌘Z does inside a session (the UI's rule)
        return ("edit.undo", {})
    if r < 0.94:
        return ("edit.redo", {})
    return ("reopen", {})


def run(name, p):
    if name == "reopen":
        cmd("project.save")
        settle()
        cmd("project.open", path=PROJECT["path"])
        settle()
        return "reopened"
    r = cmd(name, **p)
    if isinstance(r, dict) and "job_id" in r:
        cmd("job.wait", id=r["job_id"], timeout_ms=60000)
    settle()
    return r


def fuzz(seed, steps):
    rng = random.Random(seed)
    trace = []
    try:
        ids = build(rng, "s%d" % seed)
    except ObjekatError as e:
        return trace, ["build refused: %s" % e], {}
    bad = check_invariants()
    if bad:
        return trace, bad, ids
    for _ in range(steps):
        s = step(rng)
        if s is None:
            continue
        name, p = s
        try:
            res = run(name, p)
            trace.append((name, p, "ok", res))
        except ObjekatError as e:
            trace.append((name, p, "refused", str(e)))
            continue
        if VERBOSE:
            print("   %s %s -> %s" % (name, json.dumps(p), json.dumps(res)[:160]))
        bad = check_invariants()
        if bad:
            return trace, bad, ids
    return None



# ── minimal reproductions (one per bug found) ─────────────────────────────────────────────────

def fresh(tag):
    proj = os.path.join(ROOT, "case-" + tag)
    os.makedirs(proj, exist_ok=True)
    PROJECT["path"] = os.path.join(proj, "p.objekat")
    cmd("project.new")
    cmd("project.save_as", path=PROJECT["path"])


def instance_of_x():
    """A consolidated X (two clips) and its first instance, at the root, lane 0, [0, 1.5]."""
    consolidate(group_of([add(0, 0.0, 1.0), add(1, 0.5, 1.0)]))
    return defs()[0]["placements"][0]


def wait_mirrors():
    import time
    time.sleep(1.2)       # the live-mirror debounce (0.6 s)
    settle()


def case_alt_copy_group_root():
    """⌥-drag of a GROUP onto a root lane held by another object: the copy must overwrite it."""
    fresh("alt_copy_group_root")
    add(0, 0.0, 2.0)
    g = group_of([add(2, 0.0, 1.0)])
    settle()
    cmd("debug.move_drop", id=g, dl=-2, dt=0.5, alt=True)
    settle()
    return check_invariants()


def case_mirror_overwritten():
    """A drop over a LIVE MIRROR (another instance of the open object), then commit."""
    fresh("mirror_overwritten")
    ix = instance_of_x()
    ix2 = cmd("object.duplicate", ids=[ix])["ids"][0]
    cmd("object.move", id=ix2, lane=3, start=0.0)
    k = add(5, 1.0, 1.0)
    settle()
    cmd("consolidate.edit_begin", placement=ix2); settle()
    cmd("debug.move_drop", id=k, dl=-100, dt=0.0); settle()     # onto lane 0, over the mirror's tail
    r = cmd("consolidate.edit_commit", mode="propagate")
    cmd("job.wait", id=r["job_id"], timeout_ms=60000); settle()
    return check_invariants()


def case_mirror_moved():
    """A live mirror moved in time during the session must not jump back at the commit."""
    fresh("mirror_moved")
    ix = instance_of_x()
    ix2 = cmd("object.duplicate", ids=[ix])["ids"][0]
    cmd("object.move", id=ix2, lane=3, start=0.0)
    add(0, 2.0, 1.0)
    settle()
    cmd("consolidate.edit_begin", placement=ix2); settle()
    wait_mirrors()
    cmd("debug.move_drop", id=ix, dl=0, dt=3.5); settle()          # mirror → [3.5, 5]
    r = cmd("consolidate.edit_commit", mode="propagate")
    cmd("job.wait", id=r["job_id"], timeout_ms=60000); settle()
    bad = check_invariants()
    st = cmd("object.get", id=ix)["start"]
    if abs(st - 3.5) > EPS:
        bad.append("mirror moved to 3.5 during the session, back at %.3f after the commit" % st)
    return bad


def case_drop_over_open_stage():
    """A drop covering an OPEN stage: the stage must survive (it holds the session)."""
    fresh("drop_over_open_stage")
    ix = instance_of_x()
    k = add(4, 0.0, 3.0)
    settle()
    cmd("consolidate.edit_begin", placement=ix); settle()
    cmd("debug.move_drop", id=k, dl=-100, dt=-0.5); settle()
    bad = check_invariants()
    try:
        cmd("object.get", id=ix)
    except ObjekatError:
        bad.append("the open stage was DELETED by the drop (the session is left without it)")
    try:
        cmd("consolidate.edit_cancel", discard=True); settle()
    except ObjekatError as e:
        bad.append("cancel refused: %s" % e)
    return bad + ["after cancel: " + b for b in check_invariants()]


def case_insert_lane_then_cancel():
    """A lane inserted above an open stage (the stage goes down a lane), then cancel."""
    fresh("insert_lane_then_cancel")
    ix = instance_of_x()
    cmd("object.move", id=ix, lane=1, start=0.0)
    add(2, 0.0, 1.5)
    z = add(5, 0.0, 1.5)
    settle()
    cmd("consolidate.edit_begin", placement=ix); settle()
    row = [e for e in entries() if e["id"] == ix][0]["display_lane"]
    cmd("debug.move_drop", id=z, insert_row=row); settle()
    cmd("consolidate.edit_cancel", discard=True); settle()
    return check_invariants()


def case_insert_lane_then_commit_undo():
    """The same, closed by a commit then undone."""
    fresh("insert_lane_then_commit_undo")
    ix = instance_of_x()
    cmd("object.move", id=ix, lane=1, start=0.0)
    add(2, 0.0, 1.5)
    z = add(5, 0.0, 1.5)
    settle()
    cmd("consolidate.edit_begin", placement=ix); settle()
    row = [e for e in entries() if e["id"] == ix][0]["display_lane"]
    cmd("debug.move_drop", id=z, insert_row=row); settle()
    r = cmd("consolidate.edit_commit", mode="propagate")
    cmd("job.wait", id=r["job_id"], timeout_ms=60000); settle()
    cmd("edit.undo"); settle()
    return check_invariants()


def case_sibling_groups_shared_rows():
    """Two OPEN groups on one lane: a group dropped over the tail of the other crops its WINDOW
    (its children stay, a frame not a cut) — and those children are drawn on the rows the
    newcomer's children use, on top of them."""
    fresh("sibling_groups_shared_rows")
    ga = group_of([add(0, 0.0, 2.0)])
    gb = group_of([add(3, 0.0, 1.0)])
    cmd("object.move", id=gb, lane=3, start=1.5)
    for g in (ga, gb):
        cmd("group.expand", id=g, expanded=True)
    settle()
    row_a = [e for e in entries() if e["id"] == ga][0]["display_lane"]
    row_b = [e for e in entries() if e["id"] == gb][0]["display_lane"]
    cmd("debug.move_drop", id=gb, dl=row_a - row_b, dt=0.0); settle()
    return check_invariants()


# ── ⌘G on a zone over GROUPS, and the content of a cut looping group (2026-12-15, 2026-12-27) ──────────

def find_obj(i, items=None):
    for o, _, _ in walk(model() if items is None else items):
        if o["id"] == i:
            return o
    return None


def signature():
    """What the undo must give back: every object's id, parent, lane and window."""
    return sorted((o["id"], p or "", o["lane"], round(o["startTime"], 6), round(o["duration"], 6))
                  for o, p, _ in walk(model()))


def zone_group(start, end, lanes):
    cmd("timesel.set", start=start, end=end, lanes=lanes)
    return cmd("timesel.group")["id"]


def check_ordered(g, P, label):
    """A cut looping group's right piece (M-GRP-08): the pattern whole, in one piece as it was, IN at most one period
    before its own edge, OUT = IN + P."""
    bad = []
    o = find_obj(g)
    if o is None:
        return ["%s: %s missing" % (label, g[:8])]
    a, b = o.get("loopRangeStart"), o.get("loopRangeEnd")
    if a is None or not -P < a <= EPS or abs(b - a - P) > EPS:
        bad.append("%s: IN/OUT %s/%s, expected IN in ]-%.3f, 0] and OUT one period later" % (label, a, b, P))
    kids = children(o)
    if len(kids) != 1 or abs(kids[0]["duration"] - 4.0) > EPS or abs(kids[0]["startTime"] - o["startTime"] - (a or 0)) > EPS:
        bad.append("%s: the content was cut or moved off its IN: %s" % (label, [(c["startTime"], c["duration"]) for c in kids]))
    return bad


def looping_group(start, P, dur, lane=0):
    """A group holding one clip [start, start + 4] on its lane 0, looping on [0, P], `dur` long."""
    g = group_of([add(lane, start, 4.0)])
    cmd("object.set_duration", id=g, duration=dur)
    cmd("object.set_loop", id=g, enabled=True)
    cmd("object.set_loop_range", id=g, start=0.0, end=P)
    settle()
    return g


def case_zone_over_groups():
    """The reported bug: ⌘G on a zone whose lane holds only GROUPS gave an EMPTY group laid on top."""
    fresh("zone_over_groups")
    ga = group_of([add(0, 0.0, 2.0)])
    gb = group_of([add(0, 2.0, 1.0)])
    cmd("object.move", id=gb, lane=0, start=2.0)
    group_of([add(1, 0.0, 3.0)])
    settle()
    before = signature()
    g = zone_group(0.5, 2.5, [0]); settle()
    bad = check_invariants()
    new = find_obj(g)
    if new is None or not children(new):
        bad.append("the zone's group is EMPTY: %s" % (new and children(new)))
    elif not all(kind_of(c) == "group" for c in children(new)):
        bad.append("the zone's group does not hold the groups' pieces")
    cmd("edit.undo"); settle()
    if signature() != before:
        bad.append("undo does not give the groups back whole")
    return bad + ["after undo: " + b for b in check_invariants()]


def case_zone_over_looping_group(cut_lo, cut_hi, tag):
    def run_case():
        """A zone over a LOOPING group: the zone's piece and the piece after it keep the whole
        pattern in its order, and an undo gives the group back."""
        fresh(tag)
        P = 1.0
        lg = looping_group(0.0, P, 10.0)
        before = signature()
        g = zone_group(cut_lo, cut_hi, [0]); settle()
        bad = check_invariants()
        kids = children(find_obj(g) or {})
        if len(kids) != 1:
            bad.append("the zone's group holds %d pieces, expected 1" % len(kids))
        else:
            bad += check_ordered(kids[0]["id"], P, "zone piece")
        after = [o for o in model() if o["id"] not in (g, lg) and kind_of(o) == "group"
                 and abs(o["startTime"] - cut_hi) < EPS]
        if len(after) != 1:
            bad.append("no piece after the zone")
        else:
            bad += check_ordered(after[0]["id"], P, "piece after the zone")
        left = find_obj(lg)
        if left is None or abs(end_of(left) - cut_lo) > EPS or abs(left.get("loopRangeStart", 0)) > EPS:
            bad.append("the piece before the zone changed: %s" % left)
        cmd("edit.undo"); settle()
        if signature() != before:
            bad.append("undo does not give the looping group back whole")
        return bad + ["after undo: " + b for b in check_invariants()]
    return run_case


def case_nested_looping_group_cut():
    """A LOOPING group inside a group, cut with the scissors through its parent: its order kept too."""
    fresh("nested_looping_cut")
    P = 1.0
    inner = looping_group(0.0, P, 6.0)
    outer = group_of([inner])
    settle()
    before = signature()
    cmd("object.split_at", ids=[outer], seconds=2.3); settle()
    bad = check_invariants()
    right = [o for o in model() if o["id"] != outer and abs(o["startTime"] - 2.3) < EPS]
    if len(right) != 1 or len(children(right[0])) != 1:
        bad.append("no right half of the outer group holding the inner one: %s" % right)
    else:
        bad += check_ordered(children(right[0])[0]["id"], P, "inner right half")
    cmd("edit.undo"); settle()
    if signature() != before:
        bad.append("undo does not give the nested group back whole")
    return bad


def case_empty_zone():
    """An EMPTY zone still makes an (empty) group — wanted; but never over an infinite bus."""
    fresh("empty_zone")
    add(0, 0.0, 1.0)
    settle()
    g = zone_group(3.0, 4.0, [0]); settle()
    bad = check_invariants()
    if find_obj(g) is None:
        bad.append("an empty zone gave no group")
    bus = group_of([add(3, 0.0, 1.0)])
    lane = cmd("object.set_infinite", id=bus, on=True).get("lane")
    settle()
    row = [e for e in entries() if e["id"] == bus][0]["display_lane"]
    n = len(list(walk(model())))
    cmd("timesel.set", start=5.0, end=6.0, lanes=[row])
    try:
        cmd("timesel.group")
        bad.append("an empty group was laid over the infinite bus (lane %s)" % lane)
    except ObjekatError:
        pass
    if len(list(walk(model()))) != n:
        bad.append("the refusal changed the project")
    return bad + check_invariants()


def case_delete_looping_head(cut_hi, fade_in, tag):
    def run_case():
        """A zone deleting the HEAD of a LOOPING group: the survivor is rotated onto its new edge
        (IN = 0, its first repeat inside its window), keeps the fade-in the deletion owes it, and an
        undo gives the group back."""
        fresh(tag)
        P = 1.0
        lg = looping_group(0.0, P, 10.0)
        if fade_in:
            cmd("object.set_fade", id=lg, **{"in": fade_in}); settle()
        before = signature()
        cmd("timesel.set", start=0.0, end=cut_hi, lanes=[0])
        cmd("timesel.delete"); settle()
        bad = check_invariants()
        left = [o for o in model() if kind_of(o) == "group"]
        if len(left) != 1 or abs(left[0]["startTime"] - cut_hi) > EPS or abs(end_of(left[0]) - 10.0) > EPS:
            bad.append("expected ONE group [%.2f, 10]: %s" % (cut_hi, [(o["startTime"], end_of(o)) for o in left]))
        else:
            bad += check_ordered(left[0]["id"], P, "survivor")
            want = max(0.0, fade_in - cut_hi)
            if abs(left[0].get("fadeIn", 0.0) - want) > EPS:
                bad.append("fade-in %.3f, expected %.3f" % (left[0].get("fadeIn", 0.0), want))
        cmd("edit.undo"); settle()
        if signature() != before:
            bad.append("undo does not give the looping group back whole")
        return bad + ["after undo: " + b for b in check_invariants()]
    return run_case


CASES = [
    ("zone_over_groups", case_zone_over_groups, None),
    ("zone_over_looping_mid", case_zone_over_looping_group(2.3, 5.6, "zone_loop_mid"), None),
    ("zone_over_looping_boundary", case_zone_over_looping_group(3.0, 5.0, "zone_loop_boundary"), None),
    ("nested_looping_cut", case_nested_looping_group_cut, None),
    ("empty_zone", case_empty_zone, None),
    ("delete_looping_head_mid", case_delete_looping_head(2.3, 0.0, "del_head_mid"), None),
    ("delete_looping_head_boundary", case_delete_looping_head(3.0, 0.0, "del_head_boundary"), None),
    ("delete_looping_head_fade", case_delete_looping_head(0.4, 1.5, "del_head_fade"), None),
    ("alt_copy_group_root", case_alt_copy_group_root, None),
    ("mirror_overwritten", case_mirror_overwritten, None),
    ("mirror_moved", case_mirror_moved, None),
    ("drop_over_open_stage", case_drop_over_open_stage, None),
    ("insert_lane_then_cancel", case_insert_lane_then_cancel, None),
    ("insert_lane_then_commit_undo", case_insert_lane_then_commit_undo, None),
    ("sibling_groups_shared_rows", case_sibling_groups_shared_rows, None),
]


def run_cases(only=None):
    """Returns the number of failing cases. A case tagged with a pending question (Q…) is reported
    as XFAIL until the behaviour is decided, and does not count."""
    failed = 0
    for name, fn, pending in CASES:
        if only and name != only:
            continue
        try:
            bad = fn()
        except ObjekatError as e:
            bad = ["refused: %s" % e]
        if not bad:
            print("case  ok     %s%s" % (name, "  (pending %s: it passes)" % pending if pending else ""))
            continue
        if pending:
            print("case  XFAIL  %s  (decision %s pending)" % (name, pending))
        else:
            failed += 1
            print("case  FAIL   %s" % name)
        for b in bad[:6]:
            print("        " + b)
    return failed


def dump_tree():
    ents = {e["id"]: e for e in entries()}
    def w(items, d=0):
        for o in items:
            e = ents.get(o["id"])
            print("      %s%s %-5s lane=%-2d [%.2f,%.2f]%s%s row=%s" % (
                "  " * d, o["id"][:4], kind_of(o), o["lane"], o["startTime"], end_of(o),
                " def" if o.get("definitionID") else "",
                (" open" if o["kind"].get("isExpanded") else " fold") if kind_of(o) == "group" else "",
                e["display_lane"] if e else "-"))
            w(children(o), d + 1)
    w(model())
    print("      session:", cmd("consolidate.state").get("placement"))


def main():
    lo, hi = (OPTS.get("seeds", "1-20") + "-").split("-")[:2]
    lo = int(lo); hi = int(hi or lo)
    steps = int(OPTS.get("steps", "25"))
    failures = run_cases(OPTS.get("case"))
    if "case" in OPTS or "cases-only" in OPTS:
        sys.exit(1 if failures else 0)
    for seed in range(lo, hi + 1):
        out = fuzz(seed, steps)
        if out is None:
            print("seed %3d  ok" % seed)
            continue
        failures += 1
        trace, bad, ids = out
        print("seed %3d  FAIL after %d steps   (%s)" % (seed, len(trace),
              ", ".join("%s=%s" % (k, v[:8]) for k, v in ids.items())))
        for name, p, status, res in trace:
            print("    %-26s %s  %s %s" % (name, json.dumps(p), status, json.dumps(res)[:200]))
        for b in bad[:12]:
            print("    !! " + b)
        if "tree" in OPTS:
            dump_tree()
    print("\n%d seed(s) failed" % failures)
    if "keep" not in OPTS:
        shutil.rmtree(ROOT, ignore_errors=True)
    sys.exit(1 if failures else 0)


if __name__ == "__main__":
    main()
