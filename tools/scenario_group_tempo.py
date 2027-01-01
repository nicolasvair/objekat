#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""A group's own tempo (spec docs/spec/modele/tempo.md, M-TMP-09, M-TMP-12 to 18).

  N  given (nothing moves), set (its content follows), removed (in bars, in seconds), one undo each, saved; the project's
     tempo moves it in one piece
  C  carried: moved, copied, pasted, into another tab, head trimmed, cut, a zone of it, dissolved, joined; infinite refused
  T  time inserted, deleted, duplicated inside it: its map follows when all of its rows are taken
  K  consolidated: opened elsewhere it keeps its map, deconsolidated too, a lone clip is counted again
  S  sound: the export of a group at 90 in a project on a ramp, before and after a dissolution and a consolidation

    ./scenario_group_tempo.py /path/to/objekat.app [N C …]

Exit: 0 if every assertion passes, 1 otherwise, 2 on bad usage.
"""
import os, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import scenario_tempo_map as M
from scenario_tempo_map import Map, RAMP, JUMP, check, near

def group(a, start=2.0, beats=(0, 1, 2, 3), length=2.0, lane=0):
    i = a.midi(start, start + length, beats, lane=lane); g = a("group.create", ids=[i])["id"]; a("group.expand", id=g, expanded=True)
    return g, i
def heard(a, g):
    """The instants of the notes of the group, as its map lays them."""
    if not kids(a, g): a("group.expand", id=g, expanded=True)
    f = a("group.tempo", id=g); m = Map(*[(p["at"], p["bpm"]) for p in f["points"]]); o = f["origin"]; out = []
    for k in a.objs().values():
        if k["parent"] == g: out += [round(o + m.time(m.beat(k["start"] - o) + b), 4) for b in a.beats(k["id"])]
    return sorted(out)
def bpms(a, g, times): return [round(x["bpm"], 3) for x in a("group.tempo", id=g, times=times)["times"]]
def give(a, g, *points):
    r = a("group.set_own_tempo", id=g, on=True)
    return a("group.set_tempo_map", id=g, points=[{"at": q, "bpm": b} for q, b in points]) if points else r
def new(a, before): return [i for i in a.objs() if i not in before]
def kids(a, g): return [o["id"] for o in a.objs().values() if o["parent"] == g]

def N(a):
    a.new(RAMP); g, i = group(a); was = a.at(g), a.at(i), heard(a, g), a.beats(i)
    r = give(a, g)
    check("N given: nothing moves, the map told from its start (M-TMP-13)", r["own"] and near(r["origin"], 2) and near(heard(a, g), was[2]) and near(a.beats(i), was[3], 1e-6) and (a.at(g), a.at(i)) == was[:2], r)
    check("N given: the same tempo at the same instants", near(bpms(a, g, [3, 4, 9]), [RAMP_bpm(t) for t in (3, 4, 9)]), bpms(a, g, [3, 4, 9]))
    a("edit.undo"); check("N one step", not a("group.tempo", id=g)["own"])
    a.new(); g, i = group(a); n = a.tone(5, 1); give(a, g, (0, 60))
    check("N set: twice as slow, start kept, content and window follow", near(a.at(g), (2, 4)) and near(heard(a, g), [2, 3, 4, 5]), (a.at(g), heard(a, g)))
    a("edit.undo"); check("N undone: as before", near(a.at(g), (2, 2)) and a("group.tempo", id=g)["points"][0]["bpm"] == 120, a.at(g))
    a("edit.redo"); path = os.path.join(M.WORK, "g.json"); a("project.save_as", path=path); a("project.new"); a("project.open", path=path)
    check("N saved and reopened", near(heard(a, g), [2, 3, 4, 5]) and a("group.tempo", id=g)["own"], a("group.tempo", id=g))
    a("project.set_grid_mode", mode="bpm"); a("project.set_tempo", bpm=60)
    check("N the project twice as slow: it starts later, in one piece (M-TMP-09)", near(a.at(g), (4, 4)) and near(heard(a, g), [4, 5, 6, 7]), (a.at(g), heard(a, g))); a("edit.undo")
    a("group.set_own_tempo", id=g, on=False)
    check("N removed, in bars: laid by the map above (M-TMP-14)", near(a.at(g), (2, 2)) and near(heard(a, g), [2, 2.5, 3, 3.5]), (a.at(g), heard(a, g))); a("edit.undo")
    a("project.set_grid_mode", mode="time"); a("group.set_own_tempo", id=g, on=False)
    check("N removed, in seconds: nothing moves", near(a.at(g), (2, 4)) and near(heard(a, g), [2, 3, 4, 5]) and near(a.beats(kids(a, g)[0]), [0, 2, 4, 6], 1e-5), (a.at(g), heard(a, g))); a("edit.undo")
    a("group.set_tempo_map", id=g, points=[{"at": 0, "bpm": 120}]); check("N set, in seconds: nothing moves, the notes counted again", near(heard(a, g), [2, 3, 4, 5]) and near(a.beats(kids(a, g)[0]), [0, 2, 4, 6], 1e-5))
    a.new(); g, i = group(a); h = a("group.create", ids=[g])["id"]; a("group.expand", id=h, expanded=True); give(a, h, (0, 60))
    check("N a group inside follows the nearest above (M-TMP-01)", not a("group.tempo", id=g)["own"] and near(heard(a, g), [2, 3, 4, 5]), a("group.tempo", id=g))
def B(a):
    """Its « Tempo » row (I-TMP-06, I-TMP-07), by the gestures of its hand."""
    a.new(); g, i = group(a); give(a, g); pts = lambda: [(p["at"], p["bpm"]) for p in a("group.tempo", id=g)["points"]]
    a("debug.tempo_drag", group=g, **{"from": [1, 120], "to": [1, 60]})
    check("B its line dragged: its content follows, the project's tempo does not", pts() == [(0, 60)] and near(heard(a, g), [2, 3, 4, 5]) and a("project.tempo_map")["points"][0]["bpm"] == 120, (pts(), heard(a, g)))
    a("edit.undo"); check("B one step", pts() == [(0, 120)] and near(heard(a, g), [2, 2.5, 3, 3.5]), (pts(), heard(a, g)))
    depth = lambda: a("perf.census")["undo_depth"]; d = depth(); r = a("debug.tempo_scrub", group=g, travel=[-8, -100, -480])
    check("B its figure dragged like the transport's (I-TMP-06): whole numbers, one step, its content follows", r["tempo"] == 60 and depth() == d + 1 and near(heard(a, g), [2, 3, 4, 5]) and a("project.tempo_map")["points"][0]["bpm"] == 120, (r, depth() - d, heard(a, g)))
    a("edit.undo"); r = a("debug.tempo_scrub", group=g, travel=[8, 16], shift=True); check("B with shift, tenths", r["tempo"] == 120.2, r); a("edit.undo")
    d = depth(); a("debug.tempo_scrub", group=g, travel=[2, 0]); check("B nothing changed, no step", depth() == d and pts() == [(0, 120)], depth() - d)
    rows = lambda: [(r["group"] == g, r["to"] >= r["from"], r["bpm"], set(r["snap_bpm"])) for r in a("debug.tempo_band")["grid_rows"]]
    a("automation.open", id=g, open=True); a("debug.tempo_drag", group=g, **{"from": [1, 120], "to": [1, 90]})
    check("B automation open: its rows show its bars, and snap to them, as its tempo is set (I-TMP-09, I-TMP-10)", rows() == [(True, True, 90, {90})], rows())
    a("edit.undo"); a("automation.open", id=g, open=False); check("B closed: its children's rows do", rows() == [(True, True, 120, {120})], rows())
    r = a("project.set_tempo_passage", group=g, **{"from": 0, "to": 2, "bpm": 60, "numerator": 3, "denominator": 4})
    check("B a passage of the group", near(heard(a, g), [2, 3, 4, 4.5]) and r["signatures"][0]["numerator"] == 3, (r, heard(a, g)))
    a("debug.tempo_band", group=g, pick=[0], act="delete"); check("B delete takes a point of the group", len(pts()) < len(r["points"]) and g in a.objs(), pts())

def RAMP_bpm(t):      # straight in time from 120 to 60 over 16/3 s
    return max(60, 120 - 60 * t / (16 / 3))

def C(a):
    def fresh(mode="bpm"):
        a.new(JUMP, mode); g, i = group(a); give(a, g, (0, 60), (2, 60), (2, 120)); return g, i      # 2, 3, 4, 4.5
    N0 = [2, 3, 4, 4.5]; at = lambda d: [t + d for t in N0]
    for mode in ("bpm", "time"):
        L = "C %s: " % mode; g, i = fresh(mode)
        if mode == "time": a("project.set_grid_mode", mode="bpm"); a("group.set_tempo_map", id=g, points=[{"at": 0, "bpm": 60}, {"at": 2, "bpm": 60}, {"at": 2, "bpm": 120}]); a("project.set_grid_mode", mode="time")
        base = heard(a, g); at = lambda d: [t + d for t in base]; dur = a.at(g)[1]
        a("object.move", id=g, start=12.0); check(L + "moved, its map goes with it", near(heard(a, g), at(10)) and near(a.at(g), (12, dur)), (heard(a, g), at(10))); a("edit.undo")
        b = set(a.objs()); a("debug.move_drop", id=g, dl=0, dt=10.0, alt=True); c = [o for o in new(a, b) if a.objs()[o]["kind"] == "group"][0]
        a("group.expand", id=c, expanded=True) if not kids(a, c) else None
        check(L + "copied", near(heard(a, c), at(10)) and near(heard(a, g), base), heard(a, c)); a("edit.undo")
        r = a("object.split_at", ids=[g], seconds=3.5)["ids"]; r = [x for x in r if x != g][0]; a("group.expand", id=r, expanded=True) if not kids(a, r) else None
        inr = [t for t in heard(a, r) if t >= 3.5]
        check(L + "cut: both pieces have it", near(inr, [t for t in base if t >= 3.5]) and a("group.tempo", id=r)["own"] and near(bpms(a, r, [3.9, 4.2]), bpms(a, g, [3.9, 4.2])), (heard(a, r), base)); a("edit.undo")
        a("object.trim", id=g, start=3.0, duration=dur - 1); check(L + "head trimmed: bar 1 stays where it was (M-TMP-15)", near(a("group.tempo", id=g)["origin"], 2) and near(heard(a, g), base), (a("group.tempo", id=g), heard(a, g))); a("edit.undo")
        a("group.disband", id=g); o = a.objs(); frame = JUMP
        t = sorted(k["start"] + frame.time(frame.beat(k["start"]) + b) - k["start"] for k in o.values() for b in a.beats(k["id"]))
        check(L + "dissolved: nothing moves (M-TMP-16)", near(t, base), (t, base)); a("edit.undo")
    g, i = fresh(); h, j = group(a, start=a.at(g)[0] + a.at(g)[1], beats=(0, 1)); b = heard(a, g) + heard(a, h)
    a("group.heal", ids=[g, h]); check("C joined: the map of the left one, nothing moves", near(heard(a, g), b) and a("group.tempo", id=g)["own"], (heard(a, g), b)); a("edit.undo")
    g, i = fresh(); a("timesel.set", start=2, end=3.5, lanes=[0]); a("timesel.copy"); a("timesel.clear"); a("transport.seek", seconds=12.0); b = set(a.objs()); a("clipboard.paste")
    c = [o for o in new(a, b) if a.objs()[o]["kind"] == "group"][0]; a("group.expand", id=c, expanded=True) if not kids(a, c) else None
    check("C a zone of it: the piece has the map", near([t for t in heard(a, c) if t < 13.5], [12, 13]) and near(bpms(a, c, [12.5, 14.2]), [60, 120]), (heard(a, c), bpms(a, c, [12.5, 14.2])))
    e = a.refused("object.set_infinite", id=g, on=True); check("C no infinite with its own tempo (M-TMP-17)", e and "tempo" in e, e)
    a.new(); g, i = group(a); a("object.set_infinite", id=g, on=True); e = a.refused("group.set_own_tempo", id=g, on=True); check("C and no tempo for an infinite", e and "infinite" in e, e)
    g, i = fresh(); a("selection.set", ids=[g]); a("clipboard.copy"); a("tab.new"); a("project.set_grid_mode", mode="bpm"); a("project.set_tempo", bpm=200); a("transport.seek", seconds=5.0); a("clipboard.paste")
    c = [o["id"] for o in a.objs().values() if o["kind"] == "group"][0]; a("group.expand", id=c, expanded=True) if not kids(a, c) else None
    check("C pasted into another project: it keeps its tempo", near(heard(a, c), [5, 6, 7, 7.5]), heard(a, c))

def G(a):
    a.new(); g, i = group(a, start=2.3); a("project.set_grid_mode", mode="bpm"); give(a, g, (0, 90)); n = a.tone(20, 1, lane=4)
    snap = lambda t, **k: a("debug.snap_time", time=t, zoom=40, **k); row = a.objs()[i]["display_lane"]
    beat = 60 / 90
    check("G the magnet: the group's own bars for its content (I-TMP-10)", near(snap(3.7, object=i)["time"], 2.3 + 2 * beat) and near(snap(3.7, lane=row)["time"], 2.3 + 2 * beat), snap(3.7, object=i))
    check("G the project's for the group itself, and elsewhere", near([snap(3.7, object=g)["time"], snap(3.7, lane=4)["time"], snap(3.7)["time"]], [3.5, 3.5, 3.5]) or near(snap(3.7, object=g)["time"], 4), [snap(3.7, object=g), snap(3.7)])
    a("project.set_tempo_map", points=[{"at": 0, "bpm": 120}, {"at": 8, "bpm": 120}, {"at": 8, "bpm": 60}], signatures=[{"at": 0, "numerator": 4, "denominator": 4}, {"at": 10, "numerator": 3, "denominator": 4}])
    z = lambda t: a("debug.snap_time", time=t, zoom=10)
    check("G the project's bars stand on its map: one cut short by 3/4 (M-TMP-05)", near([z(3.4)["lower"], z(3.4)["upper"]], [2, 4]) and near([z(5)["lower"], z(5)["upper"]], [4, 6]) and near([z(6.5)["lower"], z(6.5)["upper"]], [6, 9]), [z(3.4), z(5), z(6.5)])
    a("project.set_grid_mode", mode="time"); check("G in seconds: the same steps everywhere", near(snap(3.7, object=i)["time"], snap(3.7)["time"]))

def T(a):
    def fresh():
        a.new(); i = a.midi(2, 3, [0, 1]); j = a.midi(4, 5, [0, 1]); g = a("group.create", ids=[i, j])["id"]; a("group.expand", id=g, expanded=True)
        a("project.set_grid_mode", mode="time"); a("group.set_own_tempo", id=g, on=True); a("group.set_tempo_map", id=g, points=[{"at": 0, "bpm": 120}, {"at": 4, "bpm": 120}, {"at": 4, "bpm": 60}]); a("project.set_grid_mode", mode="bpm")
        return g, i, j                       # 120 until 4 s, then 60
    pts = lambda g: [(p["at"], p["bpm"]) for p in a("group.tempo", id=g)["points"]]
    row = lambda i: a.objs()[i]["display_lane"]
    g, i, j = fresh(); was = heard(a, g); a("timesel.set", start=3.5, end=4.0, lanes=[row(i)]); a("timesel.insert_time")
    check("T inserted on all of its rows: the map follows", pts(g) == [(0, 120), (5, 120), (5, 60)] and near(heard(a, g), was[:2] + [t + .5 for t in was[2:]]), (pts(g), heard(a, g), was))
    a("edit.undo"); check("T undone", pts(g) == [(0, 120), (4, 120), (4, 60)] and near(heard(a, g), was), pts(g))
    a("timesel.set", start=3.0, end=3.5, lanes=[row(i)]); a("timesel.ripple_delete")
    check("T deleted: what follows keeps its tempo", pts(g) == [(0, 120), (3, 120), (3, 60)] and near(heard(a, g), was[:2] + [t - .5 for t in was[2:]]), (pts(g), heard(a, g))); a("edit.undo")
    a("timesel.set", start=3.5, end=4.5, lanes=[row(i)]); a("timesel.duplicate_time")
    check("T duplicated: the tempi of the zone too", near(bpms(a, g, [3.7, 4.3, 4.7, 5.3, 6]), [120, 60, 120, 60, 60]), (bpms(a, g, [3.7, 4.3, 4.7, 5.3, 6]), pts(g)))
    g, i, j = fresh(); a("timesel.set", start=1, end=1.5, from_ruler=True); a("timesel.insert_time")
    check("T opened before it from the ruler: it slides in one piece", pts(g) == [(0, 120), (4, 120), (4, 60)] and near(heard(a, g), [t + .5 for t in was]), (pts(g), heard(a, g)))

def K(a):
    a.new(JUMP); os.makedirs(os.path.join(M.WORK, "k"), exist_ok=True)
    g, i = group(a, beats=(0, 1, 2)); a("project.save_as", path=os.path.join(M.WORK, "k", "k.json"))
    r = a("consolidate.make", id=g); a("job.wait", id=r["job_id"], timeout_ms=60000) if "job_id" in r else a("app.wait_idle", timeout_ms=60000)
    a("object.move", id=g, start=12.0); a("consolidate.unmake", placement=g); a("group.expand", id=g, expanded=True) if not kids(a, g) else None
    f = a("group.tempo", id=g); k = kids(a, g)
    check("K a group taken out where the tempo differs: it keeps its map, same sound (M-TMP-18)", f["own"] and near(heard(a, g), [12, 12.5, 13]), (f, heard(a, g), k))
    a.new(JUMP); g, i = group(a, beats=(0, 1, 2)); a("project.save_as", path=os.path.join(M.WORK, "k", "k2.json"))
    r = a("consolidate.make", id=g); a("job.wait", id=r["job_id"], timeout_ms=60000) if "job_id" in r else a("app.wait_idle", timeout_ms=60000)
    a("object.move", id=g, start=4.0); a("consolidate.unmake", placement=g); check("K where the tempo is the same: no tempo of its own", not a("group.tempo", id=g)["own"])
    a.new(JUMP); i = a.midi(2, 4, [0, 1, 2]); a("project.save_as", path=os.path.join(M.WORK, "k", "k3.json"))
    r = a("consolidate.make", id=i); a("job.wait", id=r["job_id"], timeout_ms=60000) if "job_id" in r else a("app.wait_idle", timeout_ms=60000)
    a("object.move", id=i, start=12.0); a("consolidate.edit_begin", placement=i)
    st = a("group.tempo", id=i); check("K opened elsewhere: the map it was rendered with", near(bpms(a, i, [12.5]), [120]) and near(heard(a, i), [12, 12.5, 13]), (st, heard(a, i)))
    c = kids(a, i)[0]; a("midi.add_note", id=c, pitch=70, start_beat=3, length_beats=.25, velocity=100)
    a("job.wait", id=a("consolidate.edit_commit", mode="propagate")["job_id"], timeout_ms=60000); a("object.move", id=i, start=2.0); a("consolidate.edit_begin", placement=i)
    check("K edited there, closed, opened back where it came from: the same instants", near(heard(a, i), [2, 2.5, 3, 3.5]), heard(a, i)); a("consolidate.edit_cancel"); a("object.move", id=i, start=12.0)
    a("consolidate.unmake", placement=i); a("group.expand", id=i, expanded=True) if not kids(a, i) else None
    check("K a lone clip taken out: counted again, no tempo of its own", not a("group.tempo", id=i)["own"] and near(a.beats(kids(a, i)[0]), [0, .5, 1, 1.5], 1e-5), (a("group.tempo", id=i), a.beats(kids(a, i)[0])))

def S(a):
    dls = next(p for p in a("plugin.list_available", instruments_only=True)["plugins"] if p["name"] == "DLSMusicDevice")
    a.inst = {"identifier": dls["identifier"], "format": dls["format"]}
    a.new(RAMP); i = a.midi(1, 2, []); [a("midi.add_note", id=i, pitch=60, start_beat=b, length_beats=.25, velocity=127) for b in range(4)]
    g = a("group.create", ids=[i])["id"]; a("object.trim", id=g, start=1.0, duration=4.0); a("group.expand", id=g, expanded=True); a("object.trim", id=i, start=1.0, duration=4.0)
    a("project.set_grid_mode", mode="time"); a("group.set_own_tempo", id=g, on=True); a("project.set_grid_mode", mode="bpm")
    a("group.set_tempo_map", id=g, points=[{"at": 0, "bpm": 90}]); want = [1 + k * 60 / 90 for k in range(4)]
    def same(label):
        got = M.onsets(a, 6); lag = got[0] - want[0] if got else 0
        check(label, near([x - lag for x in got], want, .012) and 0 <= lag < .06, (want, got))
    same("S a group at 90 in a project on a ramp: a note every 0.667 s")
    a("group.disband", id=g); same("S the same once dissolved"); a("edit.undo")
    os.makedirs(os.path.join(M.WORK, "s"), exist_ok=True); a("project.save_as", path=os.path.join(M.WORK, "s", "s.json"))
    r = a("consolidate.make", id=g); a("job.wait", id=r["job_id"], timeout_ms=60000) if "job_id" in r else a("app.wait_idle", timeout_ms=60000)
    same("S the same once consolidated")

if __name__ == "__main__":
    M.PARTS.clear(); M.PARTS.update({"B": B, "N": N, "C": C, "G": G, "T": T, "K": K, "S": S})
    with M.ThreadPoolExecutor(4) as ex: list(ex.map(M.run, sys.argv[2:] or list(M.PARTS)))
    M.shutil.rmtree(M.WORK, ignore_errors=True)
    print("\n%d checks, %d failed" % (M.TOTAL[0], len(M.FAILS))); sys.exit(1 if M.FAILS else 0)
