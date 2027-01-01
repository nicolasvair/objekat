#!/usr/bin/env python3
"""Les deux apps devant les mêmes gestes : même réponse, et même projet après chacun (docs/portage/lot-2.md, point 5).

    memes_gestes.py APP_SWIFT APP_RUST [SUITE ...]

Sur Mac. Ni fenêtre, ni son, ni vraie carte ; dossier d'utilisateur jetable. Chaque suite part d'un projet d'essai. Les différences voulues sont
celles d'aller_retour.py. Dans un geste, « <ici> » est le dossier de l'app (les sons d'essai y sont) et « $1 » le premier objet que la suite a posé.
"""
import json, os, random, re, shutil, subprocess, sys, wave
import aller_retour
from aller_retour import App, FIX, diff, normal

G, SON, INFINI, NOTES = ("000000%02X-0000-4000-8000-0000000000%02X" % (n, n) for n in (0x67, 0x64, 0x6C, 0x66))
VITE = [{"at": 0, "bpm": 90}, {"at": 8, "bpm": 180}, {"at": 8, "bpm": 60}]


def carte(r):
    """Une carte au hasard : rampes, sauts, mesures."""
    points, at = [], 0
    for _ in range(r.randint(1, 4)):
        points.append({"at": at, "bpm": r.choice([60, 97.5, 120, 180, 12, 400])}); at += r.choice([0, 2, 4, 7.5])
    return dict(points=points, signatures=[{"at": 0, "numerator": r.choice([3, 4, 7]), "denominator": r.choice([4, 8])}, {"at": r.choice([6, 9, 12]), "numerator": 5, "denominator": 4}])


def sons(ici):
    """Les sons d'essai : stéréo, mono, et les mêmes en AIFF et FLAC. Quinze blocs de FLAC tout juste : l'app Swift compte le dernier entier, même à moitié plein."""
    for nom, canaux in (("stereo", 2), ("mono", 1)):
        with wave.open("%s/%s.wav" % (ici, nom), "wb") as w: w.setparams((canaux, 2, 44100, 0, "NONE", "")); w.writeframes(bytes(2 * canaux * 15 * 4608))
    for fin, options in (("aiff", "-f AIFF -d BEI16"), ("flac", "-f flac -d flac")):
        subprocess.run(["afconvert", *options.split(), ici + "/stereo.wav", ici + "/stereo." + fin], check=True)


def reglages():
    """Poser, sélectionner, régler, enlever. Rien ne se recouvre : les chevauchements sont à l'étape C."""
    S, MIDI, KICK, AUX, INST, IMAGE, B, VIDE = ("000000%s-0000-4000-8000-0000000000%s" % (n, n) for n in ("64", "66", "68", "05", "69", "6A", "6D", "6B"))
    INCONNU = "000000EE-0000-4000-8000-0000000000EE"; W = "<ici>/stereo.wav"
    add = lambda **p: ("object.add", p)
    yield "poser", "format-59", [add(path=W, start=7), add(path=W, lane=1, start=2.5, name="un"), add(path="<ici>/stereo.aiff", lane=2, start=-3), add(path="<ici>/stereo.flac", lane=3, duration=.5),
        add(path="<ici>/non.wav"), add(path=W, duration=0), add(), add(path="<ici>/mono.wav", lane=6, name=""), ("object.list", {}), ("object.get", dict(id="$2")), ("edit.undo", {}), ("edit.undo", {}), ("edit.redo", {})]
    yield "poser dans un groupe", "complet", [add(path=W, group=VIDE), add(path=W, group=VIDE, start=-2), add(path=W, group=VIDE, lane=7, start=3), add(path=W, group=S), add(path=W, group=INCONNU), add(path=W, group=G),
        add(path=W, lane=2, start=30), add(path=W, lane=3, start=40), add(path=W, lane=4, start=50), add(path=W, lane=5, start=60), add(path=W, lane=6, start=70), add(path=W, lane=8, start=80), add(path=W, lane=40, start=90), ("object.list", {}),
        ("edit.undo", {}), ("edit.undo", {}), ("edit.redo", {})]
    get = ("selection.get", {})
    yield "sélection", "complet", [get, ("selection.set", dict(ids=[S, MIDI])), ("selection.set", dict(ids=[G, MIDI, KICK])), ("selection.set", dict(ids=S)), ("selection.set", dict(ids=[INCONNU])), ("selection.set", dict(ids=[3])), ("selection.set", {}), get,
        ("selection.set", dict(ids=[MIDI, KICK])), ("selection.all", {}), ("selection.clear", {}), ("selection.all", {}), ("selection.set", dict(ids=[])), ("selection.clear", {}), ("selection.delete", {}), ("object.remove", {}),
        ("selection.all", {}), ("selection.delete", {}), get, ("edit.undo", {}), ("selection.set", dict(ids=[KICK, S])), ("selection.delete", {}), ("edit.undo", {}), ("edit.redo", {})]
    yield "enlever", "complet", [("object.remove", dict(ids=[S])), ("object.remove", dict(ids=[KICK, INST])), ("object.remove", dict(ids=[INCONNU])), ("object.remove", dict(ids=[G, MIDI])), ("object.remove", dict(ids=[AUX])), ("selection.get", {}),
        ("edit.undo", {}), ("edit.undo", {}), ("edit.undo", {}), ("edit.undo", {}), ("edit.redo", {})]
    yield "gain et panoramique", "complet", [("object.set_gain", dict(db=-3.26, ids=[S, KICK])), ("selection.get", {}), ("object.set_gain", dict(db=-3.26, ids=[S, KICK])), ("object.set_gain", dict(db=2.04, relative=True)), ("object.set_gain", dict(db=90)), ("object.set_gain", dict(db=-200, ids=[S])),
        ("object.set_gain", dict(db=90, relative=True)), ("object.set_gain", dict(ids=[S])), ("object.set_gain", dict(db=1, ids=[])), ("object.set_gain", dict(db=1, ids=[INCONNU])), ("object.set_pan", dict(pan=.333, ids=[S])), ("object.set_pan", dict(pan=3, ids=[S, G])), ("object.set_pan", dict(pan=.5)),
        ("object.adjust_pan", dict(by=-.27, ids=[S])), ("object.adjust_pan", dict(by=-.123, fine=True, ids=[S, S])), ("object.adjust_pan", dict(by=9, ids=[KICK])), ("selection.clear", {}), ("object.set_pan", dict(pan=0)), ("object.set_mute", dict(ids=[S, G])), ("object.set_mute", dict(muted=True, ids=[S, G])),
        ("object.set_mute", dict(muted=True, ids=[S, G])), ("object.set_mute", dict(ids=[S])), ("object.get", dict(id=S))] + [("edit.undo", {})] * 8 + [("edit.redo", {})] * 3
    yield "couleurs et noms", "complet", [("object.set_color", dict(ids=[S], color_hex="#ff8a00")), ("object.set_color", dict(ids=[S, INST], color_index=3)), ("object.set_color", dict(ids=[S], color_index=16)), ("object.set_color", dict(ids=[S], color_hex="#12345")), ("object.set_color", dict(ids=[S], color_hex=None, color_index=None)),
        ("object.set_color", dict(color_index=1)), ("object.rename", dict(id=S, name="Basse")), ("object.rename", dict(id=S, name="")), ("object.rename", dict(id=INST, name="Boucle")), ("object.rename", dict(id=INST, name="")), ("object.rename", dict(id=G, name="")), ("object.rename", dict(id=INCONNU, name="a")), ("object.rename", dict(id=S)),
        ("object.rename_many", dict(ids=[B, S, KICK, MIDI], name=" prise ")), ("object.rename_many", dict(ids=[B, S], name="  ")), ("object.rename_many", dict(ids=[B, INCONNU], name="x")), ("edit.undo", {}), ("edit.undo", {}), ("edit.redo", {})]
    formes = [dict(id=KICK, **{"in": f}) for f in ("convex", "concave", "sCurve", "sCurveInverse", "linear", "rond")]
    yield "fondus", "complet", [("object.set_fade", {"id": S, "in": 1}), ("object.set_fade", dict(id=S, out=4)), ("object.set_fade", {"id": S, "in": 3, "out": 3}), ("object.set_fade", dict(id=S, out=90)), ("object.set_fade", {"id": S, "in": -1}), ("object.set_fade", dict(id=S)), ("object.set_fade", {"id": INCONNU, "in": 1})] + [
        ("object.set_fade_curve", f) for f in formes] + [("object.set_fade_curve", dict(id=KICK, in_bend=.4, **{"in": "convex"})), ("object.set_fade_curve", dict(id=KICK, in_bend=.7)), ("object.set_fade_curve", dict(id=KICK, out="sCurve", out_bend=.25)), ("object.set_fade_curve", dict(id=KICK, out_bend=2)), ("object.set_fade_curve", dict(id=KICK))] + [("edit.undo", {})] * 4 + [("edit.redo", {})]
    yield "sens, source et canaux", "complet", [("object.set_reversed", dict(id=S)), ("object.set_reversed", dict(id=S, reversed=False)), ("object.set_reversed", dict(id=S, reversed=True)), ("object.set_reversed", dict(id=KICK)), ("object.set_reversed", dict(id=KICK)), ("object.set_reversed", dict(id=MIDI)), ("object.set_reversed", dict(id=IMAGE)),
        ("object.set_source_offset", dict(id=S, offset=1.25)), ("object.set_source_offset", dict(id=S, offset=-4)), ("object.set_source_offset", dict(id=S, offset=40)), ("object.set_source_offset", dict(id=KICK, offset=3)), ("object.set_source_offset", dict(id=KICK, offset=40)), ("object.set_source_offset", dict(id=KICK, offset=-1)),
        ("object.set_source_offset", dict(id=AUX, offset=1)), add(path=W, lane=30), add(path="<ici>/mono.wav", lane=31)] + [("object.set_channel_mode", dict(id=i, mode=m)) for i, m in
        (("$1", "l"), ("$1", "c"), ("$1", "c"), ("$1", "x"), ("$1", "lr"), ("$2", "l"), ("$2", "lr"), (MIDI, "l"), (INST, "r"), (KICK, "r"), (KICK, "lr"), (MIDI, "lr"))] + [("edit.undo", {})] * 5 + [("edit.redo", {})] * 2
    tous = [S, MIDI, KICK, AUX, INST, B, G, VIDE]; sonores = [S, KICK, INST, B]
    for graine in range(8):
        r = random.Random(100 + graine); qui = lambda: r.sample(tous, r.randint(1, 3)); gestes = []
        for i in range(30):
            gestes.append(r.choice([lambda: ("object.set_gain", dict(db=round(r.uniform(-30, 12), 2), relative=r.random() < .5, ids=qui())), lambda: ("object.set_pan", dict(pan=round(r.uniform(-1.2, 1.2), 3), ids=qui())), lambda: ("object.set_mute", dict(ids=qui())),
                lambda: ("object.adjust_pan", dict(by=round(r.uniform(-1, 1), 3), ids=[r.choice(tous)], fine=r.random() < .5)), lambda: ("object.set_fade", {"id": r.choice(tous), r.choice(["in", "out"]): round(r.uniform(0, 5), 3)}), lambda: ("object.set_reversed", dict(id=r.choice(sonores))),
                lambda: ("object.set_source_offset", dict(id=r.choice(sonores), offset=round(r.uniform(-1, 9), 3))), lambda: ("object.set_color", dict(ids=qui(), color_index=r.randint(0, 15))), lambda: ("object.rename", dict(id=r.choice(tous), name=r.choice(["a", "b", ""]))),
                lambda: add(path=W, lane=50 + i, start=r.randint(0, 9)), lambda: ("edit.undo", {}), lambda: ("edit.undo", {}), lambda: ("edit.redo", {})])())
        yield "réglages au hasard %d" % graine, "complet", gestes


