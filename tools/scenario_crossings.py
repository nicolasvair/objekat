#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Rules that meet: undo inside an open consolidated object (I-EDI-12), a knob turned in a plugin's window (M-EDI-30), what an
extension keeps (M-CTL-16), a tab left and found again (M-PRJ-20), a clip that loops reversed under a speed curve (M-GRP-10), a
looping group cut in two (M-GRP-08), a send that follows its groups (S-MIX-16), a consolidated image (M-VID-08).

  steps    all of them in one open consolidated object: every step back, every step again, closed, saved, reopened
  porthole a looping group that holds a looping, reversed, curved clip with a send: cut, trimmed, a zone deleted: the same sound
  picture  a consolidated image that loops, reversed or fast; ⌘Z while the image of a closing is being written

    ./scenario_crossings.py /path/to/objekat.app [steps|porthole|picture]      (ENGINE=rust for the other engine)

Exit: 0 if every assertion passes.
"""
import glob, os, random, shutil, sys, time

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import scenario_undo_in_consolidate as U
from scenario_undo_in_consolidate import SR, WORK, begin, check, export, follow, get, inside, job, make, redo, reopen, same, same_sound, settle, tone, tree, undo, view, walk

NUMBER = "example-tool-extension"
CURVE = [{"t": 0, "v": 0}, {"t": 1.0, "v": 5}, {"t": 2.5, "v": -4}]


RUST = os.environ.get("ENGINE") == "rust"


def alike(label, x, y, seams=(), curve=False):
    """The same sound. Tracktion: a looping group that starts inside its matter opens it over 40 samples (left out here, 1.5 ms;
    2 samples in Rust, an edge that is not on a whole one), and under a speed curve it may sit half a sample off."""
    keep = np.ones(min(len(x), len(y)), bool)
    for t in seams:
        side = 2 / SR if RUST else 0.0015
        keep[max(0, int((t - side) * SR)):int((t + side) * SR)] = False
    return same_sound(label, x[:len(keep)][keep], y[:len(keep)][keep], 0.03 if curve and not RUST else 2e-5)


def noise():
    """A noise: a place wrong by one sample shows."""
    f = os.path.join(WORK, "noise.wav")
    if not os.path.exists(f):
        s = np.fft.rfft(np.random.default_rng(3).uniform(-0.3, 0.3, 4 * SR))
        s[4 * 12000:] = 0
        v = np.fft.irfft(s, 4 * SR)
        with U.wave.open(f, "wb") as w:
            w.setnchannels(1); w.setsampwidth(3); w.setframerate(SR)
            w.writeframes(np.round(v * 8388607).astype("<i4").view(np.uint8).reshape(-1, 4)[:, :3].tobytes())
    return f


def twisted(a, oid, curve=True):
    """`oid` loops, reversed, under a speed curve."""
    a("object.set_reversed", id=oid, reversed=True)
    if curve:
        a("automation.set_points", id=oid, param="speed", points=CURVE)
    a("object.set_loop", id=oid, enabled=True)
    a("object.set_loop_range", id=oid, start=0.2, end=0.75)


# ---- everything in one open object ---------------------------------------------------------------------------------------------
def steps():
    ext = os.path.join(WORK, "extensions")
    if not os.path.exists(ext):
        shutil.copytree(os.path.join(HERE, NUMBER), os.path.join(ext, NUMBER))
    os.environ["OBJEKAT_EXTENSIONS_DIR"] = ext
    a = U.app()
    U.new(a, "steps")
    path = os.path.join(WORK, "steps", "p.objekat")
    x = a("object.add", path=noise(), lane=0, start=0, duration=2.4)["id"]
    twisted(a, x, curve=False)                                   # (under a curve a cut may sit a sample off, journal, E-GRP-06)
    y = a("object.add", path=tone(330), lane=1, start=0.5, duration=2.0)["id"]
    a("plugin.add", host=y, identifier="AudioUnit:Effects/aufx,lpas,appl", format="AudioUnit")
    g = a("group.create", ids=[x, y])["id"]
    job(a, "consolidate.make", id=g)
    ids = [next(o["id"] for o, _ in walk(tree(a)) if o.get("definitionID"))]
    for k in (4.0, 8.0):
        i = a("object.duplicate", ids=[ids[-1]])["ids"][0]
        a("object.move", id=i, lane=0, start=k)
        ids.append(i)
    settle(a)
    home = next(t for t in a("tab.list")["tabs"] if t["active"])["id"]

    def kept(): return a("extension.project")["stored"].get(NUMBER, {}).get("data")
    def whole():
        def quiet(v):                                            # which knob was touched last is not undone, anywhere
            if isinstance(v, dict):
                return {k: quiet(x) for k, x in v.items() if k not in ("automationTouch", "automationTouchOrder")}
            return [quiet(x) for x in v] if isinstance(v, list) else v
        return dict(quiet(view(a)), kept=kept())
    def sound():
        """Tracktion: Apple's filter GLIDES to its values the first time it plays them (a baked wave holds that glide)."""
        s = export(a)
        for t in () if RUST else (0.5, 4.5, 8.5):
            s[int(t * SR) - 2:int((t + 0.1) * SR)] = 0
        return s
    def knobs(): return [round(p["value"], 5) for p in a("plugin.get_params", plugin=filt)["params"]]
    def clip(): return next(o for o in inside(a) if o["kind"].get("isReversed"))
    def flat(): return next(o for o in inside(a) if o.get("plugins"))

    closed, quiet = whole(), sound()
    root = begin(a, ids[1])
    filt = flat()["plugins"][0]["id"]
    names, seen, values, sounds = ["open"], [whole()], [knobs()], [sound()]

    def step(what, f):
        d = a("perf.census")["undo_depth"]
        f(); settle(a)
        check("%s: one step" % what, a("perf.census")["undo_depth"] == d + 1, a("perf.census")["undo_depth"] - d)
        names.append(what); seen.append(whole()); values.append(knobs()); sounds.append(sound())

    def turn(index, value):
        a("debug.plugin_hand", plugin=filt, action="open"); time.sleep(0.4)
        a("debug.plugin_hand", plugin=filt, action="begin", index=index)
        a("debug.plugin_hand", plugin=filt, action="set", index=index, value=value)
        a("debug.plugin_hand", plugin=filt, action="end", index=index)

    def number(oid):
        a("tool.set", tool="extension:" + NUMBER)
        a("extension.tool.click", id=oid)
        end = time.time() + 10
        while next(t for t in a("extension.project")["tools"] if t["script"] == NUMBER)["running"] and time.time() < end:
            time.sleep(0.05)
        a("tool.set", tool="selection")

    time.sleep(1.5)                                             # an AudioUnit lays its state a little after it is there
    values[0] = knobs()
    step("a knob turned in the plugin's window", lambda: turn(0, 0.1))
    check("... it is heard", np.abs(sounds[-1] - sounds[-2]).max() > 0.01)
    step("the looping reversed clip pulled in by its left edge", lambda: a("object.trim", id=clip()["id"], start=clip()["startTime"] + 0.37, duration=clip()["duration"] - 0.37))
    step("the extension numbers it", lambda: number(clip()["id"]))
    step("a second knob", lambda: turn(1, 0.9))
    step("the clip cut in two", lambda: a("object.split_at", ids=[clip()["id"]], seconds=clip()["startTime"] + 0.9))
    same_sound("... it is not heard", sounds[-1], sounds[-2], 2e-3)
    step("the extension numbers the other sound", lambda: number(flat()["id"]))
    step("the extension numbers an object outside", lambda: number(ids[2]))
    check("the extension's count", kept() == {"next": 4}, kept())
    follow("at the end", a, ids, ids[1])

    # The tab is left, and found again.
    a("tab.new"); other = next(t for t in a("tab.list")["tabs"] if t["active"])["id"]
    a("object.add", path=tone(500), lane=0, start=0, duration=1.0)
    a("tab.select", id=home); settle(a)
    same("the tab left and found again: the same project, still open", whole(), seen[-1])
    check("... and the plugin's settings", knobs() == values[-1])
    same_sound("... and the sound", sound(), sounds[-1])

    def back(what, last=0):
        for k in range(len(seen) - 2, last - 1, -1):
            undo(a); settle(a)
            same("%s: %s" % (what, names[k]), whole(), seen[k])
            check("%s: %s, the knobs" % (what, names[k]), knobs() == values[k], [(p, q) for p, q in zip(knobs(), values[k]) if p != q])
            same_sound("%s: %s, the sound" % (what, names[k]), sound(), sounds[k])

    def forth(what, first=1):
        for k in range(first, len(seen)):
            redo(a); settle(a)
            same("%s: %s" % (what, names[k]), whole(), seen[k])
            check("%s: %s, the knobs" % (what, names[k]), knobs() == values[k], [(p, q) for p, q in zip(knobs(), values[k]) if p != q])
        same_sound(what + ": the sound at the end", sound(), sounds[-1])
    back("undo")
    undo(a); settle(a)
    same("one undo more: closed, the project of before", whole(), closed)
    same_sound("... its sound", sound(), quiet)
    # Left closed with everything to redo.
    a("tab.select", id=other); a("tab.select", id=home); settle(a)
    same("the tab left and found again, all undone", whole(), closed)
    redo(a); settle(a)
    same("redo: open", whole(), seen[0])
    forth("redo")
    # A knob, and ⌘Z before its step had time to be made.
    a("debug.plugin_hand", plugin=filt, action="open"); time.sleep(0.4)
    turn(0, 0.6); undo(a); settle(a)
    same("a knob and an undo at once: that knob alone", whole(), seen[-1])
    a("tab.select", id=other); turned_away = [t["id"] for t in a("tab.list")["tabs"]]; a("tab.select", id=home); settle(a)
    check("both tabs are there", sorted(turned_away) == sorted([home, other]))

    job(a, "consolidate.edit_commit", mode="propagate"); settle(a)
    done, last = whole(), sound()
    same_sound("closed: the sound it had open", last, sounds[-1], 5e-3)
    check("closed: the extension's data are still there", kept() == {"next": 4}, kept())
    undo(a); settle(a)
    same("undo of the closing: the project of before, the extension's data too", whole(), closed)
    redo(a); settle(a)
    same("redo of the closing", whole(), done)
    reopen(a, path)
    same("saved, reopened: the same project", whole(), done)
    same_sound("saved, reopened: the same sound", sound(), last)


