#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Control mappings, INCREMENT 3b of docs/plan_midi_mapping.md (2.17, section 8): what a CUT does to the mappings aimed at
the object it cuts. A plain division asks Left / Right / Both / Remove (headless: the question is journalled and the
session's policy answers); a cut that keeps one side asks nothing and the mappings follow the survivor; the effect is in
the undo; the router's memory about a re-aimed mapping is forgotten.

  A  headless, no policy: nothing is shown, the question is in `app.dialogs` (kind mapping_cut), the answer is `left`
  B  `mapping_on_cut: right` — the mappings move to the right piece; the controller drives the right piece at once
  C  `both` — an independent copy aims at the right piece; the two live their own life; options carried over
  D  `remove` — the mappings go; ⌘Z brings them back at their places, ⇧⌘Z removes them again
  E  ⌘Z / ⇧⌘Z of `right` and `both`; a mapping the hand removes or adds afterwards is a step of its own (M-CTL-01)
  F  a cut that keeps ONE side asks nothing: the mappings follow the survivor (`keep: right` moves them, `left` does not)
  G  several objects, ONE question: one journal entry naming both objects, one answer for both
  H  the zone deletions — `timesel.delete`, `timesel.cut`, `timesel.ripple_delete` — ask for the objects the hole cuts in
     two, and ONLY for those (a crop asks nothing and moves nothing); `object.ripple_cut` / `object.ripple_delete` act on
     the grabbed lanes, nothing there straddles the hole: nothing asked
  I  the session's policy (`mapping.set_cut_policy`) and the command's `mapping_on_cut` which wins over it; refusals
  J  a plugin parameter follows the plugin of its piece (the right piece's plugin is a clone under a new id)
  K  a `batch` and a `singleUndoStep`-style run: ONE undo takes the whole thing back, mappings included
  L  runtime coherence: the `synced` flag of a re-aimed mapping is forgotten, the knob's position is not
  M  the objects are not rebuilt by the undo that gives the mappings back (patched / intact, nothing recreated)
  N  a re-aimed mapping is saved and reopened as it is

    ./scenario_mapping_cut.py /path/to/objekat.app

Headless only (`--virtual-audio --virtual-midi`), never a window. Exit: 0 if every assertion passes, 1 otherwise, 2 on bad usage.
"""
import os, tempfile
from mapping_scenario_common import *

BIN = usage(__doc__)
D = 0.4   # bip.wav


def fresh(c):
    c.send("project.new")
    c.send("input.enable")
    c.send("app.dialogs", {"clear": True})
    c.send("mapping.set_cut_policy", {"policy": "ask"})
    seek(c, 0.1)


def maps(c):
    return {m["id"]: m for m in c.send("mapping.list")["mappings"]}


def aims(c, mid):
    """The object a mapping is aimed at (None for a mapping that is gone)."""
    m = maps(c).get(mid)
    return m["target"].get("object_id") if m else None


def dialogs(c, clear=False):
    return c.send("app.dialogs", {"clear": clear})["dialogs"]


def mapping_dialogs(c):
    return [d for d in dialogs(c) if d.get("kind") == "mapping_cut"]


def split(c, ids, t, **kw):
    r = c.send("object.split_at", dict({"ids": ids, "seconds": t}, **kw))
    return r


def other(pieces, a):
    return [i for i in pieces["ids"] if i != a][0]


def leaves(c, host):
    """The ids of the plugin LEAVES of a host (the FX blocks the engine wraps them in are walked through)."""
    out = []

    def walk(ps):
        for x in ps:
            if x.get("plugins"):
                walk(x["plugins"])
            else:
                out.append(x["id"])
    walk(c.send("plugin.list", {"host": host})["plugins"])
    return out


def trio(c, a):
    """A volume, a pan and a mute mapping on `a`. Answers their ids (volume, pan, mute)."""
    dev = device(c)
    v = add(c, src_cc(dev, 20), t_param(a, "volume"), takeover="jump")
    p = add(c, src_cc(dev, 21), t_param(a, "pan"), takeover="jump", invert=True, min=-0.5, max=0.5)
    m = add(c, src_note(dev, 60), t_mute(a))
    return v, p, m


def body(c):
    dev = device(c)

    # ── A ---------------------------------------------------------------------------------------------------
    section("A  headless, no policy: the question is journalled, `left` answers")
    fresh(c)
    a = add_clip(c, lane=0, start=0)
    v, p, m = trio(c, a)
    before = c.send("mapping.list")["mappings"]
    r = split(c, [a], 0.2)
    b = other(r, a)
    check("the object was cut in two", b != a and len(r["ids"]) == 2, r)
    check("no mapping moved (the left piece keeps the id)", [aims(c, x) for x in (v, p, m)] == [a, a, a])
    check("the list is exactly what it was", c.send("mapping.list")["mappings"] == before)
    q = mapping_dialogs(c)
    check("ONE question in the journal, kind mapping_cut", len(q) == 1, dialogs(c))
    check("... answered `left`, naming the object and the three mappings",
          q and q[0]["answer"] == "left" and q[0]["objects"] == [a] and sorted(q[0]["mappings"]) == sorted([v, p, m]), q)
    check("the command says what was done", r["mapping_cut_choice"] == "left" and r["mapping_retargeted"] == []
          and r["mapping_added"] == [] and r["mapping_removed"] == [], r)
    check("the policy reads `ask`", c.send("mapping.cut_policy")["policy"] == "ask")
    check("an object nobody maps asks nothing", (lambda x: (split(c, [x], 0.2), len(mapping_dialogs(c)))[1])(add_clip(c, lane=3)) == 1)

    # ── B ---------------------------------------------------------------------------------------------------
    section("B  right: the mappings move to the new piece")
    fresh(c)
    a = add_clip(c, lane=0, start=0)
    v, p, m = trio(c, a)
    c.send("object.set_gain", {"ids": [a], "db": -12})
    reset(c)
    cc(c, dev, 20, 0.5); cc(c, dev, 20, 0.6)
    check("setup: the volume mapping had synced", mstate(c, v)["synced"] is True, mstate(c, v))
    r = split(c, [a], 0.2, mapping_on_cut="right")
    b = other(r, a)
    check("the three mappings aim at the right piece", [aims(c, x) for x in (v, p, m)] == [b, b, b], maps(c))
    check("the answer lists them", sorted(r["mapping_retargeted"]) == sorted([v, p, m]) and r["mapping_cut_choice"] == "right", r)
    check("their targets are found", all(mstate(c, x)["target_found"] for x in (v, p, m)))
    check("the pan mapping kept its options", (lambda q: q["invert"] is True and near(q["min"], -0.5, 0.01) and near(q["max"], 0.5, 0.01)
                                               and q["takeover"] == "jump")(maps(c)[p]))
    check("nothing is journalled as an unanswered question when the command answers", len(mapping_dialogs(c)) == 0, dialogs(c))
    seek(c, 0.3)
    o = cc(c, dev, 20, 0.9)
    check("the controller drives the RIGHT piece at once (the knob's position is known)",
          (outcome_for(o, v) or {}).get("ran") is True and volume(c, b) > volume(c, a) + 20, (o, volume(c, a), volume(c, b)))
    seek(c, 0.1)
    va = volume(c, a)
    o = cc(c, dev, 20, 0.2)
    check("with the head on the left piece the mapping is inactive: the left piece is left alone",
          (outcome_for(o, v) or {}).get("ran") is not True and near(volume(c, a), va, 0.01), (o, va, volume(c, a)))

    # ── C ---------------------------------------------------------------------------------------------------
    section("C  both: an independent copy aims at the right piece")
    fresh(c)
    a = add_clip(c, lane=0, start=0)
    v, p, m = trio(c, a)
    r = split(c, [a], 0.2, mapping_on_cut="both")
    b = other(r, a)
    check("the originals stay on the left piece", [aims(c, x) for x in (v, p, m)] == [a, a, a])
    added = r["mapping_added"]
    check("three copies, new ids", len(added) == 3 and not set(added) & {v, p, m}, r)
    check("the copies aim at the right piece", all(aims(c, x) == b for x in added), maps(c))
    check("six mappings in all", c.send("mapping.list")["count"] == 6)
    lst = [m_["id"] for m_ in c.send("mapping.list")["mappings"]]
    check("a copy sits right after its original", all(lst.index(added[i]) == lst.index(o_) + 1 for i, o_ in enumerate((v, p, m))), lst)
    cp = maps(c)[added[1]]
    check("a copy carries the options of its original", cp["invert"] is True and cp["takeover"] == "jump"
          and near(cp["min"], -0.5, 0.01) and near(cp["max"], 0.5, 0.01) and cp["source"] == maps(c)[p]["source"], cp)
    check("a copy has no memory yet (synced null)", mstate(c, added[0])["synced"] is None, mstate(c, added[0]))
    reset(c)
    c.send("object.set_gain", {"ids": [a, b], "db": -12})
    cc(c, dev, 20, 0.5)
    seek(c, 0.3)
    o = cc(c, dev, 20, 0.9)
    check("with the head on the right piece the COPY writes, the original does not",
          (outcome_for(o, added[0]) or {}).get("ran") is True and (outcome_for(o, v) or {}).get("ran") is not True
          and near(volume(c, a), -12, 0.1) and near(volume(c, b), -9.6, 0.3), (o, volume(c, a), volume(c, b)))
    seek(c, 0.1)
    o = cc(c, dev, 20, 0.3)
    check("with the head on the left piece the ORIGINAL writes",
          (outcome_for(o, v) or {}).get("ran") is True and volume(c, a) < -50, (o, volume(c, a)))
    c.send("mapping.update", {"id": added[0], "min": -30})
    check("changing the copy leaves the original alone", maps(c)[v]["min"] is None and maps(c)[added[0]]["min"] is not None)

    # ── D ---------------------------------------------------------------------------------------------------
    section("D  remove: the mappings go, ⌘Z gives them back")
    fresh(c)
    a = add_clip(c, lane=0, start=0)
    a2 = add_clip(c, lane=5, start=0)
    v, p, m = trio(c, a)
    v2 = add(c, src_cc(dev, 30), t_param(a2, "volume"))                 # another object's: not concerned
    before = c.send("mapping.list")["mappings"]
    r = split(c, [a], 0.2, mapping_on_cut="remove")
    check("the three mappings are gone, the other object's stays",
          sorted(r["mapping_removed"]) == sorted([v, p, m]) and [x["id"] for x in c.send("mapping.list")["mappings"]] == [v2], r)
    c.send("edit.undo")
    check("⌘Z gives them all back, at their places, as they were", c.send("mapping.list")["mappings"] == before,
          c.send("mapping.list")["mappings"])
    check("... and the object is whole again", len(c.send("object.list")["objects"]) == 2)
    c.send("edit.redo")
    check("⇧⌘Z removes them again", [x["id"] for x in c.send("mapping.list")["mappings"]] == [v2])
    c.send("edit.undo")
    check("and ⌘Z once more gives them back", c.send("mapping.list")["mappings"] == before)

    # ── E ---------------------------------------------------------------------------------------------------
    section("E  undo / redo of right and both; what the hand did since is respected")
    fresh(c)
    a = add_clip(c, lane=0, start=0)
    v, p, m = trio(c, a)
    before = c.send("mapping.list")["mappings"]
    r = split(c, [a], 0.2, mapping_on_cut="right")
    b = other(r, a)
    c.send("edit.undo")
    check("right, ⌘Z: the mappings are back on the original", c.send("mapping.list")["mappings"] == before)
    c.send("edit.redo")
    check("right, ⇧⌘Z: they are on the right piece again (same ids)", [aims(c, x) for x in (v, p, m)] == [b, b, b], maps(c))
    c.send("mapping.remove", {"id": p})
    c.send("edit.undo")
    check("a mapping the hand removed since is a step of its own: the first ⌘Z gives it back, on the right piece",
          [aims(c, x) for x in (v, p, m)] == [b, b, b], maps(c))
    c.send("edit.undo")
    check("... the second undoes the cut", c.send("mapping.list")["mappings"] == before, maps(c))
    c.send("edit.redo"); c.send("edit.redo")
    check("... and two ⇧⌘Z cut again, then remove it again", p not in maps(c) and aims(c, v) == b, maps(c))
    c.send("edit.undo"); c.send("edit.undo")
    fresh(c)
    a = add_clip(c, lane=0, start=0)
    v, p, m = trio(c, a)
    before = c.send("mapping.list")["mappings"]
    r = split(c, [a], 0.2, mapping_on_cut="both")
    added = r["mapping_added"]
    mine = add(c, src_cc(dev, 40), t_param(a, "volume"))
    c.send("edit.undo"); c.send("edit.undo")
    check("both, ⌘Z twice: the mapping added since, then the copies, are gone",
          all(x not in maps(c) for x in added) and mine not in maps(c) and v in maps(c) and c.send("mapping.list")["count"] == 3, maps(c))
    c.send("edit.redo"); c.send("edit.redo")
    check("both, ⇧⌘Z twice: the SAME copies come back (same ids), and it", all(x in maps(c) for x in added) and mine in maps(c), maps(c))
    c.send("edit.undo"); c.send("edit.undo"); c.send("edit.undo")                 # the cut, then the project's previous point
    check("two ⌘Z further nothing stays on a piece that no longer exists", all(aims(c, x) in (a, None) for x in added + [v, p, m]), maps(c))

    # ── F ---------------------------------------------------------------------------------------------------
    section("F  a cut that keeps ONE side asks nothing: the mappings follow the survivor")
    fresh(c)
    a = add_clip(c, lane=0, start=0)
    v, p, m = trio(c, a)
    r = split(c, [a], 0.2, keep="right")
    b = r["ids"][0]
    check("keep=right: a single piece left, a new id", len(r["ids"]) == 1 and b != a, r)
    check("the mappings follow it", [aims(c, x) for x in (v, p, m)] == [b, b, b], maps(c))
    check("nothing was asked", len(mapping_dialogs(c)) == 0, dialogs(c))
    check("the answer names the three", sorted(r["mapping_retargeted"]) == sorted([v, p, m]), r)
    c.send("edit.undo")
    check("⌘Z gives them back to the original", [aims(c, x) for x in (v, p, m)] == [a, a, a], maps(c))
    c.send("edit.redo")
    check("⇧⌘Z follows the survivor again", [aims(c, x) for x in (v, p, m)] == [b, b, b])
    fresh(c)
    a = add_clip(c, lane=0, start=0)
    v, p, m = trio(c, a)
    r = split(c, [a], 0.2, keep="left")
    check("keep=left: nothing moves, nothing asked", [aims(c, x) for x in (v, p, m)] == [a, a, a] and len(mapping_dialogs(c)) == 0
          and r["mapping_retargeted"] == [], (r, dialogs(c)))
    check("keep=right is not changed by a `mapping_on_cut` (no question to answer)", (lambda a2: (
        split(c, [a2], 0.2, keep="right", mapping_on_cut="remove"), True)[1])(add_clip(c, lane=4)))

    # ── G ---------------------------------------------------------------------------------------------------
    section("G  several objects, ONE question")
    fresh(c)
    a = add_clip(c, lane=0, start=0)
    a2 = add_clip(c, lane=1, start=0)
    va = add(c, src_cc(dev, 20), t_param(a, "volume"))
    vb = add(c, src_cc(dev, 21), t_param(a2, "volume"))
    r = split(c, [a, a2], 0.2)
    q = mapping_dialogs(c)
    check("one journal entry for the gesture, naming both objects and both mappings",
          len(q) == 1 and sorted(q[0]["objects"]) == sorted([a, a2]) and sorted(q[0]["mappings"]) == sorted([va, vb]), q)
    fresh(c)
    a = add_clip(c, lane=0, start=0)
    a2 = add_clip(c, lane=1, start=0)
    va = add(c, src_cc(dev, 20), t_param(a, "volume"))
    vb = add(c, src_cc(dev, 21), t_param(a2, "volume"))
    r = split(c, [a, a2], 0.2, mapping_on_cut="right")
    ra = [i for i in r["ids"] if i not in (a, a2)]
    check("one answer for both: both mappings moved", aims(c, va) in ra and aims(c, vb) in ra and aims(c, va) != aims(c, vb), maps(c))
    c.send("edit.undo")
    check("ONE ⌘Z gives both back", aims(c, va) == a and aims(c, vb) == a2, maps(c))

    # ── H ---------------------------------------------------------------------------------------------------
    section("H  the zone deletions ask for what the hole cuts in two")
    for cmd, extra in (("timesel.delete", {}), ("timesel.cut", {}), ("timesel.ripple_delete", {})):
        fresh(c)
        a = add_clip(c, lane=0, start=0)
        v, p, m = trio(c, a)
        c.send("timesel.set", {"start": 0.15, "end": 0.25, "lanes": [0]})
        r = c.send(cmd, {"mapping_on_cut": "right"})
        pieces = [o["id"] for o in c.send("object.list")["objects"]]
        right = [i for i in pieces if i != a]
        check("%s: the hole made two pieces" % cmd, len(pieces) == 2 and len(right) == 1, pieces)
        check("%s: with `right`, the mappings follow the piece AFTER the hole" % cmd,
              right and [aims(c, x) for x in (v, p, m)] == [right[0]] * 3, maps(c))
        check("%s: the answer says so" % cmd, sorted(r["mapping_retargeted"]) == sorted([v, p, m]), r)
        c.send("edit.undo")
        check("%s: ⌘Z gives the object and its mappings back" % cmd,
              [aims(c, x) for x in (v, p, m)] == [a] * 3 and [o["id"] for o in c.send("object.list")["objects"]] == [a], maps(c))
        c.send("edit.redo")
        check("%s: ⇧⌘Z again" % cmd, [aims(c, x) for x in (v, p, m)] == [right[0]] * 3)
    fresh(c)                                     # the journalled question, no `mapping_on_cut`
    a = add_clip(c, lane=0, start=0)
    v, p, m = trio(c, a)
    c.send("timesel.set", {"start": 0.15, "end": 0.25, "lanes": [0]})
    c.send("timesel.delete")
    q = mapping_dialogs(c)
    check("timesel.delete, no answer given: the question is journalled and `left` stays",
          len(q) == 1 and q[0]["answer"] == "left" and [aims(c, x) for x in (v, p, m)] == [a] * 3, q)
    fresh(c)                                     # a crop: nothing to ask
    a = add_clip(c, lane=0, start=0)
    v, p, m = trio(c, a)
    c.send("timesel.set", {"start": 0.25, "end": 0.5, "lanes": [0]})
    r = c.send("timesel.delete", {"mapping_on_cut": "remove"})
    check("deleting the TAIL cuts nothing in two: nothing asked, nothing moved, nothing removed",
          len(mapping_dialogs(c)) == 0 and [aims(c, x) for x in (v, p, m)] == [a] * 3 and r["mapping_removed"] == [], (r, dialogs(c)))
    # a ripple cut acts on the grabbed object's own LANE: nothing there can straddle its hole, so it asks nothing and
    # the grabbed object (cropped at one end, keeping its id) keeps its mappings; the other lanes are not concerned.
    fresh(c)
    a = add_clip(c, lane=0, start=0.1)
    z = add_clip(c, lane=1, start=0)
    vz = add(c, src_cc(dev, 22), t_param(z, "volume"))
    vv = add(c, src_cc(dev, 23), t_param(a, "volume"))
    r = c.send("object.ripple_cut", {"id": a, "seconds": 0.3, "keep": "right", "mapping_on_cut": "remove"})
    check("ripple_cut: nothing asked, nothing moved, nothing removed (the other lane is not concerned)",
          len(mapping_dialogs(c)) == 0 and aims(c, vz) == z and aims(c, vv) == a and r["mapping_removed"] == []
          and r["mapping_retargeted"] == [], (r, maps(c)))
    c.send("edit.undo")
    check("ripple_cut: ⌘Z leaves the mappings where they were", aims(c, vz) == z and aims(c, vv) == a, maps(c))
    q = c.send("object.ripple_delete", {"ids": [a], "mapping_on_cut": "remove"})
    check("ripple_delete: the fields are there; the tail crop of the other object asks nothing, removes nothing",
          q["mapping_removed"] == [] and "mapping_cut_choice" in q and aims(c, vz) == z, q)

    # ── I ---------------------------------------------------------------------------------------------------
    section("I  the session's policy, and the command that wins over it")
    fresh(c)
    check("an unknown policy is refused", refused(c, "mapping.set_cut_policy", policy="sideways") == "bad_params")
    check("an unknown `mapping_on_cut` is refused", refused(c, "object.split_at", seconds=0.2, mapping_on_cut="middle") is not None)
    check("the policy is read back", c.send("mapping.set_cut_policy", {"policy": "right"})["policy"] == "right"
          and c.send("mapping.cut_policy")["policy"] == "right")
    a = add_clip(c, lane=0, start=0)
    v, p, m = trio(c, a)
    r = split(c, [a], 0.2)
    b = other(r, a)
    check("policy `right`: no question, the mappings go right", [aims(c, x) for x in (v, p, m)] == [b, b, b]
          and len(mapping_dialogs(c)) == 0 and r["mapping_cut_choice"] == "right", (r, dialogs(c)))
    c2 = add_clip(c, lane=2, start=0)
    v2 = add(c, src_cc(dev, 33), t_param(c2, "volume"))
    r = split(c, [c2], 0.2, mapping_on_cut="remove")
    check("`mapping_on_cut` wins over the policy", r["mapping_removed"] == [v2] and v2 not in maps(c), r)
    c.send("mapping.set_cut_policy", {"policy": "both"})
    c3 = add_clip(c, lane=3, start=0)
    v3 = add(c, src_cc(dev, 34), t_param(c3, "volume"))
    r = split(c, [c3], 0.2)
    check("policy `both`", len(r["mapping_added"]) == 1 and aims(c, v3) == c3, r)
    c.send("mapping.set_cut_policy", {"policy": "remove"})
    c4 = add_clip(c, lane=4, start=0)
    v4 = add(c, src_cc(dev, 35), t_param(c4, "volume"))
    r = split(c, [c4], 0.2)
    check("policy `remove`", r["mapping_removed"] == [v4], r)

    # ── J ---------------------------------------------------------------------------------------------------
    section("J  a plugin parameter follows the plugin of its piece")
    fresh(c)
    a = add_clip(c, lane=0, start=0)
    plug = c.send("plugin.add", {"host": a, "identifier": "lowpass"})["plugin"]["id"]
    mp = add(c, src_cc(dev, 25), t_param(a, "plugin:%s:frequency" % plug), takeover="jump")
    r = split(c, [a], 0.2, mapping_on_cut="right")
    b = other(r, a)
    rplug = leaves(c, b)
    tgt = maps(c)[mp]["target"]
    check("the right piece's plugin is a CLONE under a new id", len(rplug) == 1 and rplug[0] != plug, rplug)
    check("the mapping aims at the right piece AND at its clone",
          tgt["object_id"] == b and tgt["param"] == "plugin:%s:frequency" % rplug[0], tgt)
    check("... and finds its target", mstate(c, mp)["target_found"] is True)
    seek(c, 0.3)
    reset(c)
    cc(c, dev, 25, 0.0)
    cc(c, dev, 25, 1.0)
    pr = c.send("plugin.get_params", {"plugin": rplug[0]})
    fq = [x for x in pr["params"] if x.get("id") == "frequency" or x.get("name", "").lower().startswith("freq")]
    check("the controller moves the CLONE's parameter", bool(fq) and fq[0]["value"] > 1000, pr)
    c.send("edit.undo")                                      # the controller's own gesture (INC 3)
    c.send("edit.undo")                                      # the cut
    check("⌘Z puts the mapping back on the original plugin of the original object",
          maps(c)[mp]["target"]["object_id"] == a and maps(c)[mp]["target"]["param"] == "plugin:%s:frequency" % plug, maps(c)[mp])
    fresh(c)
    a = add_clip(c, lane=0, start=0)
    plug = c.send("plugin.add", {"host": a, "identifier": "lowpass"})["plugin"]["id"]
    mp = add(c, src_cc(dev, 25), t_param(a, "plugin:%s:frequency" % plug), takeover="jump")
    r = split(c, [a], 0.2, mapping_on_cut="both")
    b = other(r, a)
    rplug = leaves(c, b)
    check("both: the original keeps the original plugin, the copy aims at the clone",
          maps(c)[mp]["target"]["param"].startswith("plugin:%s:" % plug)
          and maps(c)[r["mapping_added"][0]]["target"]["param"] == "plugin:%s:frequency" % rplug[0], maps(c))

    # ── K ---------------------------------------------------------------------------------------------------
    section("K  a batch: ONE undo takes the whole thing back")
    fresh(c)
    a = add_clip(c, lane=0, start=0)
    z = add_clip(c, lane=1, start=0)
    v, p, m = trio(c, a)
    before = c.send("mapping.list")["mappings"]
    c.send("batch", {"commands": [
        {"cmd": "object.split_at", "params": {"ids": [a], "seconds": 0.2, "mapping_on_cut": "both"}},
        {"cmd": "object.set_pan", "params": {"ids": [z], "pan": 0.3}}]})
    check("in the batch the cut made its copies", c.send("mapping.list")["count"] == 6, c.send("mapping.list")["count"])
    c.send("edit.undo")
    check("ONE ⌘Z: the copies are gone and the object whole", c.send("mapping.list")["mappings"] == before
          and len(c.send("object.list")["objects"]) == 2, c.send("object.list"))
    check("... the list is exactly what it was", c.send("mapping.list")["mappings"] == before)
    c.send("edit.redo")
    check("ONE ⇧⌘Z lays it all again", c.send("mapping.list")["count"] == 6)

    # ── L ---------------------------------------------------------------------------------------------------
    section("L  runtime coherence")
    fresh(c)
    a = add_clip(c, lane=0, start=0)
    v = add(c, src_cc(dev, 20), t_param(a, "volume"))                    # takeover scaled (the default)
    c.send("object.set_gain", {"ids": [a], "db": -20})
    reset(c)
    cc(c, dev, 20, 0.2); cc(c, dev, 20, 0.3)
    s0 = mstate(c, v)
    check("setup: the mapping has written (a synced flag, a last controller value)", s0["synced"] is not None
          and near(s0["last_controller_value"], 0.3, 0.01), s0)
    r = split(c, [a], 0.2, mapping_on_cut="right")
    s1 = mstate(c, v)
    check("re-aimed: what the router kept about the OLD target is forgotten", s1["synced"] is None, s1)
    check("... the knob's position is not (it is the controller's)", near(s1["last_controller_value"], 0.3, 0.01), s1)
    fresh(c)
    a = add_clip(c, lane=0, start=0)
    v = add(c, src_cc(dev, 20), t_param(a, "volume"))
    reset(c)
    cc(c, dev, 20, 0.2); cc(c, dev, 20, 0.3)
    r = split(c, [a], 0.2, mapping_on_cut="both")
    cp = r["mapping_added"][0]
    check("a copy is born with no memory, but reads the same knob",
          mstate(c, cp)["synced"] is None and near(mstate(c, cp)["last_controller_value"], 0.3, 0.01), mstate(c, cp))
    check("the original keeps its own synced flag (it did not move)", mstate(c, v)["synced"] is not None, mstate(c, v))

    # ── M ---------------------------------------------------------------------------------------------------
    section("M  the undo that gives the mappings back does not rebuild the objects")
    fresh(c)
    a = add_clip(c, lane=0, start=0)
    bystander = add_clip(c, lane=7, start=0)
    v, p, m = trio(c, a)
    r = split(c, [a], 0.2, mapping_on_cut="right")
    ids_before = sorted(o["id"] for o in c.send("object.list")["objects"])
    c.send("edit.undo")
    ids_after = sorted(o["id"] for o in c.send("object.list")["objects"])
    check("the undo gave the object back whole and left the bystander in place",
          sorted([a, bystander]) == ids_after and len(ids_before) == 3, (ids_before, ids_after))
    c.send("edit.redo")
    c.send("mapping.update", {"id": v, "invert": True})
    c.send("edit.undo"); c.send("edit.undo")
    check("a cut then a setting: two steps back", maps(c)[v]["invert"] is False and aims(c, v) == a, maps(c)[v])
    c.send("edit.redo"); c.send("edit.redo")
    check("...and forward again: the target of the cut and the setting both",
          maps(c)[v]["invert"] is True and aims(c, v) != a, maps(c)[v])

    # ── N ---------------------------------------------------------------------------------------------------
    section("N  saved and reopened as it is")
    fresh(c)
    a = add_clip(c, lane=0, start=0)
    v, p, m = trio(c, a)
    r = split(c, [a], 0.2, mapping_on_cut="both")
    b = other(r, a)
    snapshot = c.send("mapping.list")["mappings"]
    path = os.path.join(tempfile.mkdtemp(prefix="objk-cut-"), "cut.objekat")
    c.send("project.save_as", {"path": path})
    c.send("project.new")
    c.send("project.open", {"path": path})
    check("the copies and the re-aimed mappings survive a save and a reopening",
          [(x["id"], x["target"]) for x in c.send("mapping.list")["mappings"]] == [(x["id"], x["target"]) for x in snapshot],
          c.send("mapping.list"))


run(BIN, "cut", body)