def coupes():
    """Déplacer, rogner, couper, recouvrir, croiser."""
    S, MIDI, KICK, AUX, INST, IMAGE, B, VIDE = ("000000%s-0000-4000-8000-0000000000%s" % (n, n) for n in ("64", "66", "68", "05", "69", "6A", "6D", "6B"))
    INCONNU = "000000EE-0000-4000-8000-0000000000EE"; W = "<ici>/stereo.wav"; tous = [S, MIDI, KICK, INST, IMAGE, B, G, VIDE]
    add = lambda **p: ("object.add", p); move = lambda i, **p: ("object.move", dict(id=i, **p)); trim = lambda i, a, d: ("object.trim", dict(id=i, start=a, duration=d))
    fin = lambda i, d: ("object.set_duration", dict(id=i, duration=d)); cut = lambda t, *i, **p: ("object.split_at", dict(seconds=t, ids=list(i), **p)); liste = ("crossfade.list", {})
    annuler = [("edit.undo", {})] * 4 + [("edit.redo", {})] * 4
    for mode in ("bpm", "time"):
        yield "déplacer " + mode, "complet", [("project.set_grid_mode", dict(mode=mode)), move(S, start=3.3), move(S, lane=9), move(S), move(INCONNU, lane=1), move(KICK, start=2.513, lane=2), move(G, start=2), move(G, start=-4, lane=-3), move(MIDI, start=-1.2),
            move(INFINI, lane=8), move(INFINI, lane=0), move(AUX, lane=5), move(AUX, start=3), move(S, lane=5), move(B, start=2.97, snap=True), move(B, start=9.02, snap=True), move(KICK, start=3.1, snap=True), ("project.set_time_lock", dict(locked=True)), move(B, start=7), move(B, lane=12),
            ("project.set_time_lock", dict(locked=False)), ("project.set_tempo_map", dict(points=VITE)), move(G, start=5), move(MIDI, start=7), move(MIDI, start=7, lane=4), ("group.set_own_tempo", dict(id=G, on=False)), move(G, start=1.1), move(MIDI, start=1.3)] + annuler
    yield "rogner", "complet", [trim(S, 1, 2), trim(S, -3, 5), trim(S, 2, 0), trim(KICK, 2.25, .5), trim(KICK, 1.5, 3), trim(MIDI, 1.5, 1), trim(MIDI, .5, 3), fin(MIDI, 4), fin(MIDI, .3), trim(G, 1, 4), fin(G, 30), fin(G, 0), trim(AUX, 1, 1), trim(IMAGE, 13, 1), fin(IMAGE, 5), trim(INST, 9.5, 1), fin(INCONNU, 1)] + annuler
    for plugins in ("link", "copy", "none"):
        for i, t in ((S, 1), (G, 2.25), (G, 1.5), (INST, 10), (IMAGE, 13), (B, 3.5), (AUX, .5), (MIDI, 2)):
            yield "couper %s %s %s" % (plugins, i[6:8], t), "complet", [("selection.set", dict(ids=[i])), cut(t, i, copied_plugins=plugins), ("selection.get", {}), cut(t + .2, i, "$1", copied_plugins=plugins) if 0 else cut(t - .25, i, copied_plugins=plugins)] + annuler[2:6]
    yield "couper à un côté", "complet", [cut(1, S, keep="left"), cut(.5, S, keep="right"), cut(2.5, G, keep="left"), cut(1.5, G, keep="right"), cut(3.5, B, keep="milieu"), cut(3.5, B, copied_plugins="x"), cut(3.5, B, mapping_on_cut="x"), cut(3.5), ("object.split_at", dict(seconds=3.5)), cut(50, B), cut(3.5, B, INST, INCONNU)] + annuler
    yield "couper la fenêtre", "complet", [cut(2.5, G, MIDI, window_only=True), cut(1.25, G, KICK, window_only=True, keep="left"), cut(2.5, KICK, MIDI, B)] + annuler
    yield "recouvrir", "complet", [add(path=W, start=.5), add(path=W, start=2, duration=.3), add(path=W, start=11.5), add(path=W, start=13.2, duration=.4), add(path=W, lane=1, start=2.2, duration=.5), add(path=W, group=G, lane=0, start=1.4, duration=.3), add(path=W, group=G, lane=1, start=1.5),
        add(path=W, lane=1, start=7.5), add(path=W, lane=1, start=-1), add(path=W, lane=5, start=.2, duration=.5), ("object.list", {})] + annuler * 2
    w = lambda l, r, **p: ("crossfade.open", dict(left=l, right=r, **p)); A, C, D = "$1", "$2", "$3"
    pose = [add(path=W, lane=30, start=10), add(path=W, lane=30, start=20), add(path=W, lane=30, start=30), trim(A, 10.3, .9), trim(C, 20.3, .9), trim(D, 30.3, .9), move(A, start=10), move(C, start=10.9), move(D, start=11.8)]
    yield "croiser", "complet", pose + [w(A, C, width=.2), liste, w(C, D, width=5), liste, w(C, A, width=.1, start=10.8), w(A, C, width=.3, start=10.7, pin="start"), w(A, C, width=.3, start=10.7, pin="end"), w(A, C, width=.3, pin="end"), w(A, C, width=.3, start=10.7, pin="x"), w(A, C, width=-1), w(A, C), w(A, D, width=.1), w(A, S, width=.1),
        w(A, INCONNU, width=.1), ("crossfade.open", dict(at=10.9, width=.1, lane=30)), ("crossfade.open", dict(at=10.9, width=.1, lane=29)), ("crossfade.open", dict(width=.1)), ("crossfade.open", dict(at=1, width=.1, container=G)), ("crossfade.open", dict(at=1, width=.1, container=INCONNU)), liste, move(C, start=10.8), liste, trim(C, 10.7, 1), fin(A, 1), liste,
        cut(10.4, A), cut(11.2, C), liste, ("crossfade.close", dict(left=A, right=C)), ("crossfade.close", dict(at=11.8, lane=30)), liste, move(D, start=14), w(C, D, width=.1), w(C, D, width=.1, cross_gap="left"), w(C, D, width=.1, cross_gap="right"), w(C, D, width=.1, cross_gap="x")] + annuler * 2
    sel = lambda l, r, **p: ("crossfade.select", dict(left=l, right=r, **p)); vu = ("crossfade.selection", {}); suppr = ("crossfade.delete_selected", {})
    yield "sélection des croisés", "complet", pose + [w(A, C, width=.2), w(C, D, width=.2), vu, suppr, sel(A, C), sel(C, D, toggle=True), sel(A, C, toggle=True), ("selection.get", {}), ("selection.set", dict(ids=[S])), vu, sel(D, C, extend=True), suppr, liste, ("edit.undo", {}), sel(A, C), sel(C, D, extend=True), ("selection.clear", {}), vu, sel(A, D), sel(A, C), suppr] + annuler
    for graine in range(12):                             # des crossfades qu'on tire dans tous les sens ; rien ne s'y pose en travers
        r = random.Random(900 + graine); gestes = list(pose); d = lambda a, b: round(r.uniform(a, b), 3); paire = lambda: dict(zip(("left", "right"), r.choice([(A, C), (C, D), (C, A)])))
        for i in range(25):
            gestes.append(r.choice([lambda: ("crossfade.open", dict(width=d(0, .6), **paire())), lambda: ("crossfade.open", dict(width=d(0, .6), start=d(10, 12), pin=r.choice(["start", "end"]), **paire())), lambda: ("crossfade.open", dict(width=d(0, .6), cross_gap=r.choice(["left", "right"]), **paire())), lambda: ("crossfade.close", paire()),
                lambda: move(r.choice([A, C, D]), start=d(9.5, 12.5)), lambda: trim(r.choice([A, C, D]), d(9.5, 12.5), d(.1, 1.5)), lambda: fin(r.choice([A, C, D]), d(.1, 1.5)), lambda: cut(d(10, 12), A, C, D), lambda: liste, lambda: ("edit.undo", {})])())
        yield "croisés au hasard %d" % graine, "complet", gestes
    for graine in range(40):
        r = random.Random(500 + graine); gestes = [("project.set_grid_mode", dict(mode=r.choice(["bpm", "time"])))] + ([("project.set_tempo_map", carte(r))] if graine % 3 == 0 else []); t = lambda a=-1, b=14: round(r.uniform(a, b), 3)
        for i in range(25):
            gestes.append(r.choice([lambda: cut(t(0, 12), *r.sample(tous, r.randint(1, 3)), **r.choice([{}, {}, dict(window_only=True), dict(keep=r.choice(["left", "right"]))]), copied_plugins=r.choice(["link", "link", "copy", "none"])), lambda: cut(t(0, 12), *r.sample(tous, 4)),
                lambda: add(path=W, lane=r.randint(0, 4), start=t(), duration=round(r.uniform(.05, 2), 3)), lambda: add(path=W, group=G, lane=r.randint(0, 2), start=t(0, 8), duration=round(r.uniform(.05, 2), 3)), lambda: move(r.choice(tous), start=t(), lane=r.randint(0, 4)), lambda: move(r.choice(tous), start=t()),
                lambda: trim(r.choice(tous), t(), round(r.uniform(.02, 6), 3)), lambda: fin(r.choice(tous), round(r.uniform(.02, 6), 3)), lambda: liste, lambda: ("edit.undo", {}), lambda: ("edit.redo", {})])())
        yield "coupes au hasard %d" % graine, "complet", gestes


