#!/usr/bin/env python3
"""Le même projet rendu par les deux apps, comparé échantillon par échantillon (docs/portage/lot-3.md, point 5).

    meme_son.py APP_SWIFT APP_RUST [CAS ...]        (variables : TIRAGES, le nombre de projets au hasard ; PART=k/n, une part sur n)

Sur Mac. Ni fenêtre, ni carte ; dossier d'utilisateur jetable. L'app Rust compose chaque projet par l'API, puis les deux l'ouvrent et l'exportent
en WAV 24 bits sans tramage (son bruit est tiré au hasard). Les plugins sont ceux d'Objekat et d'Apple, les notes et les courbes de plugin sont
écrites dans le fichier du projet : l'API ne sait pas encore tout poser (docs/portage/lot-4.md). Demande numpy.
"""
import json, os, random, shutil, subprocess, sys, uuid, wave
import numpy as np
from aller_retour import App

TIRAGES = int(os.environ.get("TIRAGES", 20)); SR = 48000
PART, PARTS = map(int, os.environ.get("PART", "0/1").split("/"))
SONS = {"a": (2, 44100, 2), "b": (1, 48000, 3), "c": (2, 48000, 2), "d": (2, 96000, 3)}      # canaux, fréquence, octets


def sons(ou, bruit=.01):
    for n, (nom, (canaux, sr, octets)) in enumerate(SONS.items()):
        r = np.random.default_rng(n); t = np.arange(6 * sr) / sr
        x = np.stack([.03 * np.sin(2 * np.pi * (220 + 90 * n + 7 * c) * t * (1 + .2 * t)) + bruit * r.standard_normal(t.size) for c in range(canaux)], 1)
        q = np.round(np.clip(x, -1, .999) * (1 << 8 * octets - 1)).astype("<i4")
        with wave.open("%s/%s.wav" % (ou, nom), "wb") as w:
            w.setparams((canaux, octets, sr, 0, "NONE", "")); w.writeframes(q.reshape(-1, 1).view("u1").reshape(-1, 4)[:, :octets].tobytes())
    subprocess.run(["afconvert", "-f", "AIFF", "-d", "BEI16", ou + "/a.wav", ou + "/a.aiff"], check=True)
    subprocess.run(["afconvert", "-f", "flac", "-d", "flac", ou + "/c.wav", ou + "/c.flac"], check=True)


class Projet:
    """Le projet en cours dans l'app Rust. Une commande refusée est une faute du cas, sauf dans un tirage."""
    def __init__(self, app, ou, souple=False): self.app, self.ou, self.souple, self.rang = app, ou, souple, 0; self.retouches = []; app.ask("project.new")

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
    def ecrire(self, f):
        """Ce que l'API ne pose pas encore, à même le fichier."""
        if not self.retouches: return
        d = json.load(open(f, encoding="utf-8")); objets = {}
        def voir(l):
            for o in l: objets[o["id"]] = o; voir(o["kind"].get("children", []))
        voir(d["items"])
        for g in self.retouches: g(d, objets)
        json.dump(d, open(f, "w", encoding="utf-8"))
    def poser(self, i, **champs): self.retouches.append(lambda d, o: o[i].update(champs))
    def chaine(self, i, *plugins, courbes=()):
        """`courbes` : (le plugin, le réglage, ses points)."""
        q = [dict(param=dict(type="plugin", pluginKey=x["id"], paramID=str(r)), points=[dict(t=t, v=v, c=c) for t, v, c in pts]) for x, r, pts in courbes]
        self.retouches.append(lambda d, o: (o[i].setdefault("plugins", []).extend(plugins), o[i].setdefault("automation", []).extend(q)))
    def stem(self, nom, *plugins): self.retouches.append(lambda d, o: [s["plugins"].extend(plugins) for s in d["stems"] if s["name"] == nom])
    def envoi_avec(self, i, *plugins): self.retouches.append(lambda d, o: o[i]["sends"][0].update(plugins=list(plugins)))
    def midi(self, debut, fin, *notes, instrument=None, **champs):
        """`notes` : (hauteur, début, longueur[, le reste])."""
        self.rang += 1; i = self("midi.create_clip", start=debut, end=fin, lane=self.rang)["id"]
        l = [dict(id=neuf(), pitch=h, startBeat=a, lengthBeats=b, velocity=60 + 7 * k % 60, **(plus[0] if plus else {})) for k, (h, a, b, *plus) in enumerate(notes)]
        def faire(d, o): o[i]["kind"]["notes"] = l; o[i].update(champs, **({"instruments": [instrument]} if instrument else {}))
        self.retouches.append(faire); return i
    def groupe(self, *ids): r = self("group.create", ids=list(ids)); return r.get("id") or r["ids"][0]


