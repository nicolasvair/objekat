#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""What an export used to lose of the audio bridge: a send's fades and silence, a bus's own key.

  • E — a send that taps BEFORE the window-fade (input, pre-fader, in the chain, or carrying plugins)
    follows its object's fades in a render on a COPY (background export, consolidation) as it does in
    playback and in a direct export;
  • G — the sends of a child of a MUTED group stay silent there, and what was silent when an export
    was put in the QUEUE is what is written, whatever is unmuted since (the copy is frozen);
  • C — a group that holds its own aux sounds the same before and after its consolidation;
  • K — a stem, or the Main, keyed by one of its OWN objects is ducked, in both kinds of export
    (plugin in series, or in a voice of a rack), and the key of an object outside still works;
  • L — the same key in PLAYBACK: no block of it is read before it was written.

    objekat.app/Contents/MacOS/objekat --headless --api --no-recent --language=en --virtual-audio \
        --socket=/tmp/oe.sock
    ./scenario_export_sends_keys.py /tmp/oe.sock /tmp/trial/project.objekat [EGCK]     (sections; all by default)

`--virtual-audio`: section L plays, and nothing may come out of a real card. A DEBUG build (it reads
`debug.bridge_report`). A fresh instance. Exit: 0 if everything passes, 1 otherwise.
"""

import os, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient, ObjekatError
import bridge_scenario_common as B

if len(sys.argv) not in (3, 4):
    print(__doc__)
    sys.exit(2)

SOCK, PROJ = sys.argv[1], sys.argv[2]
ONLY = sys.argv[3] if len(sys.argv) == 4 else "EGCK"
DIR = os.path.dirname(PROJ)
os.makedirs(DIR, exist_ok=True)
T = B.Tally(ObjekatError)
check = T.check
OUT = lambda n: os.path.join(DIR, n)

SINE, KICK = OUT("sine.wav"), OUT("bursts.wav")
B.make_sine(SINE)
B.make_bursts(KICK)
HZ = 220.0
BURSTS = [(1.05, 1.45), (2.55, 2.95)]
QUIET = [(0.3, 0.8), (1.9, 2.3)]
LIMITER = "AudioUnit:Effects/aufx,lmtr,appl"


def render(c, name, background):
    r = c.send("export.run", {"format": "wav", "sample_rate": B.SR, "bit_depth": 24, "dithering": False,
                              "start": 0.0, "end": 4.0, "path": OUT(name), "background": background})
    c.send("job.wait", {"id": r["job_id"], "timeout_ms": 120000})
    return B.read_wav(OUT(name))[0]


PLAYED = 3.0


def played(c):
    """The left side of what the Rust engine has just played, at the export's rate."""
    x, _, rate = c.played(OUT("played.f32"))
    k = rate / B.SR
    out = []
    for i in range(int((len(x) - 1) / k)):
        j = int(i * k)
        out.append(x[j] + (x[j + 1] - x[j]) * (i * k - j))
    return out


def diff_db(a, b):
    return B.db(max(abs(x - y) for x, y in zip(a, b)))


