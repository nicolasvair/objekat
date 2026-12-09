#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Pasting into a BRAND-NEW tab (lot G, plan_retouches_2026-12-09_G_collage_onglet_neuf.md) — headless.

⌘T used to empty the clipboards, a zone copy was never hoisted across tabs, and a stale card
selection swallowed ⌘C / ⌘V in the new tab. What this proves, case by case (each case starts from
its OWN `tab.new` source):

  N1-N12  objects and zones: copy → `tab.new` (or an existing tab) → paste; the zone is recreated
          (Q1); one undo removes the whole paste; a card selection left in the tab quitted does not
          take ⌘V in the new one.
  M1-M3   MIDI notes follow the tab (⌘T no longer empties them); a copy from another tab never aims
          at the clip of the same id (Save As pair).
  A1-A2   automation passages (already survived ⌘T).
  P1-P3   plugin cards: pasted cold, the sidechain key dropped across tabs and kept in the tab itself.
  S1-S2   sends: an aux the target does not hold is ignored (no undo point); a Save As pair lays it,
          with fresh plugin ids, the same state, no sidechain.
  Q8      `project.new` in the same tab lets go of a stale card selection too.

    objekat.app/Contents/MacOS/objekat --headless --api --virtual-audio --no-recent --language=en \
        --socket=/tmp/o.sock
    ./scenario_paste_new_tab.py /tmp/o.sock /tmp/trial_paste_new_tab