def groupes():
    """Grouper, dissoudre, entrer, sortir, boucler, rendre infini, changer la vitesse."""
    S, MIDI, KICK, AUX, INST, IMAGE, B, VIDE = ("000000%s-0000-4000-8000-0000000000%s" % (n, n) for n in ("64", "66", "68", "05", "69", "6A", "6D", "6B"))
    INCONNU = "000000EE-0000-4000-8000-0000000000EE"; W = "<ici>/stereo.wav"; MAIN, VOIX = ("000000%s-0000-4000-8000-0000000000%s" % (n, n) for n in ("01", "02"))
    add = lambda **p: ("object.add", p); gr = lambda *i, **p: ("group.create", dict(ids=list(i), **p)); dis = lambda i: ("group.disband", dict(id=i)); ouvre = lambda i, **p: ("group.expand", dict(id=i, **p))
    entre = lambda i, g, **p: ("group.reparent", dict(ids=[i], group=g, **p)); sort = lambda i, **p: ("group.eject", dict(ids=[i], **p)); vite = lambda i, r: ("object.set_speed", dict(id=i, ratio=r)); inf = lambda i, **p: ("object.set_infinite", dict(id=i, **p))
    boucle = lambda i, **p: ("object.set_loop", dict(id=i, **p)); bornes = lambda i, a, b: ("object.set_loop_range", dict(id=i, start=a, end=b)); trim = lambda i, a, d: ("object.trim", dict(id=i, start=a, duration=d)); fin = lambda i, d: ("object.set_duration", dict(id=i, duration=d))
    move = lambda i, **p: ("object.move", dict(id=i, **p)); cut = lambda t, *i, **p: ("object.split_at", dict(seconds=t, ids=list(i), **p)); liste, sel = ("object.list", {}), ("selection.get", {}); prend = lambda *i: ("selection.set", dict(ids=list(i)))
    annuler = [("edit.undo", {})] * 4 + [("edit.redo", {})] * 4; A, C, D, E = "$1", "$2", "$3", "$4"
    for mode in ("bpm", "time"):
        m = [("project.set_grid_mode", dict(mode=mode))]
        yield "grouper " + mode, "complet", m + [gr(S, IMAGE), gr(S, IMAGE, stem=VOIX), sel, ouvre(A), liste, gr(S), liste, dis(A), liste, gr(MIDI, KICK), liste, sel, dis(C), dis(G), liste, gr(S, KICK), gr(INCONNU), gr(), ("selection.clear", {}), ("group.create", {}), prend(B, INST), ("group.create", {}), dis(B)] + annuler
        yield "dissoudre " + mode, "complet", m + [trim(G, 1.5, 1.2), dis(G), liste, ("edit.undo", {}), trim(G, 2.5, 5), dis(G), ("edit.undo", {}), fin(G, 1.5), cut(1.2, G, window_only=True), dis(G), dis(VIDE), dis(INFINI)] + annuler
        yield "entrer et sortir " + mode, "complet", m + [("project.set_tempo_map", dict(points=VITE)), entre(B, G), entre(B, G, child_lane=3), entre(INST, G, child_lane=1), entre(G, G), entre(G, VIDE), entre(VIDE, G), entre(S, INCONNU), entre(S, INFINI), sort(MIDI), sort(KICK, lane=0), sort(S, lane=9), sort(S), sort(INCONNU), move(G, start=5), entre(MIDI, G), liste] + annuler * 2
    # Sur des lignes libres : l'app Swift laisse deux objets superposés quand la place est prise (M-EDI-09).
    notes = [("midi.create_clip", dict(start=1, end=3.2, lane=30)), ("midi.add_note", dict(id=A, pitch=60, start_beat=1, length_beats=1)), ("midi.add_note", dict(id=A, pitch=200, start_beat=-1, length_beats=0, velocity=300)), ("midi.add_note", dict(id=S, pitch=6, start_beat=1, length_beats=1)), ("midi.create_clip", dict(start=2, end=1)), sel]
    yield "clip MIDI", "complet", notes + [("midi.create_clip", dict(start=-1, end=.1, lane=40)), boucle(A), bornes(A, .5, 1), fin(A, 5), trim(A, 2, 4), cut(3, A), boucle(A), ("midi.add_note", dict(id=MIDI, pitch=61, start_beat=.5, length_beats=.25)), ("midi.create_clip", dict(start=20, end=20.1, lane=3))] + annuler
    yield "boucler", "complet", [boucle(S), boucle(S), boucle(AUX), boucle(INCONNU), bornes(S, 0, 1), boucle(B), bornes(B, .1, .35), bornes(B, 1, 1), fin(B, 4), cut(4.2, B), boucle(B), boucle(IMAGE, enabled=True), boucle(IMAGE, enabled=True), fin(IMAGE, 9), boucle(IMAGE), boucle(G), fin(G, 12), bornes(G, .5, 3), cut(6, G, window_only=True), trim(G, 1.3, 4),
        dis(G), boucle(VIDE), inf(VIDE), boucle(VIDE), bornes(VIDE, 0, 1)] + annuler * 2
    yield "boucle posée", "complet", [add(path=W, lane=30, start=10), trim(A, 10.25, .5), boucle(A), bornes(A, -.1, .3), fin(A, 6), ("object.set_reversed", dict(id=A)), vite(A, .5), fin(A, 9), boucle(A), ("object.set_reversed", dict(id=A)), boucle(A), vite(A, 3), boucle(A)] + annuler * 2
    yield "groupe en boucle dissous", "complet", [add(path=W, lane=30, start=10, duration=.5), add(path=W, lane=31, start=10.5, duration=.5), gr(A, C), boucle(D), fin(D, 7), cut(12.3, D), boucle(D), dis(D), liste] + annuler
    yield "infini", "complet", [inf(S), inf(MIDI), inf(KICK), inf(INCONNU), inf(G), ("group.set_own_tempo", dict(id=G, on=False)), inf(G, on=True), inf(G, on=True), inf(AUX), inf(AUX), inf(VIDE), liste, prend(VIDE, AUX, G), ("object.toggle_infinite", dict(id=AUX)), ("object.toggle_infinite", dict(id=AUX)), ("object.toggle_infinite", dict(id=INFINI)),
        prend(VIDE, S), ("object.toggle_infinite", dict(id=VIDE)), ("object.toggle_infinite", dict(id=S)), ("object.toggle_infinite", dict(id=MIDI)), dis(VIDE)] + annuler * 2
    yield "infinis d'une ligne", "complet", [add(path=W, lane=30, start=10), add(path=W, lane=30, start=12), add(path=W, lane=31, start=12), gr(A), gr(C), ("group.create", dict(ids=[D])), prend(E, "$5"), ("object.toggle_infinite", dict(id=E)), liste, ("object.toggle_infinite", dict(id=E)), inf(E), move(E, lane=2), add(path=W, lane=33), gr(E, S, stem=MAIN)] + annuler * 2
    yield "vitesse", "complet", [vite(S, 2), vite(S, 1), vite(MIDI, 2), vite(INCONNU, 2), vite(KICK, .5), vite(KICK, 90), vite(KICK, 0), vite(KICK, 1), vite(IMAGE, 1.5), vite(INST, .25), vite(INST, 2), add(path=W, lane=30, start=10), add(path=W, lane=30, start=12), ("object.set_fade", {"id": A, "in": .4, "out": .5}), vite(A, .25), vite(A, .5), vite(A, 1), vite(A, .2), ("object.set_fade", dict(id=A, out=.1)),
        vite(A, 1), vite(A, .2), fin(A, 1), vite(A, 1), ("object.set_reversed", dict(id=A)), trim(A, 10.1, .6), vite(A, 2), vite(A, .5), move(C, start=10.9), ("crossfade.open", dict(left=A, right=C, width=.1)), vite(A, .7), vite(C, 2), vite(A, 3)] + annuler * 2
    tous = [S, MIDI, KICK, IMAGE, B, G, VIDE, AUX]
    for graine in range(40):
        r = random.Random(700 + graine); t = lambda a=-1, b=14: round(r.uniform(a, b), 3); un = lambda: r.choice(tous + [A, C, D] * 2)
        gestes = [("project.set_grid_mode", dict(mode=r.choice(["bpm", "time"])))] + ([("project.set_tempo_map", carte(r))] if graine % 3 == 0 else []) + [add(path=W, lane=0, start=5), add(path=W, lane=2, start=6), add(path=W, lane=4, start=7)]
        for i in range(25):
            gestes.append(r.choice([lambda: gr(*sorted({un() for _ in range(r.randint(1, 3))}), stem=MAIN), lambda: dis(r.choice([G, VIDE, "$%d" % r.randint(4, 7)])), lambda: entre(un(), r.choice([G, VIDE]), child_lane=r.randint(0, 2)), lambda: sort(un(), lane=r.randint(0, 9)), lambda: boucle(un()), lambda: bornes(un(), t(-1, 1), t(1, 3)),
                lambda: inf(r.choice([VIDE, AUX, G])), lambda: vite(un(), round(r.uniform(.3, 3), 3)), lambda: trim(un(), t(), round(r.uniform(.05, 6), 3)), lambda: fin(un(), round(r.uniform(.05, 8), 3)), lambda: cut(t(0, 12), un(), window_only=r.random() < .5), lambda: ouvre(r.choice([G, VIDE])), lambda: ("edit.undo", {}), lambda: ("edit.redo", {})])())
        yield "groupes au hasard %d" % graine, "complet", [(c, json.loads(json.dumps(p))) for c, p in gestes]


