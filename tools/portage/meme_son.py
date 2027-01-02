#!/usr/bin/env python3
"""Le même projet rendu par les deux apps, comparé échantillon par échantillon (docs/portage/lot-3.md, point 5).

    meme_son.py APP_SWIFT APP_RUST [CAS ...]        (variables : TIRAGES, le nombre de projets au hasard ; PART=k/n, une part sur n)

Sur Mac. Ni fenêtre, ni carte ; dossier d'utilisateur jetable. L'app Rust compose chaque projet par l'API, puis les deux l'ouvrent et l'exportent
en WAV 24 bits sans tramage (son bruit est tiré au hasard). Sans plugin : ils arrivent au lot 4. Demande numpy.
"""
import json, os, random, shutil, subprocess, sys, wave
import numpy as np
from aller_retour import App

TIRAGES = int(os.environ.get("TIRAGES", 20)); SR = 48000
PART, PARTS = map(int, os.environ.get("PART", "0/1").split("/"))
SONS = {"a": (2, 44100, 2), "b": (1, 48000, 3), "c": (2, 48000, 2), "d": (2, 96000, 3)}      # canaux, fréquence, octets


def sons(ou):
    for n, (nom, (canaux, sr, octets)) in enumerate(SONS.items()):
        r = np.random.default_rng(n); t = np.arange(6 * sr) / sr
        x = np.stack([.03 * np.sin(2 * np.pi * (220 + 90 * n + 7 * c) * t * (1 + .2 * t)) + .01 * r.standard_normal(t.size) for c in range(canaux)], 1)
        q = np.round(np.clip(x, -1, .999) * (1 << 8 * octets - 1)).astype("<i4")
        with wave.open("%s/%s.wav" % (ou, nom), "wb") as w:
            w.setparams((canaux, octets, sr, 0, "NONE", "")); w.writeframes(q.reshape(-1, 1).view("u1").reshape(-1, 4)[:, :octets].tobytes())
    subprocess.run(["afconvert", "-f", "AIFF", "-d", "BEI16", ou + "/a.wav", ou + "/a.aiff"], check=True)
    subprocess.run(["afconvert", "-f", "flac", "-d", "flac", ou + "/c.wav", ou + "/c.flac"], check=True)


class Projet:
    """Le projet en cours dans l'app Rust. Une commande refusée est une faute du cas, sauf dans un tirage."""
    def __init__(self, app, ou, souple=False): self.app, self.ou, self.souple, self.rang = app, ou, souple, 0; app.ask("project.new")

    def __call__(self, cmd, **p):
        r = self.app.ask(cmd, **p)
        if "error" in r and not self.souple: raise SystemExit("%s %s : %s" % (cmd, p, r["error"]))
        return r

    def son(self, nom="a.wav", start=0, lane=None, **p):
        self.rang += 1
        r = self("object.add", path="%s/%s" % (self.ou, nom), start=start, lane=self.rang if lane is None else lane, **p); return r.get("id") or r["ids"][0]

    def points(self, i, param, *points): self("automation.set_points", id=i, param=param, points=[dict(t=t, v=v, c=c) for t, v, c in points])
    def aux(self, start=0, end=9): self.rang += 1; return self("aux.create", start=start, end=end, lane=self.rang)["id"]
    def envoi(self, i, aux, db=-3, **p): self("send.create", id=i, aux=aux, **p); self("send.set_level", id=i, aux=aux, db=db)
    def boucle(self, i, a, b): self("object.set_loop", id=i, enabled=True); self("object.set_loop_range", id=i, start=a, end=b)
    def groupe(self, *ids): r = self("group.create", ids=list(ids)); return r.get("id") or r["ids"][0]


def nu(p): p.son()
def mono(p): p.son("b.wav")
def frequences(p): p.son("a.wav"); p.son("b.wav", 1); p.son("c.wav", .333); p.son("d.wav", 2)
def formats(p): p.son("a.aiff"); p.son("c.flac", .5)
def rogner(p): i = p.son("c.wav"); p("object.trim", id=i, start=1.2345, duration=2.1); j = p.son(); p("object.set_source_offset", id=j, offset=.777)
def avant_zero(p): i = p.son("c.wav", 2); p("object.move", id=i, start=-1.3); p.son("b.wav", -2.00001)
def gain_pan(p):
    for k, (db, pan) in enumerate([(-6, -.5), (4, 1), (0, -1), (-60, .2), (-13.7, .01)]): i = p.son(start=k * .5); p("object.set_gain", db=db, ids=[i]); p("object.set_pan", pan=pan, ids=[i])
