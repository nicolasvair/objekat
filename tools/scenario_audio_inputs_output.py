#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Choosing an INPUT never changes the OUTPUT, and the menu says what is really open, on virtual cards. No hardware, no window.

The inputs of another card open through an aggregate, on the virtual cards as on the real ones: these are the moments it is
built, left, or loses one of its cards.

  gone     the output card leaves while the inputs are open on another card: with no lock another takes over and SOUNDS; locked, it is
           waited for, then taken again and sounds; the lock removed meanwhile, the machine's card sounds
  settings the rate and the buffer chosen while such inputs are open stay when they close
  same     the chosen input card becomes the output card: its inputs open all the same
  headset  a headset's speaker leaves the list for a moment while its microphone opens, or closes: the output stays its own
  refused  a card that does not open leaves the one that was playing; an input card at another rate is refused, nothing else moves
  group    an output that is itself a group of devices takes no other card's inputs: said at once
  machine  with only the input locked, that card coming and going never brings back an older output
  take     a card goes during a take: it is kept, and another can start
  random   nine long walks of choices, cards unplugged, tabs, locks (`random3` for one of them)

    ./scenario_audio_inputs_output.py /path/to/objekat.app [section ...]      (ENGINE=rust for the other engine)

Exit: 0 if every assertion passes.
"""
import os, random, sys, time, wave, struct
sys.argv, KEPT = sys.argv[:2], sys.argv[2:]
import scenario_audio_locks as L
from scenario_audio_locks import App, check, project, front, is_on, A, B, MIC, WORK
import array

SPEC = "in:2,in2:3,out2:2,sr:48000,sr2:48000,bs:256"


def peak(a, seconds=0.4):
    """The loudest sample the card really lets out: the output opened, but on channels nobody hears, reads 0."""
    path = os.path.join(WORK, "cap.wav")
    if a.st()["live"]["device"] is None:
        return 0.0
    a("audio.virtual.capture", on=True, seconds=5); time.sleep(seconds)
    a("audio.virtual.capture", on=False, path=path)
    raw = open(path, "rb").read(); at = raw.index(b"data") + 8
    f = array.array("f"); f.frombytes(raw[at:at + (len(raw) - at) // 4 * 4])
    return max((abs(x) for x in f), default=0.0)


def sounds(a, label):
    try:
        a("transport.stop"); a("transport.seek", seconds=1.0); a("transport.play"); time.sleep(0.5)
        p = peak(a)
        check("%s: it sounds" % label, p > 0.05, (p, a.st()["text"]))
        a("transport.stop")
    except L.ObjekatError as e:
        check("%s: it sounds" % label, False, e)


def t_gone():
    # The inputs of the main card, which has outputs of its own: the output card's channels are then the aggregate's 3 and 4.
    a = App(SPEC); project(a, "gone")
    a("audio.set_device", name=B); a("audio.set_input_device", uid=A); a("input.enable")
    s = a.st(); check("the inputs of A, the output on B", s["input_channels"] == 2 and is_on(s, B), s["text"])
    check("their levels are read", len(a("input.levels")["channels"]) == 2)
    sounds(a, "inputs open on another card")
    a("transport.play"); a.plug(False)
    s = a.until(lambda s: is_on(s, A), 5)
    check("no lock: another card takes over", is_on(s, A) and s["output_channels"] == 2, s)
    time.sleep(0.6); p = peak(a); check("and the playback goes on there", a("transport.state")["playing"] and p > 0.05, p)
    sounds(a, "after the output has gone")
    a.end()

    a = App(SPEC); p = project(a, "gone2")
    a("audio.set_device", name=B); a.lock("output"); a("audio.set_input_device", uid=A); a("input.enable"); a("project.save_as", path=p)
    a.plug(False); s = a.until(lambda s: s["locks"]["awaited_output"] == B); time.sleep(1.5)
    check("locked: waited for", a.st()["live"]["device"] is None and s["locks"]["awaited_output"] == B, s["text"])
    a.plug(True); s = a.until(lambda s: is_on(s, B), 5)
    check("it comes back: taken again", is_on(s, B) and not s["locks"]["awaited_output"], (s["text"], s["locks"]))
    sounds(a, "the locked card back")
    a("input.enable"); a.plug(False); a.until(lambda s: s["locks"]["awaited_output"] == B); time.sleep(1.5)
    a.lock("output", False); s = a.until(lambda s: s["running"], 4)
    check("the lock removed while it is away: another card", is_on(s, A), s["text"])
    sounds(a, "the lock removed")
    a.end()


def t_settings():
    a = App(SPEC); project(a, "settings")
    a("audio.set_input_device", uid=MIC); a("input.enable")
    a("audio.set_buffer_size", frames=512); a("audio.set_sample_rate", hz=96000)
    s = a.until(lambda s: is_on(s, A, 96000, 512))
    check("rate and buffer chosen with the inputs open", is_on(s, A, 96000, 512) and s["input_channels"] == 3, s)
    check("the rates offered are the output card's", len(a("audio.devices")["sample_rates"]) == 4)
    a("input.disable"); time.sleep(0.3); s = a.st()
    check("the inputs closed: kept", is_on(s, A, 96000, 512) and s["input_channels"] == 0, s["text"])
    a("input.enable"); a("audio.set_input_device"); time.sleep(0.3); s = a.st()
    check("another input chosen while open: kept", is_on(s, A, 96000, 512) and s["input_channels"] == 2, s["text"])
    sounds(a, "after all that")
    a.end()


def t_same():
    a = App(SPEC); project(a, "same")
    a("audio.set_device", name=B); a("audio.set_input_device", uid=A)
    a("audio.set_device", name=A); s = a.st()
    check("the chosen input card becomes the output: the same card", is_on(s, A) and s["input_device"] is None, s["input_device"])
    w = a.refused("input.enable"); s = a.st()
    check("its inputs open", w is None and s["input_channels"] == 2, w or s)
    a.end()
    a = App(SPEC); project(a, "same2")
    a("audio.set_device", name=B); a("audio.set_input_device", uid=A); a.plug(False)
    a.until(lambda s: is_on(s, A), 4); time.sleep(0.3)
    w = a.refused("input.enable"); s = a.st()
    check("the same when the output falls back on it", w is None and s["input_channels"] == 2 and is_on(s, A), w or s)
    a.end()


def watch(a, seconds):
    seen, end = set(), time.time() + seconds
    while time.time() < end:
        d = a.st()["live"]["device"]
        if d: seen.add(d)
        time.sleep(0.03)
    return seen


def t_headset():
    for lock in (False, True):
        how = "locked" if lock else "free"
        a = App(SPEC + ",hfp:1,hfpdrop:1"); project(a, "headset")
        a("audio.set_device", name=B); a("audio.set_input_device", uid=MIC)
        if lock: a.lock("output")
        import threading
        t = threading.Thread(target=lambda: a.refused("input.enable")); t0 = time.time(); t.start(); t.join()
        c2 = watch(a, 3.5); s = a.st()
        check("headset, %s: the output stays its own" % how, c2 <= {B} and is_on(s, B), (c2, s["text"]))
        check("  and its microphone opens", s["input_channels"] == 3, (s["inputs_state"], s["input_channels"]))
        sounds(a, "headset, " + how)
        # Closed: the headset goes back to music, and its speaker blinks again.
        a("input.disable"); a.plug(False); time.sleep(0.4); a.plug(True)
        seen = watch(a, 1.5); s = a.until(lambda s: is_on(s, B), 3)
        check("  its microphone closed, the speaker blinks: still its own", seen <= {B} and is_on(s, B), (seen, s["text"]))
        a.plug(False); time.sleep(0.2); s = a.until(lambda s: s["device"] == A or s["locks"]["awaited_output"], 6)
        check("  really gone: %s" % ("waited for" if lock else "another card"), s["locks"]["awaited_output"] == B if lock else is_on(s, A), s["text"])
        a.end()


def t_refused():
    a = App(SPEC); project(a, "refused")
    a("audio.virtual.set_present", present=True, card="output", broken=True)
    a.refused("audio.set_device", name=B); time.sleep(0.4); s = a.st()
    check("a card that does not open: the one that played stays", is_on(s, A), s["text"])
    sounds(a, "after the refusal")
    a.plug(True); a("audio.set_device", name=B); a.lock("output")
    p = os.path.join(WORK, "refused", "refused.objekat"); a("project.save_as", path=p); a("project.new"); a("audio.set_device", name=A)
    a("audio.virtual.set_present", present=True, card="output", broken=True)
    a("project.open", path=p); time.sleep(0.5); s = a.st()
    check("locked and not opening: no other card", s["live"]["device"] is None and s["locks"]["awaited_output"] == B, s["text"])
    t0 = time.time(); [a.st() for _ in range(20)]
    check("  and the application answers", time.time() - t0 < 3, time.time() - t0)
    time.sleep(7); a("audio.virtual.set_present", present=True, card="output")      # nothing moves in the list: it just answers again
    s = a.until(lambda s: is_on(s, B), 7)
    check("it answers again: taken", is_on(s, B), s["text"])
    a.end()
    a = App(SPEC + ",insr2:24000"); project(a, "rate")
    a("audio.set_input_device", uid=MIC); a("audio.set_buffer_size", frames=512); w = a.refused("input.enable"); s = a.st()
    check("an input card at another rate: refused, with its rate", w and "48000" in w, w)
    check("  the output has not moved", is_on(s, A, 48000, 512) and s["input_channels"] == 0, s["text"])
    a.end()


def t_group():
    a = App(SPEC + ",group:1"); project(a, "group")
    a("audio.set_device", name=B); a("audio.set_input_device", uid=MIC)
    t0 = time.time(); w = a.refused("input.enable"); t = time.time() - t0; s = a.st()
    check("the output is a group of devices: refused at once, with the reason", w and "group of devices" in w and t < 2, (w, t))
    check("  the output has not moved", is_on(s, B) and s["input_channels"] == 0, s["text"])
    sounds(a, "after that refusal")
    a("audio.set_device", name=A); w = a.refused("input.enable"); s = a.st()
    check("  on another output the same input opens", w is None and s["input_channels"] == 3 and is_on(s, A), (w, s["text"]))
    a.end()


def t_machine():
    a = App(SPEC); project(a, "machine")
    a("audio.set_input_device", uid=MIC); a.lock("input")
    a("audio.set_device", name=B)
    a.plug(False, "input"); a.until(lambda s: s["locks"]["awaited_input"], 4); time.sleep(1.5); s = a.st()
    check("input locked, its card gone: the output just chosen stays", is_on(s, B), s["text"])
    a.plug(True, "input"); time.sleep(0.5); s = a.st()
    check("  and when it comes back", is_on(s, B) and s["input_device"]["uid"] == MIC, s["text"])
    a.plug(False); a.until(lambda s: is_on(s, A), 4); a.plug(True); time.sleep(0.4)
    a.plug(False, "input"); time.sleep(1.8); a.plug(True, "input"); time.sleep(0.4); s = a.st()
    check("  the output fallen back on another card: nor is the old one taken again", is_on(s, A), s["text"])
    a.end()
    a = App(SPEC); p = project(a, "machine2")
    a("audio.set_sample_rate", hz=44100); a.lock("rate"); a("project.save_as", path=p); a("project.new")
    a("audio.set_sample_rate", hz=96000); a("project.new"); s = a.st()
    check("a rate chosen on a free project: the machine's", is_on(s, A, 96000), s["text"])
    a("audio.set_input_device", uid=A); a("audio.set_device", name=B); a("audio.set_input_device", uid=A)
    q = project(a, "machine3"); a("audio.set_device", name=A); a.lock("output"); a("project.save_as", path=q)
    a("project.new"); a("audio.set_device", name=B); a("audio.set_input_device", uid=A)
    a("project.open", path=q); a("project.new"); s = a.until(lambda s: is_on(s, B))
    check("the machine's input, which was the locked output card: given back", is_on(s, B) and s["input_device"] and s["input_device"]["uid"] == A, s["input_device"])
    a.end()


def t_take():
    # A take is running on the microphone card when one of the two cards goes: it is kept, and the next one can start.
    for card, lock in (("output", False), ("output", True), ("input", False), ("input", True)):
        how = "take, the %s goes, %s" % (card, "locked" if lock else "free")
        a = App(SPEC); path = project(a, "take-%s-%s" % (card, lock))
        a("audio.set_device", name=B); a("audio.set_input_device", uid=MIC); a("input.enable")
        if lock: a.lock(card)
        a("timesel.set", start=0, end=30, lanes=[2]); g = a("rec.drop", first=0, count=1, lane=2, time=15)["group"]; a("timesel.clear")
        a("rec.arm", group=g, on=True); a("transport.seek", seconds=0); a("rec.start"); time.sleep(1.2)
        w = [a.refused("audio.set_device", name=A), a.refused("audio.set_input_device"), a.refused("audio.set_sample_rate", hz=44100), a.refused("audio.set_buffer_size", frames=512)]
        check(how + ": no card nor setting changes under it", all(w) and a("rec.status")["recording"], w)
        a.plug(False, card); time.sleep(2.5)
        a("group.expand", id=g, expanded=True)
        takes = [o for o in a("object.list")["objects"] if o["parent"] == g]
        files = [f for d, _, fs in os.walk(os.path.join(os.path.dirname(path), "samples")) for f in fs if "rec" in d]
        s = a.until(lambda s: s["locks"]["awaited_" + card] if lock else s["running"], 5)
        check("  stopped, kept with its file", not a("rec.status")["recording"] and len(takes) == 1 and len(files) == 1, (takes, files))
        if card == "output": check("  " + ("waited for" if lock else "another card"), s["live"]["device"] is None if lock else is_on(s, A), s["text"])
        else: check("  the output has not moved", is_on(s, B) and s["input_channels"] == 0, s["text"])
        a.plug(True, card); time.sleep(1)
        if not lock and card == "input": a("audio.set_input_device", uid=MIC)
        a.refused("input.enable"); s = a.until(lambda s: s["input_channels"], 3)
        check("  back: the inputs open", s["input_channels"] == 3 and is_on(s, A if card == "output" and not lock else B), (s["text"], s["input_channels"], s["inputs_message"]))
        a("rec.arm", group=g, on=True); a("transport.seek", seconds=5); w = a.refused("rec.start"); time.sleep(0.8)
        check("  and another take starts", w is None and a("rec.status")["recording"], w)
        a("rec.stop"); a.end()


def t_random(seed):
    rnd = random.Random(seed)
    a = App(SPEC + (",hfp:1,hfpdrop:1" if seed % 3 == 0 else ""))
    for i in range(2):
        if i: a("tab.new")
        project(a, "w%d-%d" % (seed, i))
    tabs = [t["id"] for t in a("tab.list")["tabs"]]
    plug = {"output": True, "input": True}
    out, bad, journal, silent = A, None, [], 0
    inputs = {A: 2, MIC: 3}
    for n in range(60):
        k = rnd.choice(["out", "in", "in", "in", "on", "on", "off", "rate", "buffer", "plug", "tab", "lock", "unlock", "play"])
        before = a.st(); locks = a("audio.lock")
        arg = None
        if k == "out":
            arg = rnd.choice([A, B] if plug["output"] else [A])
            if a.refused("audio.set_device", name=arg) is None: out = arg
        elif k == "in":
            arg = rnd.choice([None, A] + ([MIC] if plug["input"] else []))
            w = a.refused("audio.set_input_device", **({"uid": arg} if arg else {}))
        elif k == "on": a.refused("input.enable")
        elif k == "off": a.refused("input.disable")
        elif k == "rate": arg = rnd.choice([44100, 48000, 96000]); a.refused("audio.set_sample_rate", hz=arg)
        elif k == "buffer": arg = rnd.choice([128, 256, 512]); a.refused("audio.set_buffer_size", frames=arg)
        elif k == "plug":
            arg = rnd.choice(["output", "input"]); plug[arg] = not plug[arg]; a.plug(plug[arg], arg); time.sleep(1.8)
        elif k == "tab": a("tab.select", id=rnd.choice(tabs))
        elif k in ("lock", "unlock"): arg = rnd.choice(["output", "input", "rate", "buffer"]); a.refused("audio.lock", setting=arg, on=k == "lock")
        elif k == "play": a.refused("transport.play")
        journal.append((n, k, arg, dict(plug)))
        locks = a("audio.lock")
        waits = locks["output"] is not None and locks["output"] == B and not plug["output"]
        s = a.until(lambda s: s["live"]["device"] is None if waits else s["running"], 5); time.sleep(0.05); s = a.st(); live = s["live"]

        def wrong():
            if waits: return None if live["device"] is None and s["locks"]["awaited_output"] == B else "another card than the awaited one"
            if not s["running"] or s["output_channels"] != 2: return "no output"
            if s["device"] != live["device"] or s["sample_rate"] != live["sample_rate"] or s["input_channels"] != live["input_channels"]: return "the menu does not say what is open"
            if s["device"] == B and not plug["output"]: return "on a card that has gone"
            for key, now in (("output", s["device"]), ("rate", s["sample_rate"]), ("buffer", s["buffer_size"])):
                if locks[key] is not None and locks[key] != now: return "the %s is not the locked one" % key
            if k in ("in", "on", "off", "play") and (s["device"], s["sample_rate"], s["buffer_size"]) != (before["device"], before["sample_rate"], before["buffer_size"]):
                return "a gesture on the inputs moved the output"
            if k == "out" and out == arg and locks["output"] is None and s["device"] != arg: return "not the card chosen"
            if s["input_channels"]:
                want = inputs[s["input_device"]["uid"]] if s["input_device"] else 2
                if s["input_channels"] != want: return "the inputs of another card"
            return None
        bad = wrong()
        if not bad and not waits and n % 6 == 5:
            a("transport.stop"); a("transport.seek", seconds=1.0); a("transport.play"); time.sleep(0.4)
            if peak(a, 0.2) < 0.05: bad = "silent"
        if bad: bad = (bad, journal[-6:], {x: before[x] for x in ("text", "input_channels")}, s["text"], s["input_channels"], s["input_device"], locks); break
    check("random %d: 60 gestures" % seed, not bad, bad)
    a.end()


if __name__ == "__main__":
    todo = {"gone": t_gone, "settings": t_settings, "same": t_same, "headset": t_headset, "refused": t_refused, "group": t_group, "machine": t_machine, "take": t_take,
            **{"random%d" % s: (lambda s=s: t_random(s)) for s in range(1, 10)}}
    for k, f in todo.items():
        if KEPT and k not in KEPT and k.rstrip("0123456789") not in KEPT: continue
        print("— " + k)
        try: f()
        except Exception as e: check(k + ": ran to its end", False, repr(e))
    L.shutil.rmtree(WORK, ignore_errors=True)
    print("\n" + ("ALL PASS" if not L.ko else "%d FAILED" % L.ko))
    sys.exit(1 if L.ko else 0)
