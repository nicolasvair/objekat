#!/usr/bin/env python3
"""Ce que coûte un geste sur un objet parmi N pendant la lecture (L3-5), sur la carte simulée.

    mesure_lecture.py APP [N=2501] [GESTES=60] [BLOC=64]
"""
import json, math, os, shutil, statistics, sys, time, uuid, wave

OUTILS = os.path.dirname(os.path.dirname(os.path.abspath(__file__))); sys.path.insert(0, OUTILS)
import app_launch
from objekat_cli import ObjekatClient

app = sys.argv[1]; n, gestes, bloc = [int(x) for x in sys.argv[2:5]] + [2501, 60, 64][len(sys.argv[2:5]):]
d = app_launch.temp_dir("objml"); ident = lambda: str(uuid.uuid4()).upper()
sons = []
for k in range(20):
    sons.append(os.path.join(d, "s%d.wav" % k))
    with wave.open(sons[-1], "wb") as w:
        w.setnchannels(2); w.setsampwidth(2); w.setframerate(48000)
        w.writeframes(b"".join(int(6000 * math.sin(i * (k + 5) / 200)).to_bytes(2, "little", signed=True) * 2 for i in range(96000)))
items = [{"id": ident(), "startTime": (i // 20) * 1.0, "duration": 1.5, "lane": i % 20, "volume": -20, "pan": 0,
          "kind": {"type": "clip", "filePath": sons[i % 20], "sourceOffset": 0, "fileDuration": 2, "speedRatio": 1}} for i in range(n)]
projet = os.path.join(d, "p.objekat.json")
with open(projet, "w") as f: json.dump({"version": 62, "bpm": 120, "stems": [{"id": ident(), "name": "Main", "colorIndex": 0, "format": "stereo"}], "items": items}, f)
adresse = os.path.join(d, "a" + app_launch.ADDRESS_EXT)
p = app_launch.launch(app, "--language=en", "--virtual-audio=bs:%d" % bloc, "--socket=" + adresse, env=app_launch.home_env(d))
try:
    while not os.path.exists(adresse): time.sleep(.02)
    c = ObjekatClient(adresse, timeout=60); c.connect()
    c.send("project.open", {"path": projet}); t = time.perf_counter(); c.send("wait_idle", {"timeout_ms": 30000})
    print("premier son prêt après l'ouverture : %.1f ms" % (1000 * (time.perf_counter() - t)))
    c.send("transport.play", {"seconds": 2}); time.sleep(1)
    lire = lambda: c.send("perf.audio_probe", {"action": "stats"})
    avant = lire(); vide, geste, pret, prepare = [], [], [], []
    for k in range(gestes):
        t0 = time.perf_counter(); c.send("transport.state"); t1 = time.perf_counter()
        c.send("object.set_gain", {"ids": [items[40 + k % 20]["id"]], "db": -20 - k % 7 - 1}); t2 = time.perf_counter()
        c.send("wait_idle", {"timeout_ms": 10000}); t3 = time.perf_counter()
        vide.append(t1 - t0); geste.append(t2 - t1); pret.append(t3 - t2); prepare.append(lire()["prepare_ms"] / 1000); time.sleep(.1)
    apres = lire(); dire = lambda nom, v: print("%-34s médiane %.2f ms, pire %.2f" % (nom, 1000 * statistics.median(v), 1000 * max(v)))
    dire("question simple, aller-retour", vide); dire("le geste, aller-retour", geste); dire("le nouveau son, préparé", prepare); dire("puis, jusqu'à ce qu'il s'entende", pret)
    print("blocs en retard %d, manqués %d, raccords %d" % tuple(apres[k] - avant[k] for k in ("late_callbacks", "missed", "edits")))
    print(json.dumps({k: apres[k] for k in ("serve_ms", "worst_serve_ms", "preroll", "session_block", "block")}))
finally:
    app_launch.stop(p); shutil.rmtree(d, ignore_errors=True)
