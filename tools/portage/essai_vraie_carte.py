#!/usr/bin/env python3
"""L'app Rust sur la VRAIE carte du Mac : ouvrir, jouer un son très faible, changer de bloc, de fréquence et de carte, rendre la main.

    tools/audio_state_guard.py run -- python3 tools/portage/essai_vraie_carte.py rust/target/release/objekat
"""
import json, math, os, struct, subprocess, sys, tempfile, time, wave
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
from objekat_cli import ObjekatClient
if os.environ.get("OBJ_SKIP_REAL_CARD") == "1": print("sauté : vraie carte"); sys.exit(0)
if not os.environ.get("OBJEKAT_AUDIO_GUARD"): print("à lancer sous tools/audio_state_guard.py run --"); sys.exit(2)
rate = 0


def dire(quoi, bon, detail=""):
    global rate; rate += not bon; print(("ok    " if bon else "RATÉ  ") + quoi + "  " + str(detail), flush=True)


d = tempfile.mkdtemp(); son = d + "/la.wav"
with wave.open(son, "wb") as w:
    w.setparams((1, 2, 48000, 0, "NONE", "")); w.writeframes(b"".join(struct.pack("<h", int(30 * math.sin(i * 0.0576))) for i in range(48000 * 60)))
sock = "/tmp/obvraie%d.sock" % os.getpid(); t0 = time.time()
p = subprocess.Popen([sys.argv[1], "--headless", "--api", "--no-recent", "--language=en", "--socket=" + sock])
while not os.path.exists(sock) and time.time() - t0 < 30: time.sleep(0.005)
try:
    with ObjekatClient(sock) as c:
        s = c.send("audio.status"); dire("lancée en %.0f ms" % ((time.time() - t0) * 1000), s["device"] is not None, s["text"]); print(json.dumps(s["live"]))
        o = c.send("audio.devices"); print(json.dumps(o, ensure_ascii=False))
        c.send("project.new"); c.send("object.add", {"path": son, "lane": 0, "start": 0}); c.send("wait_idle"); c.send("transport.play"); time.sleep(1)
        def avance(quoi):
            time.sleep(0.7)   # une carte qui vient de changer de fréquence met un moment à repartir
            a = c.send("transport.state")["position"]; t = time.time(); time.sleep(2); b = c.send("transport.state"); r = (b["position"] - a) / (time.time() - t)
            dire(quoi + " : joue à l'heure", b["playing"] and 0.95 < r < 1.05, "%.3f  %s" % (r, c.send("audio.status")["text"]))
        avance("au lancement")
        avant = (s["device"], s["sample_rate"], s["buffer_size"])
        for b in [b for b in (64, 256, 1024) if b in o["buffer_sizes"] and b != avant[2]]:
            r = c.send("audio.set_buffer_size", {"frames": b}); dire("bloc %d" % b, r["buffer_size"] == b, r["text"]); avance("  ensuite")
        for f in [f for f in (44100, 48000) if f in o["sample_rates"] and f != avant[1]][:1] + [avant[1]]:
            r = c.send("audio.set_sample_rate", {"hz": f}); dire("fréquence %g" % f, r["sample_rate"] == f, r["text"]); avance("  ensuite")
        for n in [n for n in o["outputs"] if n != avant[0]] + [avant[0]]:
            try: r = c.send("audio.set_device", {"name": n}); dire("carte suivante", r["device"] == n, r["text"]); avance("  ensuite")
            except Exception as e: print("refus : %s" % e)
        c.send("transport.stop"); time.sleep(1); u = lambda: float(subprocess.run(["ps", "-o", "%cpu=", "-p", str(p.pid)], capture_output=True, text=True).stdout.replace(",", "."))
        time.sleep(4); print("au repos : %.1f %% d'un cœur" % u())
finally:
    t = time.time(); p.terminate(); p.wait(15); dire("rendue en %.0f ms" % ((time.time() - t) * 1000), p.returncode in (0, -15), p.returncode)
sys.exit(1 if rate else 0)
