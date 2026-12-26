#!/usr/bin/env python3
"""La boucle d'une prise dont on déplace un bord PENDANT la prise, et la boucle après un changement de carte : les deux moteurs.

    scenario_rust_loop_rec.py --app APP(Debug) --work DIR [--engine rust|tracktion]

Carte et clavier simulés, faux dossier personnel, aucun son. Une boucle [1 s, 2 s] tourne pendant une prise MIDI ; son bord droit
passe à 1,4 s (tête devant), puis on lit la tête : elle doit rester dans [1 s, 1,4 s] ; un bord ramené DERRIÈRE la tête la laisse filer tout droit. Ensuite, hors prise, `perf.audio_probe mark fresh`
refait le lecteur (ce que fait un changement de carte ou de tampon) : la boucle doit tourner encore. Sortie : 0 si tout passe.
"""
import argparse, os, sys, time, types
HERE = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, HERE + "/moteur-rust-etape0")
a = argparse.ArgumentParser(); a.add_argument("--app", required=True); a.add_argument("--work", required=True); a.add_argument("--engine", default="rust"); o = a.parse_args()
os.environ.update(OREF_AUDIO="--virtual-audio=sr:48000,bs:256", OREF_ARGS="--virtual-midi" + (" --engine=rust" if o.engine == "rust" else ""), OBJ_SKIP_REAL_CARD="1")
import reference as ref
bad = 0
def check(what, good, more=""):
    global bad; bad += not good; print("%s %s   %s" % ("ok   " if good else "ÉCHEC", what, more), flush=True)
def heads(c, sec):
    v = []; t = time.time()
    while time.time() - t < sec: v.append(c.send("transport.state")["position"]); time.sleep(.02)
    return v
def until(c, a, b, sec=5):
    t = time.time()
    while time.time() - t < sec:
        if a < c.send("transport.state")["position"] < b: return
        time.sleep(.01)
def turns(v): return sum(b < x - .1 for x, b in zip(v, v[1:]))
with ref.App(types.SimpleNamespace(app=os.path.abspath(o.app), work=o.work, tag="R", jobs=1), "looprec" + o.engine) as c:
    c.send("project.new"); c.send("input.enable"); c.send("project.save_as", {"path": os.path.join(o.work, "looprec-%s-%d" % (o.engine, os.getpid()), "p.objekat")})
    c.send("timesel.set", {"start": 0, "end": 60, "lanes": [0]}); g = c.send("rec.drop", {"midi": c.send("midi.virtual.status")["device_id"], "lane": 0, "time": 30})["group"]; c.send("timesel.clear")
    c.send("rec.arm", {"group": g, "on": True}); c.send("debug.transport_loop", {"start": 1.0, "end": 2.0, "enabled": True}); c.send("transport.seek", {"seconds": .8}); c.send("rec.start")
    v = heads(c, 1.6); check("la prise tourne dans [1, 2]", turns(v) >= 1 and max(v) < 2.05, "%.2f" % max(v))
    until(c, 1.02, 1.2)
    c.send("debug.transport_loop", {"start": 1.0, "end": 1.4, "enabled": True, "dragging": False}); time.sleep(.3)
    v = heads(c, 1.6); check("bord ramené à 1,4 s devant la tête : elle tourne dans [1, 1,4]", max(v) < 1.5 and turns(v) >= 3, "tours %d, tête jusqu'à %.2f" % (turns(v), max(v)))
    c.send("debug.transport_loop", {"start": 1.0, "end": 3.0, "enabled": True, "dragging": False}); time.sleep(1.2)
    until(c, 2.0, 2.6)
    c.send("debug.transport_loop", {"start": 1.0, "end": 1.5, "enabled": True, "dragging": False}); time.sleep(.3)
    v = heads(c, 1.6); check("bord ramené derrière la tête : elle file tout droit", max(v) > 3.05 and turns(v) == 0, "tours %d, tête jusqu'à %.2f" % (turns(v), max(v)))
    s = c.send("rec.stop"); t = sorted(s["last_takes"], key=lambda x: x["pass"]); print("      prises : " + ", ".join("%.2f+%.2f" % (x["start"], x.get("duration", 0)) for x in t))
    if o.engine == "rust":
        c.send("transport.stop"); c.send("debug.transport_loop", {"start": 1.0, "end": 1.5, "enabled": True}); c.send("transport.play", {"seconds": .8}); time.sleep(.6)
        c.send("perf.audio_probe", {"action": "mark", "label": "fresh"}); time.sleep(.3); v = heads(c, 2.4)      # le document se rouvre d'abord
        check("lecteur refait (carte changée) : la boucle tourne toujours", max(v) < 1.6 and turns(v) >= 1, "tours %d, tête jusqu'à %.2f" % (turns(v), max(v)))
sys.exit(bad > 0)
