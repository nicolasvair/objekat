#!/usr/bin/env python3
"""P-16 : ce que coûte l'app. Même mesure pour l'app Swift et pour l'app Rust.

    mesure_app.py EXECUTABLE_OU_APP --work DIR [--fenetre] [--tours 2] [--secondes 6] [--json FICHIER] [--vide | --sans-lecture] [--plafonds]

Deux projets : vide, et 2 501 objets synthétiques (60 WAV, 36 lignes, sans plugin). Pour chacun, une instance neuve par tour :
temps jusqu'à la première réponse de l'API, temps d'ouverture du projet, puis mémoire et processeur au repos et en lecture.
Carte simulée (`--virtual-audio`) : aucun son, la vraie carte n'est pas ouverte. Sans `--fenetre`, rien n'est dessiné.
`--sans-lecture` : ouvre les projets sans les jouer, pour une app qui n'a pas encore de moteur ; `--vide` : sans en ouvrir non plus. `--plafonds` : sort en erreur si la taille ou le
processeur au repos dépasse son plafond (docs/portage/lot-0.md, point 5) ; les autres, qui dépendent de la machine, sont seulement comparés.
Mémoire = empreinte (`phys_footprint`, celle du Moniteur d'activité) sur Mac, mémoire résidente ailleurs. 100 % = un cœur.
"""
import argparse, ctypes, json, math, os, platform, random, shutil, statistics, struct, subprocess, sys, tempfile, time, wave

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
from objekat_cli import ObjekatClient

MAC = sys.platform == "darwin"


def usage(pid):
    """(mémoire en Mo, secondes de processeur consommées depuis le lancement)."""
    if MAC:
        buf = (ctypes.c_uint64 * 40)()                    # rusage_info_v2 : uuid (2 mots), user, system, … phys_footprint
        if ctypes.CDLL(None).proc_pid_rusage(pid, 2, ctypes.byref(buf)) != 0:
            raise RuntimeError("proc_pid_rusage a refusé")
        tb = (ctypes.c_uint32 * 2)()
        ctypes.CDLL(None).mach_timebase_info(ctypes.byref(tb))
        return buf[9] / 1e6, (buf[2] + buf[3]) * tb[0] / tb[1] / 1e9
    with open("/proc/%d/stat" % pid) as f:
        s = f.read().rsplit(")", 1)[1].split()
    return int(s[21]) * os.sysconf("SC_PAGE_SIZE") / 1e6, (int(s[11]) + int(s[12])) / os.sysconf("SC_CLK_TCK")


