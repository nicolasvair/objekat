#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""A smoke scenario over the command families (increment 5).

What this file brings over `tools/smoke.jsonl`: a JSON-lines scenario cannot
REUSE an identifier returned by an earlier command. Yet almost everything here depends on that
(grouping the object just added, sending to the aux just created). Hence a Python
driver, which chains the commands while keeping the identifiers to hand.

    # 1. launch the app with the API, on a SHORT socket (a system limit: 103 bytes).
    #    `--no-recent`: the throwaway project created below does not enter "Recent projects".
    objekat.app/Contents/MacOS/objekat --headless --api --no-audio --no-recent --socket=/tmp/o.sock

    # 2. replay the scenario
    ./scenario_families.py /tmp/o.sock /tmp/trial/project.objekat.json

The second argument is the project path to create: a consolidated object requires a project
folder (samples/consolidate/). Exit: 0 if everything passes, 1 as soon as one command fails.
"""

import sys, os, json

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient, ObjekatError

if len(sys.argv) != 3:
    print(__doc__)
    sys.exit(2)

SOCK = sys.argv[1]
PROJ = sys.argv[2]
BIP  = os.path.join(HERE, "fixtures", "bip.wav")

ok, ko = 0, 0
def step(label, fn):
    global ok, ko
    try:
        r = fn()
        ok += 1
        print("  OK   %-28s %s" % (label, json.dumps(r, ensure_ascii=False)[:150]))
        return r
    except ObjekatError as e:
        ko += 1
        print("  FAIL %-28s %s" % (label, e.args[0]))
        return None

def check(label, cond, detail=""):
    """An assertion on what a command ANSWERED, not merely on its answering."""
    global ok, ko
    if cond:
        ok += 1
        print("  OK   %-28s" % label)
    else:
        ko += 1
        print("  FAIL %-28s %s" % (label, detail))

with ObjekatClient(SOCK) as c:
    n = len(c.send("help")["commands"])
    print("commands registered:", n)

    c.send("app.set_dialog_policy", {"policy": "assume_yes"})
    c.send("project.new")
    c.send("project.save_as", {"path": PROJ})

    a = step("object.add A",  lambda: c.send("object.add", {"path": BIP, "lane": 0, "start": 0}))
    b = step("object.add B",  lambda: c.send("object.add", {"path": BIP, "lane": 1, "start": 0}))
    ida, idb = a["id"], b["id"]

    # --- object attributes
    step("object.get",        lambda: c.send("object.get", {"id": ida}))
    step("object.rename",     lambda: c.send("object.rename", {"id": ida, "name": "Bip A"}))
    step("object.set_fade",   lambda: c.send("object.set_fade", {"id": ida, "in": 0.05, "out": 0.1}))
    step("object.set_speed",  lambda: c.send("object.set_speed", {"id": ida, "ratio": 2.0}))
    step("object.set_reversed", lambda: c.send("object.set_reversed", {"id": ida}))
    step("object.set_pan",    lambda: c.send("object.set_pan", {"ids": [ida], "pan": -0.5}))
    step("object.set_mute",   lambda: c.send("object.set_mute", {"ids": [idb], "muted": True}))
    step("object.set_duration", lambda: c.send("object.set_duration", {"id": idb, "duration": 0.3}))
    step("object.trim",       lambda: c.send("object.trim", {"id": idb, "start": 0.1, "duration": 0.2}))
    step("object.set_source_offset", lambda: c.send("object.set_source_offset", {"id": idb, "offset": 0.01}))

    # --- pan: every gesture clicks onto the tenths, for one object and for several
    c.send("project.set_snap", {"enabled": True})
    c.send("object.set_pan", {"ids": [ida], "pan": 0.0})
    r = step("object.adjust_pan one object", lambda: c.send("object.adjust_pan", {"by": 0.13, "ids": [ida]}))
    check("one object: it lands on the tenth",
          r and abs(r["pans"][0] - 0.1) < 1e-6, str(r and r["pans"]))
    # The detent is UNCONDITIONAL: the grid's snap is about time, and turning it off must not leave
    # the pan continuous (which is exactly the regression reported on 15 September 2026).
    c.send("project.set_snap", {"enabled": False})
    c.send("object.set_pan", {"ids": [ida], "pan": 0.0})
    r = step("object.adjust_pan, snap off", lambda: c.send("object.adjust_pan", {"by": 0.13, "ids": [ida]}))
    check("the snap off changes nothing: still the tenth",
          r and abs(r["pans"][0] - 0.1) < 1e-6, str(r and r["pans"]))
    # object.set_pan is the machine's door and stays exact — the detent belongs to the hand.
    r = step("object.set_pan is exact", lambda: c.send("object.set_pan", {"ids": [ida], "pan": 0.37}))
    check("object.set_pan writes the value as given",
          abs(c.send("object.get", {"id": ida})["pan"] - 0.37) < 1e-6)
    c.send("project.set_snap", {"enabled": True})
    c.send("object.set_pan", {"ids": [ida], "pan": 0.0})
    c.send("object.set_pan", {"ids": [idb], "pan": 0.5})
    r = step("object.adjust_pan two objects", lambda: c.send("object.adjust_pan", {"by": 0.13, "ids": [ida, idb]}))
    check("several objects click onto the tenths too",
          r and sorted(round(v, 4) for v in r["pans"]) == [0.1, 0.6], str(r and r["pans"]))
    # The ±0.1 arrows go down the same path, and they are what the detent must not disturb: ten
    # presses walk the whole half-range and land on 1, with none of the float dust a chain of
    # additions leaves behind. (What CANNOT be asserted from here is the drag itself: a gesture
    # holds ONE anchor for its whole length and hands over its total travel, whereas each call of
    # this command takes a fresh anchor — that invariant lives in the gesture, and only the hand
    # can see it.)
    c.send("object.set_pan", {"ids": [ida], "pan": 0.0})
    for _ in range(10):
        r = c.send("object.adjust_pan", {"by": 0.1, "ids": [ida]})
    check("ten steps of a tenth land exactly on the edge, with no float dust",
          abs(r["pans"][0] - 1.0) < 1e-6, str(r["pans"]))
    # ⇧ is the fine adjustment of every value, the pan's included (22 October 2026): it lifts the tenth detent
    # down to the percent, whatever the snap. Bare, the same travel still clicks onto the tenth.
    c.send("object.set_pan", {"ids": [ida], "pan": 0.0})
    r = step("object.adjust_pan fine", lambda: c.send("object.adjust_pan", {"by": 0.0137, "fine": True, "ids": [ida]}))
    check("fine: the detent is the percent (0.0137 lands on 0.01)",
          r and abs(r["pans"][0] - 0.01) < 1e-6, str(r and r["pans"]))
    r = c.send("object.adjust_pan", {"by": 0.0137, "ids": [ida]})
    check("bare, the same travel is back on a tenth (0.0237 lands on 0.0)",
          abs(r["pans"][0] - 0.0) < 1e-6, str(r["pans"]))
    c.send("object.set_pan", {"ids": [ida, idb], "pan": 0.0})

    # --- TWO GESTURES, told apart (21 September 2026). The hand on the edge HANDLE — the crop,
    #     the trim, `object.resize` / `object.trim` — does not change the SIZE of a fade: the fade
    #     travels with the edge it is anchored to. Matter REMOVED — a time selection deleted, the
    #     cut that keeps the left — shortens the fade by exactly what went, its start (or its end)
    #     staying opposite the same material. Lengths are taken as fractions of the fixture's own
    #     duration, so the assertions hold whatever bip.wav lasts.
    fo = step("object.add fade", lambda: c.send("object.add", {"path": BIP, "lane": 10, "start": 0}))
    idf = fo["id"]
    D = c.send("object.get", {"id": idf})["duration"]
    c.send("object.set_fade", {"id": idf, "in": 0, "out": 0.4 * D})
    step("object.set_duration crops", lambda: c.send("object.set_duration", {"id": idf, "duration": 0.8 * D}))
    g = c.send("object.get", {"id": idf})
    check("cropping the end keeps the fade's SIZE — it follows the edge",
          abs(g["fade_out"] - 0.4 * D) < 1e-6, "fade_out=%s, expected %s" % (g["fade_out"], 0.4 * D))
    step("object.set_duration lengthens", lambda: c.send("object.set_duration", {"id": idf, "duration": 0.9 * D}))
    check("pulling the end back OUT leaves the fade alone too",
          abs(c.send("object.get", {"id": idf})["fade_out"] - 0.4 * D) < 1e-6)
    step("object.set_duration under the fade", lambda: c.send("object.set_duration", {"id": idf, "duration": 0.3 * D}))
    check("cropped SHORTER than its fade, the object clamps — a physical limit, not the rule",
          abs(c.send("object.get", {"id": idf})["fade_out"] - 0.3 * D) < 1e-6)

    # The left edge under the same hand: the fade-in keeps its size against the new start, which
    # is the fade-out's mirror just above. This is what tells `object.trim` from a deletion.
    tr = step("object.add trim", lambda: c.send("object.add", {"path": BIP, "lane": 14, "start": 0}))
    idtr = tr["id"]
    c.send("object.set_fade", {"id": idtr, "in": 0.2 * D, "out": 0.2 * D})
    step("object.trim moves the start in",
         lambda: c.send("object.trim", {"id": idtr, "start": 0.2 * D, "duration": 0.6 * D}))
    g = c.send("object.get", {"id": idtr})
    check("trimming the start keeps BOTH fades' size",
          abs(g["fade_in"] - 0.2 * D) < 1e-6 and abs(g["fade_out"] - 0.2 * D) < 1e-6, str(g))

    # And the other gesture on the same edge: matter taken off the head shortens the fade-in by
    # exactly what went, instead of leaving it whole or clearing it.
    hd = step("object.add fade head", lambda: c.send("object.add", {"path": BIP, "lane": 15, "start": 0}))
    idhd = hd["id"]
    c.send("object.set_fade", {"id": idhd, "in": 0.4 * D, "out": 0})
    c.send("timesel.set", {"start": 0, "end": 0.2 * D, "lane": 15})
    step("timesel.delete the head", lambda: c.send("timesel.delete"))
    g = c.send("object.get", {"id": idhd})
    check("a selection deleted off the head SHORTENS the fade-in by what went",
          abs(g["fade_in"] - 0.2 * D) < 1e-6 and abs(g["duration"] - 0.8 * D) < 1e-6, str(g))
    c.send("timesel.clear")

    ft = step("object.add fade tail", lambda: c.send("object.add", {"path": BIP, "lane": 11, "start": 0}))
    idt = ft["id"]
    c.send("object.set_fade", {"id": idt, "in": 0, "out": 0.4 * D})
    c.send("timesel.set", {"start": 0.8 * D, "end": 2 * D, "lane": 11})
    step("timesel.delete the tail", lambda: c.send("timesel.delete"))
    g = c.send("object.get", {"id": idt})
    check("a selection deleted off the tail keeps the fade too",
          abs(g["duration"] - 0.8 * D) < 1e-6 and abs(g["fade_out"] - 0.2 * D) < 1e-6, str(g))
    c.send("timesel.clear")

    fc = step("object.add fade cut", lambda: c.send("object.add", {"path": BIP, "lane": 12, "start": 0}))
    idc = fc["id"]
    c.send("object.set_fade", {"id": idc, "in": 0, "out": 0.4 * D})
    c.send("object.set_fade_curve", {"id": idc, "out": "convex", "out_bend": 0.5})
    step("ripple_cut keeping the left", lambda: c.send("object.ripple_cut",
         {"id": idc, "seconds": 0.8 * D, "keep": "left"}))
    g = c.send("object.get", {"id": idc})
    check("keeping the left half is deleting the end, so the fade stays",
          abs(g["fade_out"] - 0.2 * D) < 1e-6, str(g))
    check("…and its SHAPE stays with it: a shortened fade is the same curve with less room",
          g["fade_out_curve"] == "convex" and abs(g["fade_out_bend"] - 0.5) < 1e-9, str(g))
    # A plain SPLIT is not that: there the fade goes with the right-hand piece, which is the half
    # that still ends where it ended.
    fs = step("object.add split", lambda: c.send("object.add", {"path": BIP, "lane": 13, "start": 0}))
    ids_ = fs["id"]
    c.send("object.set_fade", {"id": ids_, "in": 0.2 * D, "out": 0.4 * D})
    # Both edges BENT before the cut: what the two halves do with the shapes is the whole
    # question (21 September 2026). A shape left on the fade of no length the cut opens does not
    # show — it lies in wait and comes out the first time that edge is pulled.
    c.send("object.set_fade_curve", {"id": ids_, "in": "concave", "in_bend": 0.5,
                                     "out": "convex", "out_bend": 0.75})
    halves = step("object.split_at", lambda: c.send("object.split_at", {"ids": [ids_], "seconds": 0.8 * D}))
    check("a split leaves the left half without a fade-out",
          abs(c.send("object.get", {"id": ids_})["fade_out"]) < 1e-9)
    gl = c.send("object.get", {"id": ids_})
    gr = c.send("object.get", {"id": [i for i in halves["ids"] if i != ids_][0]})
    check("the edge the cut OPENED starts straight, on either half",
          gl["fade_out_curve"] == "linear" and abs(gl["fade_out_bend"]) < 1e-9
          and gr["fade_in_curve"] == "linear" and abs(gr["fade_in_bend"]) < 1e-9,
          "left=%s/%s right=%s/%s" % (gl["fade_out_curve"], gl["fade_out_bend"],
                                      gr["fade_in_curve"], gr["fade_in_bend"]))
    check("and each half keeps the edge it already had, shape included",
          gl["fade_in_curve"] == "concave" and abs(gl["fade_in_bend"] - 0.5) < 1e-9
          and abs(gl["fade_in"] - 0.2 * D) < 1e-6
          # 0.4 D of fade on a half 0.2 D long: the length clamps to the room left, the shape does not.
          and gr["fade_out_curve"] == "convex" and abs(gr["fade_out_bend"] - 0.75) < 1e-9
          and abs(gr["fade_out"] - 0.2 * D) < 1e-6,
          "left=%s right=%s" % (gl, gr))

    # --- THE SELECTION AFTER A CUT (22 September 2026). "A cut does not re-aim the selection: the
    #     selection follows the matter." An object never selected keeps none of its pieces
    #     selected; an object that WAS selected hands its selection to the surviving piece — the
    #     SHORTER one, of the two, for a plain division (one cuts, most often, to throw a small
    #     scrap away). An object selected but not itself cut is left alone. `cutSelectionSide`
    #     (Shared/CutSelection.swift) carries the arithmetic on its own — this block drives the
    #     GESTURE end to end, through the API, which is the only way to see whether the rule
    #     actually reaches `selectedIDs` and not merely the pure function behind it.
    # Everything below is swept up at the very end, by comparing the object set before and after —
    # a stray fixture left lying around at a high lane number would shift where the LATER,
    # pre-existing tests expect the timeline's last row to fall. Leaving no trace is therefore part
    # of the correctness of this block, not tidiness. (A ripple used to reach the WHOLE timeline
    # from the top level, which made every fixture here a hazard for the others; since 29
    # September 2026 it only acts on the lanes it is aimed at — the ripple block further down.)
    before_ids = {o["id"] for o in c.send("object.list")["objects"]}
    def add(lane, start=0.0, duration=None):
        params = {"path": BIP, "lane": lane, "start": start}
        if duration is not None:
            params["duration"] = duration
        return c.send("object.add", params)["id"]

    # 1-2. Nothing selected, cut A at 80%: the selection stays EMPTY (the case that motivates the
    #      whole rule), and the cut still happened — two pieces on the wire.
    a = add(40)
    c.send("selection.clear")
    r = step("split_at, nothing selected", lambda: c.send("object.split_at", {"ids": [a], "seconds": 0.8 * D}))
    check("cutting an UNSELECTED object leaves the selection empty",
          c.send("selection.get")["count"] == 0, str(c.send("selection.get")))
    check("…and the cut did happen: two pieces came out of it",
          len(r["ids"]) == 2, str(r))

    # 3. B selected, cut A: B is untouched, and still the whole of the selection.
    a = add(41); b = add(42)
    c.send("selection.set", {"ids": [b]})
    c.send("object.split_at", {"ids": [a], "seconds": 0.5 * D})
    check("cutting A while B is selected leaves B, and only B, selected",
          c.send("selection.get")["ids"] == [b], str(c.send("selection.get")))

    # 4-5. A selected, cut at 80%: left = 0.8 D, right = 0.2 D — the right, SHORTER piece
    #      inherits the selection, and it really is the shorter one.
    a = add(43)
    c.send("selection.set", {"ids": [a]})
    r = step("split_at, A selected, 80%", lambda: c.send("object.split_at", {"ids": [a], "seconds": 0.8 * D}))
    newID = [i for i in r["ids"] if i != a][0]
    sel = c.send("selection.get")
    check("the selection moves to the new, SHORTER piece",
          sel["ids"] == [newID] and newID != a, str(sel))
    check("…which really is the shorter one",
          c.send("object.get", {"id": newID})["duration"] < c.send("object.get", {"id": a})["duration"])

    # 18. Right after 4-5, on the SAME undo entry: edit.undo gives the whole object back.
    step("edit.undo", lambda: c.send("edit.undo"))
    check("undo brings the object back whole",
          abs(c.send("object.get", {"id": a})["duration"] - D) < 1e-6, str(c.send("object.get", {"id": a})))
    try:
        c.send("object.get", {"id": newID})
        check("…and the piece the cut had made is gone again", False, "object.get(newID) should fail")
    except ObjekatError as e:
        check("…and the piece the cut had made is gone again", e.code == "not_found", e.args[0])

    # 6. A selected, cut at 20%: left = 0.2 D (shorter) — the selection does not move at all.
    a = add(44)
    c.send("selection.set", {"ids": [a]})
    c.send("object.split_at", {"ids": [a], "seconds": 0.2 * D})
    check("cutting near the START leaves the (shorter, left) original selected",
          c.send("selection.get")["ids"] == [a], str(c.send("selection.get")))

    # 7. A selected, cut EXACTLY at the middle: a tie, and ties go left — the selection does not move.
    a = add(45)
    c.send("selection.set", {"ids": [a]})
    c.send("object.split_at", {"ids": [a], "seconds": 0.5 * D})
    check("an exact half-and-half cut ties left: the selection does not move",
          c.send("selection.get")["ids"] == [a], str(c.send("selection.get")))

    # 8. A and B both selected, both cut at 80%: two new, shorter pieces inherit the selection —
    #    neither A nor B is in it any more.
    a = add(46); b = add(47)
    c.send("selection.set", {"ids": [a, b]})
    c.send("object.split_at", {"ids": [a, b], "seconds": 0.8 * D})
    sel = c.send("selection.get")
    check("cutting a whole selection moves it wholesale to the new, shorter pieces",
          sel["count"] == 2 and a not in sel["ids"] and b not in sel["ids"], str(sel))

    # 9. A, B and C selected; only A and B are cut. C was never touched by the cut: it stays
    #    selected, and it is still there.
    a = add(48); b = add(49); cc = add(50)
    c.send("selection.set", {"ids": [a, b, cc]})
    c.send("object.split_at", {"ids": [a, b], "seconds": 0.8 * D})
    sel = c.send("selection.get")
    check("an object selected but not cut stays selected, untouched",
          cc in sel["ids"], str(sel))
    check("…and it is still there to answer for itself",
          c.send("object.get", {"id": cc})["id"] == cc)

    # 10. `ids` in the split_at ANSWER always names the PIECES, never the selection — even when
    #     the object cut is not the one selected. (This is also what the split just above, at
    #     line ~186, already relies on: `halves["ids"]` has to be the two pieces regardless of
    #     what is selected at the time.)
    a = add(51); b = add(52)
    c.send("selection.set", {"ids": [b]})
    r = c.send("object.split_at", {"ids": [a], "seconds": 0.5 * D})
    check("split_at's `ids` names the pieces cut, not the selection",
          len(r["ids"]) == 2 and a in r["ids"], str(r))
    check("…and `selection` in the same answer is the untouched selection",
          r["selection"] == [b], str(r))

    # 11. A selected, keep='left': the survivor keeps A's own id, and it is the ONLY piece —
    #     one object fewer than a plain division of the same object would have left (which
    #     produces two, @see test 10 just above).
    a = add(53)
    c.send("selection.set", {"ids": [a]})
    r = step("split_at keep=left", lambda: c.send("object.split_at", {"ids": [a], "seconds": 0.7 * D, "keep": "left"}))
    check("keep='left' leaves exactly A, ALONE, still selected",
          r["ids"] == [a] and r["count"] == 1 and c.send("selection.get")["ids"] == [a], str(r))

    # 12. A selected, keep='right': a NEW id survives and takes the selection, A itself is gone.
    a = add(54)
    c.send("selection.set", {"ids": [a]})
    r = step("split_at keep=right", lambda: c.send("object.split_at", {"ids": [a], "seconds": 0.3 * D, "keep": "right"}))
    check("keep='right' selects the ONE surviving piece, which is not A",
          len(r["ids"]) == 1 and r["ids"][0] != a and c.send("selection.get")["ids"] == r["ids"], str(r))
    try:
        c.send("object.get", {"id": a})
        check("…and A itself no longer answers", False, "object.get(A) should fail")
    except ObjekatError as e:
        check("…and A itself no longer answers", e.code == "not_found", e.args[0])

    # 13. A NOT selected, keep='right': the selection stays exactly as untouched as the rule says
    #     for any cut of an unselected object — oriented or not changes nothing about that.
    a = add(55)
    c.send("selection.clear")
    c.send("object.split_at", {"ids": [a], "seconds": 0.3 * D, "keep": "right"})
    check("keep='right' on an unselected object still leaves the selection empty",
          c.send("selection.get")["count"] == 0, str(c.send("selection.get")))

    # 14-15. `object.ripple_cut` no longer empties the selection either — it goes through no
    #        separate id at all (the surviving matter is TRIMMED in place, never re-split), so the
    #        grabbed object simply keeps answering to its own id, and to its own selection.
    #        A ripple acts on the LANES it is aimed at (29 September 2026), so a top-level object
    #        needs no group of its own to keep the rest of the timeline out of it. That scoping is
    #        not what this test is about; the selection rule is.
    a = add(56)
    a_dur = c.send("object.get", {"id": a})["duration"]
    c.send("selection.set", {"ids": [a]})
    step("ripple_cut keep=left, A selected", lambda: c.send("object.ripple_cut", {"id": a, "seconds": 0.7 * a_dur, "keep": "left"}))
    check("ripple_cut keep='left' leaves A selected (today's code would have emptied it)",
          c.send("selection.get")["ids"] == [a], str(c.send("selection.get")))

    a = add(57)
    a_dur = c.send("object.get", {"id": a})["duration"]
    c.send("selection.set", {"ids": [a]})
    step("ripple_cut keep=right, A selected", lambda: c.send("object.ripple_cut", {"id": a, "seconds": 0.1 * a_dur, "keep": "right"}))
    check("ripple_cut keep='right' leaves A selected too",
          c.send("selection.get")["ids"] == [a], str(c.send("selection.get")))

    # 16. A GROUP obeys the very same rule: selected, cut with keep='right', it is the right half
    #     — a fresh id — that ends up both the answer's one piece and the whole selection.
    ga = add(58); gb = add(59)
    g = c.send("group.create", {"ids": [ga, gb]})["id"]
    gdur = c.send("object.get", {"id": g})["duration"]
    c.send("selection.set", {"ids": [g]})
    r = step("split_at a group, keep=right", lambda: c.send("object.split_at", {"ids": [g], "seconds": 0.8 * gdur, "keep": "right"}))
    check("a selected GROUP hands its selection to its surviving (right) half too",
          len(r["ids"]) == 1 and r["ids"][0] != g and c.send("selection.get")["ids"] == r["ids"], str(r))

    # 17. And a CHILD of an open group follows the same rule as a top-level object: selected,
    #     cut near its own start, the shorter (left) piece keeps its id and its selection.
    ha = add(60); hb = add(61)
    h = c.send("group.create", {"ids": [ha, hb]})["id"]
    c.send("group.expand", {"id": h, "expanded": True})
    e = [o["id"] for o in c.send("object.list")["objects"] if o["parent"] == h][0]
    edur = c.send("object.get", {"id": e})["duration"]
    c.send("selection.set", {"ids": [e]})
    c.send("object.split_at", {"ids": [e], "seconds": 0.2 * edur})
    check("a selected CHILD of an open group keeps its own selection after being cut near its start",
          c.send("selection.get")["ids"] == [e], str(c.send("selection.get")))

    # --- ⌘G LEAVES THE NEW GROUP SELECTED (11 October 2026). The three grouping paths — a root
    #     selection, a selection of children of one group (sub-group), and a time selection — all end
    #     with the selection on EXACTLY the group just made. The root path used to drop its members
    #     from the selection and select nothing. One undo takes the group away and gives the members
    #     back as top-level objects. (The selection is NOT part of an undo snapshot: the id of the
    #     vanished group stays in `selectedIDs` after the undo, as it already did for the sub-group
    #     and time-selection paths — so it is not asserted here.)
    def top_ids():
        return {o["id"] for o in c.send("object.list")["objects"] if o["parent"] is None}
    g1a = add(90); g1b = add(91)
    c.send("selection.set", {"ids": [g1a, g1b]})
    g1 = step("group.create (root)", lambda: c.send("group.create", {"ids": [g1a, g1b]}))["id"]
    check("⌘G, root: the selection is exactly the new group",
          c.send("selection.get")["ids"] == [g1], str(c.send("selection.get")))
    c.send("edit.undo")
    check("…one undo gives the members back at top level and removes the group",
          {g1a, g1b} <= top_ids() and g1 not in top_ids(),
          "top=%s" % sorted(top_ids() & {g1a, g1b, g1}))

    g2a = add(92); g2b = add(93); g2c = add(94)
    g2 = c.send("group.create", {"ids": [g2a, g2b, g2c]})["id"]
    c.send("group.expand", {"id": g2, "expanded": True})
    kids = [o["id"] for o in c.send("object.list")["objects"] if o["parent"] == g2]
    c.send("selection.set", {"ids": [g2]})
    sub = step("group.create (sub-group)", lambda: c.send("group.create", {"ids": kids[:2]}))["id"]
    check("⌘G, sub-group: the selection is exactly the new sub-group",
          c.send("selection.get")["ids"] == [sub]
          and c.send("object.get", {"id": sub})["parent"] == g2, str(c.send("selection.get")))
    c.send("edit.undo")
    check("…one undo removes the sub-group, its members are back under the parent",
          all(c.send("object.get", {"id": k})["parent"] == g2 for k in kids)
          and sub not in {o["id"] for o in c.send("object.list")["objects"]},
          "kids=%s" % kids)
    c.send("group.expand", {"id": g2, "expanded": False})

    g3 = add(95)
    c.send("selection.set", {"ids": [g2]})
    dl3 = c.send("object.get", {"id": g3})["display_lane"]
    d3 = c.send("object.get", {"id": g3})["duration"]
    c.send("timesel.set", {"start": 0.0, "end": d3, "lanes": [dl3]})
    tg = step("timesel.group", lambda: c.send("timesel.group"))["id"]
    check("⌘G, time selection: the selection is exactly the new group",
          c.send("selection.get")["ids"] == [tg], str(c.send("selection.get")))
    c.send("edit.undo")
    check("…one undo gives the clip back at top level",
          g3 in top_ids() and tg not in top_ids(), "g3=%s tg=%s" % (g3, tg))

    # --- SOLO ACROSS A CUT (30 September 2026). Solo is keyed by id, and a cut gives the right
    #     piece a fresh one: the piece has to inherit the DIRECT solo of the object cut, and a piece
    #     cut out of a child of a soloed group has to be audible by ancestry. `solo.get` answers
    #     `confirmed` (the roots) and `audible` (the cached closure the listening is built from).
    #     Every solo is cleared at the end of each case so the others start from the full mix.
    def solo_state():
        return c.send("solo.get")

    # S1. Plain division of a soloed clip: BOTH halves are roots and audible.
    a = add(70)
    c.send("solo.set", {"ids": [a], "on": True})
    r = step("solo: split_at a soloed clip", lambda: c.send("object.split_at", {"ids": [a], "seconds": 0.5 * D}))
    other = [i for i in r["ids"] if i != a][0]
    st = solo_state()
    check("a soloed clip cut in two: the new half is soloed too",
          a in st["confirmed"] and other in st["confirmed"], str(st))
    check("…and both halves are audible under the solo",
          a in st["audible"] and other in st["audible"], str(st))
    c.send("solo.clear")

    # S2. Oriented cut, keep='right': the survivor (a new id) is soloed, the removed original is
    #     not left behind as a root naming nothing.
    a = add(71)
    c.send("solo.set", {"ids": [a], "on": True})
    r = step("solo: split_at keep=right", lambda: c.send("object.split_at", {"ids": [a], "seconds": 0.3 * D, "keep": "right"}))
    st = solo_state()
    check("keep='right' on a soloed clip: the surviving piece is soloed and audible",
          len(r["ids"]) == 1 and r["ids"][0] in st["confirmed"] and r["ids"][0] in st["audible"], str(st))
    check("…and the discarded original is no longer a solo root",
          a not in st["confirmed"], str(st))
    c.send("solo.clear")

    # S3. keep='left': the survivor keeps the id (still soloed), no phantom root for the discarded half.
    a = add(72)
    c.send("solo.set", {"ids": [a], "on": True})
    c.send("object.split_at", {"ids": [a], "seconds": 0.7 * D, "keep": "left"})
    st = solo_state()
    check("keep='left' on a soloed clip: exactly the survivor is a root",
          st["confirmed"] == [a] and a in st["audible"], str(st))
    c.send("solo.clear")

    # S4. A soloed GROUP cut in two: the right half (new id) is a root, and the children of BOTH
    #     halves are audible (by ancestry — the fragments are new ids the cache has never seen).
    ga = add(73); gb = add(74)
    g = c.send("group.create", {"ids": [ga, gb]})["id"]
    gdur = c.send("object.get", {"id": g})["duration"]
    c.send("solo.set", {"ids": [g], "on": True})
    r = step("solo: split_at a soloed group", lambda: c.send("object.split_at", {"ids": [g], "seconds": 0.5 * gdur}))
    st = solo_state()
    right_g = [i for i in r["ids"] if i != g][0]
    check("a soloed group cut in two: the right half is soloed as well",
          g in st["confirmed"] and right_g in st["confirmed"], str(st))
    for gid in (g, right_g):
        c.send("group.expand", {"id": gid, "expanded": True})
    kids = [o["id"] for o in c.send("object.list")["objects"] if o["parent"] in (g, right_g)]
    check("…and every child of both halves is audible",
          len(kids) >= 2 and all(k in st["audible"] for k in kids), str(st))
    c.send("solo.clear")

    # S5. A CHILD of an open group, soloed on its own and cut: the fragment is a root too, and the
    #     group above stays lit.
    ha = add(75); hb = add(76)
    h = c.send("group.create", {"ids": [ha, hb]})["id"]
    c.send("group.expand", {"id": h, "expanded": True})
    e = [o["id"] for o in c.send("object.list")["objects"] if o["parent"] == h][0]
    edur = c.send("object.get", {"id": e})["duration"]
    c.send("solo.set", {"ids": [e], "on": True})
    r = c.send("object.split_at", {"ids": [e], "seconds": 0.5 * edur})
    piece = [i for i in r["ids"] if i != e][0]
    st = solo_state()
    check("a soloed child of an open group: its right fragment is soloed and audible",
          piece in st["confirmed"] and piece in st["audible"] and h in st["audible"], str(st))
    c.send("solo.clear")

    # S6. A child of a SOLOED group cut on its own: the fragment has no solo of its own, but it
    #     is inside the soloed group, so the recomputed closure must hear it.
    ia = add(77); ib = add(78)
    i_g = c.send("group.create", {"ids": [ia, ib]})["id"]
    c.send("group.expand", {"id": i_g, "expanded": True})
    f = [o["id"] for o in c.send("object.list")["objects"] if o["parent"] == i_g][0]
    fdur = c.send("object.get", {"id": f})["duration"]
    c.send("solo.set", {"ids": [i_g], "on": True})
    r = c.send("object.split_at", {"ids": [f], "seconds": 0.5 * fdur})
    piece = [i for i in r["ids"] if i != f][0]
    st = solo_state()
    check("a child of a soloed group, cut: its new fragment is audible by ancestry",
          piece in st["audible"] and f in st["audible"], str(st))
    c.send("solo.clear")

    # S7. Nothing soloed: a cut must not invent a solo.
    a = add(79)
    c.send("object.split_at", {"ids": [a], "seconds": 0.5 * D})
    check("cutting with no solo active leaves no solo behind",
          not solo_state()["active"], str(solo_state()))

    # Sweep up everything this block introduced (@see the note at the top of it) — whatever is
    # NEW relative to `before_ids`, whichever of the splits, ripples and groups above left it
    # standing. Removing the survivors is enough: a group taken out cascades to its descendants.
    after_ids = {o["id"] for o in c.send("object.list")["objects"]}
    leftover = list(after_ids - before_ids)
    if leftover:
        c.send("object.remove", {"ids": leftover})
    c.send("selection.clear")

    # --- RIPPLE ON THE SELECTED LANES ONLY (29 September 2026). The scope is still the shallowest
    #     container touched, but only the lanes one SELECTED are hollowed out and slide back; the
    #     container's window shrinks only if EVERY lane of it was selected. Cost, chosen by the
    #     user: the synchronisation between lanes is no longer guaranteed.
    #     Fixture: a group of three lanes A, B, C, two objects per lane (at 0 and at 2 D, D long),
    #     the hole [0.25 D, 0.5 D] — inside the first object, before the second.
    rp_before = {o["id"] for o in c.send("object.list")["objects"]}
    LO, HI = 0.25 * D, 0.5 * D
    HOLE = HI - LO
    def rp_add(lane, start):
        return c.send("object.add", {"path": BIP, "lane": lane, "start": start})["id"]
    def rp_group(base):
        ids = {}
        for name, off in (("A", 0), ("B", 1), ("C", 2)):
            ids[name + "1"] = rp_add(base + off, 0.0)
            ids[name + "2"] = rp_add(base + off, 2 * D)
        gid = c.send("group.create", {"ids": list(ids.values())})["id"]
        c.send("group.expand", {"id": gid, "expanded": True})
        return gid, ids
    def rp_layout(gid):
        """{base lane: [(start, duration), …]} of the group's children, lanes ascending = A, B, C."""
        out = {}
        for o in c.send("object.list")["objects"]:
            if o["parent"] == gid:
                out.setdefault(o["lane"], []).append((o["start"], o["duration"]))
        return [sorted(out[k]) for k in sorted(out)]
    def rp_win(gid):
        o = c.send("object.get", {"id": gid})
        return (o["start"], o["duration"])
    def rp_dl(i):
        return c.send("object.get", {"id": i})["display_lane"]
    def near(x, y):
        if isinstance(x, (list, tuple)):
            return len(x) == len(y) and all(near(p, q) for p, q in zip(x, y))
        return abs(x - y) < 1e-3
    def rp_tsel(lanes):
        c.send("selection.clear")
        c.send("timesel.set", {"start": LO, "end": HI, "lanes": lanes})

    # 1. Ripple on lane A alone: B and C are IDENTICAL, A closed the gap, the window did not move.
    g1, i1 = rp_group(200)
    init = rp_layout(g1); win0 = rp_win(g1)
    check("fixture: three lanes of two objects", len(init) == 3 and all(len(l) == 2 for l in init), str(init))
    rp_tsel([rp_dl(i1["A1"])])
    r = step("timesel.ripple_delete on A only", lambda: c.send("timesel.ripple_delete"))
    now = rp_layout(g1)
    check("ripple on A alone: B and C are untouched", near(now[1], init[1]) and near(now[2], init[2]), str(now))
    check("…A is hollowed out (its first object cut) and its second slid back by the hole",
          near(now[0], [(0.0, LO), (LO, D - HI), (2 * D - HOLE, D)]), str(now[0]))
    check("…and the group's window did NOT shrink (not every lane was selected)",
          near(rp_win(g1), win0), "%s vs %s" % (rp_win(g1), win0))
    check("…the answer names the group as the container", r and r["container"] == g1, str(r))
    step("edit.undo (one)", lambda: c.send("edit.undo"))
    check("ONE undo gives everything back, window included",
          near(rp_layout(g1), init) and near(rp_win(g1), win0), str(rp_layout(g1)))

    # 2. A + B: C is intact, the window still stays.
    g2, i2 = rp_group(210)
    init = rp_layout(g2); win0 = rp_win(g2)
    rp_tsel([rp_dl(i2["A1"]), rp_dl(i2["B1"])])
    step("timesel.ripple_delete on A+B", lambda: c.send("timesel.ripple_delete"))
    now = rp_layout(g2)
    slid = [(0.0, LO), (LO, D - HI), (2 * D - HOLE, D)]
    check("ripple on A+B: both closed the gap, C is intact",
          near(now[0], slid) and near(now[1], slid) and near(now[2], init[2]), str(now))
    check("…and the window did not move", near(rp_win(g2), win0), str(rp_win(g2)))

    # 3. Every lane: the old behaviour, window included.
    g3, i3 = rp_group(220)
    init = rp_layout(g3); win0 = rp_win(g3)
    rp_tsel([rp_dl(i3[k]) for k in ("A1", "B1", "C1")])
    step("timesel.ripple_delete on A+B+C", lambda: c.send("timesel.ripple_delete"))
    now = rp_layout(g3)
    check("ripple on every lane: all three closed the gap", all(near(l, slid) for l in now), str(now))
    check("…and the window shrank by the hole (the old behaviour)",
          near(rp_win(g3), (win0[0], win0[1] - HOLE)), "%s vs %s" % (rp_win(g3), win0))
    step("edit.undo (one, every lane)", lambda: c.send("edit.undo"))
    check("…one undo gives it all back", near(rp_layout(g3), init) and near(rp_win(g3), win0))

    # 3b. timesel.set all_lanes — what a drag in the time ruler traces: every OBJECT lane the
    # timeline has, so a ripple / delete / copy reads it like any other range. Read-only here (a
    # ripple over the whole timeline would reach the other fixtures of this file).
    c.send("selection.clear")
    r = step("timesel.set all_lanes", lambda: c.send("timesel.set", {"start": LO, "end": HI, "all_lanes": True}))
    ts_all = r and r.get("time_selection")
    every_dl = {o["display_lane"] for o in c.send("object.list")["objects"]}
    check("all_lanes covers the display lane of every object",
          ts_all and every_dl <= set(ts_all["lanes"]), "%s vs %s" % (ts_all and ts_all["lanes"], sorted(every_dl)))
    check("all_lanes starts at row 0", ts_all and ts_all["lanes"][0] == 0, str(ts_all and ts_all["lanes"]))
    check("all_lanes keeps the range asked", ts_all and near(ts_all["start"], LO) and near(ts_all["end"], HI), str(ts_all))
    step("timesel.clear after all_lanes", lambda: c.send("timesel.clear"))

    # 4. object.ripple_delete: the lane of the object only, then every lane.
    g4, i4 = rp_group(230)
    init = rp_layout(g4); win0 = rp_win(g4)
    step("object.ripple_delete A1", lambda: c.send("object.ripple_delete", {"ids": [i4["A1"]]}))
    now = rp_layout(g4)
    check("object.ripple_delete A1: A closed over it (A2 slid back by D), B and C intact",
          near(now[0], [(D, D)]) and near(now[1], init[1]) and near(now[2], init[2]), str(now))
    check("…the window stayed", near(rp_win(g4), win0), str(rp_win(g4)))
    step("edit.undo (one, ripple_delete)", lambda: c.send("edit.undo"))
    check("…one undo", near(rp_layout(g4), init) and near(rp_win(g4), win0))
    step("object.ripple_delete A1+B1+C1", lambda: c.send("object.ripple_delete",
         {"ids": [i4["A1"], i4["B1"], i4["C1"]]}))
    now = rp_layout(g4)
    check("object.ripple_delete on the three first objects: all lanes closed over them",
          all(near(l, [(D, D)]) for l in now), str(now))
    check("…every lane selected, so the window shrank by D",
          near(rp_win(g4), (win0[0], win0[1] - D)), "%s vs %s" % (rp_win(g4), win0))

    # 5. object.ripple_cut, both sides: only the object's lane closes.
    g5, i5 = rp_group(240)
    init = rp_layout(g5); win0 = rp_win(g5)
    step("object.ripple_cut keep left", lambda: c.send("object.ripple_cut",
         {"id": i5["A1"], "seconds": HI, "keep": "left"}))
    now = rp_layout(g5)
    check("ripple_cut keep='left': A1 ends at the cut, A2 came back by what went, B and C intact",
          near(now[0], [(0.0, HI), (2 * D - (D - HI), D)]) and near(now[1], init[1])
          and near(now[2], init[2]) and near(rp_win(g5), win0), str(now))
    g6, i6 = rp_group(250)
    init = rp_layout(g6); win0 = rp_win(g6)
    step("object.ripple_cut keep right", lambda: c.send("object.ripple_cut",
         {"id": i6["B1"], "seconds": HI, "keep": "right"}))
    now = rp_layout(g6)
    check("ripple_cut keep='right' on B: B1 starts back at 0 and is shorter, B2 slid, A and C intact",
          near(now[1], [(0.0, D - HI), (2 * D - HI, D)]) and near(now[0], init[0])
          and near(now[2], init[2]) and near(rp_win(g6), win0), str(now))
    step("edit.undo (one, ripple_cut)", lambda: c.send("edit.undo"))
    check("…one undo", near(rp_layout(g6), init) and near(rp_win(g6), win0))

    # 6. Top level, two lanes: the other lanes (and the rest of the timeline) stay put.
    x1 = rp_add(260, 0.0); x2 = rp_add(260, 2 * D)
    y1 = rp_add(261, 0.0); y2 = rp_add(261, 2 * D)
    z2 = rp_add(262, 2 * D)
    before = {k: (c.send("object.get", {"id": v})["start"], c.send("object.get", {"id": v})["duration"])
              for k, v in (("y1", y1), ("y2", y2), ("z2", z2))}
    rp_tsel([rp_dl(x1)])
    r = step("timesel.ripple_delete at the top level", lambda: c.send("timesel.ripple_delete"))
    after = {k: (c.send("object.get", {"id": v})["start"], c.send("object.get", {"id": v})["duration"])
             for k, v in (("y1", y1), ("y2", y2), ("z2", z2))}
    check("top level: the other lanes are intact (y and z did not move)", near(list(after.values()), list(before.values())),
          "%s vs %s" % (after, before))
    check("…and the selected lane closed (x2 slid back by the hole)",
          near(c.send("object.get", {"id": x2})["start"], 2 * D - HOLE))
    check("…the container is the whole timeline", r and r["container"] is None, str(r))

    # 7. A PARTIALLY selected sub-group: a child row selected under a top-level row. The scope is
    #    the top level; the group keeps its window, its selected child slides in absolute time.
    g7, i7 = rp_group(270)
    init = rp_layout(g7); win0 = rp_win(g7)
    r1 = rp_add(280, 0.0); r2 = rp_add(280, 2 * D)
    rp_tsel([rp_dl(r1), rp_dl(i7["A1"])])
    step("timesel.ripple_delete, top row + one child row", lambda: c.send("timesel.ripple_delete"))
    now = rp_layout(g7)
    check("partial group: the selected child closed the gap, the others did not",
          near(now[0], slid) and near(now[1], init[1]) and near(now[2], init[2]), str(now))
    check("…and the group's own window did not move", near(rp_win(g7), win0), str(rp_win(g7)))
    check("…the top-level lane went with it", near(c.send("object.get", {"id": r2})["start"], 2 * D - HOLE))

    # 8. A LOOPING container is refused: nothing moves.
    g8, i8 = rp_group(290)
    c.send("object.set_loop", {"id": g8, "enabled": True})
    init = rp_layout(g8); win0 = rp_win(g8)
    rp_tsel([rp_dl(i8["A1"])])
    step("timesel.ripple_delete in a looping group", lambda: c.send("timesel.ripple_delete"))
    check("a looping container refuses the ripple: nothing moved",
          near(rp_layout(g8), init) and near(rp_win(g8), win0), str(rp_layout(g8)))

    leftover = list({o["id"] for o in c.send("object.list")["objects"]} - rp_before)
    if leftover:
        c.send("object.remove", {"ids": leftover})
    c.send("selection.clear")
    c.send("timesel.clear")

    # --- WHERE a crossfade's zone is taken FROM. `crossfade.open` on its own centres the zone on
    #     the join, both edges giving half: nothing there says which of two alike objects should
    #     give, so the join is the only landmark. A fade PULLED onto its neighbour is not that
    #     gesture — the fade drawn is the source and the facing one its consequence, so the zone is
    #     anchored on the NEIGHBOUR's own edge and the whole travel happens on the pulled side.
    #     Both readings go through this one command (`start` = the wish, clamped like the width),
    #     which is what lets the difference be asserted with no hand on the screen.
    #     The two fixtures are trimmed on purpose: opening a seam re-exposes hidden matter, so a
    #     pair of untouched clips has nothing to give and the zone could not open at all.
    xa = step("object.add crossfade left", lambda: c.send("object.add", {"path": BIP, "lane": 16, "start": 0}))
    xb = step("object.add crossfade right", lambda: c.send("object.add", {"path": BIP, "lane": 16, "start": D}))
    idxa, idxb = xa["id"], xb["id"]
    c.send("object.set_duration", {"id": idxa, "duration": 0.5 * D})   # 0.5 D of file left behind its end
    c.send("object.trim", {"id": idxb, "start": 1.2 * D, "duration": 0.6 * D})  # 0.2 D behind its start
    c.send("object.move", {"id": idxb, "start": 0.5 * D})              # butted against the left one
    step("crossfade.open centred", lambda: c.send("crossfade.open",
         {"left": idxa, "right": idxb, "width": 0.25 * D}))
    g = c.send("object.get", {"id": idxb})
    check("told only a width, the zone is shared out — the neighbour backs up by half of it",
          abs(g["start"] - 0.375 * D) < 1e-6, "start=%s, expected %s" % (g["start"], 0.375 * D))
    c.send("crossfade.close", {"left": idxa, "right": idxb})
    step("crossfade.open from the neighbour's edge", lambda: c.send("crossfade.open",
         {"left": idxa, "right": idxb, "width": 0.25 * D, "start": 0.5 * D}))
    gb = c.send("object.get", {"id": idxb})
    ga = c.send("object.get", {"id": idxa})
    check("anchored on the neighbour's edge, it does not move and the pulled side travels alone",
          abs(gb["start"] - 0.5 * D) < 1e-6
          and abs(ga["start"] + ga["duration"] - 0.75 * D) < 1e-6
          and abs(ga["fade_out"] - 0.25 * D) < 1e-6 and abs(gb["fade_in"] - 0.25 * D) < 1e-6,
          "left=%s right=%s" % (ga, gb))
    # And the two facing SHAPES stay each edge's own through it: the zone commands the LENGTH and
    # nothing else, which is what lets the created fade be the MIRROR of the one that was drawn
    # (`a^p` and `a^(1/p)`, reflected through the diagonal) instead of a copy of it.
    c.send("object.set_fade_curve", {"id": idxa, "out": "convex", "out_bend": 0.5})
    c.send("object.set_fade_curve", {"id": idxb, "in": "concave", "in_bend": 0.5})
    c.send("crossfade.open", {"left": idxa, "right": idxb, "width": 0.25 * D, "start": 0.5 * D})
    ga = c.send("object.get", {"id": idxa})
    gb = c.send("object.get", {"id": idxb})
    check("a bulged fade and its hollowed mirror survive the zone being laid again",
          ga["fade_out_curve"] == "convex" and abs(ga["fade_out_bend"] - 0.5) < 1e-9
          and gb["fade_in_curve"] == "concave" and abs(gb["fade_in_bend"] - 0.5) < 1e-9,
          "left=%s right=%s" % (ga["fade_out_curve"], gb["fade_in_curve"]))

    # Every fixture goes, the split's right-hand half included: the rows they occupy are the
    # timeline's LAST, and one left behind would move the floor the arrow assertions below stop at.
    step("remove the fade fixtures",
         lambda: c.send("object.remove", {"ids": [idf, idtr, idhd, idt, idc, idxa, idxb]
                                                 + (halves["ids"] if halves else [ids_])}))
    c.send("selection.clear")

    # --- the time selection slides across the rows (the bare arrows), moving nothing
    c.send("timesel.set", {"start": 0, "end": 1, "lane": 0, "lane_count": 2})
    before = c.send("object.get", {"id": ida})
    r = step("timesel.step_lane \u2193", lambda: c.send("timesel.step_lane", {"by": 1}))
    ts = r and r["time_selection"]
    check("\u2193 slides the passage one row down, its height and its span kept",
          ts and ts["lanes"] == [1, 2] and ts["start"] == 0 and ts["end"] == 1, str(ts))
    r = step("timesel.step_lane \u2193 again", lambda: c.send("timesel.step_lane", {"by": 1}))
    check("at the last row the timeline draws it stops, keeping the selection",
          r and r["moved"] is False and r["time_selection"]["lanes"] == [1, 2], str(r))
    r = step("timesel.step_lane \u2191", lambda: c.send("timesel.step_lane", {"by": -1}))
    check("\u2191 brings it back up", r and r["time_selection"]["lanes"] == [0, 1],
          str(r and r["time_selection"]))
    r = step("timesel.step_lane \u2191 at the top", lambda: c.send("timesel.step_lane", {"by": -1}))
    check("row 0 stops it too, and does not clip the selection",
          r and r["moved"] is False and r["time_selection"]["lanes"] == [0, 1], str(r))
    after = c.send("object.get", {"id": ida})
    check("and NOT ONE object moved — it is the frame that travels",
          after["lane"] == before["lane"] and after["start"] == before["start"],
          "%s → %s" % (before, after))
    c.send("timesel.clear")

    # --- the same arrows with OBJECTS selected and no range traced: the frame they FILL is
    #     adopted and travels, and the objects are let go of as it leaves them.
    c.send("selection.set", {"ids": [ida]})
    ga = c.send("object.get", {"id": ida})       # A is on row 0: ↑ has nowhere to go
    r = step("timesel.step_lane ↑ object", lambda: c.send("timesel.step_lane", {"by": -1}))
    check("at row 0 a press changes NOTHING, the object selection included",
          r and r["moved"] is False and r["count"] == 1 and "time_selection" not in r, str(r))
    r = step("timesel.step_lane ↓ object", lambda: c.send("timesel.step_lane", {"by": 1}))
    ts = r and r.get("time_selection")
    check("an object selection is read as the frame it fills, one row lower",
          ts and ts["lanes"] == [ga["display_lane"] + 1]
          and abs(ts["start"] - ga["start"]) < 1e-9
          and abs(ts["end"] - (ga["start"] + ga["duration"])) < 1e-9,
          "%s from %s" % (ts, ga))
    check("and the objects are let go of — the frame has left them", r and r["count"] == 0, str(r))
    moved = c.send("object.get", {"id": ida})
    check("the object itself has not budged",
          moved["lane"] == ga["lane"] and abs(moved["start"] - ga["start"]) < 1e-9,
          "%s → %s" % (ga, moved))
    c.send("timesel.clear")
    c.send("selection.clear")

    # --- with NOTHING selected the arrows are not idle either: a plain click lays a CARET, and it
    #     is that point of insertion which then walks the rows (same floor, same ceiling, no undo).
    r = step("caret.set row 1", lambda: c.send("caret.set", {"lane": 1, "time": 0.25}))
    check("a caret is laid where the click was, the selections let go of",
          r and r.get("caret", {}).get("lane") == 1 and r["count"] == 0
          and "time_selection" not in r, str(r))
    r = step("caret.step_lane ↓", lambda: c.send("caret.step_lane", {"by": 1}))
    check("↓ walks the caret one row down, its instant kept",
          r and r["moved"] is True and r["caret"]["lane"] == 2
          and abs(r["caret"]["time"] - 0.25) < 1e-9, str(r))
    r = step("caret.step_lane ↓ at the floor", lambda: c.send("caret.step_lane", {"by": 1}))
    check("the last row the timeline draws stops it, and the caret is kept",
          r and r["moved"] is False and r["caret"]["lane"] == 2, str(r))
    r = step("caret.step_lane ↑ ×3", lambda: c.send("caret.step_lane", {"by": -3}))
    check("row 0 stops it going up, without losing the caret",
          r and r["caret"]["lane"] == 0, str(r))
    c.send("selection.clear")

    # --- an infinite bus changes row: an empty one takes it, an occupied one refuses it,
    #     even by another bus (a full-width band would cover whatever is there).
    x1 = step("aux.create bus 1",  lambda: c.send("aux.create", {"start": 0, "end": 1, "lane": 4}))
    x2 = step("aux.create bus 2",  lambda: c.send("aux.create", {"start": 0, "end": 1, "lane": 6}))
    id1, id2 = x1["id"], x2["id"]
    step("object.set_infinite 1",  lambda: c.send("object.set_infinite", {"id": id1, "on": True}))
    r = step("object.set_infinite 2", lambda: c.send("object.set_infinite", {"id": id2, "on": True}))
    check("object.get reports the infinite", c.send("object.get", {"id": id1})["infinite"] is True)
    l2 = c.send("object.get", {"id": id2})["lane"]

    r = step("object.move bus, empty row", lambda: c.send("object.move", {"id": id1, "lane": 12}))
    check("an empty row simply takes it", r and r["lane"] == 12, str(r))
    try:
        c.send("object.move", {"id": id1, "lane": l2})
        check("a row holding another infinite bus refuses it", False, "it went through")
    except ObjekatError as e:
        check("a row holding another infinite bus refuses it", e.code == "invalid_state", e.code)
    try:
        c.send("object.move", {"id": id1, "lane": 0})   # row 0 carries object A
        check("a row holding matter refuses the band", False, "it went through")
    except ObjekatError as e:
        check("a row holding matter refuses the band", e.code == "invalid_state", e.code)
    check("and the refusal moved NOTHING",
          c.send("object.get", {"id": id1})["lane"] == 12
          and c.send("object.get", {"id": id2})["lane"] == l2
          and c.send("object.get", {"id": ida})["lane"] == 0)
    # --- a timeline cut does not concern an infinite bus: it is skipped whether it is named alone or
    #     together with finite objects, and nothing is superposed (no second bus appears).
    def inf_count():
        return len([o for o in c.send("object.list")["objects"]
                    if c.send("object.get", {"id": o["id"]}).get("infinite")])
    inf_n0 = inf_count()
    n_all0 = len(c.send("object.list")["objects"])
    ic = c.send("object.add", {"path": BIP, "lane": 40, "start": 0})["id"]
    icd = c.send("object.get", {"id": ic})["duration"]
    n_all1 = len(c.send("object.list")["objects"])
    r = c.send("object.split_at", {"ids": [id1], "seconds": 0.5 * icd})
    check("cutting an infinite bus alone produces nothing", r["count"] == 0, str(r))
    check("…no second bus appears (no superposition)",
          len(c.send("object.list")["objects"]) == n_all1 and inf_count() == inf_n0)
    r = c.send("object.split_at", {"ids": [id1, id2, ic], "seconds": 0.5 * icd})
    check("a multi-object cut splits the finite object and skips the buses",
          r["count"] == 2 and ic in r["ids"] and id1 not in r["ids"] and id2 not in r["ids"], str(r))
    check("…the buses are still two, and the clip became two pieces",
          inf_count() == inf_n0 and len(c.send("object.list")["objects"]) == n_all1 + 1)
    c.send("selection.set", {"ids": [id1]})
    r = c.send("object.split_at", {"ids": [id1], "seconds": 0.25 * icd, "keep": "left"})
    check("a directed cut (keep=left) leaves a selected infinite bus whole",
          r["count"] == 0 and c.send("object.get", {"id": id1})["infinite"] is True, str(r))
    c.send("selection.clear")
    # The clip pieces go away with the rest of this block's fixtures.
    inf_pieces = [o["id"] for o in c.send("object.list")["objects"] if o["lane"] == 40]
    step("object.remove cut fixtures", lambda: c.send("object.remove", {"ids": inf_pieces}))

    # The two buses go away again: the rest of the scenario lays its own auxes on these rows, and
    # a band left lying about would be one more sender in every `aux.list` below.
    step("object.remove buses", lambda: c.send("object.remove", {"ids": [id1, id2]}))
    c.send("selection.clear")

    # --- paste of N lanes onto a lane INSIDE an open group: the WHOLE batch lands in the group
    #     The target is the row the batch's first lane lands on. A clipboard of three lanes set down
    #     on a group's first sub-lane used to leave lane 1 (and the group's spare row) inside and
    #     spill the third lane onto the parent's rows; every lane now becomes a child, the group's
    #     lane span growing by itself, in ONE undo step. Fixture at high lanes so nothing else moves.
    pn_before = {o["id"] for o in c.send("object.list")["objects"]}
    def pn_add(lane, start):
        return c.send("object.add", {"path": BIP, "lane": lane, "start": start})["id"]
    pn_c1, pn_c2 = pn_add(400, 0.0), pn_add(400, 3 * D)
    pn_g = c.send("group.create", {"ids": [pn_c1, pn_c2]})["id"]
    c.send("group.expand", {"id": pn_g, "expanded": True})
    pn_src = [pn_add(410 + k, 0.0) for k in range(3)]
    def pn_children():
        return [o for o in c.send("object.list")["objects"] if o["parent"] == pn_g]
    def pn_top():
        return {o["id"] for o in c.send("object.list")["objects"] if o["parent"] is None}
    pn_top0 = pn_top()
    check("paste fixture: a group of two children on sub-lane 0",
          sorted(o["lane"] for o in pn_children()) == [0, 0], str(pn_children()))
    c.send("selection.set", {"ids": pn_src})
    step("clipboard.copy 3 lanes", lambda: c.send("clipboard.copy"))
    pn_first = c.send("object.get", {"id": pn_c1})["display_lane"]
    step("caret.set on the group's first sub-lane",
         lambda: c.send("caret.set", {"lane": pn_first, "time": 1.5 * D}))
    step("clipboard.paste 3 lanes into a group", lambda: c.send("clipboard.paste"))
    kids = pn_children()
    check("all three lanes landed INSIDE the group (2 + 3 children)", len(kids) == 5, str(kids))
    check("...on consecutive sub-lanes 0, 1, 2 from the target down",
          sorted({o["lane"] for o in kids}) == [0, 1, 2], str(sorted(o["lane"] for o in kids)))
    check("...nothing spilled onto the top level", pn_top() == pn_top0, str(pn_top() - pn_top0))
    check("...the group's existing children stayed on sub-lane 0",
          all(c.send("object.get", {"id": i})["lane"] == 0 for i in (pn_c1, pn_c2)))
    step("edit.undo the paste", lambda: c.send("edit.undo"))
    check("ONE undo takes the whole batch away", len(pn_children()) == 2 and pn_top() == pn_top0,
          str(pn_children()))
    # A single lane onto the same sub-lane is unchanged: one child, on the target sub-lane.
    c.send("selection.set", {"ids": [pn_src[0]]})
    c.send("clipboard.copy")
    c.send("caret.set", {"lane": pn_first, "time": 1.5 * D})
    c.send("clipboard.paste")
    check("a single lane still lands in the group on the target sub-lane",
          len(pn_children()) == 3 and sorted(o["lane"] for o in pn_children()) == [0, 0, 0],
          str(pn_children()))
    c.send("selection.clear")
    # Top-level only: removing the group takes its children with it.
    pn_gone = [i for i in pn_top() if i not in pn_before]
    step("object.remove paste fixtures",
         lambda: c.send("object.remove", {"ids": pn_gone}))

    # --- stems
    s = step("stem.add",     lambda: c.send("stem.add", {"name": "Voice", "format": "mono"}))
    sid = s["id"]
    step("stem.list",         lambda: c.send("stem.list"))
    step("stem.assign",       lambda: c.send("stem.assign", {"stem": sid, "ids": [ida]}))
    step("gain of a stem",    lambda: c.send("plugin.add_gain_stage", {"host": sid, "face": "gain", "gain_db": -3}))
    step("stem.mute",         lambda: c.send("stem.mute", {"id": sid, "muted": True}))
    step("stem.mute off",     lambda: c.send("stem.mute", {"id": sid, "muted": False}))
    step("stem.route_to_main", lambda: c.send("stem.route_to_main", {"id": sid, "on": False}))
    step("stem.rename",       lambda: c.send("stem.rename", {"id": sid, "name": "Lead voice"}))
    step("stem.recolor",      lambda: c.send("stem.recolor", {"id": sid, "color_index": 5}))
    step("stem.level",        lambda: c.send("stem.level"))

    # --- groups
    g = step("group.create",  lambda: c.send("group.create", {"ids": [ida, idb]}))
    gid = g["id"]
    step("group.expand",      lambda: c.send("group.expand", {"id": gid, "expanded": True}))
    step("group.eject",       lambda: c.send("group.eject", {"ids": [ida], "lane": 3}))
    step("group.reparent",    lambda: c.send("group.reparent", {"ids": [ida], "group": gid}))
    step("group.disband",     lambda: c.send("group.disband", {"id": gid}))

    # --- time selection + aux + sends
    step("timesel.set",       lambda: c.send("timesel.set", {"start": 0, "end": 2, "lane": 5}))
    aux = step("aux.create",  lambda: c.send("aux.create", {"start": 0, "end": 2, "lane": 5}))
    step("aux.list",          lambda: c.send("aux.list"))
    if aux:
        step("send.set_level", lambda: c.send("send.set_level", {"id": ida, "aux": aux["id"], "db": -6}))
        step("send.enable",   lambda: c.send("send.enable", {"id": ida, "aux": aux["id"], "enabled": False}))
        sl = step("send.list", lambda: c.send("send.list", {"id": ida}))
        # `automated` says whether a CURVE drives the level. Nothing has laid one here, so it
        # answers false — what this asserts is that the key EXISTS and that a free send is not
        # reported locked. The lock itself is NOT reachable from a script: the command API has no
        # door onto the automations at all (no `automation.*` family), so nothing headless can lay
        # the point that would close it. @see CLAUDE.md, the debt of 16 September 2026.
        send0 = sl and sl["sends"][0]
        check("send.list says whether a curve holds the level",
              send0 is not None and send0.get("automated") is False, str(send0))
        # The hand's own door: relative, over the SELECTION, and it names what it left alone.
        c.send("send.enable", {"id": ida, "aux": aux["id"], "enabled": True})
        c.send("send.set_level", {"id": ida, "aux": aux["id"], "db": -6})
        r = step("send.adjust_level", lambda: c.send("send.adjust_level",
                 {"aux": aux["id"], "db": 3, "ids": [ida]}))
        check("a free send follows the hand, and is not among the locked",
              r and r["count"] == 1 and r["locked"] == [], str(r))
        check("and the level really moved",
              abs(c.send("send.list", {"id": ida})["sends"][0]["level_db"] + 3) < 1e-4,
              str(c.send("send.list", {"id": ida})["sends"][0]["level_db"]))

    # --- MIDI
    m = step("midi.create_clip", lambda: c.send("midi.create_clip", {"start": 4, "end": 6, "lane": 6}))
    if m:
        mid = m["id"]
        note = step("midi.add_note", lambda: c.send("midi.add_note",
                    {"id": mid, "pitch": 60, "start_beat": 0, "length_beats": 1}))
        step("midi.list_notes", lambda: c.send("midi.list_notes", {"id": mid}))
        if note:
            nid = note["note"]["id"]
            step("midi.update_note", lambda: c.send("midi.update_note",
                 {"id": mid, "note_id": nid, "velocity": 80, "pitch": 64}))
            step("midi.transpose", lambda: c.send("midi.transpose",
                 {"semitones": 12, "note_ids": [nid]}))
            step("midi.delete_notes", lambda: c.send("midi.delete_notes",
                 {"id": mid, "note_ids": [nid]}))

    # --- plugins (a cached catalogue, no scan)
    av = step("plugin.list_available", lambda: c.send("plugin.list_available"))
    if av and av["count"]:
        name = av["plugins"][0]["identifier"]
        added = step("plugin.add", lambda: c.send("plugin.add", {"host": ida, "identifier": name}))
        step("plugin.list",   lambda: c.send("plugin.list", {"host": ida}))
        if added:
            pid = added["plugin"]["id"]
            step("plugin.get_params", lambda: c.send("plugin.get_params", {"plugin": pid}))
            step("plugin.toggle", lambda: c.send("plugin.toggle", {"host": ida, "plugin": pid}))
            step("plugin.copy",  lambda: c.send("plugin.copy", {"from": ida, "plugin": pid, "to": sid}))
            step("plugin.remove", lambda: c.send("plugin.remove", {"host": ida, "plugin": pid}))
    else:
        print("  (empty plugin catalogue — the plugin family is not exercised)")

    # --- clipboard
    step("selection.set",     lambda: c.send("selection.set", {"ids": [ida]}))
    step("clipboard.copy",    lambda: c.send("clipboard.copy"))
    step("clipboard.paste",   lambda: c.send("clipboard.paste"))
    step("timesel.set 2",     lambda: c.send("timesel.set", {"start": 0, "end": 1, "lanes": [0, 1]}))
    step("timesel.copy",      lambda: c.send("timesel.copy"))
    step("timesel.delete",    lambda: c.send("timesel.delete"))
    step("edit.undo",         lambda: c.send("edit.undo"))

    # --- consolidated objects (an asynchronous bake)
    step("selection.set B",   lambda: c.send("selection.set", {"ids": [idb]}))
    sh = step("consolidate.make",  lambda: c.send("consolidate.make", {"id": idb}))
    if sh:
        step("job.wait",      lambda: c.send("job.wait", {"id": sh["job_id"], "timeout_ms": 30000}))
        lst = step("consolidate.list", lambda: c.send("consolidate.list"))
        if lst and lst["count"]:
            # The old `definition.*` names, kept as hidden aliases (@see plan_consolidate.md Q1):
            # resolved transparently by `execute`, read here BEFORE anything below changes the
            # registry's state, so the two answers are directly comparable.
            old_list = step("definition.list (alias)", lambda: c.send("definition.list"))
            if old_list:
                check("definition.list == consolidate.list", old_list == lst, (old_list, lst))
            pl = lst["definitions"][0]["placements"]
            if pl:
                step("consolidate.edit_begin", lambda: c.send("consolidate.edit_begin", {"placement": pl[0]}))
                step("consolidate.state",  lambda: c.send("consolidate.state"))
                step("consolidate.edit_cancel", lambda: c.send("consolidate.edit_cancel", {"discard": True}))
                step("consolidate.unmake", lambda: c.send("consolidate.unmake", {"placement": pl[0]}))

    # --- object colour: a free colour (color_hex), the old pastel (color_index), undo, file, shared
    def col(i):
        o = c.send("object.get", {"id": i})
        return o.get("color_hex"), o.get("color_index")
    cx = step("colour: object.add", lambda: c.send("object.add", {"path": BIP, "lane": 7, "start": 30.0}))
    if cx:
        icx = cx["id"]
        check("colour: none at first", col(icx) == (None, None), col(icx))
        r = step("object.set_color hex", lambda: c.send("object.set_color", {"ids": [icx], "color_hex": "#ff2d2d"}))
        check("colour: answer carries the hex", r and r.get("color_hex") == "#FF2D2D" and r.get("count") == 1, r)
        check("colour: get = hex, no index", col(icx) == ("#FF2D2D", None), col(icx))
        listed = [o for o in c.send("object.list")["objects"] if o["id"] == icx]
        check("colour: object.list carries color_hex", listed and listed[0].get("color_hex") == "#FF2D2D", listed)
        step("object.set_color index", lambda: c.send("object.set_color", {"ids": [icx], "color_index": 5}))
        check("colour: index replaces the hex", col(icx) == (None, 5), col(icx))
        step("object.set_color index 15", lambda: c.send("object.set_color", {"ids": [icx], "color_index": 15}))
        check("colour: index 0..15 still works", col(icx) == (None, 15), col(icx))
        for bad in ({"ids": [icx], "color_index": 16}, {"ids": [icx], "color_hex": "red"},
                    {"ids": [icx], "color_hex": "#12345"}):
            try:
                c.send("object.set_color", bad)
                check("colour: refused %s" % bad, False, "accepted")
            except ObjekatError:
                check("colour: refused %s" % (list(bad.items())[1],), True)
        check("colour: a refusal changes nothing", col(icx) == (None, 15), col(icx))
        step("object.set_color hex 2", lambda: c.send("object.set_color", {"ids": [icx], "color_hex": "00C8FF"}))
        check("colour: hex without # accepted, index cleared", col(icx) == ("#00C8FF", None), col(icx))
        step("edit.undo (colour)", lambda: c.send("edit.undo"))
        check("colour: undo restores the pastel", col(icx) == (None, 15), col(icx))
        step("edit.redo (colour)", lambda: c.send("edit.redo"))
        check("colour: redo restores the hex", col(icx) == ("#00C8FF", None), col(icx))
        step("object.set_color reset", lambda: c.send("object.set_color", {"ids": [icx]}))
        check("colour: no argument = back to the stem's colour", col(icx) == (None, None), col(icx))
        step("edit.undo (reset)", lambda: c.send("edit.undo"))
        check("colour: undo of the reset", col(icx) == ("#00C8FF", None), col(icx))
        # file: written as "#RRGGBB", read back
        c.send("object.set_color", {"ids": [icx], "color_hex": "#FF8A00"})
        c.send("project.save")
        txt = open(PROJ).read()
        check("colour: file carries colorHex as text", '"colorHex" : "#FF8A00"' in txt, "colorHex missing")
        check("colour: file format 41", json.load(open(PROJ)).get("version", 0) >= 41)
        c.send("project.open", {"path": PROJ})
        c.send("wait_idle", {"timeout_ms": 30000})
        check("colour: reopened", col(icx) == ("#FF8A00", None), col(icx))
        # a consolidated definition: the colour is synchronised across its placements
        sh = step("colour: consolidate.make", lambda: c.send("consolidate.make", {"id": icx}))
        if sh:
            step("colour: job.wait", lambda: c.send("job.wait", {"id": sh["job_id"], "timeout_ms": 30000}))
            lst = c.send("consolidate.list")
            pls = [p for d in lst["definitions"] for p in d["placements"] if p == icx or True]
            if pls:
                p0 = pls[-1]
                p1 = c.send("object.duplicate", {"ids": [p0]})["ids"][0]
                c.send("object.set_color", {"ids": [p0], "color_hex": "#00FF5A"})
                check("colour: placement 0", col(p0) == ("#00FF5A", None), col(p0))
                check("colour: placement 1 follows", col(p1) == ("#00FF5A", None), col(p1))
                c.send("object.set_color", {"ids": [p1], "color_index": 3})
                check("colour: placement 0 follows the other way", col(p0) == (None, 3), col(p0))
                step("edit.undo (shared colour)", lambda: c.send("edit.undo"))
                check("colour: one undo restores both",
                      col(p0) == ("#00FF5A", None) and col(p1) == ("#00FF5A", None), (col(p0), col(p1)))

    # absent from bare `help`, and `help name=` names the canonical command an alias points to.
    helped = step("help",     lambda: c.send("help"))
    if helped:
        check("definition.* absent from help",
              not any(cmd["name"].startswith("definition.") for cmd in helped["commands"]),
              "an old alias leaked into the bare listing")
    aliased_help = step("help name=definition.make", lambda: c.send("help", {"name": "definition.make"}))
    if aliased_help:
        check("definition.make alias_of consolidate.make",
              aliased_help.get("alias_of") == "consolidate.make", aliased_help)

    # --- the format notice and export (an asynchronous render)
    step("project.schema",    lambda: c.send("project.schema"))
    # One export at a time (the API refuses the second): every render is waited for.
    def render(label, params):
        r = step(label, lambda: c.send("export.run", params))
        if r:
            step("  job.wait", lambda: c.send("job.wait", {"id": r["job_id"], "timeout_ms": 60000}))
        return r

    out = lambda n: os.path.join(os.path.dirname(PROJ), n)
    render("export.run", {})
    step("export.status",     lambda: c.send("export.status"))
    render("export.run range", {"format": "wav", "sample_rate": 48000,
                                "start": 0.0, "end": 0.5, "path": out("range.wav")})
    # Musical times + laying the markers, then rendering the IN/OUT zone thus laid.
    render("export.run bars", {"format": "wav", "set_markers": True,
                               "start": "1:1:0", "end": "2:1:0", "path": out("bars.wav")})
    render("export.run inout", {"format": "wav", "range": "inout", "path": out("io.wav")})

    step("wait_idle",         lambda: c.send("wait_idle", {"timeout_ms": 10000}))
    step("perf.census",       lambda: c.send("perf.census"))
    step("app.dialogs",       lambda: c.send("app.dialogs"))

print("\n=== %d OK, %d FAILED ===" % (ok, ko))
sys.exit(1 if ko else 0)
