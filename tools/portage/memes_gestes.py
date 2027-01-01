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


def main():
    aller_retour.PRES = 1e-12; swift, rust = App(sys.argv[1], "Swift"), App(sys.argv[2], "Rust"); bad = gestes = 0
    try:
        vues = set(); sons(swift.home); sons(rust.home)
        for n, (nom, projet, suite) in enumerate(suites()):
            if sys.argv[3:] and not any(s in nom for s in sys.argv[3:]): continue
            for cmd in sorted({c for c, _ in suite} - vues):
                vues.add(cmd); d = diff(swift.ask("help", name=cmd), rust.ask("help", name=cmd))
                bad += bool(d); [print("help %s  %s" % (cmd, x)) for x in d]
            connus = open("%s/%s.objekat" % (FIX, projet), encoding="utf-8").read().upper()
            for app in (swift, rust):
                ici = "%s/s%d" % (app.home, n); os.makedirs(ici); shutil.copy("%s/%s.objekat" % (FIX, projet), ici + "/a.objekat")
                app.ask("project.open", path=ici + "/a.objekat", repair_plugin_ids=False)
            faux = 0; poses = {swift: [], rust: []}
            garde = False
            for i, (cmd, p) in enumerate(suite):
                garde |= "keep" in p
                def vu(app):
                    vrai = re.sub(r"\$(\d+)", lambda m: (poses[app][int(m[1]) - 1:] or ["000000EE-0000-4000-8000-0000000000EE"])[0], json.dumps(p).replace("<ici>", app.home)); r = app.ask(cmd, **json.loads(vrai))
                    if cmd in ("object.add", "group.create", "midi.create_clip") and "id" in r: poses[app].append(r["id"])
                    if cmd.startswith(("selection.", "object.split", "crossfade.sel")): r = {k: sorted(v, key=str) if isinstance(v, list) else v for k, v in r.items()}          # l'app Swift les rend au hasard
                    fait = app.ask("project.get_state"); la = json.dumps(fait)
                    if "selection" in r: r["selection"] = [x for x in r["selection"] if x in la]                 # l'app Swift garde ceux qu'une annulation a enlevés
                    if cmd == "group.create" and "no group created" in r.get("error", ""):                       # fait, mais caché dans un groupe fermé : elle ne le retrouve pas
                        r = dict(id=app.ask("selection.get")["ids"][0], members=len(json.loads(vrai)["ids"])); poses[app].append(r["id"])
                    if cmd == "group.disband": r.pop("released", None)                                           # elle compte au mauvais étage un groupe imbriqué
                    if cmd == "midi.add_note" and NOTES in vrai: r = {}                                           # elle rend une autre note d'une prise partagée
                    return normal(json.loads(json.dumps([r, fait]).replace(app.home, "<ici>")), connus)
                a, b = vu(swift), vu(rust)
                if cmd == "group.eject" and "row of an infinite" in b[0].get("error", "") and "error" not in a[0]: break      # M-GRP-14 : l'app Swift l'y pose
                d = [x for x in diff(a, b) if "/fileSize: '(rien)'" not in x and not (garde and x.endswith("isExpanded: False | True"))]; gestes += 1     # l'app Swift l'oublie sur une copie, et replie un groupe pour un morceau qu'elle retire
                if d:
                    faux += 1; print("  %s, geste %d : %s %s" % (nom, i, cmd, json.dumps(p)[:150])); [print("      " + x) for x in d[:8]]
                    break                                                                     # la suite partirait de deux projets différents
            bad += faux; print("%-20s %s" % (nom, "pareil" if not faux else "DIFFÉRENT"))
    finally: swift.stop(); rust.stop()
    print("TOUT PAREIL, %d gestes" % gestes if not bad else "%d suites ou notices différentes" % bad); sys.exit(bool(bad))


if __name__ == "__main__": main()