def canaux(p):
    for k, m in enumerate(("l", "r", "c")): i = p.son(start=k); p("object.set_channel_mode", id=i, mode=m)
def envers(p): i = p.son("c.wav"); p("object.trim", id=i, start=.5, duration=3); p("object.set_reversed", id=i, reversed=True); j = p.son("a.wav", 2); p("object.set_reversed", id=j, reversed=True)
def vitesse(p):
    for k, v in enumerate((.5, 2, 1.0594630943592953, 1.37, .0625, 7)): i = p.son(start=k); p("object.set_speed", id=i, ratio=v); k % 2 and p("object.set_reversed", id=i, reversed=True)
def fondus(p):
    for k, f in enumerate(("linear", "convex", "concave", "sCurve", "sCurveInverse")):
        i = p.son(start=k); p("object.set_fade", id=i, **{"in": 1.3, "out": 2.1}); p("object.set_fade_curve", id=i, out=f, out_bend=.7, in_bend=.3, **{"in": f})
def croiser(p): p.son("c.wav", 0, 1); p.son("a.wav", 4, 1)
def couper(p): i = p.son("c.wav"); p("object.split_at", seconds=2.5, ids=[i])
def courbes(p):
    i = p.son(); p.points(i, "volume", (0, -20, .4), (1, 3, -.6), (1, -6, 0), (4, 0, 0)); j = p.son("c.wav"); p.points(j, "pan", (0, -1, 0), (2, 1, .5), (5, 0, 0)); p("object.set_gain", db=-3, ids=[j])
def courbe_de_vitesse(p):
    i = p.son("c.wav"); p.points(i, "speed", (0, 1, .5), (1.5, 2, 0), (1.5, .7, -.5), (3, 1.1, 0)); j = p.son("a.wav", 1); p("object.set_reversed", id=j, reversed=True); p.points(j, "speed", (0, .8, 0), (2, 1.6, 0))
def boucle(p):
    i = p.son("c.wav"); p.boucle(i, .5, 1.7); p("object.set_duration", id=i, duration=7.3)
    j = p.son("a.wav", .25); p("object.set_speed", id=j, ratio=1.3); p.boucle(j, .6, 1.1); p("object.set_duration", id=j, duration=5)
def groupe(p):
    a, b = p.son(), p.son("b.wav", 1.5); p("object.set_gain", db=-4, ids=[a]); g = p.groupe(a, b); p("object.set_gain", db=-2, ids=[g]); p("object.set_pan", pan=.4, ids=[g]); p("object.set_fade", id=g, **{"in": .5, "out": 1})
    p.points(g, "volume", (0, 0, 0), (3, -12, .3)); h = p.groupe(g, p.son("c.wav", 3)); p("object.trim", id=h, start=.7, duration=5)
def groupe_boucle(p):
    g = p.groupe(p.son("c.wav"), p.son("b.wav", 1)); p.boucle(g, .4, 2.2); p("object.set_duration", id=g, duration=8); p.groupe(g, p.son("a.wav", 2))
def envois(p):
    x, y = p.aux(), p.aux(1, 5); a, b, c = p.son(), p.son("b.wav", 1), p.son("c.wav", 2); p("object.set_gain", db=-8, ids=[a]); p("object.set_pan", pan=-.6, ids=[a])
    p.envoi(a, x); p.envoi(a, y, 2, follows_mix=False); p.envoi(b, x, -9, position="input"); p.envoi(c, y); p.envoi(x, y, -6); p("object.set_gain", db=-5, ids=[x]); p("object.set_fade", id=y, **{"in": .6, "out": .9})
    p.points(c, "send:" + y, (0, -30, 0), (2, 0, .4))
def envoi_de_groupe(p):
    x = p.aux(); a = p.son(); g = p.groupe(a, p.son("b.wav", 1)); p("object.set_gain", db=-5, ids=[g]); p("object.trim", id=g, start=.3, duration=4); p.envoi(a, x); p.envoi(g, x, -7)