def zones():
    """La zone de temps, le curseur, la boucle ; effacer, refermer, insérer, dupliquer, grouper et glisser une zone."""
    S, MIDI, KICK, AUX, INST, IMAGE, B, VIDE = ("000000%s-0000-4000-8000-0000000000%s" % (n, n) for n in ("64", "66", "68", "05", "69", "6A", "6D", "6B"))
    INCONNU = "000000EE-0000-4000-8000-0000000000EE"; W = "<ici>/stereo.wav"; MAIN = "00000001-0000-4000-8000-000000000001"; tous = [S, MIDI, KICK, INST, IMAGE, B, G, VIDE]
    z = lambda a, b, *l, **p: ("timesel.set", dict(start=a, end=b, lanes=list(l), **p)); tout = lambda a, b, **p: ("timesel.set", dict(start=a, end=b, all_lanes=True, **p)); regle = lambda a, b, **p: ("timesel.set", dict(start=a, end=b, from_ruler=True, **p))
    ferme = lambda **p: ("timesel.ripple_delete", p); ouvre = lambda **p: ("timesel.insert_time", p); double = lambda **p: ("timesel.duplicate_time", p); efface, repete = ("timesel.delete", {}), ("object.duplicate", {}); sel, lu = ("selection.get", {}), ("transport.state", {})
    prend = lambda *i: ("selection.set", dict(ids=list(i))); grille = lambda m: ("project.set_grid_mode", dict(mode=m)); add = lambda **p: ("object.add", p); glisse = lambda **p: ("debug.timesel_translate", p); ici = lambda l, t=None: ("caret.set", dict(lane=l, **({} if t is None else dict(time=t))))
    annuler = [("edit.undo", {})] * 4 + [("edit.redo", {})] * 4; descend = lambda n: ("timesel.step_lane", dict(by=n)); pas = lambda n: ("caret.step_lane", dict(by=n)); boucle = lambda **p: ("debug.transport_loop", p)
    yield "zone et curseur", "complet", [sel, z(1, 3, 0, 1), z(3, 1, 0), z(-2, 1, -1, 4), ("timesel.set", dict(start=0, end=1)), ("timesel.set", dict(start=0, end=1, lane=2, lane_count=3)), ("timesel.set", dict(start=0, end=1, lanes=["a"])), ("timesel.set", dict(start=0, end=1, lanes=[])), tout(0, 4, select_objects=True), regle(1, 3, select_objects=True), z(0, 5, 0, 1, select_objects=True),
        descend(1), descend(-9), descend(90), ("timesel.clear", {}), descend(1), ("selection.clear", {}), descend(1), prend(S, KICK), descend(1), ici(3), ici(2, 4.5), sel, pas(1), pas(-9), pas(99), z(1, 2, 0), pas(1), ("selection.clear", {}), prend(S), pas(1), ("selection.all", {}), sel]
    yield "aimant de la zone", "complet", [("timesel.snap_probe", dict(dt=1))] + [g for m in ("bpm", "time") for g in [grille(m), z(1, 2.2, 0, 1)] + [("timesel.snap_probe", dict(dt=d, **p)) for d in (-3, -.97, .02, .31, .8, 1.05, 2.96, 7) for p in ({}, dict(copy=True), dict(snap=False))]]
    yield "boucle de lecture", "complet", [lu, boucle(start=1, end=4), boucle(start=4, end=1), lu, grille("bpm"), ("project.set_tempo", dict(bpm=60)), lu, ("edit.undo", {}), lu, ("edit.redo", {}), lu, regle(2, 3), ferme(join_groups=False), lu, ("edit.undo", {}), lu, regle(2, 3), ouvre(join_groups=False), lu, ("edit.undo", {}), lu, ("edit.redo", {}), lu, z(1, 2, 0), ferme(join_groups=False), lu,
        prend(S), ("debug.loop_from_selection", {}), lu, z(3, 5, 1), ("debug.loop_from_selection", {}), lu, ("project.set_tempo_map", dict(points=VITE)), lu, sel, grille("time"), ("project.set_tempo", dict(bpm=90)), ("project.set_tempo_map", dict(points=[{"at": 0, "bpm": 50}])), lu, sel, ("edit.undo", {}), ("edit.undo", {}), ("edit.undo", {}), lu]
    for plugins in ("link", "copy", "none"):
        yield "couper au curseur " + plugins, "complet", [("object.split_at_caret", {}), ici(0, 1), ("object.split_at_caret", dict(copied_plugins=plugins)), sel, prend(G, KICK), ("object.split_at_caret", dict(copied_plugins=plugins)), ici(1, 2.5), ("object.split_at_caret", dict(copied_plugins=plugins)), sel, z(1.2, 2.7, 0, 1, 2), ("object.split_at_caret", dict(copied_plugins=plugins)), sel, z(40, 41, 0), ("object.split_at_caret", {}), ("object.split_at_caret", dict(copied_plugins="x"))] + annuler
        yield "répéter " + plugins, "complet", [repete, ("object.duplicate", dict(ids=[S], copied_plugins=plugins)), ("object.duplicate", dict(copied_plugins=plugins)), ("object.duplicate", dict(ids=[INFINI], copied_plugins=plugins)), ("object.duplicate", dict(ids=[INCONNU])), ("selection.clear", {}), z(.5, 2, 0, 1, 2, 3), ("object.duplicate", dict(copied_plugins=plugins)), sel, ("object.duplicate", dict(copied_plugins=plugins)), ("object.duplicate", dict(ids=[G], copied_plugins=plugins))] + annuler + [("object.duplicate", dict(ids=[G, B], copied_plugins=plugins))]
        for reunit in (False, True):
            yield "dupliquer le temps %s %s" % (plugins, reunit), "complet", [double(), z(.5, 1.75, 0, 1, 2, 3), double(copied_plugins=plugins, join_groups=reunit), sel, ("edit.undo", {}), tout(1.25, 2.5), double(copied_plugins=plugins, join_groups=reunit), ("edit.undo", {}), regle(1.25, 2.5), double(copied_plugins=plugins, join_groups=reunit), lu, double(ids=[S], copied_plugins=plugins, join_groups=reunit), double(ids=[G], copied_plugins=plugins, join_groups=reunit), double(ids=[INFINI]), double(ids=[INCONNU]), z(90, 91, 0), double()] + annuler + [double(ids=[G, B], copied_plugins=plugins, join_groups=reunit)]
    for m in ("bpm", "time"):
        for reunit in (False, True):
            for nom, tempo in (("", []), (" tempo", [("project.set_tempo_map", dict(points=VITE))])):
                n = "%s %s%s" % (m, reunit, nom); j = dict(join_groups=reunit)
                yield "refermer " + n, "complet", [grille(m)] + tempo + [ferme(), z(1, 2, 0), ferme(**j), z(1.25, 1.75, 1), ferme(**j), z(1.25, 1.75, 1, 2, 3, 4), ferme(**j), sel, tout(.5, 1.1), ferme(**j), tout(0, .1), ferme(**j), regle(2, 2.4), ferme(**j), regle(50, 51), ferme(**j)] + annuler
                yield "insérer " + n, "complet", [grille(m)] + tempo + [ouvre(), z(1, 2, 0), ouvre(**j), z(1.25, 1.75, 1), ouvre(**j), z(1.25, 1.75, 1, 2, 3, 4), ouvre(**j), sel, tout(.5, 1.1), ouvre(**j), tout(0, .1), ouvre(**j), regle(2, 2.4), ouvre(**j), lu, regle(90, 91), ouvre(**j), z(90, 91, 0), ouvre(**j)] + annuler
    yield "effacer une zone", "complet", [efface, z(1, 1.5, 0), efface, z(1, 1.5, 0, 1, 2, 3, 4, 5), efface, tout(2.25, 4), efface, sel, tout(90, 91), efface, tout(0, 90), efface] + annuler
    yield "refermer derrière un objet", "complet", [("object.ripple_cut", dict(id=S, seconds=1)), ("object.ripple_cut", dict(id=S, seconds=.5, keep="right")), ("object.ripple_cut", dict(id=S, seconds=90)), ("object.ripple_cut", dict(id=INCONNU, seconds=1)), ("object.ripple_cut", dict(id=S, seconds=.2, keep="x")), ("object.ripple_cut", dict(id=MIDI, seconds=1.5)), ("object.ripple_cut", dict(id=G, seconds=2)),
        ("object.ripple_delete", {}), ("object.ripple_delete", dict(ids=[KICK])), ("object.ripple_delete", dict(ids=[S, B])), ("object.ripple_delete", dict(ids=[INFINI])), prend(MIDI, INST), ("selection.delete", dict(option=True)), ("object.ripple_delete", dict(ids=[G])), ("object.ripple_delete", dict(ids=[INCONNU]))] + annuler * 2
    yield "grouper une zone", "complet", [("timesel.group", {}), z(.5, 1.5, 0), ("timesel.group", dict(stem=MAIN)), sel, z(1.25, 1.75, 2, 3), ("timesel.group", dict(stem=MAIN)), z(1.25, 2, 1, 2), ("timesel.group", dict(stem=MAIN)), z(90, 91, 0), ("timesel.group", {}), z(0, 1, 2), ("timesel.group", dict(stem=MAIN)), tout(1, 12), ("timesel.group", dict(stem=MAIN))] + annuler
    for m in ("bpm", "time"):
        yield "glisser une zone " + m, "complet", [grille(m), ("project.set_time_lock", dict(locked=False)), glisse(), z(.5, 1.5, 0), glisse(dt=2.4), sel, glisse(dt=-9), glisse(dt=.3, dl=1), sel, glisse(dt=3, alt=True), sel, z(1, 2, 1), glisse(dt=.5, dl=1), z(1, 2, 1, 2, 3), glisse(dt=6), glisse(dl=-9), z(1, 2, 0, 1), glisse(dt=1, dl=20, alt=True), z(90, 91, 0), glisse(dt=1), ("project.set_tempo_map", dict(points=VITE)), z(1, 2, 0, 1), glisse(dt=2.5),
            ("project.set_time_lock", dict(locked=True)), z(1, 2, 0, 1), glisse(dt=2.5, dl=3)] + annuler
    for graine in range(60):
        r = random.Random(1100 + graine); t = lambda a=0, b=12: round(r.uniform(a, b), 3); un = lambda: r.choice(tous + ["$1", "$2"]); j = lambda: dict(join_groups=r.random() < .5)
        gestes = [grille(r.choice(["bpm", "time"])), ("project.set_time_lock", dict(locked=False))] + ([("project.set_tempo_map", carte(r))] if graine % 3 == 0 else []) + [add(path=W, lane=0, start=5), add(path=W, lane=2, start=6), boucle(start=2, end=5)]
        def trace():
            a = t(); b = round(a + r.uniform(.05, 3), 3); return r.choice([lambda: z(a, b, *sorted(r.sample(range(8), r.randint(1, 4)))), lambda: z(a, b, *range(r.randint(1, 9))), lambda: tout(a, b), lambda: regle(a, b)])()
        for i in range(14):
            gestes += [trace(), r.choice([lambda: ferme(**j()), lambda: ouvre(**j()), lambda: double(copied_plugins=r.choice(["link", "copy", "none"]), **j()), lambda: efface, lambda: repete, lambda: glisse(dt=t(-4, 6)), lambda: glisse(dt=t(-4, 6), alt=True), lambda: ("object.ripple_cut", dict(id=un(), seconds=t())), lambda: double(ids=[un()], **j()),
                lambda: ("object.ripple_delete", dict(ids=[un(), un()])), lambda: ("object.split_at_caret", {}), lambda: ("object.move", dict(id=un(), start=t())), lambda: ("edit.undo", {}), lambda: ("edit.redo", {})])()]
        yield "zones au hasard %d" % graine, "complet", gestes + [lu]