# ---- a looping group around it all ------------------------------------------------------------------------------------------------
def porthole():
    a = U.app()
    T0, IN, P, LONG = 2.0, 0.3, 1.9, 11.0
    for curve in (False, True):
        for nested in (False, True):
            what = "looping group%s, its clip loops, reversed%s" % (" in a group" if nested else "", ", under a speed curve" if curve else "")
            U.new(a, "porthole%d%d" % (curve, nested))
            x = a("object.add", path=noise(), lane=0, start=T0, duration=2.4)["id"]
            twisted(a, x, curve)
            y = a("object.add", path=tone(440), lane=1, start=T0 + 0.6, duration=0.9)["id"]
            g = a("group.create", ids=[x, y])["id"]
            a("object.set_loop", id=g, enabled=True)
            a("object.set_loop_range", id=g, start=IN, end=IN + P)
            a("object.set_duration", id=g, duration=LONG)
            aux = a("aux.create", start=0.0, end=16.0, lane=8)["id"]
            a("send.create", id=x, aux=aux); a("send.set_level", id=x, aux=aux, db=-3.0)
            a("object.set_gain", ids=[g], db=-2.5); a("object.set_pan", ids=[g], pan=0.4)
            a("object.set_fade", id=g, **{"in": 0.5, "out": 1.0})
            top = a("group.create", ids=[g])["id"] if nested else g
            if nested:
                a("object.set_gain", ids=[top], db=-1.5)
            a("wait_idle", timeout_ms=8000)
            before, start = export(a, 15), U.plain(tree(a))
            a("send.enable", id=x, aux=aux, enabled=False)
            check(what + ": the send is heard", np.abs(export(a, 15) - before).max() > 0.02)
            a("edit.undo")

            def state(): return U.plain(tree(a))
            def groups():
                return sorted((o for o, _ in walk(tree(a)) if o["kind"]["type"] == "group" and o.get("loopEnabled")), key=lambda o: o["startTime"])
            seen, seams = [state()], []
            same(what + ": the send on again", seen[0], start)
            rnd = random.Random(7 + 2 * curve + nested)
            for k in range(5):
                o = rnd.choice(groups())
                at = round(o["startTime"] + rnd.uniform(0.15, 0.85) * o["duration"], 3)
                at = min(max(at, T0 + 0.6), T0 + LONG - 1.1)            # not in a fade: a cut there takes the fade away
                a("object.split_at", ids=[top if nested and k == 0 else o["id"]], seconds=at); a("wait_idle", timeout_ms=8000)
                seen.append(state()); seams.append(at)
                alike("%s: cut at %.3f s, the same sound" % (what, at), export(a, 15), before, seams, curve)
            # The right half's edge taken in, then out again. (A cut opens faces with no fade: the edge holds none.)
            o = groups()[2]
            a("object.trim", id=o["id"], start=o["startTime"] + 0.31, duration=o["duration"] - 0.31)
            heard = export(a, 15)
            lo, hi = int((o["startTime"]) * SR), int((o["startTime"] + 0.31) * SR)
            hole = before.copy(); hole[lo:hi] = heard[lo:hi]
            check(what + ": a half taken in by its left edge: silent there", np.abs(heard[lo + 2:hi - 2]).max() < 1e-5)
            alike(what + ": ... the rest as it was", heard, hole, seams + [hi / SR], curve)
            a("object.trim", id=o["id"], start=o["startTime"], duration=o["duration"]); a("wait_idle", timeout_ms=8000)
            alike(what + ": and out again", export(a, 15), before, seams, curve)
            a("edit.undo"); a("edit.undo")
            same(what + ": both undone", state(), seen[-1])
            if not nested:
                a("timesel.set", start=T0, end=T0 + 1.23, lanes=[0]); a("timesel.delete"); a("wait_idle", timeout_ms=8000)
                heard, hi = export(a, 15), int((T0 + 1.23) * SR)
                alike(what + ": its head deleted: the rest as it was", heard[hi + 2:], before[hi + 2:],
                      [t - (hi + 2) / SR for t in seams + [T0 + 1.23]], curve)
                a("edit.undo")
            for k in range(4, -1, -1):
                a("edit.undo")
                same("%s: undone to cut %d" % (what, k), state(), seen[k])
            same_sound(what + ": all undone, the sound", export(a, 15), before, 2e-7)
            for k in range(1, 6):
                a("edit.redo")
                same("%s: redone to cut %d" % (what, k), state(), seen[k])
            last = export(a, 15)
            alike(what + ": all redone, the sound", last, before, seams, curve)
            file = U.view(a)
            reopen(a, os.path.join(WORK, "porthole%d%d" % (curve, nested), "p.objekat"))
            same(what + ": saved, reopened, the same project", U.view(a), file)
            same_sound(what + ": saved, reopened, the same sound", export(a, 15), last, 2e-7)


