#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""An AUX that sends to another aux (lot C, session format 42; docs/plan_retouches_2026-12-06_C_aux_vers_aux.md §4.2).

What a person asks — "send this reverb into that delay" — and what can be asserted of it with no screen:

  AA1  the ear, one level, two creation orders (the engine edge of patch 0053), the bridge's counters
  AA2  latency (20 ms) on the sender aux, then on the send's own mini-chain
  AA3  a chain X -> A -> B -> C (levels add up; no rank)
  AA4  loops: refused `cycle` (create, candidates, forced entry, three auxes)
  AA5  groups: siblings in a group, up out of a group, DOWN into a group (`auxDescends`), group to group, a muted group
  AA6  stems: inside a stem, to the Main, from the Main into a stem (`outOfStem`)
  AA7  time: windows that overlap only in part, an infinite sender, the offer
  AA8  positions of the A -> B send (input / chain / pre / post) and a muted sender aux
  AA9  the send level AUTOMATED
  AA10 solo: X soloed (the chain is heard), B soloed (wet only, the whole chain that ends in it), A soloed (A's return AND
       what A feeds: B, C), C soloed
  AA11 undo / redo of every gesture, then save, KILL the app, reopen in a new process (--app), format 42
  AA12 cut / duplicate / delete of the sender aux and of the receiving aux
  AA13 the send marker of an aux (`debug.send_marker_audit`)
  AA14 the offer of an aux (the Aux tool's buttons themselves, and the wire, are T-UI: no command reads them);
       AA14b an INFINITE aux that sends (lot H: the model side of the button column its band now carries)

The wet of a send is measured as E_on - E_off (the same export with that send disabled), never by panning
(the method of scenario_bridge_sends.py, of which the helpers below are the few that are needed). Levels are
read against the SOURCE, corrected by the export's own offset (calibrated once on a bare object).

    objekat.app/Contents/MacOS/objekat --headless --api --no-recent --language=en --socket=/tmp/aa.sock
    ./scenario_aux_to_aux.py /tmp/aa.sock /tmp/trial_aa/project.objekat [--only AA1,AA5] [--app /path/to/objekat.app]

`--app` lets AA11 reopen the project in a REAL new process (its own socket, headless, killed at the end); without
it AA11 reopens in the same process and says so. NOT `--no-audio` (the sends ride the audio bridge, which reads the
device's clock; the app is launched with `--virtual-audio`, AA11's second process too): exits 2 if `app.info` says
audio is not running. A DEBUG build. Exit: 0 if everything passes, 1
otherwise. NEVER run it with a window: this scenario touches no `view.*` / `input.*`.

NOT covered here, and to be SEEN (T-UI of the plan): under the Aux tool an aux block has NO send button until it holds a
send, then the buttons appear and the aux-to-aux WIRE leaves the first one, and go again with the last send; the send
cards of an aux in the signal view and its "Send to..." menu.
"""

import json, math, os, subprocess, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient, ObjekatError
import bridge_scenario_common as B

args = sys.argv[1:]


def opt(name, n=0):
    if name in args:
        i = args.index(name)
        vals = args[i + 1:i + 1 + n]
        del args[i:i + 1 + n]
        return vals if n else True
    return None


ONLY = (opt("--only", 1) or [None])[0]
ONLY = set(ONLY.split(",")) if ONLY else None
APP = (opt("--app", 1) or [None])[0]

T = B.Tally(ObjekatError)
step, check, probe = T.step, T.check, T.probe

if len(args) != 2:
    print(__doc__)
    sys.exit(2)
SOCK, PROJ = args
DIR = os.path.dirname(PROJ)
os.makedirs(DIR, exist_ok=True)

SR = B.SR
LSB = 1.0 / 8388607.0
TOL = 2.0 * LSB
IMP_AMP = 0.2


def want(s):
    return ONLY is None or s in ONLY


def out(name):
    return os.path.join(DIR, name)


def fixtures():
    B._write24(out("imp.wav"), [IMP_AMP if i == SR else 0.0 for i in range(3 * SR)])
    B._write24(out("imp6.wav"), [IMP_AMP if i == SR else 0.0 for i in range(6 * SR)])
    B._write24(out("imp_small.wav"), [0.05 if i == 2 * SR else 0.0 for i in range(3 * SR)])
    B.make_sine(out("sine1k.wav"), seconds=4.0, hz=1000.0, dbfs=-12.0)


# --------------------------------------------------------------------------------------------------
# Helpers (the few of scenario_bridge_sends.py that this scenario needs)
# --------------------------------------------------------------------------------------------------

def wait(c):
    c.send("wait_idle")


def settle(c):
    """The bridge sync is coalesced on the main queue: let it run, then run what it scheduled."""
    wait(c)
    time.sleep(0.3)
    wait(c)


def fresh(c, name):
    c.send("solo.clear")
    c.send("project.new")
    os.makedirs(out(name), exist_ok=True)
    c.send("project.save_as", {"path": out(name + "/project.objekat")})


def render(c, name, t0=0.0, t1=3.0):
    wait(c)
    r = c.send("export.run", {"format": "wav", "sample_rate": SR, "dithering": False,
                              "start": t0, "end": t1, "path": out(name)})
    c.send("job.wait", {"id": r["job_id"], "timeout_ms": 180000})
    return B.read_wav(out(name))[0]


def sub(a, b):
    n = min(len(a), len(b))
    return [a[i] - b[i] for i in range(n)]


def add(a, b):
    n = min(len(a), len(b))
    return [a[i] + b[i] for i in range(n)]


def maxabs(s):
    return max((abs(v) for v in s), default=0.0)


def obj(c, path, lane, start=0.0):
    return c.send("object.add", {"path": out(path), "lane": lane, "start": start})["id"]


def aux(c, lane, start=0.0, end=3.0):
    return c.send("aux.create", {"start": start, "end": end, "lane": lane})["id"]


def grp(c, ids):
    return c.send("group.create", {"ids": ids})["id"]


def lay_send(c, x, a, db, **more):
    c.send("send.set_level", {"id": x, "aux": a, "db": db, **more})


def refused_and_off(c, x, a, why):
    """A send that cannot run is never "on but silent" (M-MIX-22): off, with its reason, and it is not turned on again."""
    e = send_entry(c, x, a)
    ok = e is not None and e["status"] == "refused" and e["refusal"] == why and e["enabled"] is False and not e.get("routed")
    try:
        c.send("send.enable", {"id": x, "aux": a, "enabled": True})
        return False, "turned on again"
    except Exception as err:
        return ok and why in str(err), (e, str(err))


def enable(c, x, a, on):
    c.send("send.enable", {"id": x, "aux": a, "enabled": on})


def send_entry(c, x, a):
    for e in c.send("send.list", {"id": x})["sends"]:
        if e["aux"] == a:
            return e
    return None


def candidates(c, x):
    return {e["aux"]: e["refusal"] for e in c.send("send.candidates", {"id": x})["candidates"]}


def refused(label, fn, word):
    """`send.create` must be refused invalid_state, the reason named in the message."""
    try:
        fn()
    except ObjekatError as e:
        check(label, e.code == "invalid_state" and word in e.message, "%s %s" % (e.code, e.message))
        return
    check(label, False, "it was accepted")


def silent(label, wet, tol=1e-6):
    m = maxabs(wet)
    check(label + ": silent", m <= tol, "%.3e" % m)


def add_test(c, host, kind, latency_ms=None, gain_db=None):
    p = {"host": host, "type": kind}
    if latency_ms is not None:
        p["latency_ms"] = latency_ms
    if gain_db is not None:
        p["gain_db"] = gain_db
    return c.send("debug.add_test_plugin", p)


def send_host(c, x, a):
    rows = [r for r in c.send("send.list", {"id": x})["sends"] if r["aux"] == a]
    return rows[0].get("chain_host") if rows else None


def lay_trim_stages(c, host, in_db=-6.0, out_db=-3.0):
    ids = []
    for index in (0, None):
        params = {"host": host, "face": "gain"}
        if index is not None:
            params["index"] = index
        ids.append(c.send("plugin.add_gain_stage", params)["plugin"]["id"])
    for pid, db in zip(ids, (in_db, out_db)):
        c.send("plugin.set_param", {"plugin": pid, "index": 0, "value": db})
    return ids


def build_of(c):
    return (((c.send("debug.bridge_report") or {}).get("engine") or {}).get("build") or {})


def bridge_report(c, secs=0.8):
    """The newest published build; the LIVE graph only exists once the playback context is allocated."""
    c.send("transport.play", {})
    time.sleep(secs)
    rep = c.send("debug.bridge_report")
    c.send("transport.stop")
    wait(c)
    return rep


def send_readers(rep):
    eng = rep.get("engine") or {}
    return [r for r in eng.get("readers", []) if r.get("consumer") in ("auxInput", "aux")]


# The export's own offset against the file (0.2 comes out lower: the same for the dry and any wet) and the
# place of a bare impulse, calibrated ONCE.
_CAL = {}


def calibrate(c):
    if not _CAL:
        fresh(c, "CAL")
        obj(c, "imp.wav", 0)
        d = render(c, "CAL.wav")
        pk = B.peak_index(d)
        _CAL["idx"] = pk
        _CAL["k"] = 20.0 * math.log10(abs(d[pk]) / IMP_AMP)
        print("       (a bare impulse: peak at sample %d, export offset %.3f dB)" % (pk, _CAL["k"]))
    return _CAL


def wet_db(wet):
    pw = B.peak_index(wet)
    if pw is None:
        return None
    return 20.0 * math.log10(max(abs(wet[pw]), 1e-12) / IMP_AMP) - _CAL.get("k", 0.0)


def measure(c, label, x, a, t1=3.0):
    """Wet of the send x -> a by difference: (dry, wet). Also asserts that two exports of one state agree."""
    on = render(c, label + "_on.wav", 0.0, t1)
    enable(c, x, a, False)
    off = render(c, label + "_off.wav", 0.0, t1)
    off2 = render(c, label + "_off2.wav", 0.0, t1)
    enable(c, x, a, True)
    check(label + ": two identical exports subtract to zero", maxabs(sub(off, off2)) == 0.0, maxabs(sub(off, off2)))
    return off, sub(on, off)


def check_wet(c, label, x, a, expect_db, idx=None, tol=0.05, t1=3.0):
    """The wet of x -> a is `expect_db` re the SOURCE and lands on the sample of the dry."""
    cal = calibrate(c)
    dry, wet = measure(c, label, x, a, t1)
    db, pw = wet_db(wet), B.peak_index(wet)
    print("       %s: wet peak @%s, %s dB re source (wanted %.2f)" % (label, pw, None if db is None else "%.3f" % db, expect_db))
    check(label + ": the wet is there", db is not None, "silent")
    if db is None:
        return dry, wet
    check(label + ": %.1f dB (+-%.2f)" % (expect_db, tol), abs(db - expect_db) <= tol, "%.3f" % db)
    want_idx = cal["idx"] if idx is None else idx
    check(label + ": on the sample of the dry (%d)" % want_idx, pw == want_idx, "%s vs %s" % (pw, want_idx))
    return dry, wet


def chain(c, name, order="AB", n=2, long=False, lanes=(5, 6, 7)):
    """X (lane 0) and `n` auxes. `order` is the CREATION order of the first two ("AB": A then B, "BA": B then A);
    the sends X -> A and A -> B are laid at -6 dB. Returns x, [aux...]."""
    fresh(c, name)
    end = 6.0 if long else 3.0
    x = obj(c, "imp6.wav" if long else "imp.wav", 0)
    ids = {}
    seq = list("BA") if order == "BA" else list("AB")
    for k in seq[:2]:
        ids[k] = aux(c, lanes[0] if k == "A" else lanes[1], 0.0, end)
    auxes = [ids["A"], ids["B"]]
    if n > 2:
        auxes.append(aux(c, lanes[2], 0.0, end))
    lay_send(c, x, auxes[0], -6.0)
    lay_send(c, auxes[0], auxes[1], -6.0)
    return x, auxes


# --------------------------------------------------------------------------------------------------
# AA1 - the ear, same level, two creation orders
# --------------------------------------------------------------------------------------------------

def section_AA1(c):
    print("\n--- AA1  X -> A -> B (-6, -6): the wet of B is -12 dB on the sample, whatever the creation order")
    for order in ("AB", "BA"):
        tag = "AA1" + order
        x, (a, b) = chain(c, tag, order, long=True)
        check_wet(c, tag + " wet via B", a, b, -12.0)
        e = send_entry(c, a, b)
        check(tag + ": the send A -> B is active", e is not None and e["status"] == "active" and e["routed"] is True, e)
        # (c) a 5 s play: every reader aligned, no hole
        rep = bridge_report(c, 5.0)
        rds = send_readers(rep)
        print("       %s: %d send reader(s): %s" % (tag, len(rds), [(r.get("blocks_read"), r.get("blocks_uncovered")) for r in rds]))
        probe(tag + ": two send readers (X -> A, A -> B)", len(rds) == 2, len(rds))
        probe(tag + ": every reader aligned", all(r.get("alignment_error_samples") == 0 for r in rds), rds)
        probe(tag + ": no block uncovered, some read", all(r.get("blocks_uncovered", 0) == 0 and r.get("blocks_read", 0) > 0
                                                          for r in rds), rds)
        probe(tag + ": no torn block", all(r.get("blocks_torn", 0) == 0 for r in rds), rds)


# --------------------------------------------------------------------------------------------------
# AA2 - latency
# --------------------------------------------------------------------------------------------------

def section_AA2(c):
    print("\n--- AA2  20 ms of latency on A, then on the send A -> B: the wet stays on the dry")
    calibrate(c)
    x, (a, b) = chain(c, "AA2a")
    add_test(c, a, "latencyTester", 20.0)
    settle(c)
    time.sleep(0.4)
    wait(c)
    dry, wet = measure(c, "AA2a", a, b)
    db, pw, pd = wet_db(wet), B.peak_index(wet), B.peak_index(dry)
    check("AA2a: the wet is -12 dB", db is not None and abs(db + 12.0) <= 0.05, db)
    check("AA2a: on the sample of the dry", pw == pd, "%s vs %s" % (pw, pd))
    bridge_report(c)
    bd = build_of(c)
    probe("AA2a: the build converged in at most two passes", bd.get("converged") is True and (bd.get("passes") or 9) <= 2, bd)
    x, (a, b) = chain(c, "AA2b")
    host = send_host(c, a, b)
    check("AA2b: send.list gives the send's chain_host", host is not None, host)
    if host is not None:
        add_test(c, host, "latencyTester", 20.0)
        settle(c)
        time.sleep(0.4)
        wait(c)
        dry, wet = measure(c, "AA2b", a, b)
        db, pw, pd = wet_db(wet), B.peak_index(wet), B.peak_index(dry)
        check("AA2b: the wet is -12 dB", db is not None and abs(db + 12.0) <= 0.05, db)
        check("AA2b: on the sample of the dry", pw == pd, "%s vs %s" % (pw, pd))
        bridge_report(c)
        bd = build_of(c)
        probe("AA2b: the build converged in at most two passes", bd.get("converged") is True and (bd.get("passes") or 9) <= 2, bd)


# --------------------------------------------------------------------------------------------------
# AA3 - a chain of three
# --------------------------------------------------------------------------------------------------

def section_AA3(c):
    print("\n--- AA3  X -> A -> B -> C: the gains add up, and the plan holds no rank for it")
    x, (a, b, cc) = chain(c, "AA3", n=3)
    lay_send(c, b, cc, -6.0)
    # Toggling A -> B takes away B's own wet (-12 dB) AND what B goes on to send to C (-12 + -6 = -18 dB):
    # the two land on the same sample, so the difference is their sum, not -12.
    both = 20.0 * math.log10(10.0 ** (-12.0 / 20.0) + 10.0 ** (-18.0 / 20.0))
    check_wet(c, "AA3 wet via B (B + what B sends to C: %.3f dB)" % both, a, b, both)
    check_wet(c, "AA3 wet via C", b, cc, -18.0)
    rep = bridge_report(c)
    ranks = (rep.get("model") or {}).get("aux_ranks")
    check("AA3: aux_ranks is empty (P-W0: weight 0)", not ranks, ranks)


# --------------------------------------------------------------------------------------------------
# AA4 - loops
# --------------------------------------------------------------------------------------------------

def section_AA4(c):
    print("\n--- AA4  loops: B -> A refused `cycle`, in the offer, forced entry silent, a loop of three")
    x, (a, b, cc) = chain(c, "AA4", n=3)
    refused("AA4: send.create B -> A is refused cycle", lambda: c.send("send.create", {"id": b, "aux": a}), "cycle")
    check("AA4: send.candidates of B says cycle for A", candidates(c, b).get(a) == "cycle", candidates(c, b))
    only = render(c, "AA4_only.wav")
    refused("AA4: forced through the machine's door, it asks", lambda: lay_send(c, b, a, -6.0), "cut_routes")
    check("AA4: ... and nothing was done", send_entry(c, b, a) is None, send_entry(c, b, a))
    lay_send(c, b, a, -6.0, cut_routes=True)
    check("AA4: accepted, the entry is kept, off, refused cycle, not routed", *refused_and_off(c, b, a, "cycle"))
    both = render(c, "AA4_both.wav")
    check("AA4: the refused send adds nothing (export identical without it)", maxabs(sub(both, only)) == 0.0, maxabs(sub(both, only)))
    c.send("send.remove", {"id": b, "aux": a})
    # a loop of three: A -> B (laid), B -> C, then C -> A
    lay_send(c, b, cc, -6.0)
    refused("AA4: send.create C -> A (A -> B -> C -> A) is refused cycle", lambda: c.send("send.create", {"id": cc, "aux": a}), "cycle")
    check("AA4: send.candidates of C says cycle for A", candidates(c, cc).get(a) == "cycle", candidates(c, cc))
    off = render(c, "AA4_3_off.wav")
    lay_send(c, cc, a, -6.0, cut_routes=True)
    check("AA4: the forced loop of three is off, refused cycle", *refused_and_off(c, cc, a, "cycle"))
    silent("AA4 the loop of three: the refused send adds nothing", sub(render(c, "AA4_3_on.wav"), off))


# --------------------------------------------------------------------------------------------------
# AA5 - groups
# --------------------------------------------------------------------------------------------------

def section_AA5(c):
    print("\n--- AA5  groups: inside, up, DOWN (auxDescends), group to group, a muted group")
    calibrate(c)
    # (a) A and B children of one group (X outside it)
    fresh(c, "AA5a")
    x = obj(c, "imp.wav", 0)
    o = obj(c, "imp_small.wav", 3)
    a, b = aux(c, 4), aux(c, 5)
    g = grp(c, [a, b, o])
    lay_send(c, x, a, -6.0)
    lay_send(c, a, b, -6.0)
    e = send_entry(c, a, b)
    check("AA5a: A -> B (siblings in a group) is active", e is not None and e["status"] == "active", e)
    check_wet(c, "AA5a wet via B", a, b, -12.0)
    # (b) A inside a group, B at the top level: up and out
    fresh(c, "AA5b")
    x = obj(c, "imp.wav", 0)
    o = obj(c, "imp_small.wav", 3)
    a = aux(c, 4)
    g = grp(c, [a, o])
    b = aux(c, 8)
    lay_send(c, x, a, -6.0)
    lay_send(c, a, b, -6.0)
    e = send_entry(c, a, b)
    check("AA5b: A (in a group) -> B (top level) is active", e is not None and e["status"] == "active", e)
    check_wet(c, "AA5b wet via B", a, b, -12.0)
    # The ranks that exist come from X -> A (X sends INTO the group): what A -> B must add is NOTHING.
    m1 = (bridge_report(c).get("model") or {})
    enable(c, a, b, False)
    settle(c)
    m0 = (bridge_report(c).get("model") or {})
    enable(c, a, b, True)
    settle(c)
    r1 = (m1.get("aux_ranks"), m1.get("root_ranks"), m1.get("inner_ranks"))
    r0 = (m0.get("aux_ranks"), m0.get("root_ranks"), m0.get("inner_ranks"))
    check("AA5b: A -> B (up and out of the group) adds no rank, no gate", r1 == r0, (r1, r0))
    # (c) A at the top level, B inside a group: DOWN
    fresh(c, "AA5c")
    x = obj(c, "imp.wav", 0)
    o = obj(c, "imp_small.wav", 3)
    a = aux(c, 8)
    b = aux(c, 4)
    g = grp(c, [b, o])
    lay_send(c, x, a, -6.0)
    refused("AA5c: send.create A -> B (B in a group) is refused auxDescends", lambda: c.send("send.create", {"id": a, "aux": b}), "auxDescends")
    check("AA5c: send.candidates says auxDescends", candidates(c, a).get(b) == "auxDescends", candidates(c, a))
    off = render(c, "AA5c_off.wav")
    lay_send(c, a, b, -6.0, cut_routes=True)
    check("AA5c: the forced entry is off, refused auxDescends", *refused_and_off(c, a, b, "auxDescends"))
    silent("AA5c the refused send", sub(render(c, "AA5c_on.wav"), off))
    # (d) A in a group, B in another one
    fresh(c, "AA5d")
    x = obj(c, "imp.wav", 0)
    o1 = obj(c, "imp_small.wav", 3)
    o2 = obj(c, "imp_small.wav", 6)
    a = aux(c, 4)
    b = aux(c, 7)
    g1 = grp(c, [a, o1])
    g2 = grp(c, [b, o2])
    lay_send(c, x, a, -6.0)
    lay_send(c, a, b, -6.0)
    e = send_entry(c, a, b)
    check("AA5d: A (group 1) -> B (group 2) is active", e is not None and e["status"] == "active", e)
    check_wet(c, "AA5d wet via B", a, b, -12.0)
    rep = bridge_report(c)
    rr = (rep.get("model") or {}).get("root_ranks") or {}
    check("AA5d: the group of B runs after the group of A (rank of G2 = rank of G1 + 1; the ranks come from X -> A and A -> B)",
          g1 in rr and g2 in rr and rr[g2] == rr[g1] + 1, rr)
    # (e) the group of A muted: its sends towards an aux OUTSIDE it are cut
    fresh(c, "AA5e")
    x = obj(c, "imp.wav", 0)
    o = obj(c, "imp_small.wav", 3)
    a = aux(c, 4)
    g = grp(c, [a, o])
    b = aux(c, 8)
    lay_send(c, x, a, -6.0)
    lay_send(c, a, b, -6.0)
    c.send("object.set_mute", {"ids": [g], "muted": True})
    settle(c)
    dry, wet = measure(c, "AA5e", a, b)
    silent("AA5e the group muted: A -> B (outside the group) adds nothing", wet)


# --------------------------------------------------------------------------------------------------
# AA6 - stems
# --------------------------------------------------------------------------------------------------

def section_AA6(c):
    print("\n--- AA6  stems: inside one, to the Main, from the Main into a stem (outOfStem)")
    calibrate(c)
    x, (a, b) = chain(c, "AA6a")
    s = c.send("stem.add", {"name": "S"})["id"]
    c.send("stem.assign", {"stem": s, "ids": [x, a, b]})
    check_wet(c, "AA6a A -> B inside a stem", a, b, -12.0)
    x, (a, b) = chain(c, "AA6b")
    s = c.send("stem.add", {"name": "S"})["id"]
    c.send("stem.assign", {"stem": s, "ids": [x, a]})
    e = send_entry(c, a, b)
    check("AA6b: A (stem) -> B (Main) is active", e is not None and e["status"] == "active", e)
    check_wet(c, "AA6b A (stem) -> B (Main)", a, b, -12.0)
    x, (a, b) = chain(c, "AA6c")
    s = c.send("stem.add", {"name": "S"})["id"]
    refused("AA6c: a move that loses the send asks", lambda: c.send("stem.assign", {"stem": s, "ids": [b]}), "cut_routes")
    c.send("stem.assign", {"stem": s, "ids": [b], "cut_routes": True})
    check("AA6c: send.candidates says outOfStem (A at the Main, B in a stem)", candidates(c, a).get(b) == "outOfStem", candidates(c, a))
    check("AA6c: the entry is off, refused outOfStem", *refused_and_off(c, a, b, "outOfStem"))
    on = render(c, "AA6c_on.wav")
    c.send("send.remove", {"id": a, "aux": b})
    silent("AA6c the refused send", sub(on, render(c, "AA6c_off.wav")))


# --------------------------------------------------------------------------------------------------
# AA7 - time
# --------------------------------------------------------------------------------------------------

def tone_db(s, t0, t1):
    return B.db(B.tone_rms(s, t0, t1, 1000.0))


def section_AA7(c):
    print("\n--- AA7  windows: A [0,2] s -> B [1,3] s is heard on [1,2] only; an infinite A; the offer")
    fresh(c, "AA7")
    x = obj(c, "sine1k.wav", 0)
    a = aux(c, 5, 0.0, 2.0)
    b = aux(c, 6, 1.0, 3.0)
    lay_send(c, x, a, -6.0)
    lay_send(c, a, b, -6.0)
    on = render(c, "AA7_on.wav")
    enable(c, a, b, False)
    off = render(c, "AA7_off.wav")
    enable(c, a, b, True)
    enable(c, x, a, False)
    xonly = render(c, "AA7_xonly.wav")
    enable(c, x, a, True)
    wet = sub(on, off)
    ref = tone_db(xonly, 1.2, 1.8)
    got = tone_db(wet, 1.2, 1.8)
    check("AA7: inside both windows the wet is -12 dB re the source (%.2f)" % (got - ref), abs((got - ref) + 12.0) <= 0.15, got - ref)
    check("AA7: before B (0.2-0.8 s) nothing", B.rms(wet, 0.2, 0.8) <= 1e-4, B.rms(wet, 0.2, 0.8))
    check("AA7: after A (2.3-2.9 s) nothing", B.rms(wet, 2.3, 2.9) <= 1e-4, B.rms(wet, 2.3, 2.9))
    # an infinite A: heard on the whole window of B
    c.send("object.set_infinite", {"id": a, "on": True})
    settle(c)
    on = render(c, "AA7_inf_on.wav")
    enable(c, a, b, False)
    off = render(c, "AA7_inf_off.wav")
    enable(c, a, b, True)
    wet = sub(on, off)
    got = tone_db(wet, 2.2, 2.8)
    check("AA7: an infinite A feeds B past 2 s (%.2f dB re the source)" % (got - ref), abs((got - ref) + 12.0) <= 0.15, got - ref)
    check("AA7: still nothing before B", B.rms(wet, 0.2, 0.8) <= 1e-4, B.rms(wet, 0.2, 0.8))
    # the offer: an infinite sender overlaps EVERY aux
    late = aux(c, 7, 3.2, 3.8)
    avail = c.send("send.list", {"id": a})["available_auxes"]
    check("AA7: the offer of an infinite A lists every aux (B and a late one)", b in avail and late in avail, avail)


# --------------------------------------------------------------------------------------------------
# AA8 - positions
# --------------------------------------------------------------------------------------------------

def section_AA8(c):
    print("\n--- AA8  positions of A -> B: the wet is the sum of the gains upstream of the tap")
    calibrate(c)
    fresh(c, "AA8")
    x = obj(c, "imp.wav", 0)
    a, b = aux(c, 5), aux(c, 6)
    lay_send(c, x, a, 0.0)
    add_test(c, a, "gainTester", gain_db=-12.0)
    lay_trim_stages(c, a, -6.0, -3.0)
    c.send("object.set_gain", {"ids": [a], "db": -20.0})
    c.send("send.create", {"id": a, "aux": b, "position": "input"})
    lay_send(c, a, b, 0.0)
    settle(c)
    steps = [("input", {"position": "input", "follows_mix": False}, 0.0),
             ("chain1", {"position": "chain", "index": 1}, -6.0),
             ("chain2", {"position": "chain", "index": 2}, -18.0),
             ("end, cut", {"position": "end", "follows_mix": False}, -21.0),
             ("end", {"position": "end", "follows_mix": True}, -41.0),
             ("input, following", {"position": "input", "follows_mix": True}, -20.0)]
    for name, params, expect in steps:
        r = c.send("send.set_position", dict({"id": a, "aux": b}, **params))
        check("AA8 %s: send.set_position answers %s" % (name, params["position"]), r.get("position") == params["position"], r)
        settle(c)
        check_wet(c, "AA8 %s" % name, a, b, expect)
    # a muted sender aux: its sends are cut, whether they follow the volume or not
    c.send("object.set_mute", {"ids": [a], "muted": True})
    settle(c)
    for name, follows in (("cut", False), ("following", True)):
        c.send("send.set_position", {"id": a, "aux": b, "position": "end", "follows_mix": follows})
        settle(c)
        dry, wet = measure(c, "AA8_muted_" + name, a, b)
        silent("AA8 A muted, send %s" % name, wet)


# --------------------------------------------------------------------------------------------------
# AA9 - automation
# --------------------------------------------------------------------------------------------------

def curve_db(points, t):
    if t <= points[0][0]:
        return points[0][1]
    for (t0, v0), (t1, v1) in zip(points, points[1:]):
        if t0 <= t <= t1:
            return v0 + (v1 - v0) * (t - t0) / (t1 - t0)
    return points[-1][1]


def find_obj(items, oid):
    for it in items:
        if it.get("id") == oid:
            return it
        r = find_obj((it.get("kind") or {}).get("children") or [], oid)
        if r is not None:
            return r
    return None


def automate_send(c, name, x_id, aux_id, points):
    """No `automation.*` command exists: the curve is written in the saved session, which is reopened."""
    c.send("project.save")
    path = out(name + "/project.objekat")
    d = json.load(open(path))
    o = find_obj(d["items"], x_id)
    o["automation"] = [{"param": {"type": "send", "auxID": aux_id},
                        "points": [{"t": t, "v": v, "c": 0} for t, v in points]}]
    json.dump(d, open(path, "w"), indent=1)
    c.send("project.open", {"path": path})
    settle(c)


def window_db(s, t0, t1, win=0.010):
    res = {}
    t = t0
    while t + win <= t1 + 1e-9:
        res[t] = B.db(B.rms(s, t, t + win))
        t += win
    return res


def section_AA9(c):
    print("\n--- AA9  the level of A -> B automated (a ramp -30 -> 0 dB over 1 s): the wet follows the curve")
    fresh(c, "AA9")
    x = obj(c, "sine1k.wav", 0)
    a, b = aux(c, 5, 0.0, 4.0), aux(c, 6, 0.0, 4.0)
    lay_send(c, x, a, 0.0)
    lay_send(c, a, b, 0.0)
    pts = [(0.0, -30.0), (1.0, 0.0), (4.0, 0.0)]
    automate_send(c, "AA9", a, b, pts)
    sl = c.send("send.list", {"id": a})["sends"]
    check("AA9: the send of A is automated", bool(sl) and any(s.get("automated") is True for s in sl), sl)
    on = render(c, "AA9_on.wav", 0.0, 4.0)
    enable(c, a, b, False)
    off = render(c, "AA9_off.wav", 0.0, 4.0)
    enable(c, a, b, True)
    enable(c, x, a, False)
    xonly = render(c, "AA9_xonly.wav", 0.0, 4.0)
    enable(c, x, a, True)
    wet = sub(on, off)
    wd, xd = window_db(wet, 0.2, 3.8), window_db(xonly, 0.2, 3.8)
    best = None
    for lag_ms in range(0, 65, 5):
        lag = lag_ms / 1000.0
        w = max(abs((wd[t] - xd[t]) - curve_db(pts, t + 0.005 - lag)) for t in sorted(wd) if t > 0.3)
        if best is None or w < best[0]:
            best = (w, lag_ms)
    holes = [t for t in sorted(wd) if wd[t] < -90.0]
    print("       AA9: best fit lag %d ms, worst error %.3f dB, holes: %d" % (best[1], best[0], len(holes)))
    check("AA9: the envelope follows the curve within 1 dB (lag <= 60 ms)", best[0] <= 1.0, "%.3f dB at lag %d ms" % best)
    check("AA9: no hole", not holes, holes[:5])


# --------------------------------------------------------------------------------------------------
# AA10 - solo
# --------------------------------------------------------------------------------------------------

def solo(c, ids):
    c.send("solo.clear")
    if ids:
        c.send("solo.set", {"ids": ids, "on": True})
    settle(c)


def same(label, got, want_, tol=TOL):
    d = maxabs(sub(got, want_))
    check(label, d <= tol, "max |diff| %.3e (tolerance %.1e)" % (d, tol))


def section_AA10(c):
    print("\n--- AA10 solo: X (the chain is heard), B (wet only, the chain that ends in it), A (A and what A feeds), C")
    fresh(c, "AA10")
    x = obj(c, "imp.wav", 0)
    a, b, cc = aux(c, 5), aux(c, 6), aux(c, 7)
    lay_send(c, x, a, -6.0)
    lay_send(c, a, b, -6.0)
    lay_send(c, a, cc, -6.0)
    # EVERY reference is taken with the solo CLEARED (a solo still held would filter the export)
    solo(c, [])
    full = render(c, "AA10_full.wav")
    enable(c, a, b, False)
    no_b = render(c, "AA10_no_b.wav")
    enable(c, a, b, True)
    enable(c, a, cc, False)
    no_c = render(c, "AA10_no_c.wav")
    enable(c, a, cc, True)
    enable(c, x, a, False)
    x_off = render(c, "AA10_x_off.wav")                   # X's dry alone: A, B and C receive nothing
    enable(c, x, a, True)
    wet_b = sub(full, no_b)
    wet_c = sub(full, no_c)
    wet_a_and_below = sub(full, x_off)                    # A's return + what A sends to B and to C
    check("AA10: the wet of B is there (peak %.4f)" % maxabs(wet_b), maxabs(wet_b) > 1e-3, maxabs(wet_b))
    # (a) X soloed: the whole chain (A, B and C) is audible: the full mix
    solo(c, [x])
    same("AA10 a: solo(X) == the full mix (A, B and C are heard)", render(c, "AA10_solo_x.wav"), full)
    # (b) B soloed: X through A through B, and nothing else (no dry of X, no dry of A, no C)
    solo(c, [b])
    same("AA10 b: solo(B) == the wet of B alone (X through A through B)", render(c, "AA10_solo_b.wav"), wet_b)
    enable(c, a, b, False)
    silent("AA10 b: solo(B) with A -> B disabled", render(c, "AA10_solo_b_off.wav"))
    enable(c, a, b, True)
    # (c) A soloed: A's return AND what A feeds (B, C) — the dry of X is not heard
    solo(c, [a])
    same("AA10 c: solo(A) == A's return + B + C (what X sends through A), no dry", render(c, "AA10_solo_a.wav"), wet_a_and_below)
    solo(c, [a, b])
    same("AA10 c: solo(A and B) is the same", render(c, "AA10_solo_ab.wav"), wet_a_and_below)
    # (d) C soloed: what reaches C, through A
    solo(c, [cc])
    same("AA10 d: solo(C) == the wet of C alone", render(c, "AA10_solo_c.wav"), wet_c)
    solo(c, [])
    same("AA10: solo.clear gives the full mix back", render(c, "AA10_clear.wav"), full)


# --------------------------------------------------------------------------------------------------
# AA11 - undo / redo, the file, a new process
# --------------------------------------------------------------------------------------------------

def sends_state(c, x):
    rows = c.send("send.list", {"id": x})["sends"]
    return sorted((r["aux"], round(r["level_db"], 3), r["enabled"], r.get("position")) for r in rows)


def launch(app, sock, tag):
    if os.path.exists(sock):
        os.remove(sock)
    log = open(out("app_%s.log" % tag), "w")
    proc = subprocess.Popen([os.path.join(app, "Contents", "MacOS", "objekat"), "--headless", "--virtual-audio", "--api",
                             "--no-recent", "--language=en", "--socket=" + sock], stdout=subprocess.DEVNULL, stderr=log)
    for _ in range(160):
        if os.path.exists(sock):
            return proc
        time.sleep(0.25)
    proc.kill()
    raise RuntimeError("the app did not open its socket: " + sock)


def section_AA11(c):
    print("\n--- AA11 undo / redo of create, move, retarget, delete; then the file, a KILL and a new process")
    calibrate(c)
    fresh(c, "AA11")
    x = obj(c, "imp.wav", 0)
    a, b, cc = aux(c, 5), aux(c, 6), aux(c, 7)
    lay_send(c, x, a, -6.0)
    wait(c)
    states = [sends_state(c, a)]                                  # 0: no send on A
    lay_send(c, a, b, -6.0)
    states.append(sends_state(c, a))                              # 1: A -> B
    c.send("send.set_position", {"id": a, "aux": b, "position": "input"})
    states.append(sends_state(c, a))                              # 2: moved
    c.send("send.retarget", {"id": a, "aux": b, "to": cc})
    states.append(sends_state(c, a))                              # 3: retargeted to C
    c.send("send.remove", {"id": a, "aux": cc})
    states.append(sends_state(c, a))                              # 4: deleted
    check("AA11: each gesture changed the sends of A", all(states[i] != states[i + 1] for i in range(4)), states)
    for i in (3, 2, 1, 0):
        c.send("edit.undo")
        settle(c)
        check("AA11: undo restores the state %d" % i, sends_state(c, a) == states[i], (sends_state(c, a), states[i]))
    for i in (1, 2, 3, 4):
        c.send("edit.redo")
        settle(c)
        check("AA11: redo restores the state %d" % i, sends_state(c, a) == states[i], (sends_state(c, a), states[i]))
    # the persistent state: A -> B at pre-fader, a plugin on the send, a curve on its level
    fresh(c, "AA11p")
    x = obj(c, "sine1k.wav", 0)
    a, b = aux(c, 5, 0.0, 4.0), aux(c, 6, 0.0, 4.0)
    lay_send(c, x, a, 0.0)
    lay_send(c, a, b, 0.0)
    c.send("send.set_position", {"id": a, "aux": b, "position": "input", "follows_mix": False})
    host = send_host(c, a, b)
    check("AA11: the send A -> B holds a chain host", host is not None, host)
    if host is not None:
        add_test(c, host, "gainTester", gain_db=-3.0)
    settle(c)
    automate_send(c, "AA11p", a, b, [(0.0, -12.0), (2.0, -6.0), (4.0, -6.0)])
    row = send_entry(c, a, b)
    n_plugins = len((row or {}).get("plugins", []))
    check("AA11: the send carries its plugin and its curve", row is not None and n_plugins == 1 and row.get("automated") is True, row)
    before = render(c, "AA11_before.wav", 0.0, 3.0)
    c.send("project.save")
    saved = json.load(open(out("AA11p/project.objekat")))
    check("AA11: the file is format 42", saved.get("version", 0) >= 42, saved.get("version"))
    o = find_obj(saved["items"], a)
    s = [e for e in (o or {}).get("sends", []) if e.get("auxID") == b]
    check("AA11: the file keeps the send of the aux (target, tap, plugin, curve)",
          len(s) == 1 and s[0].get("tap") == "input" and s[0].get("followsMix") is False and len(s[0].get("plugins", [])) == 1
          and any((l.get("param") or {}).get("type") == "send" for l in (o or {}).get("automation", [])), s)

    def verify(cc_, label):
        row2 = None
        for e in cc_.send("send.list", {"id": a})["sends"]:
            if e["aux"] == b:
                row2 = e
        check(label + ": A -> B is back, at the input, not following, one plugin, automated, active",
              row2 is not None and row2.get("position") == "input" and row2.get("follows_mix") is False and len(row2.get("plugins", [])) == 1
              and row2.get("automated") is True and row2.get("status") == "active", row2)
        cc_.send("wait_idle")
        path = out("AA11_after_%s.wav" % label.replace(" ", "_"))
        r = cc_.send("export.run", {"format": "wav", "sample_rate": SR, "dithering": False, "start": 0.0, "end": 3.0, "path": path})
        cc_.send("job.wait", {"id": r["job_id"], "timeout_ms": 180000})
        after = B.read_wav(path)[0]
        d = maxabs(sub(after, before))
        check(label + ": the export is the one of before the save (max |diff| %.2e)" % d, d <= 1e-4, d)

    if APP:
        sock2 = "/tmp/objekat_aa11_%d.sock" % os.getpid()
        proc = launch(APP, sock2, "AA11")
        try:
            with ObjekatClient(sock2) as c2:
                B.require_audio(c2)
                c2.send("project.open", {"path": out("AA11p/project.objekat")})
                c2.send("wait_idle")
                time.sleep(0.5)
                verify(c2, "AA11 new process")
        finally:
            try:
                proc.kill()
                proc.wait(timeout=20)
            except Exception:
                pass
            if os.path.exists(sock2):
                os.remove(sock2)
    else:
        print("       (no --app: the project is reopened in THIS process; give --app for a real new process)")
        c.send("project.new")
        c.send("project.open", {"path": out("AA11p/project.objekat")})
        settle(c)
        verify(c, "AA11 same process")


# --------------------------------------------------------------------------------------------------
# AA12 - cut, duplicate, delete
# --------------------------------------------------------------------------------------------------

def aux_ids(c):
    return [e["id"] for e in c.send("aux.list")["auxes"]]


def section_AA12(c):
    print("\n--- AA12 cut / duplicate / delete: of the sender aux, of the receiving aux")
    # cut A: both halves send to B; the send's plugin is copied under a new id
    x, (a, b) = chain(c, "AA12a")
    host = send_host(c, a, b)
    if host is not None:
        add_test(c, host, "gainTester", gain_db=-3.0)
    settle(c)
    before = set(aux_ids(c))
    c.send("object.split_at", {"seconds": 1.5, "ids": [a]})
    settle(c)
    halves = [i for i in aux_ids(c) if i not in before]
    check("AA12a: the cut made a second half", len(halves) == 1, halves)
    for h in [a] + halves:
        e = send_entry(c, h, b)
        check("AA12a: the half %s sends to B" % h[:8], e is not None and e["enabled"] is True, e)
    r = c.send("debug.plugin_id_audit")
    check("AA12a: no duplicated plugin id", r.get("count") == 0 and r.get("engine_foreign_refusals", 0) == 0, r)
    ids = []
    for h in [a] + halves:
        e = send_entry(c, h, b) or {}
        ids += [p["id"] for p in e.get("plugins", [])]
    check("AA12a: the send's plugin exists on both halves, under two ids", len(ids) == 2 and len(set(ids)) == 2, ids)
    # cut B: A sends to both halves
    x, (a, b) = chain(c, "AA12b")
    before = set(aux_ids(c))
    c.send("object.split_at", {"seconds": 1.5, "ids": [b]})
    settle(c)
    halves = [i for i in aux_ids(c) if i not in before]
    row_auxes = [e["aux"] for e in c.send("send.list", {"id": a})["sends"]]
    check("AA12b: A sends to both halves of B", b in row_auxes and len(halves) == 1 and halves[0] in row_auxes, (row_auxes, halves))
    # duplicate A
    x, (a, b) = chain(c, "AA12c")
    before = set(aux_ids(c))
    c.send("object.duplicate", {"ids": [a]})
    settle(c)
    news = [i for i in aux_ids(c) if i not in before]
    check("AA12c: the duplicate of A is an aux", len(news) == 1, news)
    if news:
        e = send_entry(c, news[0], b)
        check("AA12c: the duplicate sends to B too", e is not None and e["enabled"] is True, e)
    r = c.send("debug.plugin_id_audit")
    check("AA12c: no duplicated plugin id", r.get("count") == 0, r)
    # delete B: the send A -> B is purged; delete A: no route left
    x, (a, b) = chain(c, "AA12d")
    c.send("object.remove", {"ids": [b]})
    settle(c)
    check("AA12d: deleting B purges the send A -> B", send_entry(c, a, b) is None, c.send("send.list", {"id": a}))
    x, (a, b) = chain(c, "AA12e")
    c.send("object.remove", {"ids": [a]})
    settle(c)
    rep = bridge_report(c)
    routes = (rep.get("model") or {}).get("send_routes") or []
    check("AA12e: deleting A leaves no route from or to it", not any(r.get("sender") == a or r.get("aux") == a for r in routes), routes)
    check("AA12e: the send X -> A is gone too", send_entry(c, x, a) is None, None)


# --------------------------------------------------------------------------------------------------
# AA13 - markers
# --------------------------------------------------------------------------------------------------

def section_AA13(c):
    print("\n--- AA13 the send marker of an aux: the audit has no violation (no `phantom`, no orphan)")
    x, (a, b) = chain(c, "AA13")
    lay_trim_stages(c, a, -6.0, -3.0)
    c.send("send.set_position", {"id": a, "aux": b, "position": "chain", "index": 1})
    settle(c)
    r = c.send("debug.send_marker_audit")
    check("AA13: send_marker_audit (model + engine) has no violation", r.get("ok") is True, r.get("violations"))
    check("AA13: no `phantom`", not any(v.get("rule") == "phantom" for v in r.get("violations", [])), r.get("violations"))
    probe("AA13: the engine half judged one sender", (r.get("engine_senders_checked") or 0) >= 1, r.get("engine_senders_checked"))
    lay = (r.get("engine_layouts") or {}).get(a, [])
    probe("AA13: the engine's list of A holds a send", any(e.get("role") == "send" and e.get("aux") == b for e in lay), lay)


# --------------------------------------------------------------------------------------------------
# AA14 - the Aux tool
# --------------------------------------------------------------------------------------------------

def section_AA14(c):
    print("\n--- AA14 the offer of an aux (its buttons and wire are T-UI)")
    x, (a, b) = chain(c, "AA14")
    c.send("tool.set", {"tool": "aux"})
    c.send("tool.set", {"tool": "selection"})
    # No command exposes the rows of the Aux tool's blocks (they are a drawing of the timeline): this is a
    # T-UI item of the plan, listed in the report as "to see". What IS asserted: the offer of the menu
    # ("Send to...") for an aux is populated, whatever the tool.
    avail = c.send("send.list", {"id": a})["available_auxes"]
    check("AA14: the offer of A (the menu `Send to...`) lists B", b in avail, avail)
    print("       (SEE: no knob on an aux block under the Aux tool - T-UI)")

    # AA14b - lot H: an INFINITE aux that sends. Its band carries the knob column of the Aux tool only
    # while it holds a send (`showsSendButtons`); the button itself is T-UI, the condition is the model's.
    c.send("object.set_infinite", {"id": a, "on": True})
    settle(c)
    sends = c.send("send.list", {"id": a})
    check("AA14b: an infinite A keeps its send to B", send_entry(c, a, b) is not None, sends)
    check("AA14b: the offer of an infinite A still lists B", b in sends["available_auxes"], sends["available_auxes"])
    c.send("send.remove", {"id": a, "aux": b})
    after = c.send("send.list", {"id": a})
    check("AA14b: the last send removed, an infinite A holds none (no column left)",
          not after["sends"] and b in after["available_auxes"], after)
    c.send("send.create", {"id": a, "aux": b})
    check("AA14b: created again, the send is back (the column returns)", send_entry(c, a, b) is not None)
    print("       (SEE: the knob column at the left of the infinite band, its wire, its gestures - T-UI)")


# --------------------------------------------------------------------------------------------------

SECTIONS = [("AA1", section_AA1), ("AA2", section_AA2), ("AA3", section_AA3), ("AA4", section_AA4),
            ("AA5", section_AA5), ("AA6", section_AA6), ("AA7", section_AA7), ("AA8", section_AA8),
            ("AA9", section_AA9), ("AA10", section_AA10), ("AA11", section_AA11), ("AA12", section_AA12),
            ("AA13", section_AA13), ("AA14", section_AA14)]

with ObjekatClient(SOCK) as c:
    c.send("debug.export_keeps_solo", {"on": True})   # a file ignores the solo (S-EXP-04): this is how it is heard
    B.require_audio(c)
    T.rust = c.on_rust()
    fixtures()
    calibrate(c)           # BEFORE any section: it makes (and so wipes) a project of its own
    for name, fn in SECTIONS:
        if want(name):
            try:
                fn(c)
            except ObjekatError as e:
                T.ko += 1
                print("  FAIL %-52s %s" % (name + " aborted", e.args[0]))
    c.send("solo.clear")
    T.finish()
sys.exit(1 if T.ko else 0)