def reunions():
    """Réunir, avec et sans zone ; éclater un clip."""
    S, MIDI, KICK, AUX, INST, IMAGE, B, VIDE = ("000000%s-0000-4000-8000-0000000000%s" % (n, n) for n in ("64", "66", "68", "05", "69", "6A", "6D", "6B"))
    INCONNU = "000000EE-0000-4000-8000-0000000000EE"; W = "<ici>/stereo.wav"; MAIN = "00000001-0000-4000-8000-000000000001"; tous = [S, MIDI, KICK, AUX, INST, IMAGE, B, G, VIDE]
    z = lambda a, b, *l: ("timesel.set", dict(start=a, end=b, lanes=list(l))); tout = lambda a, b: ("timesel.set", dict(start=a, end=b, all_lanes=True)); colle = ("timesel.heal", {}); sel, lu = ("selection.get", {}), ("object.list", {})
    cut = lambda t, *i, **p: ("object.split_at", dict(seconds=t, ids=list(i), **p)); unit = lambda *i: ("group.heal", dict(ids=list(i))); add = lambda **p: ("object.add", dict(path=W, **p)); gr = lambda *i: ("group.create", dict(ids=list(i), stem=MAIN)); vite = ("project.set_tempo_map", dict(points=VITE))
    eclate = lambda i, c, l, **p: ("object.explode", dict(id=i, cuts=c, lanes=l, **p)); ouvre = lambda i: ("group.expand", dict(id=i, expanded=True)); annuler = [("edit.undo", {})] * 4 + [("edit.redo", {})] * 4; clip = lambda a, b, l: ("midi.create_clip", dict(start=a, end=b, lane=l)); note = lambda i, **p: ("midi.add_note", dict(id=i, **p))
    for o, nom in ((S, "son"), (MIDI, "notes"), (KICK, "instance"), (INST, "instrument"), (AUX, "aux"), (B, "boucle"), (IMAGE, "image")):
        yield "réunir " + nom, "complet", [unit(o), cut(1.5, o), tout(1.4, 1.6), colle, sel, cut(1, o), cut(2, o), tout(.5, 2.5), colle, sel, cut(1.2, o), tout(0, 1.2), colle, tout(1.2, 3), colle] + annuler
    for dedans in (False, True):
        yield "réunir un groupe coupé %s" % dedans, "complet", [cut(1.5, G, window_only=dedans), tout(1.4, 1.6), colle, sel, lu, cut(1, G, window_only=dedans), cut(2, G, window_only=dedans), tout(.5, 2.5), colle, lu, vite, cut(1.3, G, window_only=dedans), tout(1, 2), colle, lu] + annuler
    yield "réunir des sons", "complet", [add(lane=40, start=0), add(lane=40, start=2), unit("$1", "$2"), unit("$1"), unit("$1", INCONNU), unit("$1", "$1"), ("group.heal", {}), cut(.5, "$1"), unit("$1", "$2"), unit("$1", MIDI), unit(S, MIDI), unit(G, S), unit(B, "$1"), unit(INFINI, G), unit("$1", SON), colle, z(90, 91, 0), colle,
        ("object.set_fade", {"id": "$1", "in": .1, "out": .2}), ("object.set_gain", dict(db=-6, ids=["$1"])), tout(.4, .6), colle, ("object.set_reversed", dict(id="$1")), cut(.7, "$1"), tout(.6, .8), colle, ("object.set_speed", dict(id="$1", ratio=1.7)), cut(.3, "$1"), tout(.2, .5), colle, lu] + annuler
    yield "réunir des clips MIDI", "complet", [("edit.undo", {}), clip(20, 22, 40), clip(23, 25, 40), clip(24, 26, 41), ("object.list", {}), tout(21, 24), colle, lu] + annuler
    for par in (False, True):
        for f in (0, 20, 900):
            p = dict(group_lanes=par, fade_ms=f)
            yield "éclater %s %d" % (par, f), "complet", [add(lane=40, start=3), eclate("$1", [3.2, 3.7, 4.1], [0, 1, 0, 2], names=["a", "b", "c"], group_name="tout", **p), lu, ("edit.undo", {}), ("object.set_speed", dict(id="$1", ratio=.5)), eclate("$1", [3.5, 4.321], [0, 1, 2], **p), lu, ("edit.undo", {}), ("object.set_reversed", dict(id="$1")), eclate("$1", [3.5], [0, 3], **p), lu] + annuler
    yield "éclater, refus", "complet", [add(lane=40, start=3)] + [eclate(*a, **p) for a, p in ((("$1", [], [0]), {}), (("$1", [3.2], [0]), {}), (("$1", [3.2, 3.1], [0, 1, 2]), {}), (("$1", [3], [0, 1]), {}), (("$1", [3.003], [0, 1]), {}), (("$1", [90], [0, 1]), {}), (("$1", ["x"], [0, 1]), {}), (("$1", [3.2], ["x", 1]), {}), (("$1", [3.2], [0, 1]), dict(names=["a"])), (("$1", [3.2], [0, 1]), dict(names=[1, 2])),
        (("$1", [3.2], [0, 1]), dict(fade_ms=-1)), ((INCONNU, [3.2], [0, 1]), {}), ((G, [3.2], [0, 1]), {}), ((MIDI, [3.2], [0, 1]), {}), ((S, [1], [0, 1]), {}), ((B, [1], [0, 1]), {}), (("$1", [4.56], [0, 1]), {}))] + [lu]
    for graine in range(40):
        r = random.Random(2100 + graine); t = lambda a=0, b=8: round(r.uniform(a, b), 3); un = lambda: r.choice(tous + ["$1", "$2"]); gestes = ([vite] if graine % 3 == 0 else []) + [add(lane=40, start=0), add(lane=40, start=2)]
        for i in range(16):
            o, x = un(), t()
            gestes += r.choice([lambda: [cut(x, o, window_only=r.random() < .5)] + ([r.choice([lambda: ("object.set_gain", dict(db=-3, ids=[un()])), lambda: ("object.move", dict(id=un(), start=t())), lambda: ("object.set_fade", {"id": o, "out": .2}), lambda: ("object.set_mute", dict(ids=[un()]))])()] if r.random() < .5 else []) + [tout(max(0, x - r.choice([.1, 2])), x + r.choice([.1, 2])), colle],
                lambda: [cut(x, o), cut(t(), o)], lambda: [unit(un(), un())], lambda: [tout(x, x + 3), colle], lambda: [ouvre(r.choice([G, VIDE]))], lambda: [("object.set_speed", dict(id=o, ratio=round(r.uniform(.5, 2), 2)))], lambda: [("edit.undo", {})] * 2, lambda: [("edit.redo", {})]])()
        yield "réunir au hasard %d" % graine, "complet", [(c, json.loads(json.dumps(p))) for c, p in gestes]