def stems(p):
    s = p("stem.add", name="Un")["id"]; t = p("stem.add", name="Deux", format="mono")["id"]; a, b, c = p.son(), p.son("b.wav", 1), p.son("c.wav", 2)
    p("stem.assign", stem=s, ids=[a]); p("stem.assign", stem=t, ids=[c]);
def muets(p):
    s = p("stem.add", name="Un")["id"]; a, b, c = p.son(), p.son("b.wav", 1), p.son("c.wav", 2); g = p.groupe(p.son("d.wav", 1), p.son("a.aiff", 3)); x = p.aux(); p.envoi(a, x); p("object.set_mute", ids=[a, g]); p("stem.assign", stem=s, ids=[b]); p("stem.mute", id=s)
def aux_infini(p): x = p.aux(1, 2); a = p.son("a.wav", -1); p.envoi(a, x, -2); p("object.set_infinite", id=x, on=True); g = p.groupe(p.son("c.wav", 2)); p("object.set_infinite", id=g, on=True)
def tempo(p):
    p("project.set_tempo_map", points=[dict(at=0, bpm=90), dict(at=4, bpm=150)]); g = p.groupe(p.son("c.wav"), p.son("b.wav", 1)); p("group.set_own_tempo", id=g, on=True); p.boucle(g, 0, 1.9)


CAS = [nu, mono, frequences, formats, rogner, avant_zero, gain_pan, canaux, envers, vitesse, fondus, croiser, couper, courbes, courbe_de_vitesse, boucle, groupe, groupe_boucle, envois, envoi_de_groupe, stems, muets, aux_infini, tempo]


def tirage(p, graine):
    """Un projet au hasard : des sons, puis des gestes qui peuvent être refusés."""
    r = random.Random(graine); u = lambda a, b: round(r.uniform(a, b), 4)
    tous = [p.son(r.choice(["a.wav", "b.wav", "c.wav", "d.wav", "a.aiff", "c.flac"]), u(-1, 6), r.randint(0, 5)) for _ in range(r.randint(3, 8))]; auxs = [p.aux(u(0, 2), u(4, 9)) for _ in range(r.randint(0, 2))]
    les_stems = [p("stem.add", name="S%d" % k, format=r.choice(["mono", "stereo"]))["id"] for k in range(r.randint(0, 2))]
    for _ in range(r.randint(12, 40)):
        i = r.choice(tous + auxs); forme = lambda: r.choice(["linear", "convex", "concave", "sCurve", "sCurveInverse"])
        def courbe(param, a, b, dur=6): t = sorted(u(-1, dur) for _ in range(r.randint(1, 5))); p.points(i, param, *((x, u(a, b), u(-1, 1)) for x in t))
        def grouper(): g = p("group.create", ids=r.sample(tous, r.randint(1, 3))).get("id"); g and tous.append(g)
        def dupliquer(): tous.extend(p("object.duplicate", ids=[i]).get("ids", []))
        r.choice([lambda: p("object.set_gain", db=u(-30, 6), ids=[i]), lambda: p("object.set_pan", pan=u(-1, 1), ids=[i]), lambda: p("object.trim", id=i, start=u(-1, 5), duration=u(.1, 6)), lambda: p("object.set_reversed", id=i), lambda: p("object.move", id=i, start=u(-2, 6)),
            lambda: p("object.set_speed", id=i, ratio=r.choice([.5, 2, u(.3, 3)])), lambda: p("object.set_fade", id=i, **{"in": u(0, 2), "out": u(0, 2)}), lambda: p("object.set_fade_curve", id=i, out=forme(), out_bend=u(0, 1), in_bend=u(0, 1), **{"in": forme()}), lambda: p("object.split_at", seconds=u(0, 7), ids=[i]),
            lambda: p("object.set_source_offset", id=i, offset=u(0, 3)), lambda: p("object.set_loop_range", id=i, start=u(0, 1), end=u(1, 3)), lambda: p("object.set_loop", id=i), lambda: p("object.set_duration", id=i, duration=u(1, 9)), lambda: p("object.set_channel_mode", id=i, mode=r.choice("lrc")),
            lambda: r.random() < .4 and p("object.set_mute", ids=[i]), lambda: courbe("volume", -40, 6), lambda: courbe("pan", -1, 1), lambda: courbe("speed", .4, 2.5), grouper, grouper, dupliquer, lambda: r.random() < .3 and p("object.set_infinite", id=i),
            lambda: auxs and p.envoi(i, r.choice(auxs), u(-20, 3), position=r.choice(["input", "chain", "end"]), follows_mix=r.random() < .6), lambda: auxs and p.envoi(i, r.choice(auxs), u(-20, 3)), lambda: auxs and courbe("send:" + r.choice(auxs), -40, 6),
            lambda: les_stems and p("stem.assign", stem=r.choice(les_stems), ids=[i])])()


