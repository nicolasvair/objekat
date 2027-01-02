#!/usr/bin/env python3
"""Un disque éjecté, arraché, revenu : les deux apps font pareil (M-PRJ-13). Mac seulement : une image disque jetable.

    python3 tools/portage/essai_disque.py EXÉCUTABLE

Ce que `scenario_volume_eject.py` et `scenario_volume_return.py` vérifient, sans plugin, consolidé ni vidéo.
"""
import array, math, os, shutil, subprocess, sys, tempfile, time, wave

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
from objekat_cli import ObjekatClient
from volume_image import Image

RATES = []


def dire(quoi, bon, detail=""):
    print(("ok    " if bon else "ROUGE ") + quoi + ("" if bon else "  " + str(detail)), flush=True)
    if not bon:
        RATES.append(quoi)


def attendre(f, secondes=12):
    fin = time.time() + secondes
    while not (r := f()) and time.time() < fin:
        time.sleep(0.1)
    return r


def sinus(chemin, secondes):
    un = array.array("h", [int(12000 * math.sin(2 * math.pi * 440 * i / 48000)) for i in range(48000)]).tobytes()
    with wave.open(chemin, "wb") as w:
        w.setnchannels(1), w.setsampwidth(2), w.setframerate(48000)
        for _ in range(secondes):
            w.writeframes(un)
    return chemin


class App:
    def __init__(self, binaire):
        self.prise = "/tmp/objk-disque-%d.sock" % os.getpid()
        args = ["--headless", "--api", "--no-recent", "--language=en", "--virtual-audio", "--socket=" + self.prise]
        self.p = subprocess.Popen([binaire] + args, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                                  env=dict(os.environ, OBJ_SKIP_REAL_CARD="1"))
        attendre(lambda: os.path.exists(self.prise), 60)
        self.c = ObjekatClient(self.prise).connect()

    def __call__(self, nom, **p):
        return self.c.send(nom, p)

    def fermer(self):
        self.p.terminate()
        try:
            self.p.wait(15)
        except subprocess.TimeoutExpired:
            self.p.kill()


def essayer(app, image, racine):
    vol = image.attach()
    court, long, lien = sinus(vol + "/court.wav", 4), sinus(vol + "/long.wav", 60), racine + "/lien.wav"
    os.symlink(court, lien)
    dedans = [court, long, lien]
    sons = [sinus(racine + "/ici.wav", 4)] + dedans
    app("app.set_dialog_policy", policy="assume_yes")
    app("project.new")
    ids = [app("object.add", path=s, lane=k, start=5.0 * k)["id"] for k, s in enumerate(sons)]
    projet = racine + "/p.objekat"
    app("project.save_as", path=projet)
    app("object.move", id=ids[0], start=0.5)
    app("wait_idle", timeout_ms=30000)
    sale, hauteur = app("app.info")["dirty"], app("perf.census")["undo_depth"]

    def etat():
        return app("debug.volume_eject_state", volume=vol)

    def fort(k):
        # le long fichier s'écoute là où il est seul
        a = [0.5, 5.0, 20.0, 15.0][k] + 1
        sortie = racine + "/e.wav"
        j = app("export.run", format="wav", sample_rate=48000, dithering=False, start=a, end=a + 1, path=sortie)["job_id"]
        app("job.wait", id=j, timeout_ms=60000)
        b = open(sortie, "rb").read()
        return max(b[-144000:][2::3], key=lambda o: min(o, 255 - o)) not in (0, 255)

    def entendus():
        return [fort(k) for k in range(4)]

    def absents():
        return sorted(o["id"] for o in app("object.list")["objects"] if o["missing"])

    def revenu():
        return attendre(lambda: not absents() and not etat()["released"] and not etat()["pending_restore"])

    partis = sorted(ids[1:])
    dire("tout sonne au départ", entendus() == [True] * 4, entendus())

    print("-- éjection au repos")
    dire("le disque part", image.detach() == 0, etat())
    e = etat()
    dire("ses objets sont lâchés", sorted(e["released"]) == partis, e)
    dire("la réponse le dit", (e["last_approval"] or {}).get("decision") == "released", e)
    dire("plus rien d'ouvert dessous", e["open_files"] == 0, e)
    dire("ses objets manquent", absents() == partis, absents())
    dire("le reste sonne encore", entendus() == [True, False, False, False], entendus())
    image.attach()
    dire("revenu, tout est repris", revenu(), etat())
    dire("et sonne", entendus() == [True] * 4, entendus())
    dire("ni geste ni modification", (app("app.info")["dirty"], app("perf.census")["undo_depth"]) == (sale, hauteur))

    print("-- en lecture")
    app("transport.seek", seconds=0.0)
    app("transport.play")
    dire("le disque part", image.detach() == 0, etat())
    dire("la lecture continue", app("transport.state")["playing"])
    image.attach()
    dire("revenu, il attend l'arrêt", attendre(lambda: etat()["pending_restore"]) and sorted(etat()["released"]) == partis, etat())
    app("transport.stop")
    dire("à l'arrêt, tout est repris", revenu(), etat())
    dire("et sonne", entendus() == [True] * 4, entendus())

    print("-- arraché pendant la lecture")
    app("transport.seek", seconds=12.0)
    app("transport.play")
    time.sleep(0.5)
    dire("arraché", image.detach(force=True) == 0)
    dire("l'app vit, ses objets sont lâchés", attendre(lambda: sorted(etat()["released"]) == partis), etat())
    app("transport.stop")
    image.attach()
    dire("revenu, tout est repris", revenu(), etat())
    dire("et sonne", entendus() == [True] * 4, entendus())

    print("-- refusé par un autre programme")
    autre = subprocess.Popen(["tail", "-f", court], stdout=subprocess.DEVNULL)
    time.sleep(0.5)
    dire("le disque reste", image.detach() != 0)
    dire("tout est repris", revenu(), etat())
    autre.terminate()
    autre.wait()
    dire("et sonne", entendus() == [True] * 4, entendus())

    print("-- pendant un export")
    j = app("export.run", format="wav", sample_rate=48000, dithering=False, start=0.0, end=3000.0, path=racine + "/l.wav")["job_id"]
    parti = image.detach()
    e = etat()["last_approval"]
    if e["decision"] == "released":
        print("      (l'export avait fini avant : rien d'essayé)")
    else:
        dire("refusé, et la raison le dit", parti != 0 and e["decision"] == "refused" and "export" in e["reason"].lower(), e)
    app("job.wait", id=j, timeout_ms=120000)
    if image.mounted():
        dire("après, le disque part", image.detach() == 0, etat())

    print("-- ouvert sans le disque")
    app("project.open", path=projet)
    dire("ses objets manquent", attendre(lambda: absents() == partis), absents())
    image.attach()
    dire("revenu, rien ne manque", revenu(), etat())
    dire("et sonne", attendre(lambda: entendus() == [True] * 4), entendus())


def main():
    racine = os.path.realpath(tempfile.mkdtemp(prefix="objk-disque-"))
    image = Image(racine, "OBJESSAI%d" % (os.getpid() % 10000), size="64m")
    app = App(sys.argv[1])
    try:
        essayer(app, image, racine)
    finally:
        app.fermer()
        image.throw_away()
        shutil.rmtree(racine, ignore_errors=True)
    print("%d rouge(s)" % len(RATES) if RATES else "TOUT BON")
    return bool(RATES)


if __name__ == "__main__":
    sys.exit(main())
