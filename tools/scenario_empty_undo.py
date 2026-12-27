#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""M-APP-07: no command leaves an EMPTY undo step.

The commands that carry their own undo point (`undo: handled` in `help`) are each called, then called AGAIN with
the same parameters — the second call usually changes nothing, which is where an empty step is born. After every
call that adds a step, ONE undo must change the project file, and the redo must give the same file back. A call that
changes the file and adds no step is named too.

    objekat.app/Contents/MacOS/objekat --headless --api --no-audio --no-recent --socket=/tmp/o.sock
    ./scenario_empty_undo.py /tmp/o.sock

Exit: 0 if every assertion passes, 1 otherwise. The handled commands it does not reach are listed at the end.
"""

import json, os, re, shutil, sys, tempfile, wave

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient, ObjekatError

if len(sys.argv) != 2:
    print(__doc__)
    sys.exit(2)

BIP = os.path.join(HERE, "fixtures", "bip.wav")
WORK = tempfile.mkdtemp(prefix="objk_undo_")
STEREO = os.path.join(WORK, "stereo.wav")
with wave.open(STEREO, "wb") as w:
    w.setnchannels(2); w.setsampwidth(2); w.setframerate(44100)
    w.writeframes(b"\1\0\2\0" * 44100)
OTHER = os.path.join(WORK, "other.wav")
shutil.copy(BIP, OTHER)
SYNTH = "AudioUnit:Synths/aumu,dls ,appl"
INTERNAL = "TracktionInternal"
fails, reached, total = [], set(), 0
# Kept outside the undo on purpose.
OUTSIDE = {"marker_lane.set_visible", "consolidate.edit_begin", "consolidate.edit_cancel", "edit.copy", "rec.stop"}

c = ObjekatClient(sys.argv[1])
c.connect()


def send(name, /, **p):
    return c.send(name, p or None)


def check(label, ok, detail=""):
    global total
    total += 1
    if not ok:
        fails.append(label)
        print("FAIL  %s  %s" % (label, str(detail)[:300]))


def depth():
    return send("perf.census")["undo_depth"]


def idle():
    send("wait_idle", timeout_ms=60000, settle_ms=0)


def state():
    idle()
    send("project.save")
    with open(PATH) as f:
        text = f.read()
    # The engine's own number for a plugin instance: a rebuilt instance gets another one, it says nothing of the project.
    return json.loads(re.sub(r'(<PLUGIN\b[^>]*?) id=\\"[^"]*\\"', r"\1", text))


def differ(a, b, at=""):
    """The first places two files differ."""
    if type(a) != type(b):
        return ["%s: %r / %r" % (at, str(a)[:60], str(b)[:60])]
    if isinstance(a, dict):
        out = []
        for k in sorted(set(a) | set(b)):
            if a.get(k) != b.get(k):
                out += differ(a.get(k), b.get(k), at + "." + k)
        return out[:4]
    if isinstance(a, list):
        if len(a) != len(b):
            return ["%s: %d / %d elements" % (at, len(a), len(b))]
        out = []
        for i, (x, y) in enumerate(zip(a, b)):
            if x != y:
                out += differ(x, y, "%s[%d]" % (at, i))
        return out[:4]
    if isinstance(a, str) and isinstance(b, str) and len(a) > 60:
        i = next((i for i, (x, y) in enumerate(zip(a, b)) if x != y), min(len(a), len(b)))
        a, b = a[max(0, i - 25):i + 35], b[max(0, i - 25):i + 35]
    return [] if a == b else ["%s: %r / %r" % (at, str(a)[:60], str(b)[:60])]


def once(label, name, p, must):
    reached.add(name)
    s0, d0 = state(), depth()
    try:
        r = send(name, **p)
    except ObjekatError as e:
        check(label + ": accepted", not must, e)
        r = None
    s1, d1 = state(), depth()
    if name == "consolidate.edit_begin":       # inside, ⌘Z is the open object's own (I-EDI-12)
        return r
    if d1 > d0:
        check(label + ": one step at most", d1 - d0 == 1, d1 - d0)
        send("edit.undo")
        s2 = state()
        check(label + ": the undo undoes something", s2 != s1, "empty step (the call changed: %s)" % differ(s0, s1))
        if d1 - d0 == 1 and s0 != s1:
            check(label + ": the undo gives the file back", s2 == s0, differ(s0, s2))
        send("edit.redo")
        s3 = state()
        check(label + ": the redo gives it again", s3 == s1, differ(s1, s3))
    elif s1 != s0 and name not in OUTSIDE:
        check(label + ": what it changed can be undone", False, differ(s0, s1))
    return r


def act(name, /, again=True, **p):
    r = once(name, name, p, True)
    if again:
        once(name + " (again)", name, p, False)
    return r


def new(path=None):
    global PATH
    send("project.new")
    send("project.set_snap", enabled=False)
    PATH = send("project.save_as", path=os.path.join(WORK, "p%d.objekat" % len(os.listdir(WORK)))).get("path")


def clip(lane, start=0.0, dur=1.0):
    return send("object.add", path=BIP, lane=lane, start=start, duration=dur)["id"]


def plug(host, ident="4bandEq"):
    return send("plugin.add", host=host, identifier=ident, format=INTERNAL)["plugin"]["id"]


def near(a, b):
    return abs(a - b) < 1e-6


def pick(r):
    """The id of what a creation answers, whatever it wraps it in."""
    for v in [r.get("id")] + list(r.values()):
        if isinstance(v, dict) and "id" in v:
            return v["id"]
        if isinstance(v, str) and len(v) == 36 and v.count("-") == 4:
            return v
    raise KeyError("id in %s" % r)


def section(name, body):
    print("== " + name)
    new()
    try:
        body()
    except (ObjekatError, KeyError, TypeError, IndexError) as e:
        check("%s: the section ran to its end" % name, False, repr(e))


def objects():
    a, b = clip(0), clip(1)
    act("object.rename", id=a, name="one")
    act("object.rename_many", ids=[a, b], name="many")
    act("object.set_color", ids=[a], color_index=3)
    st = send("object.add", path=STEREO, lane=8, start=0.0)["id"]
    act("object.set_channel_mode", id=st, mode="l")
    act("object.replace_source", id=b, path=OTHER)
    m = act("object.add_marker", object=a, rel=0.3, name="m", again=False)
    m = m.get("marker", m)["id"] if isinstance(m.get("marker", m), dict) else m["marker"]
    act("object.move_marker", object=a, marker=m, rel=0.4)
    act("object.rename_marker", object=a, marker=m, name="n")
    act("object.set_marker_color", object=a, marker=m, color_index=2)
    act("object.remove_marker", object=a, marker=m)
    act("object.split_at", seconds=0.5, ids=[a])
    o = send("object.get", id=b)
    act("object.ripple_cut", id=b, seconds=o["start"] + o["duration"] / 2, again=False)
    act("object.ripple_delete", ids=[b])
    x = send("aux.create", start=0.0, end=2.0, lane=5)["id"]
    act("object.set_infinite", id=x, on=True)
    act("object.toggle_infinite", id=x, again=False)
    send("selection.set", ids=[a])
    act("edit.copy")
    act("edit.paste", again=False)
    act("edit.cut")
    d = clip(7, 3.0)
    act("object.explode", id=d, cuts=[3.4], lanes=[0, 1], again=False)
    send("selection.set", ids=[x])
    act("selection.delete")


def groups():
    a, b, e = clip(0), clip(1), clip(3)
    g = act("group.create", ids=[a, b], again=False)["id"]
    act("group.disband", id=g)
    send("object.split_at", seconds=0.5, ids=[e])
    parts = [o["id"] for o in send("object.list")["objects"] if o["kind"] == "clip" and near(o["start"] % 0.5, 0) and o["duration"] < 0.6]
    act("group.heal", ids=parts, again=False)
    send("object.split_at", seconds=0.5, ids=[e])
    row = next(o["display_lane"] for o in send("object.list")["objects"] if o["id"] == e)
    send("timesel.set", start=0.4, end=0.6, lanes=[row])
    act("timesel.heal", again=False)
    send("timesel.set", start=0.2, end=0.6, lanes=[0, 1])
    act("timesel.group", again=False)
    clip(10, 5.0)
    send("timesel.set", start=5.2, end=5.6, lanes=[10])
    act("timesel.insert_time", again=False)
    send("timesel.set", start=5.0, end=5.1, lanes=[10])
    act("timesel.duplicate_time", again=False)
    send("timesel.set", start=5.0, end=5.1, lanes=[10])
    act("timesel.cut")
    send("timesel.set", start=5.12, end=5.15, lanes=[10])
    act("timesel.delete")
    send("timesel.set", start=0.1, end=0.2, lanes=[0, 1, 2, 3])
    act("timesel.ripple_delete")


def marks():
    l = act("marker_lane.create", name="L", again=False)
    l = pick(l)
    l2 = send("marker_lane.create", name="M"); l2 = pick(l2)
    m = act("marker.add", at=1.0, lane=l, name="x", again=False)
    m = pick(m.get("marker") or {k: v for k, v in m.items() if k != "lane"})
    act("marker.move", lane=l, marker=m, at=2.0)
    act("marker.rename", lane=l, marker=m, name="y")
    act("marker.set_color", lane=l, marker=m, color_index=3)
    act("marker.set_lane", lane=l, marker=m, to=l2)
    act("marker_lane.rename", lane=l, name="N")
    act("marker_lane.set_color", lane=l, color_index=4)
    act("marker_lane.set_visible", lane=l, visible=False)
    act("marker.remove", lane=l2, marker=m)
    act("marker_lane.remove", lane=l2)
    k = act("comment.create", **{"from": 0.0, "to": 2.0, "lane": 3, "again": False})
    k = pick(k)
    act("comment.move", comment=k, at=1.0)
    act("comment.crop", ids=[k], edge="end", dt=0.0)
    act("comment.crop", ids=[k], edge="end", dt=0.5, again=False)
    act("comment.set_text", comment=k, text="t")
    act("comment.set_color", comment=k, color_index=2)
    act("comment.remove", comment=k)


def plugins():
    a, b = clip(0), clip(1)
    p = act("plugin.add", host=a, identifier="4bandEq", format=INTERNAL, again=False)["plugin"]["id"]
    q = plug(a, "compressor")
    act("plugin.toggle", host=a, plugin=p)
    act("plugin.set_trims", plugin=p, input=1.0)
    act("plugin.nudge_trims", plugin=p, delta=0.0)
    act("plugin.nudge_trims", plugin=p, delta=1.0, again=False)
    act("plugin.set_mono_fold", host=a, plugin=p, fold="left")
    act("plugin.set_sidechain", host=a, plugin=q, source=b)
    act("plugin.add_gain_stage", host=a, face="gain", again=False)
    act("plugin.branch", host=a, plugin=q, again=False)
    act("plugin.copy", **{"from": a, "plugin": p, "to": b, "again": False})
    act("plugin.drop", **{"from": a, "plugin": p, "to": b, "mode": "copy", "again": False})
    act("plugin.drop_at", **{"from": a, "plugin": p, "host": a, "at": 0, "series": "root", "mode": "move"})
    send("plugin.select", host=a, plugins=[p])
    act("plugin.toggle_selected")
    send("plugin.copy_selected")
    act("plugin.duplicate_selected", again=False)
    act("plugin.paste", host=b, again=False)
    act("plugin.move", **{"from": a, "plugin": p, "to": b})
    last = send("plugin.list", host=b)["plugins"][-1]["id"]
    act("plugin.remove", host=b, plugin=last)
    act("plugin.remove_selected")


def links():
    a, b = clip(0), clip(1)
    p, q = plug(a), plug(a, "compressor")
    l = act("fxlink.create", host=a, plugins=[p, q], name="B", again=False)["id"]
    act("fxlink.attach", link=l, host=b, again=False)
    act("fxlink.rename", link=l, name="C")
    act("fxlink.set_color", link=l, color_index=3)
    act("fxlink.set_enabled", link=l, enabled=False)
    d = send("fxlink.list")
    d = next(x for x in d.get("links", d.get("fx_links", [])) if x["id"] == l)
    ids = [x["id"] for x in d["plugins"]]
    act("fxlink.set_plugin_enabled", link=l, plugin=ids[0], enabled=False)
    act("fxlink.move_plugin", link=l, plugin=ids[0], index=0)
    act("fxlink.move_block", host=a, link=l, index=0)
    act("fxlink.add_plugin", link=l, identifier="lowpass", format=INTERNAL, again=False)
    act("fxlink.remove_plugin", link=l, plugin=ids[1])
    act("fxlink.repair_divergences")
    act("fxlink.detach", host=b, link=l)
    act("fxlink.set_local_output", host=b, link=l, enabled=False)
    act("fxlink.reattach", host=b, link=l)
    act("fxlink.release", host=b, link=l)
    act("fxlink.remove_block", host=a, link=l)
    send("fxlink.attach", link=l, host=b)
    act("fxlink.remove_everywhere", link=l)
    l = send("fxlink.create", host=b, plugins=[plug(b)], name="D")["id"]
    act("fxlink.delete", link=l)


def midi():
    m = act("midi.create_clip", start=0.0, end=4.0, lane=0, again=False)["id"]
    n = act("midi.add_note", id=m, pitch=60, start_beat=0.0, length_beats=1.0, again=False)
    n = (n.get("note") or n).get("id") if "note_id" not in n else n["note_id"]
    act("midi.transpose", semitones=2, note_ids=[n], again=False)
    act("midi.set_notes_enabled", enabled=False, note_ids=[n])
    act("midi.set_expression", id=m, kind="cc1", points=[[0.0, 10], [1.0, 100]])
    act("midi.delete_notes", id=m, note_ids=[n])
    i = act("instrument.add", id=m, identifier=SYNTH, again=False)
    i = send("instrument.list", id=m)["instruments"][0]["id"]
    act("instrument.toggle", id=m, plugin=i)
    act("instrument.set", id=m, identifier=SYNTH)
    act("instrument.remove", id=m)


def stems():
    s = act("stem.add", name="S", again=False)
    s = s.get("id") or s["stem"]["id"]
    act("stem.rename", id=s, name="T")
    act("stem.mute", id=s, muted=True)
    act("stem.recolor", id=s, color_index=3)
    act("stem.route_to_main", id=s, on=False)
    act("stem.move", id=s, index=1)
    act("stem.remove", id=s)
    act("project.set_tempo", bpm=100)
    a = clip(0)
    x = act("aux.create", start=0.0, end=2.0, lane=4, again=False)["id"]
    send("send.create", id=a, aux=x)
    act("send.reset_level", id=a, aux=x)
    act("send.reset_selected")
    send("send.select", id=a, auxes=[x])
    send("send.copy")
    act("send.paste", ids=[a], again=False)
    send("send.select", id=a, auxes=[x])
    act("send.remove_selected", again=False)
    send("automation.set_points", id=a, param="volume", points=[{"t": 0, "v": 0}, {"t": 0.4, "v": -6}, {"t": 0.8, "v": 0}])
    act("automation.drag_point", id=a, param="volume", index=1, t=0.4, v=-6, new_gesture=True, end=True)
    act("automation.wheel_curvature", id=a, param="volume", index=0, steps=1, new_gesture=True, again=False)
    act("automation.straighten", id=a, param="volume", index=0)


def consolidated():
    a = clip(0)
    r = act("consolidate.make", id=a, again=False)
    if r and r.get("job_id"):
        send("job.wait", id=r["job_id"], timeout_ms=60000)
    act("consolidate.edit_begin", placement=a, again=False)
    act("consolidate.edit_cancel", again=False)
    act("consolidate.unmake", placement=a)


only = os.environ.get("ONLY", "").split()
for name, body in (("objects", objects), ("groups", groups), ("marks", marks), ("plugins", plugins), ("links", links),
                   ("midi", midi), ("stems", stems), ("consolidated", consolidated)):
    if not only or name in only:
        section(name, body)

handled = {x["name"] for x in send("help")["commands"] if x["undo"] == "handled" and not x["name"].startswith("debug.")}
print("not reached: " + " ".join(sorted(handled - reached)))
shutil.rmtree(WORK, ignore_errors=True)
print("%d checks, %d failed" % (total, len(fails)))
sys.exit(1 if fails else 0)
