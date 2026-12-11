#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Control mappings, INCREMENT 6 of docs/plan_midi_mapping.md: the « MIDI mapping » WINDOW, as far as it can be tested WITHOUT
one. The window itself (drawing, clicks, ↑ / ↓ / ⌫, first click) is looked at by a person; what is checked here is what the window
READS and what must hold when it can never open: the commands `mapping.window.*`, the filters, the sentence under the top
bar, the extended `mapping.list` (the rows' labels, activity at the head, device present), and that --headless creates no window.

  A  headless: the window cannot open, nothing is created, closing is harmless
  B  `mapping.list`: labels, `active_now`, `device_present`; `active_only`; `t`; bad parameters
  C  the window's filters (`active_only`, `source_filter`) and what its list would show
  D  the sentence under the top bar follows mapping mode
  E  removing the mapping mode has just made: the list follows
  F  the process owns no window at the end

    ./scenario_mapping_window_headless.py /path/to/objekat.app

Headless only (never a window). Exit: 0 if every assertion passes, 1 otherwise, 2 on bad usage.
"""
import os, subprocess
from mapping_scenario_common import *

BIN = usage(__doc__)


def window_count_for_pid(pid):
    """Windows the process owns, off the WindowServer's own list (no permission needed). None if Quartz is not there."""
    try:
        import Quartz
    except ImportError:
        return None
    info = Quartz.CGWindowListCopyWindowInfo(Quartz.kCGWindowListOptionAll, Quartz.kCGNullWindowID)
    return sum(1 for w in info if w.get("kCGWindowOwnerPID") == pid)


def app_pid():
    sock = "/tmp/objk-window-%d.sock" % os.getpid()
    try:
        out = subprocess.check_output(["pgrep", "-f", sock], text=True)
        return int(out.split()[0])
    except Exception:
        return None


def wstatus(c, **kw):
    return c.send("mapping.window.status", kw or None)


def rows(c, **kw):
    return c.send("mapping.list", kw or None)


def body(c):
    dev = device(c)
    a = add_clip(c, lane=0, start=0)        # 0 … 0.4 s
    b = add_clip(c, lane=1, start=10)       # 10 … 10.4 s
    seek(c, 0.2)
    m_a = add(c, src_cc(dev, 20), t_param(a, "volume"))
    m_b = add(c, src_cc(dev, 21), t_param(b, "pan"))
    m_act = add(c, src_note(dev, 36), t_action("transport.playStop"))
    m_key = add(c, src_key(96), t_action("transport.loop"))
    ghost = {"type": "midiCC", "device": {"id": "no-such-device", "name": "Twister"}, "channel": 3, "number": 5}
    m_ghost = add(c, ghost, t_param(a, "pan"))

    # ── A ---------------------------------------------------------------------------------------------------
    section("A  headless: no window, ever")
    st = wstatus(c)
    check("has_interface is false and the window is not open", st["has_interface"] is False and st["open"] is False, st)
    check("opening is refused (invalid_state)", refused(c, "mapping.window.open") == "invalid_state")
    check("... and nothing opened", wstatus(c)["open"] is False)
    try:
        st = c.send("mapping.window.close")
        check("closing nothing is not an error", st["open"] is False, st)
    except ObjekatError as e:
        check("closing nothing is not an error", False, e)
    check("closing does not touch mapping mode", wstatus(c)["learning"] is False)

    # ── B ---------------------------------------------------------------------------------------------------
    section("B  mapping.list, as the window reads it")
    r = rows(c)
    ms = {m["id"]: m for m in r["mappings"]}
    check("five mappings, the order they were made",
          r["count"] == 5 and r["total"] == 5 and [m["id"] for m in r["mappings"]] == [m_a, m_b, m_act, m_key, m_ghost], r)
    check("a is active under the caret, b is not", ms[m_a]["active_now"] is True and ms[m_b]["active_now"] is False, r)
    check("an action is always active", ms[m_act]["active_now"] is True)
    check("a key is a present device and active", ms[m_key]["device_present"] is True and ms[m_key]["active_now"] is True)
    check("the virtual device is present", ms[m_a]["device_present"] is True and ms[m_b]["device_present"] is True)
    check("an unplugged device is absent, and its mapping is not active", ms[m_ghost]["device_present"] is False
          and ms[m_ghost]["active_now"] is False, ms[m_ghost])
    check("labels: a CC names its device, channel and number", "ch 1" in ms[m_a]["source_label"]
          and "CC 20" in ms[m_a]["source_label"], ms[m_a]["source_label"])
    check("... the unplugged device keeps the name recorded with the mapping", "Twister" in ms[m_ghost]["source_label"]
          and "ch 3" in ms[m_ghost]["source_label"], ms[m_ghost]["source_label"])
    check("... a note is named as the piano roll names it (36 = C2, 60 = C4)", "C2" in ms[m_act]["source_label"],
          ms[m_act]["source_label"])
    check("... a target: owner · function", ms[m_a]["target_label"].endswith("· Volume")
          and ms[m_b]["target_label"].endswith("· Pan") and " · " in ms[m_a]["target_label"], ms[m_a]["target_label"])
    check("... an action has no owner", ms[m_act]["target_label"] == "Play / stop", ms[m_act]["target_label"])
    r = rows(c, active_only=True)
    check("active_only keeps the active ones (a, the action, the key)", [m["id"] for m in r["mappings"]] == [m_a, m_act, m_key]
          and r["count"] == 3 and r["total"] == 5, r)
    r = rows(c, active_only=True, t=10.2)
    check("... at t=10.2: b instead of a", [m["id"] for m in r["mappings"]] == [m_b, m_act, m_key], r)
    check("`t` alone changes `active_now`", {m["id"]: m["active_now"] for m in rows(c, t=10.2)["mappings"]}[m_a] is False)
    r = rows(c, source="midi", active_only=True)
    check("the source filter and active_only combine", [m["id"] for m in r["mappings"]] == [m_a, m_act], r)
    check("a bad `t` is refused", refused(c, "mapping.list", t="soon") == "bad_params")
    check("a bad `source` is refused", refused(c, "mapping.list", source="serial") == "bad_params")
    seek(c, 10.2)
    r = rows(c, active_only=True)
    check("the head moved: the rows follow it", [m["id"] for m in r["mappings"]] == [m_b, m_act, m_key], r)
    seek(c, 0.2)

    # ── C ---------------------------------------------------------------------------------------------------
    section("C  the window's filters")
    st = wstatus(c)
    check("the default: all sources, every mapping", st["source_filter"] == "all" and st["active_only"] is False
          and st["rows"] == 5 and st["total"] == 5, st)
    st = wstatus(c, active_only=True)
    check("« active objects »: a, the action, the key", st["active_only"] is True and st["rows"] == 3, st)
    st = wstatus(c, source_filter="key")
    check("keys only (and active): the one key", st["source_filter"] == "key" and st["rows"] == 1, st)
    st = wstatus(c, source_filter="midi")
    check("MIDI only (and active): a and the action", st["rows"] == 2, st)
    st = wstatus(c, active_only=False)
    check("MIDI only, not narrowed to the active: four", st["rows"] == 4, st)
    check("a bad filter is refused", refused(c, "mapping.window.status", source_filter="serial") == "bad_params")
    check("setting the filters opens nothing", wstatus(c)["open"] is False)
    wstatus(c, source_filter="all")

    # ── D ---------------------------------------------------------------------------------------------------
    section("D  the sentence under the top bar")
    off = wstatus(c)["hint"]
    check("off: it invites to turn mapping mode on", isinstance(off, str) and len(off) > 10, off)
    c.send("mapping.learn.start")
    st = wstatus(c)
    check("on: another sentence, and learning is reported", st["learning"] is True and st["hint"] != off, st)
    pick = st["hint"]
    c.send("mapping.learn.pick", {"target": t_param(b, "volume")})
    st = wstatus(c)
    check("a function pending: it names it", st["hint"] != pick and "Volume" in st["hint"], st)
    pending = st["hint"]
    n = len(rows(c)["mappings"])
    d = device(c)
    c.send("midi.virtual.send", {"events": [{"kind": "cc", "note": 50, "velocity": 64, "delay_ms": 0, "channel": 1}]})
    end = __import__("time").time() + 8
    while __import__("time").time() < end and len(rows(c)["mappings"]) == n:
        __import__("time").sleep(0.05)
    st = wstatus(c)
    check("a controller arrived: the mapping is made and the sentence says what it is bound to",
          len(rows(c)["mappings"]) == n + 1 and st["hint"] != pending and "CC 50" in st["hint"], st)
    bound = c.send("mapping.learn.status")["bound_mapping"]
    check("the list shows it, with its labels", any(m["id"] == bound and "CC 50" in m["source_label"]
                                                      for m in rows(c)["mappings"]))

    # ── E ---------------------------------------------------------------------------------------------------
    section("E  removing the mapping just made")
    check("it is the one mapping mode is bound to", bound is not None)
    c.send("mapping.remove", {"id": bound})
    check("the list no longer has it", all(m["id"] != bound for m in rows(c)["mappings"]))
    c.send("mapping.learn.stop")
    check("stopped: the sentence is the first again", wstatus(c)["hint"] == off and wstatus(c)["learning"] is False)

    # ── F ---------------------------------------------------------------------------------------------------
    section("F  no window was created")
    pid = app_pid()
    n = window_count_for_pid(pid) if pid else None
    if n is None:
        print("  skip  (no pid or no Quartz: the window list was not read)")
    else:
        check("the headless process owns no window (WindowServer's list)", n == 0, n)


run(BIN, "window", body)
