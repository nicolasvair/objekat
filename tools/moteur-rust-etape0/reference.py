#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Rendus de référence du moteur : petits projets, un par fonction, rendus par l'API en headless.

    ./reference.py build   --app X.app --work DIR [nom ...]   crée les projets (DIR/projects/<nom>/)
    ./reference.py render  --app X.app --work DIR --tag A     rend chaque projet dans DIR/A/<nom>.wav
    ./reference.py compare --work DIR A B                     compare deux séries, échantillon par échantillon
    ./reference.py selftest --work DIR A                      le comparateur doit VOIR 1 échantillon et 0,1 dB

Rendu : export.run, WAV 24 bits 48 kHz, sans dithering, background=true (copie du projet, sincBest), une
instance NEUVE par projet. Plugins : maison, Tracktion (compressor) et Apple seulement.
"""
import argparse, hashlib, json, os, shutil, signal, subprocess, sys, time, wave
from concurrent.futures import ThreadPoolExecutor
import numpy as np
HERE = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, os.path.dirname(HERE))
from objekat_cli import ObjekatClient, ObjekatError
SR = 48000
LOWPASS, DELAY = "AudioUnit:Effects/aufx,lpas,appl", "AudioUnit:Effects/aufx,dely,appl"
REVERB, LIMITER = "AudioUnit:Effects/aufx,mrev,appl", "AudioUnit:Effects/aufx,lmtr,appl"
DLS = "AudioUnit:Synths/aumu,dls ,appl"

# ---------------------------------------------------------------- sources, déterministes
def write(path, x, sr):
    x = np.atleast_2d(np.asarray(x)); i = np.round(np.clip(x.T, -1, 1) * 32767).astype("<i2")
    with wave.open(path, "wb") as w:
        w.setnchannels(x.shape[0]); w.setsampwidth(2); w.setframerate(sr); w.writeframes(i.tobytes())

def sources(d):
    os.makedirs(d, exist_ok=True); r = np.random.RandomState(1)
    for name, sr in (("tone", SR), ("tone44", 44100)):
        t = np.arange(3 * sr) / sr
        write(d + "/%s.wav" % name, [.2 * np.sin(2 * np.pi * (80 * t + 650 * t ** 2)) + .01 * r.randn(len(t)),
                                     0.15 * np.sin(2 * np.pi * 330 * t) * (1 + .5 * np.sin(2 * np.pi * 3 * t))], sr)
    n = np.zeros(3 * SR); n[::SR // 4] = .25; write(d + "/click.wav", n, SR)
    b = .08 * r.randn(3 * SR); b[(np.arange(3 * SR) // (SR // 4)) % 2 == 1] = 0; write(d + "/burst.wav", b, SR)

# ---------------------------------------------------------------- projets
class B:
    def __init__(s, c, d): s.c, s.d = c, d
    def __call__(s, n, **p): return s.c.send(n, p or None)
    def add(s, f, lane, start, dur=None, **k):
        p = dict(path=s.d + "/samples/" + f + ".wav", lane=lane, start=start, **k)
        if dur: p["duration"] = dur
        return s("object.add", **p)["id"]
    def fx(s, host, ident, fmt="AudioUnit"): return s("plugin.add", host=host, identifier=ident, format=fmt)["plugin"]["id"]
    def comp(s, host):
        p = s.fx(host, "compressor", "TracktionInternal"); q = s("plugin.get_params", plugin=p)["params"]
        for x in q:
            n = x["name"].lower(); lo, hi = x.get("min", 0), x.get("max", 1)
            if "thresh" in n: s("plugin.set_param", plugin=p, index=x["index"], value=lo + .1 * (hi - lo))
        return p
    def par(s, plugin, word, frac):
        for x in s("plugin.get_params", plugin=plugin)["params"]:
            if word in x["name"].lower():
                lo, hi = x.get("min", 0), x.get("max", 1); s("plugin.set_param", plugin=plugin, index=x["index"], value=lo + frac * (hi - lo)); return
        raise KeyError(word)
    def group(s, *ids): return s("group.create", ids=list(ids))["id"]
    def aux(s, a, b, lane): return s("aux.create", start=a, end=b, lane=lane)["id"]
    def send(s, i, a, db, pos="post_fader"): s("send.create", id=i, aux=a, position=pos); s("send.set_level", id=i, aux=a, db=db)
    def drop(s, h, p, rack, voice=1): s("plugin.drop_at", **{"from": h}, host=h, plugin=p, series={"voice": rack, "index": voice})
    def auto(s, i, param, pts): s("automation.set_points", id=i, param=param, points=[dict(zip("tvc", p)) for p in pts])

def clip_brut(b): b.add("tone", 0, 0); b.add("click", 1, .5003, 1.2); i = b.add("burst", 2, 1.1, 1.0); b("object.set_source_offset", id=i, offset=.73)
def clip_44k(b): b.add("tone44", 0, 0); b.add("tone44", 1, .2501, 1.3)
def fondus(b):
    for n, f in enumerate(("linear", "convex", "concave", "sCurve", "sCurveInverse")):
        i = b.add("tone", n, n * .8, 1.5); b("object.set_fade", id=i, **{"in": .4, "out": .5}); b("object.set_fade_curve", id=i, **{"in": f, "out": f, "in_bend": 1, "out_bend": .5})
def gain_pan_mute(b):
    for n, (g, p, m) in enumerate(((-6, -1, 0), (3, .4, 0), (0, 0, 1), (-20, 1, 0))):
        i = b.add("tone", n, n * .7, 1.5); b("object.set_gain", ids=[i], db=g); b("object.set_pan", ids=[i], pan=p); b("object.set_mute", ids=[i], muted=bool(m))
def canaux(b):
    for n, m in enumerate(("lr", "l", "r", "c")): b("object.set_channel_mode", id=b.add("tone", n, n * .8, .75), mode=m)
def chaine(b): i = b.add("tone", 0, 0); b.par(b.fx(i, LOWPASS), "cut", .1); b.comp(i); b.fx(i, DELAY)
def latence(b):
    b.add("click", 0, 0); i = b.add("click", 1, 0); b.fx(i, LIMITER); j = b.add("click", 2, 0); b.fx(j, LIMITER); b.fx(j, LIMITER)
def etage_gain(b): i = b.add("tone", 0, 0); b("plugin.add_gain_stage", host=i, face="gain_pan_mute", gain_db=-7.5, pan=.3); b.comp(i); b("plugin.add_gain_stage", host=i, face="gain", gain_db=4)
def groupes(b):
    a = b.add("tone", 0, 0, 2); c = b.add("click", 1, .5, 2); g = b.group(a, c); b.par(b.fx(g, LOWPASS), "cut", .2)
    d = b.add("burst", 2, .2, 2); h = b.group(g, d); b("object.set_gain", ids=[h], db=-4); b("object.set_fade", id=h, **{"in": .3, "out": .6})
    k = b.group(h, b.add("tone", 3, 1, 2)); b.comp(k); b("object.set_pan", ids=[k], pan=-.3)
def groupe_latence(b):
    g = b.group(b.add("click", 0, 0), b.add("click", 1, .1, 2)); b.fx(g, LIMITER); b.group(g, b.add("click", 2, .05, 2)); b.add("click", 3, .02)
def groupe_fenetre(b): g = b.group(b.add("tone", 0, 0), b.add("burst", 1, 0)); b("object.trim", id=g, start=.61, duration=1.37)
def envois(b):
    a = b.aux(0, 5, 4); b.fx(a, REVERB)
    for n, p in enumerate(("input", "pre_fader", "post_fader")):
        i = b.add("burst", n, n * .5, 1.5); b("object.set_gain", ids=[i], db=-9); b.par(b.fx(i, LOWPASS), "cut", .3); b.send(i, a, -6, p)
def aux_vers_aux(b):
    x = b.aux(0, 5, 3); y = b.aux(0, 5, 4); b.fx(y, DELAY); b.fx(x, LIMITER); i = b.add("burst", 0, 0); b.send(i, x, -3); b.send(x, y, -6)
def stems(b):
    ids = []
    for n, nm in enumerate("ABC"):
        r = b("stem.add", name=nm); s = r.get("id") or r["stem"]["id"]; ids.append(s); b("stem.assign", stem=s, ids=[b.add("tone" if n else "burst", n, n * .5)])
    b("plugin.add_gain_stage", host=ids[0], face="gain", gain_db=-5); b.par(b.fx(ids[0], LOWPASS), "cut", .2); b("stem.mute", id=ids[2], muted=True)
def sidechain(b): i = b.add("tone", 0, 0); p = b.comp(i); k = b.add("burst", 1, .3, 2.5); b("plugin.set_sidechain", host=i, plugin=p, source=k)
def parallele(b, lat=False):
    i = b.add("burst", 0, 0); b.par(b.fx(i, LOWPASS), "cut", .3); b("plugin.branch", host=i)
    blk = next(x for x in walk(b("plugin.list", host=i)) if isinstance(x, dict) and (x.get("voices") or x.get("branches")))
    kk = blk.get("id"); b("plugin.set_voice", host=i, block=kk, voice=1, gain_db=-8)
    b("plugin.add_gain_stage", host=i, face="gain_pan_mute", series={"voice": {"block": kk, "index": 1}}, gain_db=-3, pan=.6)
def walk(x):
    yield x
    for y in (x.values() if isinstance(x, dict) else x if isinstance(x, list) else ()): yield from walk(y)
def block(r): return r["block"]
def rack_imbrique(b):   # un rack dans une voix d'un rack, trois voix, de la latence au fond d'une seule branche
    i = b.add("burst", 0, 0); j = b.add("click", 1, .1, 2.5); g = b.group(i, j); b.par(b.fx(g, LOWPASS), "cut", .5)
    k = block(b("plugin.branch", host=g)); b("plugin.branch", host=g)
    v = lambda n: {"voice": {"block": k, "index": n}}
    b("plugin.add_gain_stage", host=g, face="gain_pan_mute", series=v(1), gain_db=-2, pan=-.5)
    q = block(b("plugin.branch", host=g, series={"voice": k, "index": 1}, at=0)); b.drop(g, b.fx(g, LIMITER), q)
    b("plugin.set_voice", host=g, block=k, voice=1, gain_db=-4); b("plugin.set_voice", host=g, block=q, voice=0, gain_db=-9)
    b.comp(g); b.add("click", 3, .02)
def rack_muet(b):       # voix vide, voix muette avec de la latence : elle retarde les autres sans s'entendre
    i = b.add("click", 0, 0); b.par(b.fx(i, LOWPASS), "cut", .4); k = block(b("plugin.branch", host=i))
    l = b.fx(i, LIMITER); b.drop(i, l, k); b("plugin.branch", host=i, plugin=l)
    b("plugin.set_voice", host=i, block=k, voice=1, muted=True); b.add("click", 1, .02)
def rack_envois(b):     # un rack à latence sur l'émetteur et sur un aux
    a = b.aux(0, 5, 3); r = []
    for h in (a, b.add("burst", 0, .2)):
        b.par(b.fx(h, LOWPASS), "cut", .3); k = block(b("plugin.branch", host=h)); b.drop(h, b.fx(h, LIMITER), k); r.append(h)
    b.send(r[1], a, -6, "pre_fader"); b.send(r[1], a, -9, "input"); b.add("click", 1, .05)
def bacs(b):            # bac partagé, éteint, détaché puis éteint chez un seul, avec un rack dedans
    ids = [b.add("burst", n, n * .4, 1.8) for n in range(4)]
    p = [b.fx(ids[0], LOWPASS), b.comp(ids[0])]; b.par(p[0], "cut", .3); link = b("fxlink.create", host=ids[0], plugins=p)["id"]
    for i in ids[1:]: b("fxlink.attach", link=link, host=i)
    b("plugin.add_gain_stage", host=ids[1], face="gain", gain_db=-3)
    b("fxlink.detach", host=ids[2], link=link); b("fxlink.set_local_output", host=ids[2], link=link, enabled=False)
    m = next(x for x in b("fxlink.get", link=link)["members"] if x["host"] == ids[1]); b("plugin.branch", host=ids[1], series={"block": m["block"]})
    o = b.add("tone", 5, 1, 2); f = b.comp(o); off = b("fxlink.create", host=o, plugins=[f])["id"]; b("fxlink.set_enabled", link=off, enabled=False)
def trims(b):
    i = b.add("tone", 0, 0); p = b.fx(i, LOWPASS); b.par(p, "cut", .3); b("plugin.set_trims", plugin=p, input=5, output=-3, compensation=1.5); b("plugin.set_trims", plugin=b.comp(i), input=6, output=-8, compensation=2)
    j = b.add("burst", 1, .5, 2); q = b.fx(j, LOWPASS); b("plugin.set_trims", plugin=q, input=-12, output=6); b("plugin.toggle", host=j, plugin=q)
def mono(b):            # plugins à une entrée, choix de canal sur les câbles
    for n, f in enumerate(("left", "right", "sum")):
        i = b.add("tone", n, n * .9, .85); p = b.fx(i, LOWPASS); b.par(p, "cut", .4); b("plugin.set_channel_layout", host=i, plugin=p, variant="mono"); b("plugin.set_mono_fold", host=i, plugin=p, fold=f)
    i = b.add("tone", 3, 2.8, 2); b.comp(i); b.fx(i, DELAY); b("chain.set_cable", host=i, index=1, choice="right")
def automation(b):
    i = b.add("tone", 0, 0); b.auto(i, "volume", ((0, -30), (1, 0, .6), (2, -12), (3, 0))); b.auto(i, "pan", ((0, -1), (1.5, 1), (3, 0)))
    j = b.add("burst", 1, 0); p = b.fx(j, LOWPASS); q = b("plugin.get_params", plugin=p)["params"][0]; lo, hi = q.get("min", 0), q.get("max", 1)
    b.auto(j, "plugin:%s:%s" % (p, q.get("id", q.get("param_id", q["index"]))), ((0, lo + .05 * (hi - lo)), (2.5, lo + .8 * (hi - lo))))
def automation_groupe(b): g = b.group(b.add("tone", 0, 0), b.add("burst", 1, .5, 2)); b.auto(g, "volume", ((0, 0), (1, -24), (2, 0)))
def auto_envoi(b):      # niveau d'envoi automatisé aux trois prises, aux lui-même automatisé
    a = b.aux(0, 5, 4); b.fx(a, DELAY); b.auto(a, "volume", ((0, 0), (2, -9, -.5), (4, 0)))
    for n, p in enumerate(("input", "pre_fader", "post_fader")):
        i = b.add("tone" if n else "burst", n, n * .7313, 2.2); b.send(i, a, -6, p); b.auto(i, "send:%s" % a, ((0, -60), (.5, 0, .4), (1.1, -20), (1.3, 3, 1), (2, -12)))
        if n: b.auto(i, "volume", ((0, 0), (1, -20), (2, 0)))
def auto_etages(b):     # étage de gain (gain, pan, mute) et compresseur interne
    i = b.add("tone", 0, 0); p = b("plugin.add_gain_stage", host=i, face="gain_pan_mute", gain_db=-7.5, pan=.3)["plugin"]["id"]
    b.auto(i, "plugin:%s:gain" % p, ((0, .3), (1, .7, -.6), (2, .4))); b.auto(i, "plugin:%s:pan" % p, ((.5, .1), (1.7, .9))); b.auto(i, "plugin:%s:mute" % p, ((0, 0), (1.2, 0, 1), (1.5, 1, 1), (1.8, 0)))
    c = b.comp(i); b.auto(i, "plugin:%s:threshold" % c, ((0, .05), (2, .6))); b.auto(i, "plugin:%s:output gain" % c, ((0, .3), (3, .5)))
def effets(b):          # un effet interne par objet, réglé loin de ses défauts ; puis deux à la suite
    def one(lane, src, kind): i = b.add(src, lane, .1 * lane); b("object.set_gain", ids=[i], db=-12); b.fx(i, kind, "TracktionInternal")
    one(0, "burst", "4bandEq"); one(1, "burst", "reverb"); one(3, "click", "delay"); one(4, "tone", "phaser"); one(5, "burst", "lowpass")
    i = b.add("burst", 6, .37); b("object.set_gain", ids=[i], db=-14); p = b.fx(i, "4bandEq", "TracktionInternal"); q = b.fx(i, "reverb", "TracktionInternal"); r = b.fx(i, "delay", "TracktionInternal")
    for k, x in ((0, .02), (1, .8), (2, .3), (4, .2), (3, .1), (7, .75), (10, .1), (9, .4)): b("plugin.set_param", plugin=p, index=k, value=b("plugin.get_params", plugin=p)["params"][k]["min"] * (1 - x) + b("plugin.get_params", plugin=p)["params"][k]["max"] * x)
    for k, x in ((0, .8), (1, .2), (2, .6), (4, .3)): b("plugin.set_param", plugin=q, index=k, value=x)
    b("plugin.set_param", plugin=r, index=0, value=-3); b("plugin.set_param", plugin=r, index=1, value=.6)
def effet_chorus(b):    # à part : la lecture de son retard saute d'un échantillon à l'arrondi, deux additions rangées autrement ne sautent pas au même
    i = b.add("tone", 0, .2); b("object.set_gain", ids=[i], db=-12); b.fx(i, "chorus", "TracktionInternal")
def effets_auto(b):     # les mêmes sous courbe
    i = b.add("burst", 0, 0); p = b.fx(i, "lowpass", "TracktionInternal"); b.auto(i, "plugin:%s:frequency" % p, ((0, .02), (1.5, .4), (2.5, .05)))
    i = b.add("burst", 1, .3); p = b.fx(i, "4bandEq", "TracktionInternal"); b.auto(i, "plugin:%s:Mid gain 1" % p, ((0, .5), (1, 1), (2, .1))); b.auto(i, "plugin:%s:Mid freq 1" % p, ((0, .01), (2, .3)))
    i = b.add("burst", 2, .6); p = b.fx(i, "reverb", "TracktionInternal"); b.auto(i, "plugin:%s:wet level" % p, ((0, 0), (1, .7), (2, .1))); q = b.fx(i, "delay", "TracktionInternal"); b.auto(i, "plugin:%s:mix proportion" % q, ((0, 1), (2, 0)))
def auto_points(b):     # points avant le bord gauche, avant le zéro, courbures fortes, marches, groupe rogné, départs hors grille
                        # (le groupe s'ouvre à plus de 40 éch. d'un bord de bloc : Tracktion adoucit les 40 premiers d'un enfant déjà ouvert)
    i = b.add("tone", 0, 0); b.auto(i, "volume", ((0, -40), (1, 0, .95), (1.5, -30, -.9), (2, 0, 1), (2.3, -10, -1), (2.7, -3), (2.7, -20), (3, 0)))
    j = b.add("burst", 1, .3107); b.auto(j, "volume", ((0, -60), (1.5, 6), (2.5, -20))); b.auto(j, "pan", ((0, -1), (2, 1))); b("object.trim", id=j, start=1.0333, duration=1.7)
    g = b.group(b.add("tone", 3, .2, 2.5), b.add("click", 4, .5, 2)); b.auto(g, "volume", ((0, -50), (1.5, 0, .7), (2.5, -24))); b.auto(g, "pan", ((0, 1), (2, -1))); b("object.trim", id=g, start=.93, duration=1.6)
    k = b.add("tone", 6, .4, 2); b.auto(k, "volume", ((0, -30), (1.4, 0, .5), (1.9, -12))); b("object.move", id=k, start=-.9)
def auto_latence(b):    # fader et plugins derrière de la latence, seuls et dans un groupe ; niveau sec et traité
    i = b.add("tone", 0, 0); b.fx(i, LIMITER); p = b.fx(i, LOWPASS); b.auto(i, "plugin:%s:0" % p, ((0, .1), (2, .8))); b.auto(i, "plugin:%s:dry level" % p, ((0, 0), (1, .5), (2, .1))); b.auto(i, "plugin:%s:wet level" % p, ((1, 1), (3, .4)))
    b.auto(i, "volume", ((0, -30), (1, 0), (2, -20))); q = b.fx(i, LOWPASS); b.auto(i, "plugin:%s:0" % q, ((0, .9), (1.5, .3)))
    j = b.add("burst", 1, .4, 2); b.fx(j, LIMITER); b.auto(j, "volume", ((0, -20), (1, 0), (2, -30))); g = b.group(j, b.add("tone", 2, .4, 2)); b.auto(g, "volume", ((0, 0), (1, -24), (2, 0)))
    b.fx(g, LIMITER); h = b.group(g, b.add("click", 3, .4, 2)); b.auto(h, "volume", ((0, -12), (.8, 0), (1.6, -18)))
def varispeed(b):
    for n, r in enumerate((.5, 1.5, 1.0594630943592953)): b("object.set_speed", id=b.add("tone", n, n * .5, 1.0), ratio=r)
def vitesses(b):   # rapports quelconques, départs hors grille et au ras d'un bord de bloc, boucles, enfant ouvert avant son groupe
    for n, (f, r, at) in enumerate((("tone", .950034965666011, .30726), ("tone44", 1.2183956016516229, .7031), ("tone", .76, 1.2799987457877), ("tone44", 1, 1.70665757))):
        b("object.set_speed", id=b.add(f, n, at, .9), ratio=r)
    for n, (f, r) in enumerate((("tone44", 1.2203123230242), ("tone", .8127))):
        i = b.add(f, 5 + n, .1137 * (n + 1), 1.5); b("object.set_source_offset", id=i, offset=.31); b("object.set_speed", id=i, ratio=r)
        b("object.set_loop", id=i, enabled=True); b("object.set_loop_range", id=i, start=.05, end=.61); b("object.set_duration", id=i, duration=4)
    i = b.add("tone44", 8, 2.5071, 1.2); b("object.set_speed", id=i, ratio=.5413515151031325); g = b.group(i, b.add("burst", 9, 2.6, 1)); b("object.trim", id=g, start=2.7113, duration=1.4)
def inverse(b): b("object.set_reversed", id=b.add("tone", 0, 0), reversed=True); i = b.add("tone44", 1, 1, 1.5); b("object.set_reversed", id=i, reversed=True); b("object.set_speed", id=i, ratio=.75)
def courbe_vitesse(b): b.auto(b.add("tone", 0, 0), "speed", ((0, 0), (1, 12, .5), (2, -5)))
def inverse_varie(b):   # rogné des deux côtés, 44,1 kHz à vitesse quelconque, sous un groupe rogné, départ sous le zéro
    r = lambda i: b("object.set_reversed", id=i, reversed=True)
    i = b.add("burst", 0, .2071, 2); b("object.set_source_offset", id=i, offset=.313); b("object.set_speed", id=i, ratio=1.2183956); r(i); b("object.trim", id=i, start=.5133, duration=1.1)
    j = b.add("tone44", 1, 1.1037, 1.4); b("object.set_speed", id=j, ratio=.8127); r(j); g = b.group(j, b.add("click", 2, 1.3, 1)); b("object.trim", id=g, start=1.4139, duration=1.2)
    k = b.add("tone", 3, .4, 2); r(k); h = b.group(k, b.add("click", 4, .9, 1)); b("object.move", id=h, start=-.7)
def courbe_varie(b):    # courbures, marches, deux octaves, inversé, rogné à gauche, 44,1 kHz, sous un groupe
    b.auto(b.add("tone44", 0, .1037, 2), "speed", ((0, -7), (.5, 5, .8), (1, -3, -.6), (1.4, 12)))
    b.auto(b.add("burst", 1, 0, 2), "speed", ((.2, 0, 1), (.6, 7, -1), (1, -5), (1.5, 3)))
    i = b.add("tone", 2, .7071, 2); b("object.set_reversed", id=i, reversed=True); b.auto(i, "speed", ((0, 0), (.8, 24), (1.2, -12)))
    j = b.add("tone", 3, 1.3, 2); b.auto(j, "speed", ((0, 4), (1.2, -8, .4))); b("object.trim", id=j, start=1.6133, duration=1)
    k = b.add("burst", 4, 2.0307, 2); b.auto(k, "speed", ((0, -2), (1, 6))); g = b.group(k, b.add("click", 5, 2.1, 1)); b("object.trim", id=g, start=2.25, duration=1.4)
def boucle(b):
    i = b.add("tone", 0, 0, 1); b("object.set_loop", id=i, enabled=True); b("object.set_loop_range", id=i, start=.2, end=.7); b("object.set_duration", id=i, duration=4)
    j = b.add("burst", 1, .3, 1); b("object.set_speed", id=j, ratio=1.25); b("object.set_loop", id=j, enabled=True); b("object.set_duration", id=j, duration=3)
def boucle_groupe(b): g = b.group(b.add("click", 0, 0, 1), b.add("tone", 1, .25, .75)); b("object.set_loop", id=g, enabled=True); b("object.set_duration", id=g, duration=3.7)
def boucle_periode(b):  # période non entière, départ hors grille, enfants à cheval sur IN et OUT, 44,1 kHz, vitesse, inversé, fondus
    ids = [b.add("tone", 0, .5037, 2), b.add("tone44", 1, .9071, .9), b.add("click", 2, 1.0137, 1)]
    i = b.add("burst", 3, .7, 1.1); b("object.set_speed", id=i, ratio=1.25); b("object.set_fade", id=i, **{"in": .1, "out": .2}); ids.append(i)
    i = b.add("tone", 4, 1.2, .3); b("object.set_reversed", id=i, reversed=True); ids.append(i)
    g = b.group(*ids); b("object.set_loop", id=g, enabled=True); b("object.set_loop_range", id=g, start=.30001, end=.93337); b("object.set_duration", id=g, duration=3.9); b("object.set_fade", id=g, **{"in": .3, "out": .4})
def boucle_fx(b):       # latence dans un enfant et sur le groupe, courbes de l'enfant et du groupe, envoi vers un aux du dehors
    a = b.aux(0, 5, 6); b.par(b.fx(a, LOWPASS), "cut", .3); i = b.add("burst", 0, .25, 1.2); b.fx(i, LIMITER); j = b.add("tone", 1, .4, 1); b.auto(j, "volume", ((0, -12), (.5, 0), (.9, -12, 1)))
    k = b.add("click", 2, .25, 1); b.send(k, a, -3); g = b.group(i, j, k); b.fx(g, LIMITER); b("object.set_loop", id=g, enabled=True); b("object.set_duration", id=g, duration=4.1); b.auto(g, "pan", ((0, -1), (4, 1)))
def boucle_imbriquee(b):  # une boucle dans une boucle, le tout sous le zéro
    g = b.group(b.add("click", 0, .5, .3), b.add("tone", 1, .6, .2)); b("object.set_loop", id=g, enabled=True); b("object.set_duration", id=g, duration=1.3)
    h = b.group(g, b.add("burst", 3, .9, 1.4)); b("object.set_loop", id=h, enabled=True); b("object.set_duration", id=h, duration=5); b("object.move", id=h, start=-.77)
def boucle_midi(b):     # aucune note tenue à la jointure : Tracktion ne l'éteint pas quand l'objet porte l'instrument
    i = midi(b); g = b.group(i, b.add("click", 1, 0, 1)); b("object.set_loop", id=g, enabled=True); b("object.set_loop_range", id=g, start=0, end=2.56); b("object.set_duration", id=g, duration=4.9)
def groupe_rogne(b):    # groupe rogné sans boucle : l'envoi et l'effet d'un enfant s'arrêtent avec lui
    a = b.aux(0, 5, 4); b.par(b.fx(a, LOWPASS), "cut", .3); i = b.add("tone", 0, 0, 3); b.send(i, a, -6); j = b.add("burst", 1, 0, 3); b.fx(j, LIMITER); b.send(j, a, -9, "pre_fader")
    g = b.group(i, j); b("object.trim", id=g, start=.6123, duration=1.2391)
def midi(b, loop=False):
    i = b("midi.create_clip", start=0, end=3, lane=0)["id"]
    for n, p in enumerate((60, 64, 67, 72, 48)): b("midi.add_note", id=i, pitch=p, start_beat=n * .75, length_beats=1, velocity=60 + 12 * n)
    b("instrument.set", id=i, identifier=DLS, format="AudioUnit"); return i
def midi_expr(b): i = midi(b); b("midi.set_expression", id=i, kind="bend", points=[[0, 0], [2, 4000], [4, -4000]]); b("midi.set_expression", id=i, kind="cc1", points=[[0, 0], [3, 127]])
def midi_boucle(b): i = midi(b); b("object.set_loop", id=i, enabled=True); b("object.set_duration", id=i, duration=7)
def notes(b, i, *l):
    for p, at, n in l: b("midi.add_note", id=i, pitch=p, start_beat=at, length_beats=n, velocity=50 + p % 60)
def clip_midi(b, lane, start, end, *l): i = b("midi.create_clip", start=start, end=end, lane=lane)["id"]; notes(b, i, *l); return i
def dls(b, i): b("instrument.set", id=i, identifier=DLS, format="AudioUnit"); return i
def midi_bords(b):      # rogné à gauche (note masquée), note au-delà de la fin, départ hors grille, même hauteur qui se chevauche, fondu de sortie, envoi, effet
    i = dls(b, clip_midi(b, 0, .3107, 2.7, (60, 0, 1), (64, .5, 1.4), (67, 1.3, .7), (67, 1.6, 1), (55, 3, 4))); b("object.trim", id=i, start=.7331, duration=1.4)
    a = b.aux(0, 5, 6); b.par(b.fx(a, LOWPASS), "cut", .3); j = dls(b, clip_midi(b, 1, 1.0113, 3, (72, 0, .7), (48, 1, 6))); b("object.set_fade", id=j, **{"in": .1, "out": .3}); b.send(j, a, -6)
def midi_latence(b):    # un synthé suivi d'un effet à latence : comparé blocs alignés (verify.py)
    b.fx(dls(b, clip_midi(b, 1, 1, 3, (72, 0, .7), (48, 1, 6))), LIMITER)
def midi_boucle_in(b):  # IN et OUT hors grille, note à cheval sur les deux ; puis rogné : IN avant le bord gauche
    for n, at in enumerate((.1037, .5)):
        i = dls(b, clip_midi(b, n, at, at + 2, (60 + n, 0, 1), (64, .8, .5), (71, 1.3, 2), (52, 2.4, .3))); b("midi.set_expression", id=i, kind="cc1", points=[[0, 20], [1, 90], [2, 0]])
        b("object.set_loop", id=i, enabled=True); b("object.set_loop_range", id=i, start=.31, end=.9371); b("object.set_duration", id=i, duration=3.1)
        if n: b("object.trim", id=i, start=.8893, duration=2.2)
def midi_groupe(b):     # l'instrument sur un groupe rogné au milieu d'une note : deux clips, un sous-groupe
    c = clip_midi(b, 0, .2, 2, (60, 0, 3), (67, 1, .5)); b("midi.set_expression", id=c, kind="bend", points=[[0, 9000], [1, 12000], [3, 5000]])
    d = b.group(clip_midi(b, 1, .5, 2.6, (48, 0, 1), (72, 1.2, 1.7)), clip_midi(b, 2, 1, 2, (76, .3, .4)))
    g = dls(b, b.group(c, d)); b("object.trim", id=g, start=.7113, duration=1.6)
def midi_tour(b):       # groupe bouclé à instrument, une note pile sur IN : elle tombe à chaque tour au milieu d'un bloc
    g = b.group(clip_midi(b, 0, .2137, 1.3, (60, 0, .5), (64, 1, .6)), clip_midi(b, 1, .2137, 1.3, (48, 0, 1.9))); dls(b, g); b("object.set_loop", id=g, enabled=True, **{"in": 0, "out": 1.0863}); b("object.trim", id=g, start=.2137, duration=4)
def midi_presse(b):     # pressions, pédale, autres contrôleurs ; un clip désaccordé puis un clip nu sur le même instrument
    c = clip_midi(b, 0, 0, 1.5, (60, 0, 1), (64, .5, .2), (67, 1, .5))
    for k, v in (("pressure", [[0, 0], [1, 100]]), ("poly60", [[.2, 90], [.8, 10]]), ("cc64", [[.4, 127], [2, 0], [2.5, 127]]), ("cc7", [[0, 100], [1.5, 60]]), ("bend", [[1, 16000]])): b("midi.set_expression", id=c, kind=k, points=v)
    dls(b, b.group(c, clip_midi(b, 0, 1.6, 3, (62, 0, 1), (65, 1.2, .5))))
def consolide(b): g = b.group(b.add("tone", 0, 0), b.add("burst", 1, .5)); b.par(b.fx(g, LOWPASS), "cut", .2); b("consolidate.make", id=g); b("wait_idle")
def bus_infini(b): a = b.aux(0, 2, 3); b("object.set_infinite", id=a, on=True); b.fx(a, DELAY); b.send(b.add("burst", 0, 1), a, -3)
def temps_negatif(b): g = b.group(b.add("tone", 0, 1), b.add("click", 1, 1.5, 1)); b("object.move", id=g, start=-.8)
def dense(b):
    a = b.aux(0, 8, 14); b.fx(a, REVERB); ids = []
    for n in range(24):
        i = b.add(("tone", "burst", "click", "tone44")[n % 4], n % 12, (n * .37) % 5, 1 + n % 3 * .6); ids.append(i)
        b("object.set_gain", ids=[i], db=-14 - n % 5); b("object.set_pan", ids=[i], pan=(n % 7 - 3) / 3); b("object.set_fade", id=i, **{"in": .05, "out": .1})
        if n % 3 == 0: b.par(b.fx(i, LOWPASS), "cut", .2 + n / 60)
        if n % 6 == 1: b.fx(i, LIMITER)
        if n % 4 == 2: b.send(i, a, -12)
    g = b.group(*ids[:6]); b.comp(g); b.group(g, *ids[6:9])
def cle(b, host, plugin, source): b("plugin.set_sidechain", host=host, plugin=plugin, source=source)
def wet(b, i, aux): return next(x["chain_host"] for x in b("send.list", id=i)["sends"] if x["aux"] == aux)
def cle_croisee(b):     # d'un groupe à l'autre, latence des deux côtés, effet à clé au milieu de sa chaîne, source rognée et fondue
    i = b.add("tone", 0, 0); b.fx(i, LIMITER); p = b.comp(i); b.par(b.fx(i, LOWPASS), "cut", .4); g = b.group(i, b.add("click", 1, .1, 2)); b.fx(g, LIMITER)
    k = b.add("burst", 2, .3, 2.2); b.fx(k, LIMITER); b.fx(k, LIMITER); b("object.set_fade", id=k, **{"in": .3, "out": .4}); b("object.set_gain", ids=[k], db=4); h = b.group(k, b.add("click", 3, .5, 1)); cle(b, i, p, k)
    q = b.comp(h); cle(b, h, q, b.add("burst", 5, .5, 1.3)); b("object.trim", id=h, start=.448, duration=1.9)
def cle_stems(b):       # un stem poussé par un autre, une piste par un stem
    ids = []
    for n, nm in enumerate("AB"): r = b("stem.add", name=nm); ids.append(r.get("id") or r["stem"]["id"])
    x = b.add("burst", 0, .2, 2.4); y = b.add("tone", 1, 0); b("stem.assign", stem=ids[0], ids=[x]); b("stem.assign", stem=ids[1], ids=[y]); b("plugin.add_gain_stage", host=ids[0], face="gain", gain_db=5)
    b.fx(ids[0], LIMITER); cle(b, ids[1], b.comp(ids[1]), ids[0]); z = b.add("tone", 2, 0, 2.4); cle(b, z, b.comp(z), ids[1])
    b.group(b.add("click", 3, .05, 2.5), b.add("burst", 4, .6, 1))
def cle_rack(b):        # dans une voix de rack, après une latence
    i = b.add("tone", 0, 0); b.par(b.fx(i, LOWPASS), "cut", .5); b.fx(i, LIMITER); k = block(b("plugin.branch", host=i)); b.drop(i, b.fx(i, LIMITER), k); p = b.comp(i); b("plugin.drop_at", **{"from": i}, host=i, plugin=p, series={"voice": k, "index": 1}, at=1)
    cle(b, i, p, b.add("burst", 1, .3, 2.5))
def cle_boucle(b):      # la source tourne dans un groupe bouclé, l'effet est dehors ; puis l'inverse
    g = b.group(b.add("burst", 0, .1, .6), b.add("click", 1, 0, .7)); b("object.set_loop", id=g, enabled=True); b("object.set_duration", id=g, duration=3.3)
    i = b.add("tone", 3, 0); b.fx(i, LIMITER); cle(b, i, b.comp(i), g)
    j = b.add("tone", 4, .2, .8); p = b.comp(j); h = b.group(j, b.add("click", 5, .2, .8)); b("object.set_loop", id=h, enabled=True); b("object.set_duration", id=h, duration=2.5); cle(b, j, p, b.add("burst", 7, 0, 2.9))
def envois_fx(b):       # des plugins sur l'envoi, à chacune des quatre positions : latence, queue, courbe de niveau
    a = b.aux(0, 5, 6); b.par(b.fx(a, LOWPASS), "cut", .5)
    for n, p in enumerate(("input", "pre_fader", "post_fader", "chain")):
        i = b.add("burst", n, n * .3, 1.5); b("object.set_gain", ids=[i], db=-9); b("object.set_pan", ids=[i], pan=.4 * n - .5); b("object.set_fade", id=i, **{"in": .2, "out": .3}); q = b.fx(i, LOWPASS); b.par(q, "cut", .3); b.fx(i, LIMITER)
        b("send.create", id=i, aux=a, position=p, **({"after_plugin": q} if p == "chain" else {})); b("send.set_level", id=i, aux=a, db=-6); w = wet(b, i, a)
        b.fx(w, (LIMITER, DELAY, LIMITER, LOWPASS)[n]); n % 2 and b.comp(w)
def envois_fx_groupe(b):  # un groupe rogné et un enfant émettent ; niveau sous courbe
    a = b.aux(0, 5, 6); i = b.add("tone", 0, 0, 3); b.send(i, a, -6); w = wet(b, i, a); b.fx(w, LIMITER); b.auto(i, "send:" + a, ((0, -6), (.9, -6), (1.5, 0), (2.5, -20)))
    g = b.group(i, b.add("burst", 1, 0, 3)); b.send(g, a, -9, "pre_fader"); b.par(b.fx(wet(b, g, a), LOWPASS), "cut", .3); b("object.trim", id=g, start=.608, duration=1.7391)
def envoi_marque(b):    # entre deux plugins, sans plugin d'envoi ; et un envoi muet, un éteint
    a = b.aux(0, 5, 4); i = b.add("burst", 0, .2, 2); q = b.fx(i, LIMITER); b.comp(i); b.fx(i, LIMITER); b("send.create", id=i, aux=a, position="chain", after_plugin=q); b("send.set_level", id=i, aux=a, db=-4)
    j = b.add("tone", 1, 0, 2); b.send(j, a, -6); b("send.enable", id=j, aux=a, enabled=False); b.add("click", 2, .01)
def muets_herites(b):   # muet : l'enfant, son groupe, son stem ; ce que deviennent son envoi et la clé qu'il donne
    a = b.aux(0, 5, 9); ids = []
    for n in range(3): i = b.add("burst", n, n * .4, 1.5); b.send(i, a, -6 - n); ids.append(i)
    b("object.set_mute", ids=[ids[0]], muted=True); g = b.group(ids[1], b.add("click", 3, 0, 1)); b("object.set_mute", ids=[g], muted=True)
    r = b("stem.add", name="M"); s = r.get("id") or r["stem"]["id"]; b("stem.assign", stem=s, ids=[ids[2]]); b("stem.mute", id=s, muted=True)
    for n, k in enumerate(ids): j = b.add("tone", 5 + n, n * .8, .7); b("object.set_gain", ids=[j], db=-3 * n); cle(b, j, b.comp(j), k)
def cle_groupe_enfant(b):  # un groupe poussé par son propre enfant
    k = b.add("burst", 0, .1, 2.4); b("object.set_gain", ids=[k], db=6); g = b.group(k, b.add("tone", 1, 0)); cle(b, g, b.comp(g), k)
def cle_stem_membre(b):    # un stem poussé par un de ses objets
    k = b.add("burst", 0, .1, 2.4); b("object.set_gain", ids=[k], db=6); y = b.add("tone", 1, 0); r = b("stem.add", name="A"); s = r.get("id") or r["stem"]["id"]; b("stem.assign", stem=s, ids=[k, y]); cle(b, s, b.comp(s), k)
def cle_main(b):           # le Main poussé par un objet
    k = b.add("burst", 0, .1, 2.4); b("object.set_gain", ids=[k], db=6); b.add("tone", 1, 0); m = next(s["id"] for s in b("stem.list")["stems"] if s["name"] == "Main"); cle(b, m, b.comp(m), k)
PROJECTS = [clip_brut, clip_44k, fondus, gain_pan_mute, canaux, chaine, latence, etage_gain, groupes, groupe_latence, groupe_fenetre,
            envois, aux_vers_aux, stems, sidechain, parallele, rack_imbrique, rack_muet, rack_envois, bacs, trims, mono, automation, automation_groupe, auto_envoi, auto_etages, effets, effet_chorus, effets_auto, auto_points, auto_latence, varispeed, vitesses, inverse, inverse_varie, courbe_vitesse, courbe_varie,
            boucle, boucle_groupe, boucle_periode, boucle_fx, boucle_imbriquee, boucle_midi, groupe_rogne, cle_croisee, cle_stems, cle_rack, cle_boucle, cle_groupe_enfant, cle_stem_membre, cle_main, envois_fx, envois_fx_groupe, envoi_marque, muets_herites, midi, midi_expr, midi_boucle, midi_bords, midi_latence, midi_boucle_in, midi_groupe, midi_tour, midi_presse, consolide, bus_infini, temps_negatif, dense]

# ---------------------------------------------------------------- instance neuve et isolée
class App:
    def __init__(s, o, name):
        s.w = "/tmp/oref-%d-%s" % (os.getpid(), name); shutil.rmtree(s.w, ignore_errors=True); os.makedirs(s.w + "/h/Library")
        subprocess.run(["cp", "-Rc", os.path.expanduser("~/Library/objekat"), s.w + "/h/Library/objekat"], stderr=subprocess.DEVNULL)
        # Les plugins tiers cherchent leur licence et leurs réglages dans le dossier personnel : sans elle, Valhalla et elysia laissent passer le son sec.
        # Copie locale (clone APFS), effacée avec le reste. OREF_VENDORS=1 seulement.
        if os.environ.get("OREF_VENDORS"):
            H = os.path.expanduser("~/Library/"); V = ("valhalla", "plugin alliance", "com.plugin", "com.fabfilter", "fabfilter", "com.izotope", "izotope", "com.goodhertz", "com.soundtoys", "softube", "com.softube", "universal audio", "com.uaudio", "waves audio", "com.waves", "com.arturia", "arturia", "sonnox", "voxengo")
            os.makedirs(s.w + "/h/Library/Audio/Plug-Ins", exist_ok=True)      # elysia refuse de s'ouvrir sans ce dossier
            for d in ("Preferences", "Application Support"):
                os.makedirs(s.w + "/h/Library/" + d, exist_ok=True)
                for x in os.listdir(H + d):
                    if x.lower().startswith(V): subprocess.run(["cp", "-Rc", H + d + "/" + x, s.w + "/h/Library/" + d + "/"], stderr=subprocess.DEVNULL)
        env = dict(os.environ, HOME=s.w + "/h", CFFIXED_USER_HOME=s.w + "/h", LLVM_PROFILE_FILE="/dev/null")
        s.p = subprocess.Popen([o.app + "/Contents/MacOS/objekat", "--headless", "--api", os.environ.get("OREF_AUDIO", "--no-audio"), "--no-recent", "--language=en", *(os.environ.get("OREF_ARGS", "") + ("" if "--engine=" in os.environ.get("OREF_ARGS", "") else " --engine=tracktion")).split(),
            "--socket=" + s.w + "/s"], env=env, stdout=open(s.w + "/log", "w"), stderr=subprocess.STDOUT, start_new_session=True)
    def __enter__(s):
        t = time.time()
        while not os.path.exists(s.w + "/s"):
            if time.time() - t > 120 or s.p.poll() is not None: raise RuntimeError("l'app ne démarre pas : " + s.w)
            time.sleep(.1)
        time.sleep(.5); s.c = ObjekatClient(s.w + "/s", timeout=300); s.c.__enter__(); return s.c
    def __exit__(s, *e):
        try: s.c.__exit__(None, None, None)
        except Exception: pass
        try: os.killpg(s.p.pid, signal.SIGTERM); s.p.wait(8)
        except (OSError, subprocess.TimeoutExpired):
            try: os.killpg(s.p.pid, signal.SIGKILL)
            except OSError: pass
        if e[0] is None: shutil.rmtree(s.w, ignore_errors=True)

def build(o, f):
    n = f.__name__; d = o.work + "/projects/" + n; shutil.rmtree(d, ignore_errors=True); sources(d + "/samples")
    with App(o, "b" + n) as c:
        c.send("project.new"); c.send("project.save_as", {"path": d + "/" + n + ".objekat"}); b = B(c, d); f(b)
        c.send("wait_idle"); c.send("project.save"); objs = c.send("object.list")
    return "%d objets" % len(objs.get("objects", objs.get("items", [])))

def render(o, f):
    n = f.__name__; os.makedirs(o.work + "/" + o.tag, exist_ok=True); out = o.work + "/%s/%s.wav" % (o.tag, n)
    d = o.work + "/projects/" + n; src = d + "/" + n + ".objekat"
    if not os.path.exists(src): src = d + "/" + n + "/" + n + ".objekat"
    if os.path.exists(out): os.remove(out)
    with App(o, o.tag + n) as c:
        c.send("project.open", {"path": src}); c.send("wait_idle")
        j = c.send("export.run", {"path": out, "format": "wav", "sample_rate": SR, "bit_depth": 24, "dithering": False, "start": 0, "end": 8 if n in ("dense", "midi_boucle") else 5, "background": True})
        r = c.send("job.wait", {"id": j["job_id"], "timeout_ms": 240000})
    if not os.path.exists(out): raise RuntimeError("pas de fichier : %s" % json.dumps(r)[:400])
    x, sr = read(out); return "%d éch., crête %.1f dBFS, %s" % (x.shape[1], db(np.abs(x).max()), hashlib.sha256(x.tobytes()).hexdigest()[:12])

# ---------------------------------------------------------------- comparaison
def read(p):
    with wave.open(p, "rb") as w: ch, sw, sr, n = w.getparams()[:4]; raw = np.frombuffer(w.readframes(n), np.uint8)
    assert sw == 3, "attendu 24 bits"
    b = raw.reshape(-1, 3).astype(np.int32); i = b[:, 0] | b[:, 1] << 8 | b[:, 2] << 16; i -= (i & 0x800000) << 1
    return i.reshape(-1, ch).T / 2.0 ** 23, sr
def db(v): return 20 * np.log10(v) if v > 0 else float("-inf")
def diff(a, b):
    """dict : identique ?, écart max et RMS (dBFS), 1er échantillon différent, décalage et gain apparents."""
    if a.shape != b.shape: return {"same": False, "note": "tailles %s / %s" % (a.shape, b.shape), "max": 0.}
    d = np.abs(a - b)
    if not d.any(): return {"same": True, "max": float("-inf")}
    m = a.sum(0); k = b.sum(0); N = 1 << int(np.ceil(np.log2(2 * len(m))))
    x = np.fft.irfft(np.conj(np.fft.rfft(m, N)) * np.fft.rfft(k, N), N); l = int(np.argmax(np.abs(x))); l = l - N if l > N // 2 else l
    return {"same": False, "max": round(db(d.max()), 1), "rms": round(db(np.sqrt((d ** 2).mean())), 1), "first": int(np.argmax(d.max(0) > 0)),
            "lag": l, "gain_db": round(db(np.sqrt((b ** 2).mean() / max((a ** 2).mean(), 1e-30))), 4)}

if __name__ == "__main__":
    a = argparse.ArgumentParser(); a.add_argument("cmd", choices=["build", "render", "compare", "selftest"]); a.add_argument("names", nargs="*")
    a.add_argument("--app"); a.add_argument("--work", required=True); a.add_argument("--tag", default="A"); a.add_argument("--jobs", type=int, default=3)
    a.add_argument("--tol", type=float, default=float("-inf"), help="écart max toléré, dBFS (défaut : identique au bit près)")
    a.add_argument("--skip", type=int, default=0, help="ignorer les N premiers échantillons (voir « début d'export » dans le rapport)")
    o = a.parse_intermixed_args(); o.work = os.path.abspath(o.work); bad = 0
    if o.cmd in ("build", "render"):
        o.app = os.path.abspath(o.app); fs = [f for f in PROJECTS if not o.names or f.__name__ in o.names]
        def go(f):
            t = time.time()
            try: return f.__name__, True, (build if o.cmd == "build" else render)(o, f), time.time() - t
            except Exception as e: return f.__name__, False, "%s %s" % (repr(e), getattr(e, "details", "") or ""), time.time() - t
        with ThreadPoolExecutor(o.jobs) as ex:
            for n, ok, m, s in ex.map(go, fs): bad += not ok; print("%-5s %-18s %5.1fs  %s" % ("ok" if ok else "ÉCHEC", n, s, m), flush=True)
    elif o.cmd == "compare":
        A, C = o.names[:2]
        for f in PROJECTS:
            p, q = (o.work + "/%s/%s.wav" % (t, f.__name__) for t in (A, C))
            if not (os.path.exists(p) and os.path.exists(q)): bad += 1; print("ABSENT %s" % f.__name__); continue
            r = diff(read(p)[0][:, o.skip:], read(q)[0][:, o.skip:]); ok = r["same"] or r["max"] <= o.tol; bad += not ok; print("%-5s %-18s %s" % ("ok" if ok else "DIFF", f.__name__, "identique" if r["same"] else r))
    else:
        for f in PROJECTS:
            p = o.work + "/%s/%s.wav" % (o.names[0], f.__name__)
            if not os.path.exists(p): continue
            x = read(p)[0]; q = lambda y: np.round(y * 2 ** 23) / 2 ** 23
            r1 = diff(x, np.roll(x, 1, 1)); r2 = diff(x, q(x * 10 ** (.1 / 20))); one = x.copy(); one[0, x.shape[1] // 2] += 2 ** -23; r3 = diff(x, one)
            ok = not r1["same"] and r1["lag"] == 1 and not r2["same"] and abs(r2["gain_db"] - .1) < .002 and not r3["same"]
            bad += not ok; print("%-5s %-18s décalage vu %s, gain vu %s dB, 1 LSB vu %s" % ("ok" if ok else "RATÉ", f.__name__, r1.get("lag"), r2.get("gain_db"), not r3["same"]))
    print("%d problème(s)" % bad); sys.exit(bad > 0)