def neuf(): return str(uuid.uuid4()).upper()


def fx(quoi, etat=None, allume=True, **plus):
    """Un plugin du fichier : d'Objekat par son nom, d'Apple par son code. `etat` : les attributs d'un effet d'Objekat."""
    apple = "," in quoi; p = dict(id=neuf(), name=quoi, manufacturer="Apple" if apple else "Tracktion", identifier=("AudioUnit:%s/" % ("Synths" if quoi[:4] == "aumu" else "Effects") if apple else "") + quoi, formatName="AudioUnit" if apple else "TracktionInternal", isEnabled=allume, **plus)
    if etat is not None and not apple: p["stateXML"] = '<PLUGIN type="%s"%s/>' % (quoi, "".join(' %s="%s"' % x for x in etat.items()))
    return p
def voies(*v, **plus): return dict(id=neuf(), name="//", manufacturer="", identifier="", formatName="", isEnabled=True, rack=dict(voices=list(v), **plus))
def canal(mode): return dict(id=neuf(), name="Canal", manufacturer="OBJEKAT", identifier="objekat.channelpick", formatName="TracktionInternal", isEnabled=True, channelPick=dict(mode=mode))
EQ = dict(loFreq=200, loGain=9, midFreq1=1500, midGain1=-12, midQ1=1.3, hiFreq=6000, hiGain=5); SYNTHE = "aumu,dls ,appl"; PASSE_BAS, RETARD, LIMITEUR = "aufx,lpas,appl", "aufx,dely,appl", "aufx,lmtr,appl"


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


def effets(p):
    for k, (nom, etat) in enumerate([("4bandEq", EQ), ("reverb", dict(roomSize=.8, wet=.4)), ("compressor", dict(threshold=.1, ratio=.8)), ("chorus", {}), ("delay", dict(length=230, mix=.5)), ("phaser", {}), ("lowpass", dict(frequency=900)), ("lowpass", dict(frequency=3000, mode="highpass")), ("gainTester", dict(gainDb=-7)), ("clipTester", dict(ceilingDb=-36))]):
        p.chaine(p.son("a.wav" if k % 2 else "c.wav", k * .7), fx(nom, etat))
def effets_ensemble(p):
    i = p.son(); p.chaine(i, fx("4bandEq", EQ), fx("delay", allume=False), fx("chorus", {}), fx("reverb")); p("object.set_gain", db=-4, ids=[i]); p("object.set_fade", id=i, **{"in": 1, "out": 2})
def gains_de_plugin(p): p.chaine(p.son(), fx("lowpass", dict(frequency=2000), inputTrimDb=5.5, outputTrimDb=-3, compensationDb=-1.25), fx("objGainStage", dict(gainDb=-3, pan=.4)))
def latences(p):
    a, b = p.son(), p.son("c.wav"); p.chaine(a, fx("latencyTester", dict(time=.0213)), fx("delay")); g = p.groupe(a, p.son("b.wav", 1)); p.chaine(g, fx("latencyTester", dict(time=.007))); x = p.aux(); p.envoi(a, x); p.chaine(x, fx("latencyTester", dict(time=.1)), fx("reverb"))
def voies_paralleles(p):
    p.chaine(p.son(), voies([fx("lowpass", dict(frequency=500))], [fx("delay"), fx("latencyTester", dict(time=.01))], []), fx("4bandEq", EQ)); p.chaine(p.son("c.wav", 1), voies([voies([fx("chorus")], [])], [fx("phaser")], wetDb=[-3, 1.5], voiceMutes=[False, False]))
def courbes_de_plugin(p):
    a, b, c = fx("lowpass", dict(frequency=900)), fx("4bandEq", EQ), fx("reverb"); p.chaine(p.son(), a, b, c, courbes=[(a, "frequency", [(0, 300, .5), (2, 9000, 0), (2, 800, -.4), (5, 4000, 0)]), (b, "Mid gain 1", [(.5, -20, 0), (4, 20, 0)]), (c, "wet level", [(1, 0, 0), (3, 1, 0)])])
    d = fx("compressor"); e = fx("latencyTester", dict(time=.03)); f = fx("lowpass"); g = p.groupe(p.son("c.wav", 1)); p.boucle(g, .4, 1.7); p("object.set_duration", id=g, duration=6); p.chaine(g, d, e, f, courbes=[(d, "threshold", [(0, .02, 0), (3, 1, 0)]), (f, "frequency", [(0, 200, 0), (4, 12000, .3)])])
