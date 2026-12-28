#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Comments held by a group (Lot D) — a scenario that ASSERTS rather than replaying.

A group carries its own comments (`SoundObject.comments`): their time is ABSOLUTE like a child's,
their row is a row of the group's band. What this suite is out to prove, through the command API
alone, is that they behave like the group's children where it matters (a move and a copy carry
them, a trim leaves them, a cut gives them whole to the side where they start, a ripple slides
them, a dissolution brings them up) and that comments can be copied, pasted, duplicated, selected
together with objects, taken by a time selection, carried across tabs, saved, migrated from
session format 41/42 and kept by a consolidated object.

    # 1. launch the app with the API, on a SHORT socket (a system limit: 103 bytes) and a FRESH
    #    instance per suite (a state leaks between scenarios chained on one process).
    objekat.app/Contents/MacOS/objekat --headless --api --no-audio --no-recent --socket=/tmp/oc.sock

    # 2. replay
    ./scenario_group_comments.py /tmp/oc.sock

    (add `--diag-log` to the launch line for T37 to read the journal of the migration: it is written
    to ~/Library/Logs/Objekat/sessions/*.log, or under `--diag-dir=<folder>` + OBJEKAT_DIAG_DIR)

Written for the plan `docs/plan_retouches_2026-12-06_D_commentaires_groupe.md` (section 8.3,
T1-T39). WRITTEN, NOT RUN: it was authored on a machine where the campaign was not to be run.
Every test sits in its own function and an exception in one is reported as a failure of THAT test
instead of aborting the others. What a headless run cannot prove (the hand's gestures: dragging a
comment to another frame, the Option copy, the mixed drag, the previews) is NOT here: see section
8.4 of the plan.

Fixture shared by most tests: two clips (lane 0 at 2.0 s, lane 1 at 4.0 s; the fixture is a 0.4 s
beep), grouped and unfolded; the group runs [gs, gs + gd], and the comment C sits IN it, at
gs + 1.0, one second long, on the first row of the group's band.

Exit: 0 if every assertion passes, 1 otherwise.
"""

import glob
import json
import os
import re
import sys
import tempfile
import uuid

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient, ObjekatError

if len(sys.argv) != 2:
    print(__doc__)
    sys.exit(2)

SOCK = sys.argv[1]
FIXTURE = os.path.join(HERE, "fixtures", "bip.wav")

fails = []


def check(label, ok, detail=""):
    if ok:
        print("ok    " + label)
    else:
        fails.append(label)
        print("FAIL  %s  %s" % (label, detail))


def approx(a, b, eps=1e-6):
    return a is not None and b is not None and abs(a - b) < eps


def test(title):
    """Runs the decorated function at once; an exception is a failure of this test only.
    `FROM=40` in the environment skips the tests numbered below 40 (the lot I block, alone)."""
    def deco(fn):
        m = re.match(r"T(\d+)", title)
        if m and int(m.group(1)) < int(os.environ.get("FROM", "0")):
            return fn
        print("--- " + title)
        try:
            fn()
        except Exception as e:  # noqa: BLE001 - a scenario reports, it does not abort
            check(title + " (raised)", False, "%s: %s" % (type(e).__name__, e))
        return fn
    return deco


with ObjekatClient(SOCK, timeout=180) as c:

    def cmd(_cmd_name, **params):
        return c.send(_cmd_name, params or None)

    # ── readings ───────────────────────────────────────────────────────────────────────────
    def lst():
        return cmd("comment.list")["comments"]

    def cget(cid):
        found = [x for x in lst() if x["id"] == cid]
        return found[0] if found else None

    def timeline_comments():
        return [x for x in lst() if x["parent"] is None]

    def objs():
        return cmd("object.list")["objects"]

    def obj(oid):
        return cmd("object.get", id=oid)

    def start_of(oid):
        return obj(oid)["start"]

    def child_lanes(gid):
        return sorted(o["display_lane"] for o in objs() if o["parent"] == gid)

    def obj_exists(oid):
        return any(o["id"] == oid for o in objs())

    def undo():
        return cmd("edit.undo")

    def redo():
        return cmd("edit.redo")

    def select_comments(ids, mode="replace"):
        return cmd("marker.select", items=[{"comment": i} for i in ids], mode=mode)

    def selected_comment_ids():
        sel = cmd("marker.selection")
        return [it.get("comment") or it.get("id") for it in sel["items"]
                if it.get("kind") == "comment"]

    def selected_object_ids():
        return cmd("selection.get")["ids"]

    # ── fixtures ───────────────────────────────────────────────────────────────────────────
    def bare():
        cmd("project.new")

    def clip(lane, start):
        oid = cmd("object.add", path=FIXTURE, lane=lane, start=start)["id"]
        cmd("wait_idle", timeout_ms=5000)
        return oid

    def new_fixture(second_start=4.0, expanded=True):
        cmd("project.new")
        a = clip(0, 2.0)
        b = clip(1, second_start)
        g = cmd("group.create", ids=[a, b])["id"]
        cmd("group.expand", id=g, expanded=expanded)
        og = obj(g)
        gs, gd = og["start"], og["duration"]
        cid = cmd("comment.create", **{"from": gs + 1.0, "to": gs + 2.0, "lane": 0,
                                       "parent": g, "text": "C"})["comment"]
        return {"a": a, "b": b, "g": g, "gs": gs, "gd": gd, "c": cid}

    def save_to(name):
        folder = tempfile.mkdtemp(prefix="objekat-group-comments-")
        path = os.path.join(folder, name + ".objekat.json")
        cmd("project.save_as", path=path)
        return path

    def read_doc(path):
        with open(path) as f:
            return json.load(f)

    def write_doc(path, doc):
        with open(path, "w") as f:
            json.dump(doc, f)

    def reopen(path):
        cmd("project.new")
        cmd("project.open", path=path)
        cmd("wait_idle", timeout_ms=10000)

    def item_by_id(items, oid):
        for it in items:
            if it.get("id") == oid:
                return it
            kind = it.get("kind") or {}
            inner = kind.get("group", {}).get("children") if isinstance(kind, dict) else None
            if inner:
                found = item_by_id(inner, oid)
                if found:
                    return found
        return None

    info = cmd("app.info")
    check("--no-recent honoured", info.get("records_recent_projects") is False,
          str(info.get("records_recent_projects")))

    # ══════════════════════════════════════════════════════════════════════════════════════
    # Retour 1 — trim and what resembles it: the comment is NOT carried by an edge
    # ══════════════════════════════════════════════════════════════════════════════════════
    @test("T1 trim the group's in by 0.5 s: the comment stays where it is")
    def _():
        f = new_fixture()
        cmd("object.trim", id=f["g"], start=f["gs"] + 0.5, duration=f["gd"] - 0.5)
        got = cget(f["c"])
        check("T1 abs_start(C) unchanged", approx(got["abs_start"], f["gs"] + 1.0),
              str(got["abs_start"]))
        check("T1 control: the surviving child did not move", approx(start_of(f["b"]), 4.0),
              str(start_of(f["b"])))

    @test("T2 trim past the comment: it is still there, and still drawn")
    def _():
        f = new_fixture()
        cmd("object.trim", id=f["g"], start=f["gs"] + 1.5, duration=f["gd"] - 1.5)
        got = cget(f["c"])
        check("T2 abs_start(C) unchanged", approx(got["abs_start"], f["gs"] + 1.0),
              str(got and got["abs_start"]))
        check("T2 C is listed and drawn (display_lane not null)",
              got is not None and got["display_lane"] is not None, str(got))
        cmd("object.trim", id=f["g"], start=f["gs"], duration=f["gd"])
        again = cget(f["c"])
        check("T2 opening the trim again: identical", again is not None
              and approx(again["abs_start"], f["gs"] + 1.0)
              and approx(again["duration"], 1.0), str(again))

    @test("T3 undo / redo of a trim: the comment is stable at every step")
    def _():
        f = new_fixture()
        cmd("object.trim", id=f["g"], start=f["gs"] + 0.5, duration=f["gd"] - 0.5)
        check("T3 after the trim", approx(cget(f["c"])["abs_start"], f["gs"] + 1.0))
        undo()
        check("T3 after undo", approx(cget(f["c"])["abs_start"], f["gs"] + 1.0)
              and approx(start_of(f["g"]), f["gs"]), str(cget(f["c"])))
        redo()
        check("T3 after redo", approx(cget(f["c"])["abs_start"], f["gs"] + 1.0))
        # Not asserted here: that the journal says `patched` and not `rebuilt` for the group
        # (read ~/Library/Logs/Objekat/LATEST.md by hand, line `[UNDO]`).

    @test("T4 a LOOPING group: the comment follows the content by the children's shift")
    def _():
        f = new_fixture()
        cmd("object.set_loop", id=f["g"], enabled=True)
        before_child = start_of(f["b"])
        before_c = cget(f["c"])["abs_start"]
        cmd("object.trim", id=f["g"], start=f["gs"] + 0.5, duration=f["gd"] - 0.5)
        shift_child = start_of(f["b"]) - before_child
        shift_c = cget(f["c"])["abs_start"] - before_c
        check("T4 C shifted exactly like the children", approx(shift_c, shift_child, 1e-6),
              "comment %.6f / child %.6f" % (shift_c, shift_child))

    @test("T5 a clip laid over the group's head at the parent level: C does not move")
    def _():
        f = new_fixture()
        lane = obj(f["g"])["lane"]
        cmd("object.add", path=FIXTURE, lane=lane, start=f["gs"] + 0.1)
        cmd("wait_idle", timeout_ms=5000)
        got = cget(f["c"])
        check("T5 C still there, same absolute start",
              got is not None and approx(got["abs_start"], f["gs"] + 1.0), str(got))

    @test("T6 moving the group by +5 s: the comment follows")
    def _():
        f = new_fixture()
        cmd("object.move", id=f["g"], start=f["gs"] + 5.0)
        got = cget(f["c"])
        check("T6 C moved by +5", approx(got["abs_start"], f["gs"] + 6.0), str(got["abs_start"]))
        check("T6 start_in_group unchanged", approx(got["start_in_group"], 1.0),
              str(got["start_in_group"]))

    # ══════════════════════════════════════════════════════════════════════════════════════
    # Cut, ripple, insert time, dissolution, heal
    # ══════════════════════════════════════════════════════════════════════════════════════
    def cut_group(f, offset, **options):
        cmd("object.split_at", seconds=f["gs"] + offset, ids=[f["g"]], **options)
        got = cget(f["c"])
        return got

    @test("T7 cut just BEFORE the comment: it goes to the RIGHT half")
    def _():
        f = new_fixture()
        got = cut_group(f, 0.9)
        check("T7 C is held by the right half (not the original id)",
              got is not None and got["parent"] not in (None, f["g"]), str(got))
        check("T7 same absolute start", got is not None and approx(got["abs_start"], f["gs"] + 1.0))

    @test("T8 cut in the MIDDLE of the comment: it stays LEFT, whole")
    def _():
        f = new_fixture()
        got = cut_group(f, 1.5)
        check("T8 C stays on the left half", got is not None and got["parent"] == f["g"], str(got))
        check("T8 still one second long", got is not None and approx(got["duration"], 1.0),
              str(got and got["duration"]))
        check("T8 no copy was made", len(lst()) == 1, str(len(lst())))

    @test("T9 cut exactly AT the comment's start: it goes RIGHT")
    def _():
        f = new_fixture()
        got = cut_group(f, 1.0)
        check("T9 C is held by the right half",
              got is not None and got["parent"] not in (None, f["g"]), str(got))

    @test("T10 cut of a LOOPING group: the right half gets a shifted COPY (fresh id)")
    def _():
        f = new_fixture()
        cmd("object.set_loop", id=f["g"], enabled=True)
        cmd("object.split_at", seconds=f["gs"] + 1.3, ids=[f["g"]])
        every = lst()
        check("T10 two comments now (the original and the copy)", len(every) == 2, str(every))
        check("T10 held by two different groups", len({x["parent"] for x in every}) == 2,
              str([x["parent"] for x in every]))
        check("T10 two different ids", len({x["id"] for x in every}) == 2)
        check("T10 the original is still on the left half and was not moved",
              cget(f["c"]) is not None and cget(f["c"])["parent"] == f["g"]
              and approx(cget(f["c"])["abs_start"], f["gs"] + 1.0))

    @test("T11 ripple delete inside the group: C slides back, a comment in the hole goes")
    def _():
        f = new_fixture()
        hole = cmd("comment.create", **{"from": f["gs"] + 0.3, "to": f["gs"] + 0.5, "lane": 0,
                                        "parent": f["g"], "text": "in the hole"})["comment"]
        out = cmd("comment.create", **{"from": 20.0, "to": 21.0, "lane": 5, "text": "elsewhere"})["comment"]
        cmd("timesel.set", start=f["gs"] + 0.2, end=f["gs"] + 0.6, lanes=child_lanes(f["g"]))
        cmd("timesel.ripple_delete")
        got = cget(f["c"])
        check("T11 C slid back by 0.4 s", got is not None and approx(got["abs_start"], f["gs"] + 0.6),
              str(got and got["abs_start"]))
        check("T11 the comment that started in the hole is gone", cget(hole) is None)
        check("T11 the timeline's own comment, out of scope, did not move",
              cget(out) is not None and approx(cget(out)["abs_start"], 20.0))

    @test("T12 insert time inside the group before C: C advances by the length inserted")
    def _():
        f = new_fixture()
        cmd("timesel.set", start=f["gs"] + 0.5, end=f["gs"] + 0.9, lanes=child_lanes(f["g"]))
        cmd("timesel.insert_time")
        got = cget(f["c"])
        check("T12 C advanced by 0.4 s", got is not None and approx(got["abs_start"], f["gs"] + 1.4),
              str(got and got["abs_start"]))

    @test("T13 disbanding the group: the comments come up to the timeline, negative time kept")
    def _():
        f = new_fixture()
        later = cmd("comment.create", **{"from": f["gs"] + 1.5, "to": f["gs"] + 1.9, "lane": 0,
                                         "parent": f["g"], "text": "above zero"})["comment"]
        path = save_to("negative")
        doc = read_doc(path)
        g_item = item_by_id(doc["items"], f["g"])
        for cm in g_item["comments"]:
            if cm["id"] == f["c"]:
                cm["startTime"] = -0.5          # Q-D1: a negative time is legal and is kept
        write_doc(path, doc)
        reopen(path)
        before_lane = obj(f["a"])["lane"]
        cmd("group.disband", id=f["g"])
        got = cget(f["c"])
        check("T13 the comment is on the timeline", got is not None and got["parent"] is None, str(got))
        check("T13 its negative time is kept (Q-D1)", got is not None and approx(got["abs_start"], -0.5),
              str(got and got["abs_start"]))
        check("T13 it sits on the row its sibling clip took", got is not None
              and got["lane"] == obj(f["a"])["lane"], "%s / %s" % (got and got["lane"], before_lane))
        check("T13 a comment above zero keeps its absolute start",
              cget(later) is not None and approx(cget(later)["abs_start"], f["gs"] + 1.5))

    @test("T14 healing two groups that each carry a comment: both land in the merged group")
    def _():
        f = new_fixture()
        r = cmd("object.split_at", seconds=f["gs"] + 1.2, ids=[f["g"]], window_only=True)
        right = [p for p in r["ids"] if p != f["g"]][0]
        d = cmd("comment.create", **{"from": f["gs"] + 1.6, "to": f["gs"] + 2.0, "lane": 0,
                                     "parent": right, "text": "D"})["comment"]
        cmd("group.heal", ids=[f["g"], right])
        c_after, d_after = cget(f["c"]), cget(d)
        check("T14 both comments are held by the surviving group",
              c_after is not None and d_after is not None
              and c_after["parent"] == f["g"] and d_after["parent"] == f["g"],
              str((c_after, d_after)))
        check("T14 at the same instants", approx(c_after["abs_start"], f["gs"] + 1.0)
              and approx(d_after["abs_start"], f["gs"] + 1.6))

    # ══════════════════════════════════════════════════════════════════════════════════════
    # Copy / paste / duplicate
    # ══════════════════════════════════════════════════════════════════════════════════════
    def laid_note(text="note", start=10.0, lane=3, duration=1.0, color=None):
        n = cmd("comment.create", **{"from": start, "to": start + duration, "lane": lane,
                                     "text": text})["comment"]
        if color is not None:
            cmd("comment.set_color", comment=n, color_index=color)
        return n

    @test("T15 copy a timeline comment, paste it at the caret; one undo")
    def _():
        bare()
        n = laid_note("hello", 10.0, 3, 1.5, color=4)
        select_comments([n])
        cmd("edit.copy")
        cmd("selection.click", lane=5, time=20.0)
        cmd("edit.paste")
        notes = timeline_comments()
        check("T15 two comments", len(notes) == 2, str(len(notes)))
        new = [x for x in notes if x["id"] != n]
        check("T15 same text, colour and duration", len(new) == 1 and new[0]["text"] == "hello"
              and new[0]["color_index"] == 4 and approx(new[0]["duration"], 1.5), str(new))
        check("T15 laid at the caret (20 s, row 5)", len(new) == 1 and approx(new[0]["abs_start"], 20.0)
              and new[0]["display_lane"] == 5, str(new))
        undo()
        check("T15 one undo: back to one", len(timeline_comments()) == 1)

    @test("T16 cut a comment, paste it back: one undo per gesture")
    def _():
        bare()
        n = laid_note("cut me", 10.0, 3)
        select_comments([n])
        cmd("edit.cut")
        check("T16 cut: none left", len(timeline_comments()) == 0)
        cmd("selection.click", lane=2, time=14.0)
        cmd("edit.paste")
        check("T16 paste: one again", len(timeline_comments()) == 1)
        undo()
        check("T16 ONE undo undoes the paste", len(timeline_comments()) == 0)

    @test("T17 paste with the caret in an open group's band: the comment is held by that group")
    def _():
        f = new_fixture()
        n = laid_note("to the band", 30.0, 8)
        select_comments([n])
        cmd("edit.copy")
        row = child_lanes(f["g"])[0]
        cmd("selection.click", lane=row, time=f["gs"] + 1.0)
        cmd("edit.paste")
        held = [x for x in lst() if x["parent"] == f["g"] and x["id"] != f["c"]]
        check("T17 a new comment is held by the group", len(held) == 1, str(lst()))

    @test("T18 copy a group that carries a comment: the copy carries a copy")
    def _():
        f = new_fixture()
        cmd("selection.set", ids=[f["g"]])
        cmd("clipboard.copy")
        cmd("timesel.set", start=20.0, end=21.0, lane=10)
        cmd("clipboard.paste")
        every = lst()
        check("T18 two comments", len(every) == 2, str(every))
        copy = [x for x in every if x["id"] != f["c"]]
        check("T18 the copy is held by ANOTHER group, with another id",
              len(copy) == 1 and copy[0]["parent"] not in (None, f["g"]), str(copy))
        check("T18 same offset from its group", len(copy) == 1 and approx(copy[0]["start_in_group"], 1.0),
              str(copy))
        orig = cget(f["c"])
        check("T18 the original is intact", orig is not None and orig["parent"] == f["g"]
              and approx(orig["abs_start"], f["gs"] + 1.0))

    def mixed_fixture():
        """A clip X at lane 0 / 2.0 s, a timeline comment N at 2.0 s on row 1; both selected."""
        bare()
        x = clip(0, 2.0)
        n = cmd("comment.create", **{"from": 2.0, "to": 3.0, "lane": 1, "text": "N"})["comment"]
        cmd("selection.set", ids=[x])
        select_comments([n], mode="toggle")
        return x, n

    @test("T19 a mixed selection: both are copied, pasted and selected together")
    def _():
        x, n = mixed_fixture()
        check("T19 selection.get shows the object", x in selected_object_ids(), str(selected_object_ids()))
        check("T19 marker.selection shows the comment", n in selected_comment_ids(),
              str(selected_comment_ids()))
        cmd("clipboard.copy")
        cmd("timesel.set", start=10.0, end=11.0, lane=0)
        pasted = cmd("clipboard.paste")
        new_objs = [i for i in selected_object_ids() if i != x]
        new_notes = [i for i in selected_comment_ids() if i != n]
        check("T19 one object and one comment pasted", len(new_objs) == 1 and len(new_notes) == 1,
              str(pasted))
        if new_objs and new_notes:
            note = cget(new_notes[0])
            check("T19 same time offset and rows as the original pair",
                  approx(note["abs_start"], start_of(new_objs[0])) and note["display_lane"] == 1,
                  str((note, start_of(new_objs[0]))))
        check("T19 the selection after the paste is mixed too",
              bool(selected_object_ids()) and bool(selected_comment_ids()))

    @test("T20 duplicate (cmd+D) a comment alone, then a mixed selection: copies go to the end")
    def _():
        bare()
        n = laid_note("dup", 10.0, 2, 2.0)
        select_comments([n])
        r = cmd("object.duplicate")
        copies = [x for x in timeline_comments() if x["id"] != n]
        check("T20 one copy, placed at the end of the original", len(copies) == 1
              and approx(copies[0]["abs_start"], 12.0), str(copies))
        check("T20 the answer names it", len(r.get("comment_ids", [])) == 1, str(r))
        x, m = mixed_fixture()
        before = len(timeline_comments())
        cmd("object.duplicate")
        check("T20 mixed: one more comment and one more object",
              len(timeline_comments()) == before + 1 and len([o for o in objs() if o["kind"] != "group"]) == 2)

    @test("T21 clipboard.copy with only a comment selected no longer fails")
    def _():
        bare()
        n = laid_note()
        select_comments([n])
        r = cmd("clipboard.copy")
        check("T21 copied one comment, no object", r.get("comments") == 1 and r.get("copied") == 0, str(r))

    # ══════════════════════════════════════════════════════════════════════════════════════
    # Selection and safety
    # ══════════════════════════════════════════════════════════════════════════════════════
    @test("T22 a plain click on an object after a mixed selection: no comment selected")
    def _():
        x, n = mixed_fixture()
        cmd("selection.click", id=x)
        check("T22 no comment is selected any more", selected_comment_ids() == [],
              str(selected_comment_ids()))

    @test("T23 delete on a mixed selection: both go, ONE undo brings both back")
    def _():
        x, n = mixed_fixture()
        objects_before = len([o for o in objs() if o["kind"] != "group"])
        r = cmd("selection.delete")
        check("T23 the object and the comment are gone",
              r["objects_after"] == r["objects_before"] - 1
              and r["comments_after"] == r["comments_before"] - 1, str(r))
        undo()
        check("T23 ONE undo restores both", cget(n) is not None
              and len([o for o in objs() if o["kind"] != "group"]) == objects_before)

    @test("T24 delete under the Volume tool on a mixed selection: reset, nothing deleted")
    def _():
        x, n = mixed_fixture()
        cmd("object.set_gain", ids=[x], db=-6)
        cmd("tool.set", tool="volume")
        try:
            r = cmd("selection.delete")
        finally:
            cmd("tool.set", tool="selection")
        check("T24 no object and no comment deleted",
              r["objects_after"] == r["objects_before"] and r["comments_after"] == r["comments_before"],
              str(r))
        check("T24 the volume was reset", approx(obj(x)["volume_db"], 0.0, 1e-3), str(obj(x)["volume_db"]))

    @test("T25 mute, solo and gain on a mixed selection leave the comments alone")
    def _():
        x, n = mixed_fixture()
        before = lst()
        cmd("object.set_mute", muted=True)
        cmd("solo.set", on=True)
        cmd("object.set_gain", db=-3)
        cmd("solo.clear")
        check("T25 comment.list identical", lst() == before, str((before, lst())))
        # No bake here: consolidate.make takes an explicit object, never the selection.

    @test("T26 grouping a mixed selection (Q-D3): the selected comments of the frame come in")
    def _():
        bare()
        a = clip(0, 2.0)
        b = clip(1, 3.0)
        n = cmd("comment.create", **{"from": 2.5, "to": 3.5, "lane": 2, "text": "adopted"})["comment"]
        bystander = cmd("comment.create", **{"from": 6.0, "to": 7.0, "lane": 2, "text": "left out"})["comment"]
        cmd("selection.set", ids=[a, b])
        select_comments([n], mode="toggle")
        g = cmd("group.create")["id"]
        got = cget(n)
        check("T26 the selected comment is now held by the new group", got is not None
              and got["parent"] == g, str(got))
        check("T26 at the same absolute time", got is not None and approx(got["abs_start"], 2.5))
        check("T26 the unselected one stays on the timeline",
              cget(bystander) is not None and cget(bystander)["parent"] is None)

    # ══════════════════════════════════════════════════════════════════════════════════════
    # Time selection
    # ══════════════════════════════════════════════════════════════════════════════════════
    @test("T27 a zone over the START of a comment copies the part inside it (12 December 2026: like an object)")
    def _():
        bare()
        n = laid_note("zone", 10.0, 2, 1.0)
        cmd("timesel.set", start=9.5, end=10.5, lanes=[2])
        r = cmd("timesel.copy")
        check("T27 the clipboard carries one comment", r.get("comments") == 1, str(r))
        cmd("timesel.set", start=30.0, end=31.0, lanes=[2])
        cmd("clipboard.paste")
        new = [x for x in timeline_comments() if x["id"] != n]
        check("T27 the part inside (0.5 s), same text, laid at the paste point",
              len(new) == 1 and approx(new[0]["duration"], 0.5) and new[0]["text"] == "zone"
              and 30.0 - 1e-6 <= new[0]["abs_start"] <= 30.5 + 1e-6, str(new))

    @test("T28 a zone that covers only the END of a comment takes that end (like an object)")
    def _():
        bare()
        laid_note("end only", 10.0, 2, 1.0)
        cmd("timesel.set", start=10.5, end=11.5, lanes=[2])
        r = cmd("timesel.copy")
        check("T28 the end taken", r.get("comments") == 1, str(r))

    @test("T29 timesel.delete cuts the comments it overlaps like objects, in the timeline AND in a group")
    def _():
        f = new_fixture()
        free = cmd("comment.create", **{"from": f["gs"] + 1.1, "to": f["gs"] + 1.6, "lane": 5,
                                        "text": "free"})["comment"]
        rows = child_lanes(f["g"]) + [cget(free)["display_lane"]]
        cmd("timesel.set", start=f["gs"] + 0.9, end=f["gs"] + 1.5, lanes=rows)
        r = cmd("timesel.delete")
        check("T29 both comments lose their head: they start where the zone ends",
              cget(f["c"]) is not None and approx(cget(f["c"])["abs_start"], f["gs"] + 1.5)
              and cget(free) is not None and approx(cget(free)["abs_start"], f["gs"] + 1.5), str(r))
        undo()
        check("T29 undo gives them back whole", approx(cget(f["c"])["abs_start"], f["gs"] + 1.0)
              and approx(cget(free)["abs_start"], f["gs"] + 1.1))

    @test("T30 timesel.cut then paste: the comments travel, one undo per gesture")
    def _():
        f = new_fixture()
        free = cmd("comment.create", **{"from": f["gs"] + 1.1, "to": f["gs"] + 1.6, "lane": 5,
                                        "text": "free"})["comment"]
        rows = child_lanes(f["g"]) + [cget(free)["display_lane"]]
        cmd("timesel.set", start=f["gs"] + 0.9, end=f["gs"] + 1.5, lanes=rows)
        r = cmd("timesel.cut")
        check("T30 cut answered with two comments", r.get("comments") == 2, str(r))
        check("T30 cut: only the tails past the zone are left", len(lst()) == 2
              and all(approx(x["abs_start"], f["gs"] + 1.5) for x in lst()), str(lst()))
        cmd("timesel.set", start=40.0, end=41.0, lanes=[rows[0]])
        cmd("clipboard.paste")
        check("T30 paste: the two parts cut come back", len(lst()) == 4, str(len(lst())))
        undo()
        check("T30 one undo for the paste", len(lst()) == 2)
        undo()
        check("T30 one undo for the cut", len(lst()) == 2)

    @test("T31 duplicating a time selection copies the comments of the zone, +duration")
    def _():
        bare()
        n = laid_note("dupzone", 10.5, 2, 0.5)
        cmd("timesel.set", start=10.0, end=12.0, lanes=[2])
        cmd("object.duplicate")
        copies = [x for x in timeline_comments() if x["id"] != n]
        check("T31 one copy, two seconds later", len(copies) == 1 and approx(copies[0]["abs_start"], 12.5),
              str(copies))

    @test("T32 a zone over a FOLDED group's title row: the fragment carries C, no free duplicate")
    def _():
        f = new_fixture(expanded=False)
        row = obj(f["g"])["display_lane"]
        cmd("timesel.set", start=f["gs"] - 0.1, end=f["gs"] + f["gd"] + 0.1, lanes=[row])
        r = cmd("timesel.copy")
        check("T32 the comment is not a free one (it rides inside the fragment)",
              r.get("comments") == 0, str(r))
        cmd("timesel.set", start=40.0, end=41.0, lane=row + 6)
        cmd("clipboard.paste")
        every = lst()
        check("T32 the pasted group carries a copy of C", len(every) == 2
              and any(x["parent"] not in (None, f["g"]) for x in every), str(every))
        check("T32 no free duplicate on the timeline", len(timeline_comments()) == 0)

    # ══════════════════════════════════════════════════════════════════════════════════════
    # The API door for changing frame
    # ══════════════════════════════════════════════════════════════════════════════════════
    @test("T33 comment.move with a parent: the comment changes list, keeps its id and its time")
    def _():
        f = new_fixture()
        a2 = clip(3, 20.0)
        b2 = clip(4, 21.0)
        g2 = cmd("group.create", ids=[a2, b2])["id"]
        cmd("group.expand", id=g2, expanded=True)
        at = cget(f["c"])["abs_start"]
        cmd("comment.move", comment=f["c"], at=at, lane=0, parent=g2)
        got = cget(f["c"])
        check("T33 now held by the other group, same id and instant",
              got is not None and got["parent"] == g2 and approx(got["abs_start"], at), str(got))
        cmd("comment.move", comment=f["c"], at=at, parent=None)
        got = cget(f["c"])
        check("T33 back on the timeline", got is not None and got["parent"] is None
              and approx(got["abs_start"], at), str(got))

    # ══════════════════════════════════════════════════════════════════════════════════════
    # Across tabs
    # ══════════════════════════════════════════════════════════════════════════════════════
    @test("T34 paste in another tab: fresh ids, same offsets, the source tab intact")
    def _():
        f = new_fixture()
        n = laid_note("across", 10.0, 6, 1.0)
        tab_a = cmd("app.info")["active_tab"]
        # Tab B is made before anything is copied (the order of scenario_cross_paste.py); a copy
        # made in A and then a `tab.new` pastes as well (@see scenario_paste_new_tab.py).
        opened = cmd("tab.new")
        tab_b = opened.get("id") or cmd("app.info")["active_tab"]
        cmd("tab.select", id=tab_a)
        select_comments([n])
        cmd("clipboard.copy")
        cmd("tab.select", id=tab_b)
        cmd("timesel.set", start=5.0, end=6.0, lane=0)
        cmd("clipboard.paste")
        free = lst()
        check("T34 the free comment arrived with a new id, at the paste point",
              len(free) == 1 and free[0]["id"] != n and approx(free[0]["abs_start"], 5.0), str(free))
        cmd("tab.select", id=tab_a)
        cmd("selection.set", ids=[f["g"]])
        cmd("clipboard.copy")
        cmd("tab.select", id=tab_b)
        cmd("timesel.set", start=30.0, end=31.0, lane=4)
        cmd("clipboard.paste")
        carried = [x for x in lst() if x["parent"] is not None]
        check("T34 the group's comment arrived with it, under a NEW id",
              len(carried) == 1 and carried[0]["id"] != f["c"] and carried[0]["parent"] != f["g"],
              str(carried))
        check("T34 same offset from its group", len(carried) == 1
              and approx(carried[0]["start_in_group"], 1.0), str(carried))
        new_group = carried[0]["parent"] if carried else None
        kids = [o for o in objs() if o["parent"] == new_group]
        check("T34 the group's children kept their offsets from it",
              len(kids) == 2 and sorted(round(o["start"] - start_of(new_group), 6) for o in kids)
              == [0.0, 2.0], str([(o["start"], start_of(new_group)) for o in kids]))
        cmd("tab.select", id=tab_a)
        check("T34 the source tab is intact", cget(f["c"]) is not None and cget(n) is not None
              and cget(f["c"])["parent"] == f["g"] and approx(cget(f["c"])["abs_start"], f["gs"] + 1.0))
        cmd("tab.close", id=tab_b, discard=True)

    # ══════════════════════════════════════════════════════════════════════════════════════
    # Persistence, migration, consolidated objects
    # ══════════════════════════════════════════════════════════════════════════════════════
    @test("T35 save and reopen: the comments of a group are written INSIDE it, format 43")
    def _():
        f = new_fixture()
        n = laid_note("timeline", 30.0, 9)
        path = save_to("format43")
        doc = read_doc(path)
        g_item = item_by_id(doc["items"], f["g"])
        check("T35 the group holds its comment", g_item is not None
              and [x["id"] for x in g_item.get("comments", [])] == [f["c"]], str(g_item and g_item.get("comments")))
        check("T35 the top-level list holds only the timeline's, with no parentID",
              [x["id"] for x in doc.get("comments", [])] == [n]
              and all("parentID" not in x for x in doc.get("comments", [])), str(doc.get("comments")))
        check("T35 format 43", doc.get("version") == 43, str(doc.get("version")))
        check("T35 the notice describes the comments a group holds",
              any("items[].comments" in line for line in doc.get("_readme", [])))
        reopen(path)
        back = cget(f["c"])
        check("T35 reopened: same parent, same instant", back is not None and back["parent"] == f["g"]
              and approx(back["abs_start"], f["gs"] + 1.0), str(back))

    def old_format_file(extra_orphan=False):
        f = new_fixture()
        path = save_to("format41")
        doc = read_doc(path)
        g_item = item_by_id(doc["items"], f["g"])
        moved = [x for x in g_item["comments"] if x["id"] == f["c"]][0]
        g_item["comments"] = [x for x in g_item["comments"] if x["id"] != f["c"]]
        old = dict(moved)
        old["parentID"] = f["g"]
        old["startTime"] = moved["startTime"] - f["gs"]        # format 41: RELATIVE to the group
        doc.setdefault("comments", []).append(old)
        orphan_id = None
        if extra_orphan:
            orphan = dict(moved)
            orphan_id = str(uuid.uuid4()).upper()
            orphan["id"] = orphan_id
            orphan["parentID"] = str(uuid.uuid4()).upper()     # a group that does not exist
            doc["comments"].append(orphan)
        doc["version"] = 41
        write_doc(path, doc)
        return f, path, orphan_id

    @test("T36 a format-41 file opens: the comment keeps its absolute start")
    def _():
        f, path, _orphan = old_format_file()
        reopen(path)
        got = cget(f["c"])
        check("T36 held by its group, same instant as before", got is not None
              and got["parent"] == f["g"] and approx(got["abs_start"], f["gs"] + 1.0), str(got))
        check("T36 the top-level list no longer carries it", len(timeline_comments()) == 0)

    @test("T37 an orphan at migration (Q-D4) is dropped, and the journal says so")
    def _():
        f, path, orphan_id = old_format_file(extra_orphan=True)
        reopen(path)
        check("T37 the orphan is gone, the real comment is not", cget(orphan_id) is None
              and cget(f["c"]) is not None, str(lst()))
        # The session journals are `<root>/sessions/*.log`. A headless instance writes one only
        # when launched with `--diag-log` (add `--diag-dir=<folder>` and export OBJEKAT_DIAG_DIR=<folder>
        # to read a throwaway root instead of ~/Library/Logs/Objekat).
        root = os.environ.get("OBJEKAT_DIAG_DIR") or os.path.expanduser("~/Library/Logs/Objekat")
        logs = sorted(glob.glob(os.path.join(root, "**", "*.log"), recursive=True),
                      key=os.path.getmtime)
        said = False
        for log in logs[-5:]:
            try:
                with open(log, errors="replace") as fh:
                    said = said or ("commentaire orphelin supprim" in (text := fh.read())
                                    and orphan_id in text)
            except OSError:
                pass
        if logs:
            check("T37 the diagnostic journal names it", said, "searched " + ", ".join(logs[-5:]))
        else:
            print("skip  T37 journal: none found (launch the instance with --diag-log)")

    def consolidated_group():
        f = new_fixture()
        save_to("consolidated")
        job = cmd("consolidate.make", id=f["g"])["job_id"]
        cmd("job.wait", id=job, timeout_ms=60000)
        cmd("wait_idle", timeout_ms=60000)
        placements = [o for o in objs() if o.get("definition")]
        return f, placements[0]["id"], placements[0]["definition"]

    def revision(definition):
        return [d for d in cmd("consolidate.list")["definitions"] if d["id"] == definition][0]["revision"]

    def content_comment():
        found = [x for x in lst() if x["text"].startswith("C")]
        return found[0] if found else None

    @test("T38 editing a consolidated object shows its comment; closing unchanged re-bakes nothing")
    def _():
        f, placement, definition = consolidated_group()
        rev = revision(definition)
        cmd("consolidate.edit_begin", placement=placement)
        got = content_comment()
        check("T38 the comment is visible while editing", got is not None
              and got["display_lane"] is not None, str(got))
        j = cmd("consolidate.edit_commit")
        cmd("job.wait", id=j["job_id"], timeout_ms=60000)
        cmd("wait_idle", timeout_ms=60000)
        check("T38 no re-bake: same revision, no render running", revision(definition) == rev
              and cmd("consolidate.state")["renders"] == [], str(cmd("consolidate.state")))

    @test("T39 editing only a comment inside a consolidated object: kept, never re-baked")
    def _():
        f, placement, definition = consolidated_group()
        rev = revision(definition)
        cmd("consolidate.edit_begin", placement=placement)
        cmd("comment.set_text", comment=content_comment()["id"], text="C2")
        j = cmd("consolidate.edit_commit")
        cmd("job.wait", id=j["job_id"], timeout_ms=60000)
        cmd("wait_idle", timeout_ms=60000)
        check("T39 revision unchanged (nothing re-baked)", revision(definition) == rev)
        cmd("consolidate.edit_begin", placement=placement)
        kept = content_comment()
        check("T39 the new text is there when reopened", kept is not None and kept["text"] == "C2", str(kept))
        cmd("comment.set_text", comment=kept["id"], text="C3")
        cmd("consolidate.edit_cancel", discard=True)
        cmd("consolidate.edit_begin", placement=placement)
        after_cancel = content_comment()
        check("T39 a cancelled edit gives the previous text back", after_cancel is not None
              and after_cancel["text"] == "C2", str(after_cancel))
        cmd("consolidate.edit_cancel", discard=True)

    # ══════════════════════════════════════════════════════════════════════════════════════
    # Lot I — a comment behaves like an object (docs/plan_retouches_2026-12-09_I_*.md)
    # ══════════════════════════════════════════════════════════════════════════════════════
    def note(frm, to, lane, parent=None, text="n"):
        params = {"from": frm, "to": to, "lane": lane, "text": text}
        if parent:
            params["parent"] = parent
        return cmd("comment.create", **params)["comment"]

    def sel_get():
        return cmd("selection.get")

    def comment_ids():
        return sorted(sel_get()["comment_ids"])

    @test("T40 the rubber band takes the objects AND the comments it encloses")
    def _():
        bare()
        a = clip(0, 2.0)                                   # 2.0 → 2.4, lane 0
        d = note(2.0, 3.0, 1, text="D")                    # enclosed
        straddle = note(2.5, 3.4, 1, text="S")             # sticks out of the zone: not taken
        other_row = note(2.0, 3.0, 2, text="R")            # a row the zone does not cover
        late = note(3.5, 4.5, 1, text="E")                 # after the zone
        r = cmd("timesel.set", start=1.8, end=3.2, lanes=[0, 1], select_objects=True)
        check("T40 the object is selected", r["ids"] == [a], str(r["ids"]))
        check("T40 only the enclosed comment is selected", comment_ids() == [d],
              "%s (D=%s)" % (comment_ids(), d))
        check("T40 the time selection is still traced", sel_get().get("time_selection") is not None)
        # A comment of a FOLDED group is not on screen, hence not taken.
        f = new_fixture()
        gs = f["gs"]
        cmd("group.expand", id=f["g"], expanded=False)
        cmd("timesel.set", start=gs - 1, end=gs + f["gd"] + 1, lanes=[0, 1, 2, 3], select_objects=True)
        check("T40 a comment held by a folded group is not taken", f["c"] not in comment_ids(),
              str(comment_ids()))

    @test("T41 ⌫ after a rubber band is the ZONE's: it carves, and cuts the comments like objects")
    def _():
        bare()
        a = clip(0, 2.0)                                   # 2.0 → 2.4
        b = clip(0, 3.0)                                   # 3.0 → 3.4, cut by the zone's end
        d = note(2.0, 3.0, 1, text="D")
        g = note(2.5, 3.4, 1, text="G")                    # starts in the zone, not enclosed
        e = note(3.5, 4.5, 1, text="E")
        n_objs, n_notes = len(objs()), len(lst())
        cmd("timesel.set", start=1.8, end=3.2, lanes=[0, 1], select_objects=True)
        check("T41 setup: the band took a and D", sel_get()["ids"] == [a] and comment_ids() == [d])
        cmd("selection.delete")
        ids_left = [o["id"] for o in objs()]
        check("T41 the enclosed object is gone, the partly covered one is trimmed, not deleted",
              a not in ids_left and b in ids_left and approx(start_of(b), 3.2, 1e-3)
              and obj(b)["duration"] < 0.4 - 0.15, str([(start_of(b), obj(b)["duration"])]))
        left = [x["id"] for x in lst()]
        check("T41 the comment inside the zone went, the one crossing its end lost its head (selected or not)",
              d not in left and g in left and approx(next(x for x in lst() if x["id"] == g)["abs_start"], 3.2)
              and e in left, str(left))
        undo()
        check("T41 ONE undo brings everything back",
              len(objs()) == n_objs and len(lst()) == n_notes and approx(start_of(b), 3.0),
              "%d/%d objects, %d/%d notes" % (len(objs()), n_objs, len(lst()), n_notes))

    @test("T42 ⇧-click on an object extends over the rectangle: comments in it are taken")
    def _():
        bare()
        a = clip(0, 2.0)                                   # 2.0 → 2.4
        b = clip(2, 3.0)                                   # 3.0 → 3.4, two rows lower
        d = note(2.0, 3.0, 1, text="D")                    # inside the rectangle
        e = note(3.5, 4.5, 1, text="E")                    # past its right edge
        cmd("selection.set", ids=[a])
        cmd("selection.click", id=b, shift=True)
        got = sel_get()
        check("T42 both objects selected", sorted(got["ids"]) == sorted([a, b]), str(got["ids"]))
        check("T42 the comment in the rectangle is taken, the one beyond is not",
              comment_ids() == [d], str(comment_ids()))
        undo_count = 0
        # A comment shift-clicked while objects are selected is the target of the same extension.
        cmd("selection.set", ids=[a])
        cmd("marker.select", items=[{"comment": e}], mode="extend")
        got = sel_get()
        check("T42 ⇧ on a comment: the rectangle runs to it, objects stay, comments join",
              a in got["ids"] and e in comment_ids() and d in comment_ids(),
              "%s / %s" % (got["ids"], comment_ids()))

    @test("T43 ↑/↓ adopt the frame the selected comments fill; nothing moves")
    def _():
        bare()
        a = clip(0, 2.0)
        low = clip(3, 8.0)                                 # a row to walk down to (the last row drawn is under it)
        d = note(2.0, 3.0, 1, text="D")
        e = note(3.5, 4.5, 1, text="E")
        select_comments([d, e])
        before = {x["id"]: (x["abs_start"], x["lane"]) for x in lst()}
        r = cmd("timesel.step_lane", by=1)
        ts = r.get("time_selection")
        check("T43 the frame is the comments' — their span, one row down",
              ts is not None and approx(ts["start"], 2.0) and approx(ts["end"], 4.5)
              and ts["lanes"] == [2], str(ts))
        check("T43 the comments are let go of", comment_ids() == [] and r["ids"] == [])
        after = {x["id"]: (x["abs_start"], x["lane"]) for x in lst()}
        check("T43 no comment moved", before == after)

    @test("T56 ⌘A takes the comments of the frame as well")
    def _():
        bare()
        a = clip(0, 2.0)
        d = note(2.0, 3.0, 1, text="D")
        e = note(3.5, 4.5, 2, text="E")
        r = cmd("selection.all")
        check("T56 the timeline's comments are selected beside the objects",
              a in r["ids"] and comment_ids() == sorted([d, e]), "%s / %s" % (r["ids"], comment_ids()))
        f = new_fixture()
        cmd("selection.set", ids=[f["a"]])
        r = cmd("selection.all")
        check("T56 inside a group: the group's own comment", f["c"] in comment_ids(), str(comment_ids()))

    def where(cid):
        x = cget(cid)
        return None if x is None else (round(x["abs_start"], 6), x["parent"], x["lane"])

    @test("T44 comments move ALONE by the object's own gesture: one undo, ⌥ copies")
    def _():
        bare()
        a = clip(0, 2.0)
        d = note(2.0, 3.0, 1, text="D")
        e = note(3.5, 4.5, 1, text="E")
        n_notes = len(lst())
        r = cmd("debug.move_drop", comment=d, comments=[d, e], dt=1.0, dl=1)
        check("T44 no object to drop: the decision is none", r["decision"] == "none", str(r))
        check("T44 both advance by 1 s and go down one row",
              where(d) == (3.0, None, 2) and where(e) == (4.5, None, 2), "%s %s" % (where(d), where(e)))
        check("T44 the answer names the comments", sorted(r["comment_ids"]) == sorted([d, e]), str(r))
        check("T44 the object is untouched", approx(start_of(a), 2.0))
        undo()
        check("T44 ONE undo gives both back", where(d) == (2.0, None, 1) and where(e) == (3.5, None, 1),
              "%s %s" % (where(d), where(e)))
        # ⌥: copies with fresh ids, originals intact, copies selected.
        r = cmd("debug.move_drop", comment=d, comments=[d, e], dt=1.0, dl=1, alt=True)
        copies = r["comment_ids"]
        check("T44 ⌥: two copies with fresh ids", len(copies) == 2 and not set(copies) & {d, e}, str(r))
        check("T44 ⌥: the originals stay", where(d) == (2.0, None, 1) and where(e) == (3.5, None, 1))
        check("T44 ⌥: the copies are where the hand put them",
              sorted(where(c) for c in copies) == [(3.0, None, 2), (4.5, None, 2)],
              str([where(c) for c in copies]))
        check("T44 ⌥: the copies are the selection", comment_ids() == sorted(copies), str(comment_ids()))
        undo()
        check("T44 ⌥: ONE undo removes the copies", len(lst()) == n_notes, str(len(lst())))
        # No travel at all: nothing happens, no undo point.
        depth = cmd("edit.undo_depth") if False else None
        r = cmd("debug.move_drop", comment=d, comments=[d], dt=0.0, dl=0)
        check("T44 a release that goes nowhere moves nothing", where(d) == (2.0, None, 1))

    @test("T44 insertion: comments alone dropped BETWEEN two rows open a row (Q-I7); mixed travels together")
    def _():
        bare()
        a = clip(0, 2.0)
        b = clip(1, 2.0)
        c = clip(2, 2.0)
        d = note(5.0, 6.0, 3, text="D")                    # alone on its row, under the three objects
        r = cmd("debug.move_drop", comment=d, comments=[d], insert_row=1)
        ins = r.get("insert")
        check("T44 the insertion applies", ins is not None and ins["count"] == 1, str(r))
        lanes = {o: obj(o)["lane"] for o in (a, b, c)}
        check("T44 the comment sits on the opened row; the rows below went down",
              where(d)[2] == 1 and lanes == {a: 0, b: 2, c: 3}, "%s %s" % (where(d), lanes))
        undo()
        lanes = {o: obj(o)["lane"] for o in (a, b, c)}
        check("T44 ONE undo restores rows and comment", where(d)[2] == 3 and lanes == {a: 0, b: 1, c: 2},
              "%s %s" % (where(d), lanes))
        # A mixed selection: the object and the comment go by the same (dt, dl).
        r = cmd("debug.move_drop", id=a, comments=[d], dt=1.0, dl=0)
        check("T44 mixed: the object and the comment both advanced by 1 s",
              approx(start_of(a), 3.0) and approx(where(d)[0], 6.0), "%s %s" % (start_of(a), where(d)))
        undo()
        check("T44 mixed: ONE undo gives both back", approx(start_of(a), 2.0) and approx(where(d)[0], 5.0))

    @test("T45 a comment let go on the band of an open group enters it; its start stays absolute")
    def _():
        f = new_fixture()
        # D on the timeline's own row 1: drawn UNDER the group's expanded band.
        d = note(0.5, 1.5, 1, text="D")
        dd = cget(d)["display_lane"]
        gband = obj(f["a"])["display_lane"]               # a row of the group's band
        r = cmd("debug.move_drop", comment=d, comments=[d], dt=0.25, dl=gband - dd)
        got = cget(d)
        check("T45 the comment changed frame: the group carries it", got["parent"] == f["g"], str(got))
        check("T45 its absolute start only moved by dt", approx(got["abs_start"], 0.75), str(got["abs_start"]))
        check("T45 it is drawn on the row it was let go on", got["display_lane"] == gband, str(got))
        undo()
        check("T45 one undo gives it back to the timeline", cget(d)["parent"] is None
              and approx(cget(d)["abs_start"], 0.5), str(cget(d)))

    @test("T46 dl == 0 leaves a comment of a group's band in its frame and on its row")
    def _():
        f = new_fixture()
        before = where(f["c"])
        cmd("debug.move_drop", comment=f["c"], comments=[f["c"]], dt=0.3, dl=0)
        got = where(f["c"])
        check("T46 it kept its group and its row, and moved in time",
              got[1] == f["g"] and got[2] == before[2] and approx(got[0], before[0] + 0.3), "%s -> %s" % (before, got))
        r = cmd("debug.move_drop", comment=f["c"], comments=[f["c"]], dt=0.2, dl=0, alt=True)
        cp = r["comment_ids"][0]
        check("T46 ⌥ with dl == 0: the copy is in the same frame, on the same row",
              where(cp)[1] == f["g"] and where(cp)[2] == before[2], str(where(cp)))

    @test("T47 the floor at 0 holds the earliest comment and keeps the gap between them")
    def _():
        bare()
        a = clip(0, 6.0)
        d = note(2.0, 3.0, 1, text="D")
        e = note(3.5, 4.5, 1, text="E")
        cmd("debug.move_drop", comment=d, comments=[d, e], dt=-5.0, dl=0)
        check("T47 the earliest stops at 0, the other keeps its distance",
              where(d)[0] == 0.0 and approx(where(e)[0], 1.5), "%s %s" % (where(d), where(e)))

    @test("T57 a comment held by its edges snaps like an object, and the other comments are targets")
    def _():
        bare()
        x = clip(0, 6.0)                                   # edges 6.0 and ~6.4
        d = note(2.0, 3.0, 1, text="D")
        e = note(3.5, 4.5, 1, text="E")
        r = cmd("debug.move_snap", comment=d, raw_dt=2.97)
        check("T57 D's END lands on the object's start (6.0)",
              r["use_end"] and approx(r["start"] + 1.0, 6.0, 1e-6), str(r))
        r = cmd("debug.move_snap", comment=d, raw_dt=0.47)
        check("T57 D's END lands on E's START (3.5): a comment is a target",
              r["use_end"] and approx(r["start"] + 1.0, 3.5, 1e-6), str(r))
        r = cmd("debug.move_snap", comment=d, comments=[e], raw_dt=0.47)
        check("T57 carried together, E is no target of D",
              not (r["use_end"] and approx(r["start"] + 1.0, 3.5, 1e-6)), str(r))

    @test("T48 a ZONE that holds comments only is carried like any other; nothing in it = refused")
    def _():
        bare()
        a = clip(0, 6.0)
        d = note(2.0, 3.0, 1, text="D")
        e = note(3.5, 4.5, 1, text="E")
        cmd("timesel.set", start=1.5, end=5.0, lanes=[1])
        r = cmd("debug.timesel_translate", dt=2.0, dl=0)
        check("T48 no object carried", r["ids"] == [], str(r))
        check("T48 both comments went 2 s later",
              where(d) == (4.0, None, 1) and where(e) == (5.5, None, 1), "%s %s" % (where(d), where(e)))
        undo()
        check("T48 ONE undo gives them back", where(d) == (2.0, None, 1) and where(e) == (3.5, None, 1))
        cmd("timesel.set", start=1.5, end=5.0, lanes=[1])
        r = cmd("debug.timesel_translate", dt=2.0, dl=1, alt=True)
        copies = r["comment_ids"]
        check("T48 ⌥: copies with fresh ids, originals stay",
              len(copies) == 2 and not set(copies) & {d, e}
              and where(d) == (2.0, None, 1) and where(e) == (3.5, None, 1), str(r))
        check("T48 ⌥: the copies are one row down and 2 s later",
              sorted(where(c) for c in copies) == [(4.0, None, 2), (5.5, None, 2)],
              str([where(c) for c in copies]))
        undo()
        n = len(lst())
        cmd("timesel.set", start=10.0, end=11.0, lanes=[1])
        refused = False
        try:
            cmd("debug.timesel_translate", dt=1.0)
        except ObjekatError as err:
            refused = err.code == "invalid_state"
        check("T48 a zone that takes nothing is refused (invalid_state)", refused)
        check("T48 ...and leaves nothing behind", len(lst()) == n and where(d) == (2.0, None, 1))

    def ripple_fixture():
        bare()
        a = clip(0, 2.0)                                   # 2.0 → 2.4, row 0
        d = note(4.0, 4.5, 0, text="D")                    # row 0, after the hole
        e = note(4.0, 4.5, 3, text="E")                    # row 3, empty of objects, after the hole
        f = note(2.5, 2.8, 0, text="F")                    # row 0, INSIDE the hole
        return a, d, e, f

    @test("T49 ripple delete moves the comments of the SELECTED rows only (timeline)")
    def _():
        a, d, e, f = ripple_fixture()
        cmd("timesel.set", start=2.0, end=3.0, lanes=[0])
        cmd("timesel.ripple_delete")
        check("T49 D (row 0, after the hole) slid back by 1 s", where(d) == (3.0, None, 0), str(where(d)))
        check("T49 E (row 3, not selected) did not move", where(e) == (4.0, None, 3), str(where(e)))
        check("T49 F (row 0, starting inside the hole) went", where(f) is None, str(where(f)))
        undo()
        check("T49 ONE undo gives everything back",
              where(d) == (4.0, None, 0) and where(e) == (4.0, None, 3) and where(f) is not None)

    def band_fixture():
        f = new_fixture()
        c2 = note(f["gs"] + 1.0, f["gs"] + 2.0, 1, parent=f["g"], text="C2")
        f["c2"] = c2
        return f

    @test("T50 ripple inside a group: only the selected ROW's comments slide; the whole band moves both")
    def _():
        f = band_fixture()
        gs = f["gs"]
        c0, c1 = where(f["c"]), where(f["c2"])
        cmd("timesel.set", start=gs + 0.5, end=gs + 0.8, lanes=[1])      # row 0 of the band only
        cmd("timesel.ripple_delete")
        w0, w1 = where(f["c"]), where(f["c2"])
        check("T50 C (selected row) slid back by 0.3 s", approx(w0[0], c0[0] - 0.3) and w0[1] == f["g"], "%s -> %s" % (c0, w0))
        check("T50 C2 (other row) stayed", w1 == c1, "%s -> %s" % (c1, w1))
        undo()
        cmd("timesel.set", start=gs + 0.5, end=gs + 0.8, lanes=[1, 2])   # the whole band
        cmd("timesel.ripple_delete")
        w0, w1 = where(f["c"]), where(f["c2"])
        check("T50 whole band: both slid back by 0.3 s",
              approx(w0[0], c0[0] - 0.3) and approx(w1[0], c1[0] - 0.3), "%s %s" % (w0, w1))

    @test("T51 insert time: the comments of the SELECTED rows slide forward")
    def _():
        a, d, e, f = ripple_fixture()
        cmd("timesel.set", start=2.0, end=3.0, lanes=[0])
        cmd("timesel.insert_time")
        check("T51 D (row 0) slid forward by 1 s", where(d) == (5.0, None, 0), str(where(d)))
        check("T51 E (row 3, not selected) stayed", where(e) == (4.0, None, 3), str(where(e)))
        check("T51 F (row 0, at 2.5, after the start of the blank) slid too", where(f)[0] == 3.5, str(where(f)))
        undo()
        g = band_fixture()
        gs = g["gs"]
        c0, c1 = where(g["c"]), where(g["c2"])
        cmd("timesel.set", start=gs + 0.5, end=gs + 0.8, lanes=[1])
        cmd("timesel.insert_time")
        w0, w1 = where(g["c"]), where(g["c2"])
        check("T51 in a group: C slid forward by 0.3 s, C2 stayed",
              approx(w0[0], c0[0] + 0.3) and w1 == c1, "%s -> %s, %s -> %s" % (c0, w0, c1, w1))

    @test("T52 from the ruler: every comment moves ONCE, even on a row under the objects")
    def _():
        a, d, e, f = ripple_fixture()
        cmd("timesel.set", start=2.0, end=3.0, **{"from_ruler": True})
        cmd("timesel.ripple_delete")
        check("T52 ripple: D and E both slid back by exactly 1 s",
              where(d) == (3.0, None, 0) and where(e) == (3.0, None, 3), "%s %s" % (where(d), where(e)))
        undo()
        cmd("timesel.set", start=2.0, end=3.0, **{"from_ruler": True})
        cmd("timesel.insert_time")
        check("T52 insert: D and E both slid forward by exactly 1 s",
              where(d) == (5.0, None, 0) and where(e) == (5.0, None, 3), "%s %s" % (where(d), where(e)))

    @test("T53 a zone on a row of comments only: what starts in it goes, what follows slides back")
    def _():
        bare()
        a = clip(0, 6.0)
        d = note(2.0, 3.0, 1, text="D")
        e = note(3.5, 4.5, 1, text="E")
        g = note(5.0, 5.5, 1, text="G")
        cmd("timesel.set", start=1.9, end=2.5, lanes=[1])
        cmd("timesel.ripple_delete")
        check("T53 D (started in the zone) is gone", where(d) is None, str(where(d)))
        check("T53 E and G slid back by 0.6 s",
              approx(where(e)[0], 2.9) and approx(where(g)[0], 4.4), "%s %s" % (where(e), where(g)))
        check("T53 the object on another row did not move", approx(start_of(a), 6.0))
        undo()
        check("T53 ONE undo restores", where(d) == (2.0, None, 1) and where(e) == (3.5, None, 1))

    @test("T49b ⌥⌫ on comments alone ripples their span (Q-I2)")
    def _():
        bare()
        a = clip(0, 6.0)
        d = note(2.0, 3.0, 1, text="D")
        e = note(3.5, 4.5, 1, text="E")
        select_comments([d])
        cmd("selection.delete", option=True)
        check("T49b D is gone and E slid back by D's whole length (1 s)",
              where(d) is None and approx(where(e)[0], 2.5), str(where(e)))
        undo()
        check("T49b ONE undo gives D and E back", where(d) == (2.0, None, 1) and where(e) == (3.5, None, 1))

    # ══════════════════════════════════════════════════════════════════════════════════════
    # Lot I, I5 — a window-only cut copies the comments (Q-I1); the veil
    # ══════════════════════════════════════════════════════════════════════════════════════
    @test("T54 window-only cut: both halves hold the comment (right = fresh id); heal gives the original back")
    def _():
        f = new_fixture()
        r = cmd("object.split_at", seconds=f["gs"] + 0.5, ids=[f["g"]], window_only=True)
        right = [p for p in r["ids"] if p != f["g"]][0]
        every = lst()
        check("T54 two comments now", len(every) == 2, str(every))
        left_c = cget(f["c"])
        check("T54 the original stays on the left half, same place",
              left_c is not None and left_c["parent"] == f["g"] and approx(left_c["abs_start"], f["gs"] + 1.0),
              str(left_c))
        twins = [x for x in every if x["id"] != f["c"]]
        check("T54 the copy is held by the right half, fresh id, same absolute place and length",
              len(twins) == 1 and twins[0]["parent"] == right
              and approx(twins[0]["abs_start"], f["gs"] + 1.0) and approx(twins[0]["duration"], 1.0),
              str(twins))
        check("T54 the left half's window ends before it: veiled there", left_c is not None
              and left_c.get("masked") is True, str(left_c))
        check("T54 the right half's window shows it: not veiled", twins and twins[0].get("masked") is False,
              str(twins))
        check("T54 a comment of the timeline is never veiled",
              all(x.get("masked") is False for x in timeline_comments()))
        # Heal: the pair is ONE note again, under the original id.
        cmd("group.heal", ids=[f["g"], right])
        after = lst()
        check("T54 heal: one comment, the ORIGINAL id, held by the surviving group",
              len(after) == 1 and after[0]["id"] == f["c"] and after[0]["parent"] == f["g"], str(after))
        check("T54 heal: same place", approx(after[0]["abs_start"], f["gs"] + 1.0))
        undo()   # the heal
        check("T54 undo of the heal gives the two halves' notes back", len(lst()) == 2, str(lst()))
        undo()   # the cut
        check("T54 undo of the cut: one comment, the original", len(lst()) == 1 and lst()[0]["id"] == f["c"],
              str(lst()))

    @test("T54b window-only cut through the comment: both halves show it; a plain cut still shares by the start rule")
    def _():
        f = new_fixture()
        cmd("object.split_at", seconds=f["gs"] + 1.5, ids=[f["g"]], window_only=True)
        every = lst()
        check("T54b both halves hold it (two comments)", len(every) == 2, str(every))
        check("T54b veiled only for the part outside each window: none is fully masked",
              all(x.get("masked") is False for x in every), str(every))
        f2 = new_fixture()
        cmd("object.split_at", seconds=f2["gs"] + 0.5, ids=[f2["g"]])
        check("T54b a deep cut gives it to ONE side (no copy)", len(lst()) == 1, str(lst()))

    # ══════════════════════════════════════════════════════════════════════════════════════
    # Lot I, I6 — the crop of several comments; an object's trim crops the selected comments (Q-I4)
    # ══════════════════════════════════════════════════════════════════════════════════════
    @test("T55 comment.crop on several comments: same delta for all, the tightest holds, one undo")
    def _():
        bare()
        clip(0, 6.0)
        d = note(2.0, 3.0, 1, text="D")           # 1 s
        e = note(4.0, 4.4, 2, text="E")           # 0.4 s
        r = cmd("comment.crop", ids=[d, e], edge="end", dt=0.5)
        check("T55 end +0.5: both lengthen by 0.5",
              approx(cget(d)["duration"], 1.5) and approx(cget(e)["duration"], 0.9)
              and approx(r["dt"], 0.5), str((cget(d), cget(e), r)))
        undo()
        check("T55 ONE undo gives both back", approx(cget(d)["duration"], 1.0) and approx(cget(e)["duration"], 0.4))
        r = cmd("comment.crop", ids=[d, e], edge="end", dt=-0.6)
        check("T55 end -0.6: E's floor (0.05 s) holds BOTH (dt = -0.35)",
              approx(r["dt"], -0.35) and approx(cget(e)["duration"], 0.05) and approx(cget(d)["duration"], 0.65),
              str((cget(d), cget(e), r)))
        undo()
        r = cmd("comment.crop", ids=[d, e], edge="start", dt=0.2)
        check("T55 start +0.2: the starts advance, the ends stay",
              approx(cget(d)["abs_start"], 2.2) and approx(cget(d)["abs_start"] + cget(d)["duration"], 3.0)
              and approx(cget(e)["abs_start"], 4.2) and approx(cget(e)["abs_start"] + cget(e)["duration"], 4.4),
              str((cget(d), cget(e))))
        undo()
        r = cmd("comment.crop", ids=[d, e], edge="start", dt=-5.0)
        check("T55 start -5: the floor at 0 holds (D has 2 s of room)",
              approx(r["dt"], -2.0) and approx(cget(d)["abs_start"], 0.0) and approx(cget(e)["abs_start"], 2.0),
              str((cget(d), cget(e), r)))

    @test("T55b an object's trim in a mixed selection crops the selected comments by the same delta (Q-I4)")
    def _():
        bare()
        a = clip(0, 2.0)
        cmd("object.trim", id=a, start=2.0, duration=2.0)
        d = note(5.0, 6.0, 1, text="D")
        other = note(8.0, 9.0, 1, text="not selected")
        cmd("selection.set", ids=[a])
        select_comments([d], mode="toggle")
        # (a right edge cannot go past the end of the 0.4 s fixture file: the crop is a SHORTENING here)
        r = cmd("debug.trim_drop", id=a, edge="end", dt=-0.5)
        check("T55b the object shortens and the SELECTED comment with it",
              approx(obj(a)["duration"], 1.5) and approx(cget(d)["duration"], 0.5), str((obj(a), cget(d))))
        check("T55b the comment not selected is left alone", approx(cget(other)["duration"], 1.0))
        undo()
        check("T55b ONE undo gives both back", approx(obj(a)["duration"], 2.0) and approx(cget(d)["duration"], 1.0))
        cmd("debug.trim_drop", id=a, edge="start", dt=0.25)
        check("T55b a left trim: the object's start and the comment's start advance by the same delta",
              approx(obj(a)["start"], 2.25) and approx(cget(d)["abs_start"], 5.25)
              and approx(cget(d)["abs_start"] + cget(d)["duration"], 6.0), str((obj(a), cget(d))))
        undo()
        # The comment's floor holds the whole gesture: it may not be shorter than 0.05 s.
        cmd("selection.set", ids=[a])
        select_comments([d], mode="toggle")
        r = cmd("debug.trim_drop", id=a, edge="start", dt=1.5)
        check("T55b the comment's floor (1 s - 0.05) holds the object too",
              approx(r["dt"], 0.95) and approx(obj(a)["start"], 2.95), str((r, obj(a))))
        undo()
        cmd("selection.set", ids=[a])
        r = cmd("debug.trim_drop", id=a, edge="end", dt=-0.5)
        check("T55b with no comment selected, the comments stay put",
              approx(cget(d)["duration"], 1.0), str(cget(d)))

    # ══════════════════════════════════════════════════════════════════════════════════════
    # Lot I, decision of 9 December: ⌥⌫ on a MIXED selection is rippled "like an object"
    # ══════════════════════════════════════════════════════════════════════════════════════
    @test("T58 ⌥⌫ on a mixed selection: the object AND the comment are rippled out; one undo")
    def _():
        bare()
        o = clip(0, 0.0)
        cmd("object.trim", id=o, start=0.0, duration=1.0)      # O: 0-1 s
        c_ = note(2.0, 4.0, 1, text="C")                        # C: 2-4 s, on row 1
        x = clip(0, 6.0)                                        # X at 6 s, on O's row
        later = note(8.0, 9.0, 1, text="after")                 # an unselected comment after
        cmd("selection.set", ids=[o])
        select_comments([c_], mode="toggle")
        r = cmd("selection.delete", option=True)
        check("T58 O and C are gone", obj_exists(o) is False and cget(c_) is None, str(r))
        check("T58 X arrives at 3 s (6 - 1 - 2), not 5", approx(start_of(x), 3.0), str(start_of(x)))
        check("T58 the comment after slides back by the same 3 s", approx(cget(later)["abs_start"], 5.0),
              str(cget(later)))
        undo()
        check("T58 ONE undo gives everything back",
              obj_exists(o) and cget(c_) is not None and approx(start_of(x), 6.0)
              and approx(cget(later)["abs_start"], 8.0), str((start_of(x), cget(later))))

print()
if fails:
    print("%d assertion(s) FAILED:" % len(fails))
    for label in fails:
        print("  - " + label)
    sys.exit(1)
print("ALL PASS")