# ---- a consolidated image -----------------------------------------------------------------------------------------------------------
def picture():
    from video_scenario_common import make_fixtures
    fx = make_fixtures(os.path.join(WORK, "fx"))
    a = U.app()
    U.new(a, "picture")
    gap = 100.0
    plain = a("video.import", path=os.path.join(fx, "silent.mp4"), start=5.0, lane=0)["id"]; settle(a)
    v = a("video.import", path=os.path.join(fx, "aac_mp4.mp4"), start=5.0 + gap, lane=0)["id"]; settle(a)
    job(a, "consolidate.make", id=v); settle(a)
    length = min(get(a, plain)["duration"], get(a, v)["duration"])

    def pictures(label):
        wrong = []
        for t in np.linspace(4.9, 5.2 + 2.6 * length, 41):
            p, q = ([(l["source_time"], l["opacity"]) for l in a("video.layers", t=float(u))["layers"]] for u in (t, t + gap))
            if len(p) != len(q) or any(abs(m[0] - n[0]) > 2e-3 or abs(m[1] - n[1]) > 1e-3 for m, n in zip(p, q)):
                wrong.append((round(float(t), 3), p, q))
        check(label + ": the same image as the plain picture", not wrong, wrong[:3])
    pictures("as laid")
    for speed in (1.0, 1.5):
        for rev in (False, True):
            for i in (plain, v):
                a("object.set_loop", id=i, enabled=False)
                a("object.set_duration", id=i, duration=round(length / 2, 3))
                a("object.set_speed", id=i, ratio=speed)
                a("object.set_reversed", id=i, reversed=rev)
                a("object.set_loop", id=i, enabled=True)
                a("object.set_loop_range", id=i, start=round(0.1 * length, 3), end=round(0.3 * length, 3))
                a("object.set_duration", id=i, duration=round(2.2 * length, 3))
                s = get(a, i)["startTime"]
                a("object.trim", id=i, start=round(s + 0.17 * length, 3), duration=round(2.0 * length, 3))
            what = "loops%s at speed %.1f" % (", reversed" if rev else "", speed)
            pictures(what)
            for i in (plain, v):
                s = get(a, i)["startTime"]
                a("object.trim", id=i, start=round(s - 0.17 * length, 3), duration=round(2.17 * length, 3))
            pictures(what + ", its edge pulled back out")

    # ⌘Z while the closing's image is being written: the sound is done, the image is what has to stop.
    U.new(a, "stopped")
    folder = os.path.join(WORK, "stopped", "samples", "consolidate")
    v = a("video.import", path=os.path.join(fx, "aac_mp4.mp4"), start=0.0, lane=0)["id"]; settle(a)
    job(a, "consolidate.make", id=v); settle(a)
    files = sorted(os.listdir(folder))
    begin(a, next(o["id"] for o in tree(a) if o.get("definitionID")))
    a("object.set_gain", ids=[inside(a)[0]["id"] if inside(a) else a("consolidate.state")["content_root_id"]], db=-6); settle(a)
    one = view(a)
    a("consolidate.edit_commit", mode="propagate")
    end, late = time.time() + 20, False
    while time.time() < end and a("consolidate.state")["renders"]:
        if [f for f in glob.glob(folder + "/*.wav") if os.path.basename(f) not in files] and max(r.get("progress") or 0 for r in a("consolidate.state")["renders"] or [{}]) >= 0.3:
            late = True
            break
    check("the closing's image is being written", late, a("consolidate.state"))
    undo(a); settle(a)
    check("⌘Z: it has stopped", not a("consolidate.state")["renders"])
    same("... the object is still open, as it was", view(a), one)
    check("... nothing is left on the disk", sorted(os.listdir(folder)) == files, sorted(set(os.listdir(folder)) - set(files)))
    check("... nothing was said to have failed", not [d for d in a("app.dialogs")["dialogs"] if "fail" in d["title"].lower()], a("app.dialogs"))
    job(a, "consolidate.edit_commit", mode="propagate"); settle(a)
    check("closed for good: an image and a sound more", len(os.listdir(folder)) > len(files) and not a("consolidate.state")["editing"])


if __name__ == "__main__":
    for k, f in {"steps": steps, "porthole": porthole, "picture": picture}.items():
        if not sys.argv[2:] or k in sys.argv[2:]:
            print("— " + k)
            try:
                f()
            except U.ObjekatError as e:
                check("%s: a command failed" % k, False, "%s (line %d)" % (e, e.__traceback__.tb_next.tb_lineno))
    shutil.rmtree(WORK, ignore_errors=True)
    print("\n" + ("ALL PASS" if not U.ko else "%d FAILED" % U.ko))
    sys.exit(1 if U.ko else 0)