def plugins_partout(p):
    p("stem.add", name="Un"); s = p("stem.list")["stems"][-1]["id"]; a = p.son(); p("stem.assign", stem=s, ids=[a]); b = p.son("b.wav", 1); x = p.aux(); p.envoi(b, x); p.envoi_avec(b, fx("lowpass", dict(frequency=700)), fx("latencyTester", dict(time=.02)))
    p.stem("Un", fx("chorus")); p.stem("Main", fx("4bandEq", EQ), fx("latencyTester", dict(time=.004))); p.chaine(x, canal("left"), fx("delay"))
def apple(p):
    for k, q in enumerate([PASSE_BAS, RETARD, LIMITEUR, "aufx,nbeq,appl", "aufx,dcmp,appl", "aufx,hpas,appl"]): p.chaine(p.son("a.wav" if k % 2 else "c.wav", k * .6), fx(q, inputTrimDb=k - 2))
def apple_courbes(p):
    a, b = fx(PASSE_BAS), fx(RETARD); p.chaine(p.son(), a, b, courbes=[(a, 0, [(0, .2, 0), (3, .9, .4)]), (b, "dry level", [(0, 0, 0), (2, 1, 0)]), (b, "wet level", [(1, 1, 0), (4, .3, 0)]), (b, 1, [(0, .1, 0), (5, .5, 0)])])
def cle(source, quoi="compressor", etat=None, **plus): return fx(quoi, etat or dict(threshold=.02, ratio=.95, attack=1, release=60), sidechain=dict(sourceID=source), **plus)
def cles(p):
    a, b, c = p.son(), p.son("b.wav", 1), p.son("c.wav", 2); p("object.set_gain", db=-4, ids=[b]); p("object.trim", id=b, start=1.3, duration=1.1); p.chaine(a, cle(b)); g = p.groupe(c, p.son("d.wav", 3)); p.chaine(g, fx("latencyTester", dict(time=.01)), cle(b, inputTrimDb=6, outputTrimDb=2), cle(a))
    p("object.trim", id=p.son("c.wav"), start=4, duration=1.5); p.chaine(a, fx("latencyTester", dict(time=.02)), voies([cle(c)], [cle(b), fx("chorus")], wetDb=[-3, -6]))
def cles_de_bus(p):
    s, t = (p("stem.add", name=n)["id"] for n in ("Un", "Deux")); a, b, c = p.son(), p.son("b.wav", 1), p.son("c.wav", 2); p("stem.assign", stem=s, ids=[a]); p("stem.assign", stem=t, ids=[b]); x = p.aux(); p.envoi(c, x)
    p.stem("Un", cle(t)); p.stem("Main", cle(c)); p.chaine(x, cle(a)); p.envoi_avec(c, cle(b), fx("lowpass", dict(frequency=900)))
def cles_refusees(p):
    a, b, c = p.son(), p.son("b.wav", 1), p.son("c.wav", 2); x = p.aux(); p.envoi(a, x); g = p.groupe(c, p.son("d.wav", 3)); p.chaine(a, cle(a), cle(x), cle(b)); p.chaine(b, cle(a), cle(neuf())); p.chaine(c, cle(g))
def cles_muettes(p):
    a, b = p.son(), p.son("b.wav", 1); g = p.groupe(p.son("c.wav"), p.son("d.wav", 2)); h = p.groupe(g, p.son("a.aiff", 3)); p("object.set_mute", ids=[b, h]); p.chaine(a, cle(b)); c = p.son("c.wav", 1); p.chaine(c, cle(g)); d = p.son("c.flac", 2); p.chaine(d, cle(h))
def notes(p):
    l = [(48 + 5 * k % 24, k * .5, .7) for k in range(12)]; p.midi(.5, 5, *l, instrument=fx(SYNTHE)); i = p.midi(1, 6, (60, 0, 1), (60, .5, 1), (64, 1, 9), (67, -1, 3), (72, 2, 1, dict(disabled=True)), instrument=fx(SYNTHE), plugins=[fx("lowpass", dict(frequency=1500))], fadeOut=.5, midiExpressions=[dict(kind="cc1", points=[0, 0, 2, 127, 4, 30]), dict(kind="bend", points=[1, 8192, 2, 12000, 3, 4000]), dict(kind="cc11", points=[0, 100])])
def ensemble(instruments, voies_, chaines, **plus):
    """Des instruments joués ensemble, chacun en tête de sa branche ; `voies_` dit lesquelles en portent un."""
    b = voies(*chaines, instrumentSlots=voies_, **plus); return dict(instruments=instruments, plugins=[b])