def lire(f):
    with wave.open(f) as w:
        assert w.getsampwidth() == 3 and w.getnchannels() == 2, f
        b = np.frombuffer(w.readframes(w.getnframes()), "u1").reshape(-1, 3)
    return (b[:, 0].astype("i4") | b[:, 1].astype("i4") << 8 | b[:, 2].view("i1").astype("i4") << 16).reshape(-1, 2)


def rendre(app, projet, vers, **p):
    r = app.ask("project.open", path=projet, repair_plugin_ids=False)
    if "error" not in r: app.ask("wait_idle", timeout_ms=20000); r = app.ask("export.run", path=vers, format="wav", sample_rate=SR, bit_depth=24, dithering=False, **p)
    if "error" not in r: r = app.ask("job.wait", id=r["job_id"])
    if "error" in r or r["result"]["phase"] != "finished": return "%s : %s" % (app.name, r.get("error") or r["result"])
    return lire(vers)


def main():
    swift, rust = App(sys.argv[1], "Swift"), App(sys.argv[2], "Rust"); choix = sys.argv[3:]; mauvais = 0; ou = rust.home + "/essai"; os.makedirs(ou); sons(ou)
    cas = [(c.__name__, c) for c in CAS] + [("hasard %d" % n, None) for n in range(TIRAGES)]
    try:
        for n, (nom, fait) in enumerate(cas):
            if n % PARTS != PART or (choix and nom not in choix): continue
            p = Projet(rust, ou, souple=fait is None); fait(p) if fait else tirage(p, int(nom.split()[1]))
            f = "%s/p%d/p%d.objekat" % (ou, n, n); os.makedirs(os.path.dirname(f)); ecrit = rust.ask("project.save_as", path=f)
            if "error" in ecrit: raise SystemExit(ecrit["error"])
            f = ecrit.get("path", f); dit, vu = [], []
            for quoi, span in (("entier", {}), ("passage", dict(start=1.234, end=3.9))):
                x, y = (rendre(app, f, "%s/%s-%s.wav" % (os.path.dirname(f), app.name, quoi), **span) for app in (swift, rust))
                if isinstance(x, str) or isinstance(y, str):
                    if not (isinstance(x, str) and isinstance(y, str)): dit.append("%s : %s" % (quoi, x if isinstance(x, str) else y))
                    vu.append("refusé"); continue
                vu.append("%.0f dB" % (20 * np.log10(max(np.abs(x).max(initial=0), .1) / (1 << 23))))
                if len(x) != len(y): dit.append("%s : %d images contre %d" % (quoi, len(x), len(y)))
                m = min(len(x), len(y)); e = np.abs(x[:m].astype("i8") - y[:m]).max(1, initial=0)
                if e.any(): dit.append("%s : écart de %d / 2^23 au plus, %d images, à partir de %.4f s (niveau %d contre %d)" % (quoi, e.max(), (e > 0).sum(), np.flatnonzero(e)[0] / SR, np.abs(x).max(), np.abs(y).max()))
                elif not x.any(): dit.append("%s : silence des deux côtés" % quoi) if fait and quoi == "entier" else None
            mauvais += bool(dit); print("%-20s %-16s %s" % (nom, ", ".join(vu), "pareil" if not dit else " | ".join(dit)), flush=True)
            if dit and os.environ.get("GARDER"): shutil.copytree(os.path.dirname(f), "%s/%s" % (os.environ["GARDER"], nom.replace(" ", "_")), dirs_exist_ok=True)
    finally: swift.stop(); rust.stop()
    print("TOUT PAREIL" if not mauvais else "%d cas diffèrent" % mauvais); sys.exit(bool(mauvais))


if __name__ == "__main__": main()
