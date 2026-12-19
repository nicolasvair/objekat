#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Punch-out, ghosts of an empty zone, disarming during a recording (feedback of 19 December 2026, points C, A, D).

Headless, virtual card and virtual MIDI input, never a window.

  C  `rec.stop keep_playing`: the recording ends, the head rolls on without a jump, the loop stays; one undo takes the take away.
  A  a zone with NO child, open, recorded through a loop: one ghost per finished pass, MIDI and audio, the rows reserved.
  D  disarm / re-arm: two takes side by side on one lane; through a loop, nothing from a pass entirely disarmed; two zones on one
     input are independent; with nothing armed the recording waits and playback goes on; Esc's door does the same.
  V  a MIDI recording where nothing is played gives an empty clip, one per pass.

    ./scenario_record_live_arm.py /path/to/objekat.app      (Debug build: debug.transport_loop)

Exit: 0 if every assertion passes, 1 if one fails, 2 on bad usage.
"""
import os, subprocess, sys, tempfile, time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient

if len(sys.argv) != 2:
    print(__doc__)
    sys.exit(2)
BIN = os.path.join(sys.argv[1], "Contents", "MacOS", "objekat")
if not os.path.exists(BIN):
    print("not an app bundle: %s" % sys.argv[1])
    sys.exit(2)

ok = ko = 0


def check(label, cond, detail=""):
    global ok, ko
    if cond:
        ok += 1
        print("  OK    %s" % label)
    else:
        ko += 1
        print("  FAIL  %s   %s" % (label, detail))


tmp = tempfile.mkdtemp(prefix="objk-livearm-")
sock = "/tmp/objk-livearm-%d.sock" % os.getpid()
proc = subprocess.Popen([BIN, "--headless", "--api", "--no-recent", "--language=en", "--virtual-audio", "--virtual-midi",
                         "--socket=" + sock], stdout=subprocess.DEVNULL, stderr=open(os.path.join(tmp, "app.err"), "w"),
                        env=dict(os.environ, OBJ_SKIP_REAL_CARD="1"))
for _ in range(240):
    if os.path.exists(sock):
        break
    time.sleep(0.25)

near = lambda a, b, tol=0.12: abs(a - b) <= tol
lane = [0]


def zone(c, source, expand=True):
    c.send("timesel.set", {"start": 0, "end": 60, "lanes": [lane[0]]})
    g = c.send("rec.drop", dict(source, lane=lane[0], time=30))["group"]
    c.send("timesel.clear")
    c.send("group.expand", {"id": g, "expanded": expand})
    lane[0] += 30
    return g


def arm(c, g, on=True):
    return c.send("rec.arm", {"group": g, "on": on})


def start(c, at, loop=None):
    c.send("debug.transport_loop", dict(start=loop[0], end=loop[1], enabled=True) if loop else {"enabled": False})
    c.send("transport.seek", {"seconds": at})
    c.send("rec.start")
    return time.time()


def until(t0, s):
    time.sleep(max(0, t0 + s - time.time()))


def notes(c, n, step=0.2):
    ev = []
    for i in range(n):
        ev += [{"kind": "on", "note": 40 + i, "velocity": 90, "delay_ms": 1000 * (0.05 + step * i)},
               {"kind": "off", "note": 40 + i, "velocity": 0, "delay_ms": 1000 * (0.10 + step * i)}]
    c.send("midi.virtual.send", {"events": ev})


def kids(c, g):
    return [o for o in c.send("object.list")["objects"] if o["parent"] == g]


try:
    with ObjekatClient(sock) as c:
        c.send("project.new")
        c.send("input.enable")
        c.send("project.save_as", {"path": os.path.join(tmp, "p", "p.objekat")})
        vid = c.send("midi.virtual.status")["device_id"]
        audio, midi = {"first": 0, "count": 1}, {"midi": vid}

        for name, src in (("audio", audio), ("MIDI", midi)):
            print("\n== C punch-out, %s" % name)
            g = zone(c, src)
            arm(c, g)
            t0 = start(c, 1.0)
            until(t0, 1.0)
            before, w0 = c.send("transport.state")["position"], time.time()
            st = c.send("rec.stop", {"keep_playing": True})
            after, w1 = c.send("transport.state"), time.time()
            time.sleep(0.5)
            later, w2 = c.send("transport.state"), time.time()
            check("the recording is over, with its take", not st["recording"] and len(st["last_takes"]) == 1, st["last_takes"])
            check("playback goes on", after["playing"] and later["playing"], after)
            check("the head did not jump", near(after["position"] - before, w1 - w0) and near(later["position"] - before, w2 - w0),
                  (before, after["position"], later["position"], w2 - w0))
            check("the take runs from the press to the punch-out",
                  near(st["last_takes"][0]["start"], 1.0) and near(st["last_takes"][0]["duration"], before - 1.0, 0.2), st["last_takes"])
            c.send("rec.start")
            time.sleep(0.4)
            check("a second punch-in on the running transport", c.send("rec.status")["recording"])
            st = c.send("rec.stop")
            check("without keep_playing everything stops", not c.send("transport.state")["playing"] and len(st["last_takes"]) == 1)
            check("the second take mutes the first, above it", [k["muted"] for k in sorted(kids(c, g), key=lambda k: k["lane"])] == [False, True],
                  [(k["lane"], k["muted"]) for k in kids(c, g)])
            c.send("edit.undo")
            check("one undo: the first take alone, heard", [k["muted"] for k in kids(c, g)] == [False])
            arm(c, g, False)

        print("\n== C the loop survives the punch-out")
        g = zone(c, audio)
        arm(c, g)
        t0 = start(c, 1.0, (1.0, 2.0))
        until(t0, 1.4)
        st = c.send("rec.stop", {"keep_playing": True})
        check("two passes, two takes", len(st["last_takes"]) == 2, len(st["last_takes"]))
        pos = []
        for _ in range(12):
            time.sleep(0.15)
            pos.append(c.send("transport.state")["position"])
        check("the head keeps looping in [1, 2]", all(0.95 <= p <= 2.1 for p in pos) and any(b < a for a, b in zip(pos, pos[1:])), pos)
        c.send("transport.stop")
        arm(c, g, False)

        for name, src in (("audio", audio), ("MIDI", midi)):
            print("\n== A ghosts of an empty zone, %s" % name)
            g = zone(c, src)
            arm(c, g)
            t0 = start(c, 1.0, (1.0, 2.0))
            if src is midi:
                notes(c, 14)
            until(t0, 2.5)
            pr = c.send("rec.status")["progress"]
            ghosts, cur = [b for b in pr if not b["current"]], [b for b in pr if b["current"]]
            check("two finished passes, two ghosts, one current block", len(ghosts) == 2 and len(cur) == 1, pr)
            check("the newest on top, the ghosts under it", cur and sorted(b["lane"] for b in pr) == [cur[0]["lane"] + i for i in range(3)], pr)
            key = "live_notes" if src is midi else "live_peaks"
            check("each ghost keeps its picture", all(b[key] > 0 for b in ghosts), pr)
            lanes = {b["pass"]: b["lane"] for b in ghosts}
            st = c.send("rec.stop")
            takes = {t["pass"]: t for t in st["last_takes"]}
            check("the takes land where the ghosts were", [takes[p]["lane"] - takes[2]["lane"] for p in (0, 1)]
                  == [lanes[p] - cur[0]["lane"] for p in (0, 1)], (takes, lanes))
            arm(c, g, False)

        for name, src in (("audio", audio), ("MIDI", midi)):
            print("\n== D disarm and re-arm, %s" % name)
            g = zone(c, src)
            arm(c, g)
            t0 = start(c, 1.0)
            if src is midi:
                notes(c, 18)
            until(t0, 1.0)
            st = arm(c, g, False)
            check("nothing armed: the recording waits", st["recording"] and st["waiting"], (st["recording"], st["waiting"]))
            e1 = [b["end"] for b in st["progress"]]
            until(t0, 2.0)
            st = c.send("rec.status")
            check("the block stopped growing, playback goes on", len(st["progress"]) == 1 and near(st["progress"][0]["end"], e1[0], 0.001) and c.send("transport.state")["playing"],
                  (e1, st["progress"]))
            st = arm(c, g)
            check("re-armed: it takes again", not st["waiting"])
            until(t0, 3.0)
            pr = c.send("rec.status")["progress"]
            check("two blocks on one lane", len(pr) == 2 and pr[0]["lane"] == pr[1]["lane"], pr)
            st = c.send("rec.stop")
            tk = sorted(st["last_takes"], key=lambda t: t["start"])
            check("two takes: [1, 2] and [3, 4]", len(tk) == 2 and near(tk[0]["start"], 1) and near(tk[0]["start"] + tk[0]["duration"], 2)
                  and near(tk[1]["start"], 3) and near(tk[1]["start"] + tk[1]["duration"], 4, 0.2), [(t["start"], t["duration"]) for t in tk])
            check("same lane, both heard", len(set(t["lane"] for t in tk)) == 1 and all(t["audible"] for t in tk), tk)
            if src is midi:
                p = [sorted(n["pitch"] - 40 for n in t["notes"]) for t in tk]
                check("what was played disarmed is in neither", p[0] and p[1] and max(p[0]) <= 5 and min(p[1]) >= 9, p)
            c.send("edit.undo")
            check("one undo takes both away", kids(c, g) == [], kids(c, g))
            arm(c, g, False)

        print("\n== D through a loop")
        g = zone(c, midi)
        arm(c, g)
        t0 = start(c, 1.0, (1.0, 2.0))
        notes(c, 24)
        until(t0, 0.6)
        arm(c, g, False)                    # pass 0 at ~1.6; pass 1 entirely disarmed
        until(t0, 2.4)
        arm(c, g)                           # pass 2 at ~1.4
        until(t0, 3.6)
        pr = c.send("rec.status")["progress"]
        check("ghosts of passes 0 and 2 only, the current one above", len([b for b in pr if not b["current"]]) == 2, pr)
        st = c.send("rec.stop")
        tk = sorted(st["last_takes"], key=lambda t: t["pass"])
        check("takes of passes 0, 2, 3", [t["pass"] for t in tk] == [0, 2, 3], [t["pass"] for t in tk])
        check("pass 0 ends at the disarm, pass 2 begins at the re-arm", near(tk[0]["start"] + tk[0]["duration"], 1.6)
              and near(tk[1]["start"], 1.4) and near(tk[1]["start"] + tk[1]["duration"], 2.0, 0.02), [(t["start"], t["duration"]) for t in tk])
        check("one lane each, the last alone heard", [t["lane"] - tk[-1]["lane"] for t in tk] == [2, 1, 0]
              and [t["audible"] for t in tk] == [False, False, True], tk)
        c.send("edit.undo")
        left = sorted(kids(c, g), key=lambda k: k["lane"])
        check("undo gives the zone as it was after pass 2", [k["muted"] for k in left] == [False, True], [(k["lane"], k["muted"]) for k in left])
        arm(c, g, False)

        print("\n== D two zones on one input")
        a, b = zone(c, audio), zone(c, audio)
        arm(c, a), arm(c, b)
        t0 = start(c, 1.0)
        until(t0, 1.0)
        st = arm(c, a, False)
        check("the other still records: no waiting", not st["waiting"])
        until(t0, 2.0)
        st = c.send("rec.disarm_all")
        check("Esc's door: the recording waits", st["recording"] and st["waiting"])
        until(t0, 2.6)
        st = c.send("rec.stop", {"keep_playing": True})
        d = {t["group"]: t for t in st["last_takes"]}
        check("each zone has its own end", len(d) == 2 and near(d[a]["duration"], 1) and near(d[b]["duration"], 2), d)
        check("one file for both", len(set(t["path"] for t in st["last_takes"])) == 1)
        c.send("transport.stop")

        print("\n== V nothing played")
        g = zone(c, midi)
        arm(c, g)
        t0 = start(c, 1.0)
        until(t0, 1.0)
        st = c.send("rec.stop")
        check("one empty clip of the recording's length", len(st["last_takes"]) == 1 and st["last_takes"][0]["notes"] == []
              and near(st["last_takes"][0]["start"], 1) and near(st["last_takes"][0]["duration"], 1, 0.2), st["last_takes"])
        t0 = start(c, 1.0, (1.0, 2.0))
        until(t0, 1.5)
        st = c.send("rec.stop")
        check("through a loop: one per pass", len(st["last_takes"]) == 2 and all(t["notes"] == [] for t in st["last_takes"]), st["last_takes"])
finally:
    proc.terminate()
    try:
        proc.wait(10)
    except subprocess.TimeoutExpired:
        proc.kill()

print("\n%d OK, %d FAIL   (%s)" % (ok, ko, tmp))
sys.exit(1 if ko else 0)