def notes_ensemble(p):
    p.midi(0, 3, (48, 0, 2), (55, 1, 2), **ensemble([fx(SYNTHE), fx(SYNTHE)], [True, True], [[], [fx("lowpass", dict(frequency=800))]], wetDb=[0, -6]))
    p.midi(4, 7, (60, 0, 2), (64, 1, 2), **ensemble([fx(SYNTHE, None, False), fx(SYNTHE)], [True, False, True], [[], [fx("lowpass")], []], voiceMutes=[False, False, False]))
def notes_en_boucle(p): p.midi(0, 7, (50, 0, 1), (57, .75, .5), (62, 1.5, 3), instrument=fx(SYNTHE), loopEnabled=True, loopRangeStart=.25, loopRangeEnd=1.6); p.midi(1.3, 6, (74, 0, .3), (76, .5, .3), instrument=fx(SYNTHE), loopEnabled=True, loopRangeStart=-.2, loopRangeEnd=.63, midiExpressions=[dict(kind="cc1", points=[0, 0, 1, 127])])
def notes_de_groupe(p):
    a, b = p.midi(0, 3, (48, 0, 2), (55, 1, 4)), p.midi(2, 6, (60, 0, 1), (64, 2, 2)); g = p.groupe(a, b); h = p.groupe(g, p.midi(4, 7, (36, 0, 4))); p.poser(h, zoneInstruments=[fx(SYNTHE)], groupType="midi"); p.poser(g, groupType="midi"); p.chaine(h, fx("reverb")); p.chaine(g, fx("lowpass", dict(frequency=100)))
def notes_mpe(p):
    n = lambda h, a, b, **q: (h, a, b, dict(bend=q.get("bend", []), pressure=q.get("pressure", []), timbre=q.get("timbre", [])))
    l = [n(60, 0, 4, bend=[0, 0, 0, 2, 2, .5, 4, -1, 0]), n(64, .5, 3, pressure=[0, 0, 0, 3, 1, 0]), n(67, 1, 1, timbre=[0, .2, 0, 1, .9, 0])] + [n(40 + k, 4 + k * .01, 3) for k in range(18)]
    p.midi(0, 6, *l, instrument=fx(SYNTHE), mpe=True); p.midi(3, 9, *l[:3], instrument=fx(SYNTHE), mpe=True, loopEnabled=True, loopRangeStart=.3, loopRangeEnd=1.4)
def notes_accordees(p):
    juste = lambda c: dict(bend=[0, c, 0]); p.midi(0, 4, (60, 0, 4, juste(0)), (64, 0, 4, juste(-.137)), (67, 0, 4, juste(.02)), (65, 4, 4, juste(-.02)), (69, 4, 4, juste(-.156)), (72, 4, 4, juste(0)), instrument=fx(SYNTHE), mpe=True, tuningRole="reference")
    p.midi(0, 6, (76, 0, 1), (79, 1.5, 1), (81, 4.2, 1), (74, 5, 1, dict(tuningDetached=True)), (70, 6, 2), instrument=fx(SYNTHE), mpe=True, tuningRole="follows"); p.midi(1, 7, (64, 0, .5), (65, .5, .4), instrument=fx(SYNTHE), mpe=True, tuningRole="follows", loopEnabled=True, loopRangeStart=0, loopRangeEnd=.77)


PLUGINS = [effets, effets_ensemble, gains_de_plugin, latences, voies_paralleles, courbes_de_plugin, plugins_partout, apple, apple_courbes, cles, cles_de_bus, cles_refusees, cles_muettes, notes, notes_ensemble, notes_en_boucle, notes_de_groupe, notes_mpe, notes_accordees]
CAS = [nu, mono, frequences, formats, rogner, avant_zero, gain_pan, canaux, envers, vitesse, fondus, croiser, couper, courbes, courbe_de_vitesse, boucle, groupe, groupe_boucle, envois, envoi_de_groupe, stems, muets, aux_infini, tempo] + PLUGINS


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
    if graine % 2: p.retouches.append(lambda d, o: garnir(random.Random(graine), d, o))


REGLAGES = {"4bandEq": ("Mid gain 1", -20, 20), "reverb": ("wet level", 0, 1), "compressor": ("threshold", .01, 1), "delay": ("mix proportion", 0, 1), "lowpass": ("frequency", 200, 9000), PASSE_BAS: ("0", 0, 1), RETARD: ("dry level", 0, 1)}