def write_project(folder, objects=2500, files=60, lanes=36):
    """Un projet au format 60, toujours le même. Repris de `generate.rs` (branche proto/rust-ui)."""
    path = os.path.join(folder, "projet.objekat.json")
    if os.path.exists(path):
        return path
    r = random.Random(0xBECA7)
    try: import numpy as np; rng = np.random.default_rng(0xBECA7)
    except ImportError: np = None                         # des silences de même durée : sans moteur, personne ne les lit
    os.makedirs(folder + "/samples", exist_ok=True)
    sounds, made = [], [0]
    for i in range(files):
        n = int(r.uniform(1.5, 14) * 44100)
        pitch = r.uniform(60, 500); pcm = bytes(4 * n)
        if np:
            t = np.arange(n) / 44100; tone, noise = np.sin(t * pitch * 2 * math.pi), rng.uniform(-1, 1, n)
            s = [tone * np.exp(-t * 1.5), noise * np.exp(-((t * 6) % 1) * 9), tone * (.4 + .3 * np.sin(t * 2.3))][i % 3] * .1
            pcm = (np.stack([s, s * .8], 1) * 32767).astype("<i2").tobytes()
        name = "samples/son %02d.wav" % (i + 1)
        with wave.open(os.path.join(folder, name), "wb") as w:
            w.setnchannels(2); w.setsampwidth(2); w.setframerate(44100); w.writeframes(pcm)
        sounds.append((name, n / 44100))
    stems = ["00000000-0000-4000-A000-%012X" % i for i in range(6)]

    def obj(start, dur, lane, kind, **more):
        made[0] += 1
        return dict({"id": "00000000-0000-4000-8000-%012X" % made[0], "startTime": start, "duration": dur, "lane": lane,
                     "volume": -r.randrange(9), "pan": 0, "fadeIn": r.choice([0, dur * .1]), "fadeOut": r.choice([0, dur * .2]),
                     "isMuted": r.random() < .04, "stemID": r.choice(stems), "plugins": [], "kind": kind}, **more)

    def any_(start, lane, depth):
        x = r.random()
        if depth < 3 and x < .10:
            kids, end = [], start
            for l in range(2 + r.randrange(3)):
                t = start + r.uniform(0, 2)
                for _ in range(1 + r.randrange(3)):
                    o, d = any_(t, l, depth + 1)
                    kids.append(o); t += d + r.uniform(.1, 2); end = max(end, t)
            return obj(start, end - start, lane, {"type": "group", "children": kids, "isExpanded": False}), end - start
        if x < .13:
            d = r.uniform(4, 12)
            return obj(start, d, lane, {"type": "aux"}, label="Réverbe"), d
        name, length = r.choice(sounds)
        speed, offset = (r.choice([.5, 1.5, 2.0]) if r.random() < .15 else 1.0), r.uniform(0, length * .3)
        d = (length - offset) / speed * r.uniform(.4, 1)
        return obj(start, d, lane, {"type": "clip", "filePath": name, "sourceOffset": offset, "fileDuration": length,
                                    "speedRatio": speed, "isReversed": False}), d

    ends, items = [r.uniform(0, 3) for _ in range(lanes)], []
    while made[0] < objects:
        lane = ends.index(min(ends))
        o, d = any_(ends[lane], lane, 0)
        items.append(o); ends[lane] += d + r.uniform(0, 3)
    doc = {"_readme": ["Projet synthétique, mesure P-16."], "version": 60, "tempo": 120, "timeSigNumerator": 4, "timeSigDenominator": 4,
           "gridMode": "Time", "snapEnabled": True, "items": items,
           "stems": [{"id": s, "name": n, "colorIndex": i, "format": "stereo", "plugins": [], "routeToMain": True, "muted": False}
                     for i, (s, n) in enumerate(zip(stems, ["Main", "Voix", "Matières", "Graves", "Rythme", "Espaces"]))]}
    with open(path, "w") as f:
        json.dump(doc, f, ensure_ascii=False)
    return path


def sample(pid, seconds):
    m0, c0 = usage(pid); t0 = time.monotonic(); peak = m0
    while time.monotonic() - t0 < seconds:
        time.sleep(.5); peak = max(peak, usage(pid)[0])
    m1, c1 = usage(pid)
    return m1, peak, 100 * (c1 - c0) / (time.monotonic() - t0)


def one_run(exe, project, seconds, window, log, play=True):
    sock = os.path.join("/tmp" if MAC else tempfile.gettempdir(), "obm%d.sock" % os.getpid())
    args = [exe, *([] if window else ["--headless"]), "--api", "--no-recent", "--virtual-audio", "--language=en", "--socket=" + sock]
    t0 = time.monotonic(); out = {}
    p = subprocess.Popen(args, stdout=log, stderr=subprocess.STDOUT)
    try:
        while True:
            if p.poll() is not None: raise RuntimeError("l'app s'est arrêtée (code %s)" % p.returncode)
            if time.monotonic() - t0 > 120: raise RuntimeError("pas de réponse en 120 s")
            try: c = ObjekatClient(sock, timeout=300).connect(); break
            except OSError: time.sleep(.01)
        info = c.send("app.info"); out["lancement_s"] = time.monotonic() - t0
        assert info.get("records_recent_projects") is False, info
        if project:
            t = time.monotonic(); c.send("project.open", {"path": project}); out["ouverture_s"] = time.monotonic() - t
            c.send("wait_idle", {"timeout_ms": 60000, "settle_ms": 500})
            if play: out["census"] = c.send("perf.census")
        time.sleep(3)                                     # laisser retomber ce qui suit l'ouverture
        out["repos_mo"], _, out["repos_cpu"] = sample(p.pid, seconds)
        if not play: c.close(); return out
        c.send("transport.seek", {"seconds": 10}); c.send("transport.play"); time.sleep(2)
        a = c.send("transport.state")
        out["lecture_mo"], out["lecture_pic_mo"], out["lecture_cpu"] = sample(p.pid, seconds)
        b = c.send("transport.state"); out["transport"] = [a, b]; out["xruns"] = c.send("perf.xruns")
        c.send("transport.stop"); c.close()
    finally:
        p.terminate()
        try: p.wait(15)
        except subprocess.TimeoutExpired: p.kill(); p.wait()
        if os.path.exists(sock): os.remove(sock)
    return out