with ObjekatClient(SOCK) as c:
    def s(command, **p):
        return c.send(command, p or None)

    def new():
        s("project.new")
        s("project.save_as", path=PROJ)

    def add(path, lane, start=0.0, dur=None):
        return s("object.add", path=path, lane=lane, start=start, **({"duration": dur} if dur else {}))["id"]

    def fx(host, ident, fmt="AudioUnit"):
        return s("plugin.add", host=host, identifier=ident, format=fmt)["plugin"]["id"]

    def compressor(host):
        # Threshold between the two signals, as in scenario_sidechain.py.
        pid = fx(host, "compressor", "TracktionInternal")
        want = {"Threshold": 0.4, "Sidechain gain": 12.0}
        for q in s("plugin.get_params", plugin=pid)["params"]:
            if q["name"] in want:
                s("plugin.set_param", plugin=pid, index=q["index"], value=want[q["name"]])
            elif q["name"] == "Ratio":
                s("plugin.set_param", plugin=pid, index=q["index"], value=q["min"])
        return pid

    def send(i, aux, pos, db=0.0, **more):
        s("send.create", id=i, aux=aux, position=pos, **more)
        s("send.set_level", id=i, aux=aux, db=db)

    s("app.set_dialog_policy", policy="assume_yes")

    # ---- E: the fades of an object, on each kind of send
    if "E" in ONLY:
        print("E. the fades on a send")
        for pos, with_fx in (("input", False), ("pre_fader", False), ("chain", False), ("post_fader", True), ("post_fader", False)):
            new()
            i = add(SINE, 0, 0.5, 3.0)
            s("object.set_fade", id=i, **{"in": 1.0, "out": 1.0})
            q = fx(i, LIMITER)
            aux = s("aux.create", start=0.0, end=4.0, lane=3)["id"]
            send(i, aux, pos, **({"after_plugin": q} if pos == "chain" else {}))
            if with_fx:
                host = next(x["chain_host"] for x in s("send.list", id=i)["sends"] if x["aux"] == aux)
                fx(host, LIMITER)
            for background in (False, True):
                s("wait_idle")
                s("send.enable", id=i, aux=aux, enabled=True)
                on = render(c, "e_on.wav", background)
                s("send.enable", id=i, aux=aux, enabled=False)
                s("wait_idle")
                off = render(c, "e_off.wav", background)
                wet = [a - b for a, b in zip(on, off)]
                mid = B.rms(wet, 1.7, 2.3)
                head, tail = B.rms(wet, 0.52, 0.60), B.rms(wet, 3.40, 3.48)
                label = "%s%s, %s" % (pos, " + plugin" if with_fx else "", "background" if background else "direct")
                check("%s: the send is heard" % label, B.db(mid) > -40, "%.1f dB" % B.db(mid))
                check("%s: it fades in and out with the object" % label,
                      B.db(head) < B.db(mid) - 15 and B.db(tail) < B.db(mid) - 15,
                      "mid %.1f, head %.1f, tail %.1f dB" % (B.db(mid), B.db(head), B.db(tail)))

    # ---- G: a child of a muted group
    if "G" in ONLY:
        print("G. a muted group")
        for pos in ("post_fader", "pre_fader"):
            new()
            i = add(SINE, 0)
            aux = s("aux.create", start=0.0, end=4.0, lane=5)["id"]
            send(i, aux, pos)
            g = s("group.create", ids=[i])["id"]
            s("wait_idle")
            open_ = B.rms(render(c, "g_open.wav", True), 1.0, 3.0)
            check("%s: heard while the group is open" % pos, B.db(open_) > -30, "%.1f dB" % B.db(open_))
            s("object.set_mute", ids=[g], muted=True)
            s("wait_idle")
            for background in (False, True):
                r = B.rms(render(c, "g_mute.wav", background), 0.0, 4.0)
                check("%s: silent once muted, %s" % (pos, "background" if background else "direct"),
                      B.db(r) < -80, "%.1f dB" % B.db(r))
            # The queue freezes when it answers; everything is opened again before it renders.
            if os.path.exists(OUT("g_frozen.wav")):
                os.remove(OUT("g_frozen.wav"))
            s("export.queue.pause")
            item = s("export.queue.add", format="wav", sample_rate=B.SR, bit_depth=24, dithering=False,
                     start=0.0, end=4.0, path=OUT("g_frozen.wav"))["item_id"]
            s("object.set_mute", ids=[g], muted=False)
            s("wait_idle")
            s("export.queue.resume")
            s("export.queue.wait", id=item, timeout_ms=120000)
            r = B.rms(B.read_wav(OUT("g_frozen.wav"))[0], 0.0, 4.0)
            check("%s: unmuted once frozen in the queue, the file keeps what was frozen" % pos, B.db(r) < -80, "%.1f dB" % B.db(r))

    # ---- C: a consolidation
    if "C" in ONLY:
        print("C. a consolidated group that holds its aux")
        new()
        i = add(SINE, 0, 0.5, 3.0)
        s("object.set_fade", id=i, **{"in": 1.0, "out": 1.0})
        aux = s("aux.create", start=0.5, end=3.5, lane=3)["id"]
        send(i, aux, "pre_fader")
        g = s("group.create", ids=[i, aux])["id"]
        s("wait_idle")
        before = render(c, "c_before.wav", False)
        s("consolidate.make", id=g)
        s("wait_idle")
        time.sleep(0.5)
        s("wait_idle")
        after = render(c, "c_after.wav", False)
        check("the consolidation was made", len(s("consolidate.list")["definitions"]) == 1)
        check("it sounds as the group did", B.rms(before, 1.7, 2.3) > 0.05 and diff_db(before, after) < -60,
              "%.1f dB apart" % diff_db(before, after))

    # ---- K / L: a bus keyed by one of its own objects
    if "K" in ONLY:
        print("K, L. a bus keyed by its own object")
        for where in ("stem", "main", "outside"):
            for rack in (False, True):
                new()
                y, k = add(SINE, 0), add(KICK, 1)
                stems = s("stem.list")["stems"]
                host = next(x["id"] for x in stems if x["name"] == "Main")
                if where != "main":
                    host = s("stem.add", name="A")["id"]
                    s("stem.assign", stem=host, ids=[y] if where == "outside" else [y, k])
                pid = compressor(host)
                if rack:
                    block = s("plugin.branch", host=host)["block"]
                    s("plugin.drop_at", **{"from": host}, host=host, plugin=pid, series={"voice": block, "index": 1})
                label = where + (", in a rack" if rack else "")

                def playing_readers():
                    return (s("debug.bridge_report")["engine"] or {}).get("readers", [])

                def duck(x):
                    a = sum(B.tone_rms(x, t0, t1, HZ) for t0, t1 in BURSTS) / len(BURSTS)
                    b = sum(B.tone_rms(x, t0, t1, HZ) for t0, t1 in QUIET) / len(QUIET)
                    return B.db(a) - B.db(b)

                # A rack adds its dry voice to the ducked one: at most 6 dB can go.
                floor = -3.0 if rack else -6.0
                s("plugin.set_sidechain", host=host, plugin=pid, source=k)
                s("wait_idle")
                depth = {}
                for background in (False, True):
                    d = depth[background] = duck(render(c, "k.wav", background))
                    check("%s: ducked, %s" % (label, "background" if background else "direct"), d <= floor, "%.2f dB" % d)
                if c.on_rust():        # no reader to count there: the duck itself, in what is played (played + 0.6 s, whole seconds of the file)
                    s("perf.audio_probe", action="reset")
                    s("transport.seek", seconds=0.0)
                    s("transport.play")
                    time.sleep(PLAYED + 0.8)
                    s("transport.stop")
                    d = duck(played(c))
                    check("%s: ducked, in playback" % label, d <= floor and abs(d - depth[False]) < 0.5, "%.2f dB, %.2f in the export" % (d, depth[False]))
                    continue
                # Counted once the playhead rolls: the first play of a process runs the graph for a
                # moment before any clip is read, and every key, whatever its source, reads nothing then.
                s("transport.play")
                time.sleep(0.6)
                first = playing_readers()
                time.sleep(0.9)
                readers = [{**r, **{k: r[k] - f[k] for k in ("blocks_read", "blocks_uncovered", "blocks_torn")}}
                           for r, f in zip(playing_readers(), first)]
                s("transport.stop")
                ok = bool(readers) and all(r["blocks_read"] > 50 and r["blocks_uncovered"] == 0 and r["blocks_torn"] == 0
                                           for r in readers)
                check("%s: in playback, no block of the key is missing" % label, ok,
                      [(r["status"], r["blocks_read"], r["blocks_uncovered"], r["blocks_torn"]) for r in readers])
                print("       ", {("background" if b else "direct"): round(d, 2) for b, d in depth.items()},
                      [(r["blocks_read"], r["blocks_uncovered"]) for r in readers])

sys.exit(T.finish())