def garnir(r, d, objets):
    """Un tirage sur deux : des chaînes, des voies, des courbes et des clips de notes un peu partout."""
    u = lambda a, b: round(r.uniform(a, b), 4)
    def un():
        q = r.choice(["4bandEq", "reverb", "compressor", "chorus", "delay", "phaser", "lowpass", "latencyTester", "gainTester", "objGainStage", PASSE_BAS, RETARD, LIMITEUR])
        etat = {"4bandEq": EQ, "latencyTester": dict(time=u(0, .05)), "gainTester": dict(gainDb=u(-9, 3)), "delay": dict(length=r.randint(1, 400)), "objGainStage": dict(gainDb=u(-9, 3), pan=u(-1, 1))}.get(q)
        return fx(q, etat, r.random() < .85, **r.choice([{}, dict(inputTrimDb=u(-6, 6), outputTrimDb=u(-6, 3))]))
    def chaine(n=3): return [r.choice([un, un, un, un, lambda: canal(r.choice(["left", "right", "sum"])), lambda: voies(chaine(1), chaine(2), wetDb=[u(-9, 0), u(-9, 0)])])() for _ in range(r.randint(1, n))]
    for o in list(objets.values()):
        if r.random() < .6:
            o["plugins"] = o.get("plugins", []) + chaine()
            for x in o["plugins"]:
                if r.random() < .5 and x["identifier"].split("/")[-1] in REGLAGES:
                    nom, a, b = REGLAGES[x["identifier"].split("/")[-1]]; o.setdefault("automation", []).append(dict(param=dict(type="plugin", pluginKey=x["id"], paramID=nom), points=[dict(t=t, v=u(a, b), c=u(-1, 1)) for t in sorted(u(-1, 6) for _ in range(r.randint(1, 4)))]))
        for e in o.get("sends", []): r.random() < .5 and e.update(plugins=chaine(2))
    for s in d["stems"]: r.random() < .5 and s.update(plugins=chaine(2))
    def pares(o, ou):
        v = [r.random() < .8 for _ in range(r.randint(2, 3))]; e = ensemble([fx(SYNTHE, None, r.random() < .8) for x in v if x], v, [chaine(1) if r.random() < .5 else [] for _ in v], wetDb=[u(-9, 0) for _ in v])
        o[ou] = e["instruments"]; o["plugins"] = e["plugins"] + o["plugins"]
    clips = []
    for k in range(r.randint(0, 3)):
        notes = [dict(id=neuf(), pitch=r.randint(36, 84), startBeat=u(-1, 9), lengthBeats=u(.05, 4), velocity=r.randint(1, 127), **r.choice([{}, dict(bend=[0, u(-2, 2), 0, u(.1, 3), u(-2, 2), u(-1, 1)], pressure=[0, u(0, 1), 0])])) for _ in range(r.randint(1, 20))]
        c = dict(id=neuf(), startTime=u(0, 4), duration=u(1, 5), lane=20 + k, volume=-9, pan=0, fadeIn=0, fadeOut=r.choice([0, .5]), isMuted=False, plugins=chaine(1), kind=dict(type="midiClip", notes=notes, lengthBeats=8), mpe=r.random() < .5, midiExpressions=[dict(kind=r.choice(["cc1", "cc11", "bend", "pressure"]), points=[0, r.randint(0, 127), u(.1, 4), r.randint(0, 127)])])
        if r.random() < .5: c.update(loopEnabled=True, loopRangeStart=u(-.3, .5), loopRangeEnd=u(.6, 3))
        clips.append(c)
    if clips and r.random() < .5:
        a, b = min(c["startTime"] for c in clips), max(c["startTime"] + c["duration"] for c in clips)
        clips = [dict(id=neuf(), startTime=a, duration=b - a, lane=20, volume=0, pan=0, fadeIn=0, fadeOut=0, isMuted=False, plugins=chaine(1), zoneInstruments=[fx(SYNTHE)], groupType="midi", kind=dict(type="group", children=clips))]
        if r.random() < .4: pares(clips[0], "zoneInstruments")
    else:
        for c in clips:
            c["instruments"] = [fx(SYNTHE)]
            if r.random() < .4: pares(c, "instruments")
    d["items"] += clips
    porteurs = []
    def dedans(l):
        for x in l:
            if x.get("rack"): [dedans(v) for v in x["rack"]["voices"]]
            elif x["identifier"] in ("compressor", "lowpass"): porteurs.append(x)
    for o in objets.values(): dedans(o.get("plugins", [])); [dedans(e.get("plugins", [])) for e in o.get("sends", [])]
    for s in d["stems"]: dedans(s["plugins"])
    for x in porteurs:
        if r.random() < .7: x["sidechain"] = dict(sourceID=r.choice(list(objets) + [s["id"] for s in d["stems"]]))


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
            f = ecrit.get("path", f); p.ecrire(f); dit, vu = [], []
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