def main():
    a = argparse.ArgumentParser(); a.add_argument("app"); a.add_argument("--work", required=True); a.add_argument("--fenetre", action="store_true")
    a.add_argument("--tours", type=int, default=2); a.add_argument("--secondes", type=float, default=6); a.add_argument("--json")
    a.add_argument("--vide", action="store_true"); a.add_argument("--sans-lecture", action="store_true"); a.add_argument("--plafonds", action="store_true")
    o = a.parse_args(); bundle = os.path.abspath(o.app)
    exe = bundle + "/Contents/MacOS/objekat" if os.path.isdir(bundle) else bundle
    size = sum(os.lstat(os.path.join(d, f)).st_size for d, _, fs in os.walk(bundle) for f in fs) if os.path.isdir(bundle) else os.path.getsize(exe)
    os.makedirs(o.work, exist_ok=True)
    big = None if o.vide else write_project(os.path.join(os.path.abspath(o.work), "gros"))
    res = {"machine": platform.platform(), "fenetre": o.fenetre, "taille_mo": size / 1e6, "executable_mo": os.path.getsize(exe) / 1e6}
    print("app %.0f Mo, dont exécutable %.0f Mo" % (res["taille_mo"], res["executable_mo"]))
    with open(os.path.join(o.work, "app.log"), "w") as log:
        for name, project in (("vide", None), ("2501 objets", big))[:1 if o.vide else 2]:
            runs = []
            for k in range(o.tours):
                runs.append(one_run(exe, project, o.secondes, o.fenetre, log, not (o.vide or o.sans_lecture)))
                print("  %s, tour %d : %s" % (name, k + 1, "  ".join("%s %.2f" % (q, v) for q, v in runs[-1].items() if isinstance(v, float))), flush=True)
            keys = [q for q, v in runs[0].items() if isinstance(v, float)]
            res[name] = {"mediane": {q: statistics.median(r[q] for r in runs) for q in keys}, "tours": runs}
            print("%-12s %s" % (name, "  ".join("%s %.2f" % kv for kv in res[name]["mediane"].items())), flush=True)
    if o.json:
        with open(o.json, "w") as f: json.dump(res, f, ensure_ascii=False, indent=1)
    if o.plafonds:
        vide, over = res["vide"]["mediane"], 0
        for name, value, limit, hard in (("taille, Mo", res["taille_mo"], 80, True), ("processeur au repos, %", vide["repos_cpu"], 1, True),
                                         ("lancement, s", vide["lancement_s"], .5, False), ("mémoire au repos, Mo", vide["repos_mo"], 30, False)):
            over += hard and value > limit
            print("%-24s %8.2f  plafond %-4s %s" % (name, value, limit, ("ok" if value <= limit else "DÉPASSÉ") + ("" if hard else " (indicatif)")))
        for name, key, limit in (("ouverture de 2501 objets, s", "ouverture_s", .2), ("mémoire au repos, 2501, Mo", "repos_mo", 150)) if big else ():
            value = res["2501 objets"]["mediane"][key]
            print("%-28s %8.2f  plafond %-4s %s (indicatif)" % (name, value, limit, "ok" if value <= limit else "DÉPASSÉ"))
        sys.exit(1 if over else 0)


if __name__ == "__main__":
    main()