(`--virtual-audio`, not `--no-audio`: P1 / S2 key a sidechain, which reads the device's clock.)
Exit: 0 if every assertion passes, 1 otherwise.
"""

import os, struct, sys

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient, ObjekatError

if len(sys.argv) != 3:
    print(__doc__)
    sys.exit(2)

SOCK, ROOT = sys.argv[1], sys.argv[2]
os.makedirs(ROOT, exist_ok=True)
SR = 48000
FILE_SECONDS = 20.0
fails = []
count = 0


def check(label, ok, detail=""):
    global count
    count += 1
    if ok:
        print("ok    " + label)
    else:
        fails.append(label)
        print("FAIL  %s  %s" % (label, detail))


def approx(a, b, eps=1e-3):
    return a is not None and abs(a - b) < eps


def write_tone(path):
    n = int(FILE_SECONDS * SR)
    x = 0.2 * np.sin(2 * np.pi * 220 * np.arange(n) / SR)
    i = np.round(x * (2 ** 23 - 1)).astype(np.int32)
    b = np.stack([i & 255, (i >> 8) & 255, (i >> 16) & 255], axis=1).astype(np.uint8)
    data = np.repeat(b, 2, axis=0).tobytes()
    with open(path, "wb") as f:
        f.write(b"RIFF" + struct.pack("<I", 36 + len(data)) + b"WAVE")
        f.write(b"fmt " + struct.pack("<IHHIIHH", 16, 1, 2, SR, SR * 6, 6, 24))
        f.write(b"data" + struct.pack("<I", len(data)) + data)


TONE = os.path.join(ROOT, "tone.wav")
write_tone(TONE)

# A Debug build's FIRST `tab.new` can take a minute or two (Perception symbolicates a call stack
# on every observed read, and the first lookup in the debug dylib is slow): hence the long timeout.
with ObjekatClient(SOCK, timeout=900) as c:
    def cmd(command, /, **params):
        return c.send(command, params or None)

    def refused(command, /, **params):
        """The error message if the command is refused, None if it went through."""
        try:
            c.send(command, params or None)
            return None
        except ObjekatError as e:
            return str(e.args[0])

    def new_tab():
        return cmd("tab.new")["id"]

    def active():
        return cmd("app.info")["active_tab"]

    def objs():
        return cmd("object.list")["objects"]

    def top():
        return [o for o in objs() if not o.get("parent")]

    def clip(start, dur, lane=0):
        return cmd("object.add", path=TONE, start=start, duration=dur, lane=lane)["id"]

    def tsel():
        return cmd("selection.get").get("time_selection")

    def can_undo():
        return refused("edit.undo") is None   # NB: really undoes — call it only as the LAST word of a case

    cmd("project.set_snap", enabled=False)

    # ═════════════════════════════════════════════════════════════════════════════════════
    # Objects and zones
    # ═════════════════════════════════════════════════════════════════════════════════════
    # N1 — objects: copy, ⌘T, paste (non-regression)
    new_tab()
    a = clip(0, 4)
    cmd("selection.set", ids=[a])
    r = cmd("edit.copy")
    check("N1 edit.copy on objects takes the objects branch", r["branch"] == "objects", str(r))
    new_tab()
    r = cmd("edit.paste")
    check("N1 edit.paste in the new tab takes the objects branch", r["branch"] == "objects", str(r))
    t = top()
    check("N1 one object with a fresh id", len(t) == 1 and t[0]["id"] != a, str(t))

    # N2 — the API door: clipboard.copy → tab.new → clipboard.paste
    new_tab()
    a = clip(0, 4)
    cmd("selection.set", ids=[a])
    cmd("clipboard.copy")
    new_tab()
    err = refused("clipboard.paste")
    check("N2 clipboard.paste in the new tab goes through", err is None, err)
    t = top()
    check("N2 one object pasted", len(t) == 1 and t[0]["id"] != a, str(t))

    # N3 — a zone, ⌘C → ⌘T → ⌘V
    new_tab()
    a = clip(0, 4)
    cmd("timesel.set", start=0.1, end=0.3, lanes=[0])
    r = cmd("edit.copy")
    check("N3 edit.copy under a zone takes the time_selection branch", r["branch"] == "time_selection", str(r))
    new_tab()
    r = cmd("edit.paste")
    t = top()
    check("N3 the zone lands in the new tab: ONE object of ~0.2 s",
          len(t) == 1 and approx(t[0]["duration"], 0.2, 5e-3), "%s %s" % (r, t))

    # N4 — the same through timesel.copy / clipboard.paste
    new_tab()
    a = clip(0, 4)
    cmd("timesel.set", start=0.1, end=0.3, lanes=[0])
    cmd("timesel.copy")
    new_tab()
    err = refused("clipboard.paste")
    t = top()
    check("N4 timesel.copy → tab.new → clipboard.paste",
          err is None and len(t) == 1 and approx(t[0]["duration"], 0.2, 5e-3), "%s %s" % (err, t))

    # N5 — an object copied, THEN a zone on another object: the paste is the zone's fragment
    new_tab()
    a = clip(0, 4, lane=0)
    b = clip(10, 6, lane=1)
    cmd("selection.set", ids=[a])
    cmd("edit.copy")
    cmd("timesel.set", start=11, end=11.5, lanes=[1])
    cmd("edit.copy")
    new_tab()
    cmd("edit.paste")
    t = top()
    check("N5 the paste is B's fragment (0.5 s), not A's 4 s",
          len(t) == 1 and approx(t[0]["duration"], 0.5, 5e-3), str(t))

    # N6 — ⌘X on a zone
    new_tab()
    src = active()
    a = clip(0, 4)
    cmd("timesel.set", start=1, end=2, lanes=[0])
    cmd("edit.cut")
    check("N6 the source lost its zone to the cut", tsel() is None, str(tsel()))
    check("N6 and the object is split around the hole", len(top()) == 2, str(top()))
    new_tab()
    cmd("edit.paste")
    t = top()
    check("N6 the cut zone pastes in the new tab (1 s)", len(t) == 1 and approx(t[0]["duration"], 1.0, 5e-3), str(t))

    # N7 — a zone on an object that sits on a stem → an EXISTING tab: no stem
    target = new_tab()                       # created FIRST, parked when the next one opens
    new_tab()
    a = clip(0, 4)
    stem = cmd("stem.add", name="S7")["id"]
    cmd("stem.assign", stem=stem, ids=[a])
    cmd("timesel.set", start=0.5, end=1.5, lanes=[0])
    cmd("edit.copy")
    cmd("tab.select", id=target)
    cmd("edit.paste")
    t = top()
    full = [cmd("object.get", id=o["id"]) for o in t]
    check("N7 pasted in the existing tab, on the Main (no stem)",
          len(t) == 1 and all("stem" not in o for o in full), str(full))

    # N8 — ONE undo takes the whole paste
    new_tab()
    a = clip(0, 4)
    b = clip(0, 4, lane=1)
    cmd("timesel.set", start=0.1, end=0.3, lanes=[0, 1])
    cmd("edit.copy")
    new_tab()
    cmd("edit.paste")
    check("N8 two fragments pasted", len(top()) == 2, str(top()))
    cmd("edit.undo")
    check("N8 a single undo removes them all", len(top()) == 0, str(top()))

    # N9 — same tab: the zone is recreated (non-regression)
    new_tab()
    a = clip(0, 4)
    cmd("timesel.set", start=0.1, end=0.3, lanes=[0])
    cmd("edit.copy")
    cmd("timesel.set", start=2, end=3, lanes=[3])
    cmd("edit.paste")
    ts = tsel()
    check("N9 same tab: the zone is re-created over the paste",
          ts and approx(ts["start"], 2.0) and approx(ts["end"], 2.2, 5e-3) and ts["lanes"] == [3], str(ts))

    # N10 — Q1: the zone is re-created in the NEW tab too, on the lanes shifted
    new_tab()
    a = clip(0, 4, lane=1)
    b = clip(0, 4, lane=2)
    cmd("timesel.set", start=0.1, end=0.3, lanes=[1, 2])
    cmd("edit.copy")
    new_tab()
    cmd("caret.set", lane=3, time=2.0)
    r = cmd("edit.paste")
    ts = tsel()
    check("N10 new tab: the zone is re-created at the caret, lanes {3,4}",
          ts and approx(ts["start"], 2.0) and approx(ts["end"], 2.2, 5e-3) and ts["lanes"] == [3, 4],
          "%s %s" % (r, ts))
    check("N10 ...with the two fragments laid", len(top()) == 2, str(top()))

    # N11 — idem into an existing tab
    target = new_tab()
    new_tab()
    a = clip(0, 4, lane=1)
    b = clip(0, 4, lane=2)
    cmd("timesel.set", start=0.1, end=0.3, lanes=[1, 2])
    cmd("edit.copy")
    cmd("tab.select", id=target)
    cmd("caret.set", lane=3, time=2.0)
    cmd("edit.paste")
    ts = tsel()
    check("N11 existing tab: the zone is re-created at the caret, lanes {3,4}",
          ts and approx(ts["start"], 2.0) and approx(ts["end"], 2.2, 5e-3) and ts["lanes"] == [3, 4], str(ts))

    # N12 — cause n°3: a card selection left in the tab quitted does not take ⌘V in the new one
    new_tab()
    a = clip(0, 4)
    pl = cmd("plugin.add", host=a, identifier="4bandEq")["plugin"]["id"]
    cmd("selection.set", ids=[a])
    cmd("clipboard.copy")
    cmd("plugin.select", host=a, plugins=[pl])
    check("N12 premise: the cards hold the keyboard in the tab we leave",
          cmd("plugin.selection")["host"] == a, str(cmd("plugin.selection")))
    new_tab()
    check("N12 the new tab holds no card selection", cmd("plugin.selection")["host"] is None,
          str(cmd("plugin.selection")))
    r = cmd("edit.paste")
    check("N12 edit.paste in the new tab takes the objects branch", r["branch"] == "objects", str(r))
    check("N12 ...and lays the object", len(top()) == 1, str(top()))

    # ═════════════════════════════════════════════════════════════════════════════════════
    # MIDI notes
    # ═════════════════════════════════════════════════════════════════════════════════════
    def midi_source():
        new_tab()
        x = cmd("midi.create_clip", start=0, end=2, lane=0)["id"]
        n = cmd("midi.add_note", id=x, pitch=60, start_beat=0, length_beats=1)["note"]["id"]
        cmd("midi.piano_roll", id=x, open=True)
        cmd("midi.select_notes", id=x, note_ids=[n])
        r = cmd("edit.copy")
        return x, n, r

    def midi_target_ready():
        y = cmd("midi.create_clip", start=0, end=2, lane=0)["id"]
        cmd("midi.piano_roll", id=y, open=True)
        cmd("midi.focus", id=y)
        return y

    # M1 — new tab
    x, n, r = midi_source()
    check("M1 edit.copy on a note selection takes midi_notes", r["branch"] == "midi_notes", str(r))
    new_tab()
    y = midi_target_ready()
    r = cmd("edit.paste")
    notes = cmd("midi.list_notes", id=y)["notes"]
    check("M1 the new tab pastes the note (pitch 60, a new id)",
          r["branch"] == "midi_notes" and len(notes) == 1 and notes[0]["pitch"] == 60 and notes[0]["id"] != n,
          "%s %s" % (r, notes))

    # M2 — existing tab
    target = new_tab()
    y = midi_target_ready()
    x, n, r = midi_source()
    cmd("tab.select", id=target)
    cmd("midi.focus", id=y)
    r = cmd("edit.paste")
    notes = cmd("midi.list_notes", id=y)["notes"]
    check("M2 an existing tab pastes the note", r["branch"] == "midi_notes" and len(notes) == 1, "%s %s" % (r, notes))

    # M3 — Save As pair: the copy never aims at the clip of the SAME id in the other version
    new_tab()
    x = cmd("midi.create_clip", start=0, end=2, lane=0)["id"]
    n = cmd("midi.add_note", id=x, pitch=60, start_beat=0, length_beats=1)["note"]["id"]
    p1 = os.path.join(ROOT, "m3_v1", "v1.objekat.json")
    p2 = os.path.join(ROOT, "m3_v2", "v2.objekat.json")
    os.makedirs(os.path.dirname(p1), exist_ok=True)
    os.makedirs(os.path.dirname(p2), exist_ok=True)
    cmd("project.save_as", path=p1)
    cmd("project.save_as", path=p2)
    v2 = active()
    v1 = cmd("tab.open", path=p1)["id"]
    cmd("midi.select_notes", id=x, note_ids=[n])
    cmd("edit.copy")
    cmd("tab.select", id=v2)
    other = cmd("midi.create_clip", start=10, end=12, lane=5)["id"]    # V2 only
    cmd("midi.select_notes", id=x, note_ids=[n])                      # notes held, no piano roll open
    cmd("selection.set", ids=[other])
    sel = cmd("selection.get")
    if n in sel.get("selected_note_ids", []):
        before = len(cmd("midi.list_notes", id=x)["notes"])
        cmd("edit.paste")
        after = len(cmd("midi.list_notes", id=x)["notes"])
        check("M3 the copy from V1 does not land in V2's clip of the same id", after == before,
              "%s -> %s" % (before, after))
        check("M3 ...it lands in the clip selected", len(cmd("midi.list_notes", id=other)["notes"]) == 1)
    else:
        print("skip  M3 not reachable by the API: selecting another clip lets go of the notes held "
              "(no state where the repli on the source clip would have decided)")

    # ═════════════════════════════════════════════════════════════════════════════════════
    # Automation
    # ═════════════════════════════════════════════════════════════════════════════════════
    def curve(oid, param="volume"):
        for lane in cmd("automation.list", id=oid)["lanes"]:
            if lane["param"] == param:
                return sorted((round(p["t"], 4), round(p["v"], 3)) for p in lane["points"])
        return []

    def row(oid, param):
        for r in cmd("automation.rows")["rows"]:
            if r["object"] == oid and r["param"] == param:
                return r
        return None

    # A1 — volume curve, zone, copy → new tab → paste on the same parameter
    new_tab()
    a = clip(0, 4)
    cmd("automation.set_points", id=a, param="volume",
        points=[{"t": 0.5, "v": -6.0}, {"t": 1.5, "v": -12.0}, {"t": 3.0, "v": -3.0}])
    cmd("automation.open", id=a, open=True)
    r = row(a, "volume")
    cmd("timesel.set", start=0, end=4, lanes=[r["lane"]])
    r = cmd("edit.copy")
    check("A1 edit.copy over the band takes the automation branch", r["branch"] == "automation", str(r))
    new_tab()
    b = clip(0, 4)
    cmd("automation.open", id=b, open=True)
    rb = row(b, "volume")
    cmd("timesel.set", start=0, end=4, lanes=[rb["lane"]])
    r = cmd("edit.paste")
    check("A1 the new tab pastes the passage (same points)",
          r["branch"] == "automation"
          and curve(b) == [(0.5, -6.0), (1.5, -12.0), (3.0, -3.0)], "%s %s" % (r, curve(b)))

    # A2 — onto the PAN row: proportion, not the raw values
    new_tab()
    a = clip(0, 4)
    cmd("automation.set_points", id=a, param="volume",
        points=[{"t": 0.5, "v": -6.0}, {"t": 1.5, "v": -12.0}])
    cmd("automation.open", id=a, open=True)
    cmd("timesel.set", start=0, end=4, lanes=[row(a, "volume")["lane"]])
    cmd("edit.copy")
    new_tab()
    b = clip(0, 4)
    cmd("automation.set_points", id=b, param="pan", points=[{"t": 0.0, "v": 0.0}])
    cmd("automation.open", id=b, open=True)
    cmd("timesel.set", start=0, end=4, lanes=[row(b, "pan")["lane"]])
    r = cmd("edit.paste")
    pan = curve(b, "pan")
    check("A2 pan row: the passage lands, values within the pan range",
          r["branch"] == "automation" and len(pan) >= 2 and all(-1.0 <= v <= 1.0 for _, v in pan), "%s %s" % (r, pan))

    # ═════════════════════════════════════════════════════════════════════════════════════
    # Plugin cards
    # ═════════════════════════════════════════════════════════════════════════════════════
    def plugin_row(host, pid):
        for p in cmd("plugin.list", host=host)["plugins"]:
            if p["id"] == pid:
                return p
        return None

    def compressor(host):
        p = cmd("plugin.add", host=host, identifier="compressor", format="TracktionInternal")["plugin"]["id"]
        return p

    new_tab()
    src_tab = active()
    a = clip(0, 4, lane=0)
    key = clip(0, 4, lane=1)
    a2 = clip(0, 4, lane=2)
    comp = compressor(a)
    params = cmd("plugin.get_params", plugin=comp)["params"]
    lo, hi = params[0]["min"], params[0]["max"]
    VAL = lo + (hi - lo) * 0.3
    cmd("plugin.set_param", plugin=comp, index=0, value=VAL)
    cmd("plugin.set_sidechain", host=a, plugin=comp, source=key)
    cmd("wait_idle", timeout_ms=10000)
    have_key = (plugin_row(a, comp) or {}).get("sidechain") not in (None, {})
    check("P1 premise: the card in the source holds a sidechain key", have_key, str(plugin_row(a, comp)))
    cmd("plugin.select", host=a, plugins=[comp])
    cmd("plugin.copy_selected")
    new_tab()
    m = clip(0, 4)
    made = cmd("plugin.paste", host=m)["plugins"]
    row_m = plugin_row(m, made[0]) if made else None
    check("P1 one card pasted, under a new id", len(made) == 1 and made[0] != comp, str(made))
    got = cmd("plugin.get_params", plugin=made[0])["params"][0]["value"] if made else None
    check("P1 the setting is the copied one", approx(got, VAL, abs(hi - lo) * 1e-3 + 1e-3), "%s vs %s" % (got, VAL))
    check("P1 the sidechain key of ANOTHER tab is dropped", row_m is not None and not row_m.get("sidechain"),
          str(row_m))

    # P3 — one undo removes the card
    cmd("edit.undo")
    check("P3 undo removes the pasted card", len(cmd("plugin.list", host=m)["plugins"]) == 0,
          str(cmd("plugin.list", host=m)))

    # P2 — back in the tab itself, after a round trip: the key is KEPT
    cmd("tab.select", id=src_tab)
    cmd("plugin.select", host=a2, plugins=[])
    made2 = cmd("plugin.paste", host=a2)["plugins"]
    row_a2 = plugin_row(a2, made2[0]) if made2 else None
    sc = (row_a2 or {}).get("sidechain")
    check("P2 same tab after a round trip: the sidechain key is kept",
          bool(sc) and key in str(sc), str(row_a2))

    # ═════════════════════════════════════════════════════════════════════════════════════
    # Sends
    # ═════════════════════════════════════════════════════════════════════════════════════
    # S1 — a new tab holds no aux: ignored, no undo point
    new_tab()
    a = clip(0, 4, lane=0)
    aux = cmd("aux.create", start=0, end=4, lane=2)["id"]
    cmd("send.set_level", id=a, aux=aux, db=-3)
    cmd("send.select", id=a, auxes=[aux])
    cmd("send.copy")
    new_tab()
    b = clip(0, 4)
    r = cmd("send.paste", ids=[b])
    check("S1 no aux in the target: laid 0", r["laid"] == 0, str(r))
    # The only undo point the new tab holds is the object's own creation: one undo takes IT, never a send.
    err = refused("edit.undo")
    check("S1 ...and no undo point of its own (the one undo takes the object's creation)",
          err is None and len(top()) == 0, "%s %s" % (err, top()))

    # S2 — a Save As pair: the aux of the same id is there
    new_tab()
    a = clip(0, 4, lane=0)
    b = clip(0, 4, lane=1)
    kk = clip(0, 4, lane=3)
    aux = cmd("aux.create", start=0, end=4, lane=2)["id"]
    cmd("send.set_level", id=a, aux=aux, db=-3)
    host = next(s for s in cmd("send.list", id=a)["sends"] if s["aux"] == aux)["chain_host"]
    sp = cmd("plugin.add", host=host, identifier="compressor", format="TracktionInternal")["plugin"]["id"]
    sparams = cmd("plugin.get_params", plugin=sp)["params"]
    slo, shi = sparams[0]["min"], sparams[0]["max"]
    SVAL = slo + (shi - slo) * 0.7
    cmd("plugin.set_param", plugin=sp, index=0, value=SVAL)
    keyed = refused("plugin.set_sidechain", host=host, plugin=sp, source=kk)
    cmd("automation.set_points", id=a, param="send:" + aux, points=[{"t": 0.0, "v": -6.0}, {"t": 2.0, "v": -12.0}])
    q1 = os.path.join(ROOT, "s2_v1", "v1.objekat.json")
    q2 = os.path.join(ROOT, "s2_v2", "v2.objekat.json")
    os.makedirs(os.path.dirname(q1), exist_ok=True)
    os.makedirs(os.path.dirname(q2), exist_ok=True)
    cmd("project.save_as", path=q1)
    cmd("project.save_as", path=q2)
    v2 = active()
    cmd("tab.open", path=q1)                                  # V1, active
    check("S2 premise: the send's plugin holds a sidechain key in V1",
          keyed is None and bool((plugin_row(host, sp) or {}).get("sidechain")), "%s %s" % (keyed, plugin_row(host, sp)))
    cmd("send.select", id=a, auxes=[aux])
    cmd("send.copy")
    cmd("tab.select", id=v2)
    r = cmd("send.paste", ids=[b])
    check("S2 the aux of the same id exists in V2: laid 1", r["laid"] == 1, str(r))
    row_b = next((s for s in cmd("send.list", id=b)["sends"] if s["aux"] == aux), {})
    ps = row_b.get("plugins", [])
    check("S2 the mini-chain holds ONE plugin, under a fresh id", len(ps) == 1 and ps[0]["id"] != sp, str(row_b))
    if len(ps) == 1:
        got = cmd("plugin.get_params", plugin=ps[0]["id"])["params"][0]["value"]
        check("S2 ...with the copied setting", approx(got, SVAL, abs(shi - slo) * 1e-3 + 1e-3), "%s vs %s" % (got, SVAL))
        check("S2 ...and no sidechain key", not (plugin_row(row_b["chain_host"], ps[0]["id"]) or {}).get("sidechain"),
              str(plugin_row(row_b["chain_host"], ps[0]["id"])))
    check("S2 the level curve came along", len(curve(b, "send:" + aux)) == 2, str(curve(b, "send:" + aux)))

    # ═════════════════════════════════════════════════════════════════════════════════════
    # Q8 — project.new in the SAME tab lets go of a stale card selection
    # ═════════════════════════════════════════════════════════════════════════════════════
    new_tab()
    a = clip(0, 4)
    pl = cmd("plugin.add", host=a, identifier="4bandEq")["plugin"]["id"]
    cmd("plugin.select", host=a, plugins=[pl])
    cmd("project.new")
    check("Q8 project.new: no card selection survives", cmd("plugin.selection")["host"] is None,
          str(cmd("plugin.selection")))

print("\n%d assertion(s), %s" % (count, "ALL PASS" if not fails else "%d FAILED: %s" % (len(fails), fails)))
sys.exit(1 if fails else 0)
