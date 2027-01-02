#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""The output card changes, leaves, refuses or chokes while the project plays (M-AUD-01 to 04, 08, S-AUD-05, I-AUD-08). Virtual cards,
inputs closed, no window.

  change   another card, another rate, another buffer, while it plays: it goes on from where it was, and sounds
  gone     the card leaves: another takes over and it goes on playing; locked, it is waited for, and the playback refused
  refused  a card that does not open leaves the one that was playing; locked, it is tried again until it answers
  news     an overload cuts the sound and lights the dot of the audio button; a refused input does too

    ./scenario_output_cards.py /path/to/objekat.app [section ...]
"""
import os, sys, time
sys.argv, KEPT = sys.argv[:2], sys.argv[2:]
import scenario_audio_locks as L
from scenario_audio_locks import App, check, project, is_on, A, B, WORK
from scenario_audio_inputs_output import peak, sounds

SPEC = "in:2,out2:2,sr:48000,sr2:48000,bs:256"
at = lambda a: a("transport.state")


def t_change():
    a = App(SPEC); project(a, "change"); a("transport.seek", seconds=1.0); a("transport.play"); time.sleep(0.5)
    for what, cmd, k in (("another card", "audio.set_device", dict(name=B)), ("another rate", "audio.set_sample_rate", dict(hz=44100)),
                         ("another buffer", "audio.set_buffer_size", dict(frames=512)), ("the first card again", "audio.set_device", dict(name=A))):
        p = at(a)["position"]; a(cmd, **k); time.sleep(0.5); q = at(a)
        check("%s: it goes on from where it was" % what, q["playing"] and p <= q["position"] < p + 2.5, (p, q["position"]))
        check("  and sounds", peak(a) > 0.05, a.st()["text"])
    a.end()


def t_gone():
    a = App(SPEC); project(a, "gone"); a("audio.set_device", name=B); a("transport.seek", seconds=1.0); a("transport.play"); time.sleep(0.4)
    p = at(a)["position"]; a.plug(False); s = a.until(lambda s: is_on(s, A), 4); time.sleep(0.3); q = at(a)
    check("the card leaves: another takes over", is_on(s, A), s["text"])
    check("  it goes on playing", q["playing"] and p <= q["position"] < p + 4, (p, q)); check("  and sounds", peak(a) > 0.05)
    a("transport.stop"); a.plug(True); time.sleep(0.4); a("audio.set_device", name=B); a.lock("output"); a("transport.play"); time.sleep(0.3)
    a.plug(False); s = a.until(lambda s: s["locks"]["awaited_output"] == B, 4)
    check("locked: no other card, the playback stops", s["live"]["device"] is None and not at(a)["playing"], s["text"])
    w = a.refused("transport.play"); check("  and is refused, with the card's name", w and B in w, w)
    check("  the button says so", s["notices"]["current"] == ["lock"], s["notices"])
    a.plug(True); s = a.until(lambda s: is_on(s, B), 6); check("  back: taken again", is_on(s, B) and not at(a)["playing"], s["text"])
    sounds(a, "  after its return"); a.end()


def t_refused():
    a = App(SPEC); project(a, "refused"); broken = lambda: a("audio.virtual.set_present", present=True, card="output", broken=True)
    broken(); a.refused("audio.set_device", name=B); time.sleep(0.4); s = a.st(); check("a card that does not open: the one that played stays", is_on(s, A), s["text"])
    sounds(a, "after the refusal"); a.plug(True); a("audio.set_device", name=B); a.lock("output")
    p = os.path.join(WORK, "refused", "refused.objekat"); a("project.save_as", path=p); a("project.new"); a("audio.set_device", name=A)
    broken(); a("project.open", path=p); time.sleep(0.5); s = a.st()
    check("locked and not opening: no other card", s["live"]["device"] is None and s["locks"]["awaited_output"] == B, s["text"])
    time.sleep(7); a("audio.virtual.set_present", present=True, card="output"); s = a.until(lambda s: is_on(s, B), 7)
    check("it answers again: taken", is_on(s, B), s["text"]); a.end()


def t_news():
    a = App(SPEC); project(a, "news"); said = lambda: a.st()["notices"]; quiet = {"badge": False, "cuts": 0, "current": []}
    a("transport.seek", seconds=0); a("transport.play"); time.sleep(1.0); check("an ordinary project: nothing to say", said() == quiet, said())
    a("debug.audio_load_limit", limit=1e-9); time.sleep(0.5); a("debug.audio_load_limit", limit=0.98); time.sleep(0.3)
    n = said(); check("the sound cut by an overload lights it", n["badge"] and n["cuts"] > 0 and n["current"] == ["overload"], n)
    a("debug.audio_menu", open=True); n = said(); check("the menu opened puts it out and still says it", not n["badge"] and n["cuts"] > 0, n)
    a("debug.audio_menu", open=False); check("closed, it is told", said() == quiet, said())
    check("the sound goes on after", peak(a) > 0.05)
    w = a.refused("audio.set_input_device", uid="no-such-card"); n = said(); check("an input refused lights it too", w and n["current"] == ["input"] and n["badge"], (w, n))
    a("audio.set_input_device"); check("until one is accepted", said()["current"] == [], said())
    a("audio.debug.broadcast_change"); check("a change that changes nothing: it plays on", at(a)["playing"] and peak(a) > 0.05); a.end()


if __name__ == "__main__":
    for k, f in (("change", t_change), ("gone", t_gone), ("refused", t_refused), ("news", t_news)):
        if KEPT and k not in KEPT: continue
        print("— " + k, flush=True)
        try: f()
        except Exception as e: check(k + ": ran to its end", False, repr(e))
    L.shutil.rmtree(WORK, ignore_errors=True)
    print("\n" + ("ALL PASS" if not L.ko else "%d FAILED" % L.ko)); sys.exit(1 if L.ko else 0)