def suites():
    temps = [-1, 0, 2.25, 8.5, 30]
    un_tempo = [("project.set_tempo", dict(bpm=b)) for b in (90, 90, 97.123456, 5, 900, 0, "x")]
    for mode in ("bpm", "time"):                         # d'abord : sans zoom dans son fichier, l'app Swift garde celui du projet d'avant
        yield "tempo " + mode, "format-59", [("project.set_grid_mode", dict(mode=mode)), ("project.set_tempo", dict(bpm=120))] + un_tempo + [
            ("project.set_time_signature", dict(numerator=n, denominator=d)) for n, d in ((6, 8), (7, 8), (65, 4), (4, 3), (3, 4))] + [
            ("edit.undo", {})] * 4 + [("edit.redo", {})] * 5
    for mode in ("bpm", "time"):
        yield "carte " + mode, "complet", [("project.set_grid_mode", dict(mode=mode)), ("project.tempo_map", dict(times=temps)), ("project.set_tempo", dict(bpm=100)),
            ("project.set_tempo_map", dict(points=VITE)), ("project.tempo_map", dict(times=temps)), ("project.set_tempo_map", dict(points=[])),
            ("project.set_tempo_map", dict(points=[3])), ("project.set_tempo_map", dict(points=[{"at": 0}])), ("project.set_tempo_map", dict(signatures=[{"at": 0, "numerator": 3, "denominator": 5}])),
            ("project.set_tempo_passage", {"from": 4, "to": 12, "bpm": 75}), ("project.set_tempo_passage", {"from": 4, "to": 8, "numerator": 3, "denominator": 4}),
            ("project.set_tempo_passage", {"from": 4, "to": 4, "bpm": 75}), ("project.set_tempo_passage", {"from": 4, "to": 8, "numerator": 3, "denominator": 5}),
            ("project.set_tempo_passage", {"from": 1, "to": 3, "bpm": 75, "group": G}), ("project.set_tempo_passage", {"from": 1, "to": 3, "bpm": 75, "group": SON}),
            ("edit.undo", {}), ("edit.undo", {}), ("edit.redo", {}), ("project.set_tempo_map", dict(points=[{"at": 0, "bpm": 60}])), ("edit.redo", {})]
        yield "groupe " + mode, "complet", [("project.set_grid_mode", dict(mode=mode)), ("group.tempo", dict(id=G, times=temps)), ("group.tempo", dict(id=INFINI)), ("group.tempo", dict(id=SON)),
            ("group.set_tempo_map", dict(id=G, points=VITE)), ("group.set_tempo_map", dict(id=G, signatures=[{"at": 0, "numerator": 7, "denominator": 8}])),
            ("group.set_own_tempo", dict(id=G, on=False)), ("group.set_tempo_map", dict(id=G, points=VITE)), ("group.set_own_tempo", dict(id=G, on=False)), ("group.set_own_tempo", dict(id=G, on=True)),
            ("group.set_own_tempo", dict(id=INFINI, on=True)), ("group.set_own_tempo", dict(id=SON, on=True)), ("project.set_tempo_map", dict(points=[{"at": 0, "bpm": 75}]))] + [
            ("edit.undo", {})] * 5 + [("edit.redo", {})] * 5
        yield "suite " + mode, "complet", [("project.set_grid_mode", dict(mode=mode))] + [
            ("project.set_tempo_map", dict(points=[{"at": 0, "bpm": b}], continuing=i > 0)) for i, b in enumerate((60, 80, 141, 97))] + [
            ("group.set_tempo_map", dict(id=G, points=[{"at": 0, "bpm": b}], continuing=i > 0)) for i, b in enumerate((60, 80, 141))] + [("edit.undo", {})] * 3
        yield "batch " + mode, "complet", [("project.set_grid_mode", dict(mode=mode)), ("batch", dict(commands=[
            {"cmd": "project.set_tempo_map", "params": dict(points=VITE)}, {"cmd": "group.set_own_tempo", "params": dict(id=G, on=False)}])), ("edit.undo", {}), ("edit.undo", {}), ("edit.redo", {})]
        for graine in range(6):
            r = random.Random(graine); gestes = [("project.set_grid_mode", dict(mode=mode))]
            for _ in range(12):
                gestes.append(r.choice([lambda: ("project.set_tempo_map", carte(r)), lambda: ("group.set_tempo_map", dict(id=G, **carte(r))), lambda: ("edit.undo", {}), lambda: ("edit.redo", {}),
                                        lambda: ("group.set_own_tempo", dict(id=G, on=r.random() < .6))])())
            yield "hasard %d %s" % (graine, mode), "complet", gestes
    yield from reglages()
    yield from coupes()
    yield from groupes()
    yield from zones(); yield from reunions()


def ranger(x):
    """Une zone glissée repose ses objets dans un ordre que l'app Swift tire au hasard : ils se comparent par ligne et début."""
    for v in x.values() if isinstance(x, dict) else x if isinstance(x, list) else (): ranger(v)
    for k in {"items", "children", "comments"} & set(x) if isinstance(x, dict) else ():
        if isinstance(x[k], list): x[k].sort(key=lambda o: (o.get("lane", 0), o["startTime"], o["duration"], o.get("text", "")))


def trop_long(objets): return any(max(o.get("fadeIn", 0), o.get("fadeOut", 0)) > o["duration"] + 1e-9 or trop_long(o["kind"].get("children") or []) for o in objets)


def main():
    voulus = 0; aller_retour.PRES = 1e-12; swift, rust = App(sys.argv[1], "Swift"), App(sys.argv[2], "Rust"); bad = gestes = 0
    try:
        vues = set(); sons(swift.home); sons(rust.home)
        a_jouer = [(s, 0) for s in suites() if not sys.argv[3:] or any(x in s[0] for x in sys.argv[3:])]; n = 0
        while a_jouer:
            (nom, projet, suite), essai = a_jouer.pop(0); n += 1
            for cmd in sorted({c for c, _ in suite if not c.startswith("debug.")} - vues):
                vues.add(cmd); d = diff(swift.ask("help", name=cmd), rust.ask("help", name=cmd))
                bad += bool(d); [print("help %s  %s" % (cmd, x)) for x in d]
            connus = open("%s/%s.objekat" % (FIX, projet), encoding="utf-8").read().upper()
            for app in (swift, rust):
                ici = "%s/s%d" % (app.home, n); os.makedirs(ici); shutil.copy("%s/%s.objekat" % (FIX, projet), ici + "/a.objekat")
                app.ask("project.open", path=ici + "/a.objekat", repair_plugin_ids=False); app.ask("selection.clear")       # l'app Swift garde la zone du projet d'avant
            faux = 0; poses = {swift: [], rust: []}
            garde = False
            for i, (cmd, p) in enumerate(suite):
                garde |= "keep" in p or cmd == "timesel.group"
                def vu(app):
                    vrai = re.sub(r"\$(\d+)", lambda m: (poses[app][int(m[1]) - 1:] or ["000000EE-0000-4000-8000-0000000000EE"])[0], json.dumps(p).replace("<ici>", app.home)); r = app.ask(cmd, **json.loads(vrai))
                    if cmd in ("object.add", "group.create", "midi.create_clip") and "id" in r: poses[app].append(r["id"])
                    if cmd.startswith(("selection.", "object.split", "crossfade.sel", "timesel.", "caret.", "object.dup", "debug.timesel")): r = {k: sorted(v, key=str) if isinstance(v, list) else v for k, v in r.items()}          # l'app Swift les rend au hasard
                    fait = app.ask("project.get_state"); la = json.dumps(fait)
                    for k in {"ids", "inspector_ids", "effective_ids", "comment_ids"} & set(r) if not cmd.startswith("selection.set") else (): r[k] = [x for x in r[k] if x in la]; r["count"] = len(r["ids"])
                    if cmd == "transport.state": [r.pop(k) for k in ("playhead", *(("cursor", "displayed", "position") if "hasard" in nom else ()))]      # elle oublie d'amener la tête au curseur après un blanc inséré, et déplace le curseur en retard
                    r.pop("engine_loop", None)
                    if "selection" in r: r["selection"] = [x for x in r["selection"] if x in la]                 # l'app Swift garde ceux qu'une annulation a enlevés
                    if cmd == "group.create" and "no group created" in r.get("error", ""):                       # fait, mais caché dans un groupe fermé : elle ne le retrouve pas
                        r = dict(id=app.ask("selection.get")["ids"][0], members=len(json.loads(vrai)["ids"])); poses[app].append(r["id"])
                    if cmd == "group.disband": r.pop("released", None)                                           # elle compte au mauvais étage un groupe imbriqué
                    if cmd == "midi.add_note" and NOTES in vrai: r = {}                                           # elle rend une autre note d'une prise partagée
                    if cmd == "timesel.heal" and "hasard" in nom and "error" in r: r["error"] = r["error"].split(":")[0]      # sur plusieurs lignes, elle donne la raison d'une ligne tirée au hasard
                    if "zone" in nom: ranger(fait)
                    return normal(json.loads(json.dumps([r, fait]).replace(app.home, "<ici>")), connus)
                a, b = vu(swift), vu(rust)
                if cmd == "group.eject" and "row of an infinite" in b[0].get("error", "") and "error" not in a[0]: break      # M-GRP-14 : l'app Swift l'y pose
                d = [x for x in diff(a, b) if "/fileSize: '(rien)'" not in x and not (garde and x.endswith("isExpanded: False | True"))]; gestes += 1     # l'app Swift l'oublie sur une copie, et replie un groupe pour un morceau qu'elle retire
                # Trois écarts voulus, où la suite s'arrête : « copier » laisse liés les plugins d'une zone coupée en bout (M-EDI-24) ; une copie posée après celle d'un groupe ouvert change de
                # ligne ; le reste d'un objet recouvert garde un fondu plus long que lui (M-CRB-14).
                if cmd == "timesel.duplicate_time" and "nothing to duplicate" in b[0].get("error", "") and a[0].get("ids") and all(x.strip().startswith("/0/") for x in d): d = []      # rien ne s'est copié : elle répond l'original
                double = cmd in ("object.duplicate", "timesel.duplicate_time")
                if d and (double and p.get("copied_plugins") == "copy" and all("/plugins/" in x or "/fxLinks" in x for x in d) or double and all(re.search(r"/items/\d+/lane: ", x) for x in d)
                          or all(re.search(r"/fade(In|Out): ", x) for x in d) and trop_long(a[1]["items"])):
                    voulus += 1; break
                if d and cmd == "debug.timesel_translate" and essai < 5:                  # l'app Swift pose ce qu'elle porte dans un ordre tiré au hasard : on rejoue
                    a_jouer.insert(0, ((nom, projet, suite), essai + 1)); faux = None; break
                if d:
                    faux += 1; print("  %s, geste %d : %s %s" % (nom, i, cmd, json.dumps(p)[:150])); [print("      " + x) for x in d[:8]]
                    break                                                                     # la suite partirait de deux projets différents
            if faux is None: continue
            bad += faux; print("%-20s %s" % (nom, "pareil" if not faux else "DIFFÉRENT"))
    finally: swift.stop(); rust.stop()
    print("%d écarts voulus" % voulus if voulus else "", "TOUT PAREIL, %d gestes" % gestes if not bad else "%d suites ou notices différentes" % bad); sys.exit(bool(bad))


if __name__ == "__main__": main()
