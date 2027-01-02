#!/usr/bin/env python3
"""Les deux apps devant les mêmes gestes : même réponse, et même projet après chacun (docs/portage/lot-2.md, point 5).

    memes_gestes.py APP_SWIFT APP_RUST [SUITE ...]

Sur Mac. Ni fenêtre, ni son, ni vraie carte ; dossier d'utilisateur jetable. Chaque suite part d'un projet d'essai. Les différences voulues sont
celles d'aller_retour.py. Dans un geste, « <ici> » est le dossier de l'app (les sons d'essai y sont) et « $1 » le premier objet que la suite a posé.
"""
import json, os, random, re, shutil, subprocess, sys, unicodedata, wave
import aller_retour
from aller_retour import App, FIX, diff, normal

G, SON, INFINI, NOTES = ("000000%02X-0000-4000-8000-0000000000%02X" % (n, n) for n in (0x67, 0x64, 0x6C, 0x66))
TIRAGES = int(os.environ.get("TIRAGES", 60))
NEUFS = {"aux.create": "id", "stem.add": "id", "marker_lane.create": "lane", "marker.add": "marker", "object.add_marker": "marker", "comment.create": "comment"}
TRACE = os.environ.get("TRACE")
MAINS = ("automation.drag_point", "automation.wheel_curvature", "automation.straighten", "edit.cut", "edit.paste")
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
    genre = lambda i, t: ("group.set_type", dict(id=i, type=t)); note = lambda a, l: ("midi.create_clip", dict(start=a, end=a + 1, lane=l)); lis = lambda *i: [("object.get", dict(id=x)) for x in i]
    yield "audio ou MIDI", "complet", [note(20, 30), note(21, 30), note(24, 31), add(path=W, lane=32, start=20), gr(A, C), gr("$5"), ouvre("$6")] + lis("$5", "$6", S, G) + [
        genre("$5", "audio"), genre("$6", "audio"), genre("$6", "audio"), genre("$5", "midi"), genre("$6", "midi"), entre(E, "$6"), entre(E, "$5"), entre(D, "$5"), genre("$6", "x"), genre(S, "midi"), genre(INCONNU, "midi"), genre(G, "audio"), genre(G, "midi"),
        genre("$6", "audio"), entre(E, "$6"), genre("$6", "midi"), ("object.duplicate", dict(id="$6"))] + annuler * 2 + [note(40, 34), note(42, 34), note(44, 34), liste] + annuler
    yield "couper et réunir des groupes MIDI", "complet", [note(20, 30), note(23, 30), gr(A, C), cut(20.5, D), liste, genre(D, "audio"), ("group.heal", dict(ids=[D, E])), genre(D, "midi"), ("group.heal", dict(ids=[D, E])), liste] + annuler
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


def lachers():
    """Le lâcher d'un glisser : lignes, groupes, copies, insertions, blocs d'un infini, bords, aimant."""
    S, MIDI, KICK, AUX, INST, IMAGE, B, VIDE = ("000000%s-0000-4000-8000-0000000000%s" % (n, n) for n in ("64", "66", "68", "05", "69", "6A", "6D", "6B"))
    INCONNU = "000000EE-0000-4000-8000-0000000000EE"; tous = [S, MIDI, KICK, AUX, INST, IMAGE, B, G, VIDE, INFINI]; lu, sel = ("object.list", {}), ("selection.get", {})
    add = lambda l, s=0, d=1.5, **p: ("object.add", dict(path="<ici>/stereo.wav", lane=l, start=s, duration=d, **p)); ouvre = lambda i, o=True: ("group.expand", dict(id=i, expanded=o)); gr = lambda *i: ("group.create", dict(ids=list(i)))
    drop = lambda i, dt=0, dl=0, **p: ("debug.move_drop", dict(id=i, dt=dt, dl=dl, **p)); bloc = lambda i, dl, **p: ("debug.move_infinite_block", dict(id=i, dl=dl, **p)); pris = lambda *i: ("selection.set", dict(ids=list(i)))
    bord = lambda i, e, dt: ("debug.trim_drop", dict(id=i, edge=e, dt=dt)); aimant = lambda i, dt, **p: ("debug.move_snap", dict(id=i, raw_dt=dt, **p)); annuler = [("edit.undo", {})] * 4 + [("edit.redo", {})] * 4
    libre = [("project.set_time_lock", dict(locked=False)), ("project.set_snap", dict(enabled=True))]; N0, N1 = ("000000A%d-0000-4000-8000-0000000000A%d" % (n, n) for n in (0, 1)); note = lambda i, dt=0, dl=0, **p: ("debug.move_drop", dict(comment=i, dt=dt, dl=dl, **p))      # « complet » a son temps verrouillé et l'aimant coupé
    for copie in (False, True):
        p = dict(alt=True) if copie else {}
        yield "lâcher sur une ligne %s" % copie, "format-59", [add(0, 1), add(1, 2), add(2, 4), drop("$1", .5, 1, **p), sel, drop("$1", -9, 0, **p), drop("$2", 0, -5, **p), drop("$1", 1, 2, ids=["$2", "$3"], **p), drop("$3", 0, 0, **p), lu] + annuler
        yield "lâcher dans un groupe %s" % copie, "format-59", [add(0, 1), add(1, 2), gr("$1", "$2"), add(4, 1), ouvre("$3"), drop("$4", 0, -3, **p), lu, drop("$1", .2, 1, **p), lu, drop("$1", 0, 6, **p), sel, lu, drop("$3", 0, 1, **p), drop("$3", 0, 2, ids=["$4"], **p), lu, ouvre("$3", False), drop("$1", 1, 0, **p)] + annuler
        for n in range(6):
            yield "insérer %d %s" % (n, copie), "format-59", [add(0, 1), add(1, 2), add(2, 3), add(3, 1), gr("$2", "$3"), ouvre("$5"), drop("$1", .25, 0, insert_row=n, **p), lu, drop("$4", 0, 0, insert_row=n, ids=["$1"], **p), lu, drop("$2", 0, 0, insert_row=n, **p), lu] + annuler
        yield "bloc d'un infini %s" % copie, "complet", libre + [lu, ("object.set_infinite", dict(id=AUX, on=True)), ("object.set_infinite", dict(id=VIDE, on=True)), bloc(AUX, 1, **p), lu, bloc(VIDE, -2, **p), pris(AUX, S, KICK), bloc(AUX, 3, **p), sel, lu, bloc(AUX, 7, **p), lu, drop(AUX, 2, 5, **p), drop(KICK, 1, 2, ids=[AUX], **p), lu, bloc(INFINI, 1, **p), lu, bloc(INFINI, -1, **p), pris(INFINI, S, B), bloc(INFINI, 2, **p), sel, lu, bloc(INFINI, -40, **p), bloc(INFINI, 0, **p), bloc(S, 1), bloc(INCONNU, 1), drop(INFINI, 2, 3, **p), drop(S, 0, 30, **p), lu] + annuler
    yield "lâcher, refus", "complet", [drop(INCONNU), ("debug.move_drop", {}), ("debug.move_drop", dict(comment=INCONNU)), drop(S, ids=[INCONNU]), drop(SON, 1, 1), drop(S, insert_row="x"), drop(S, insert_row=None), bord(S, "milieu", 1), bord(INCONNU, "end", 1), ("debug.trim_drop", dict(id=S, edge="end")), aimant(INCONNU, 1), ("debug.move_snap", dict(id=S)), aimant(S, 1, ids=[INCONNU]), ("debug.move_infinite_block", dict(id=INFINI)), ("debug.snap_time", dict(time=1)), ("debug.snap_time", dict(zoom=1))]
    yield "bords", "complet", libre + [bord(i, e, dt) for i in (S, MIDI, KICK, INST, B, G, AUX, IMAGE, INFINI) for e, dt in (("start", .3), ("start", -9), ("end", -.4), ("end", 9), ("end", -90))] + [pris(S, KICK, MIDI), bord(S, "start", .2), bord(S, "end", 3), bord(B, "end", -.2), sel, lu] + annuler
    yield "aimant", "complet", libre + [aimant(i, dt) for i in (S, KICK, G, INFINI) for dt in (0, .48, 1.03, -.51, 2.77, -60)] + [("caret.set", dict(lane=3, time=4.27)), aimant(S, 4.2), aimant(S, 2.7, ids=[KICK]), ("project.set_snap", dict(enabled=False)), aimant(S, .48), ("project.set_snap", dict(enabled=True))] + [
        ("debug.snap_time", dict(time=t, zoom=z, **p)) for t in (-1, .3, 7.77) for z in (4, 60, 900) for p in ({}, dict(object=SON), dict(object=G), dict(lane=0), dict(lane=3), dict(lane=90))]
    yield "verrou", "complet", [("project.set_time_lock", dict(locked=True)), drop(S, 2, 0), drop(S, 2, 12), drop(G, 1, 0, alt=True), bord(S, "end", -.2), lu] + annuler
    for copie in (False, True):
        p = dict(alt=True) if copie else {}
        yield "lâcher des commentaires %s" % copie, "complet", libre + [note(N0), ouvre(G), note(N1, .5, 0, **p), note(N1, -9, 1, **p), sel, lu, note(N0, .3, -1, **p), note(N1, .2, 2, comments=[N0], **p), lu, note(N0, 0, 5, **p), drop(KICK, .4, 1, comments=[N0], **p), drop(S, .5, 2, comments=[N1, N0], **p), sel, lu, note(N1, 0, 0, insert_row=1, **p), note(N1, .1, 0, insert_row=3, comments=[N0], **p), drop(B, .2, 0, insert_row=2, comments=[N1], **p), lu,
            ("debug.move_snap", dict(comment=N1, raw_dt=.46)), ("debug.move_snap", dict(comment=N0, raw_dt=.46, comments=[N1])), ("selection.all", {}), bord(S, "end", -.3), bord(S, "start", .2), lu] + annuler
    for graine in range(60):
        r = random.Random(3100 + graine); un = lambda: r.choice(tous + ["$1", "$2", "$3", SON]); gestes = ([("project.set_tempo_map", dict(points=VITE))] if graine % 3 == 0 else []) + (libre if graine % 8 else []) + [add(40, 0), add(41, 1), add(42, 2), ouvre(G)]
        for _ in range(18):
            gestes += r.choice([lambda: [drop(un(), round(r.uniform(-3, 3), 3), r.randint(-6, 6), ids=[un() for _ in range(r.randint(0, 2))], **(dict(alt=True) if r.random() < .3 else {}))], lambda: [drop(un(), round(r.uniform(-2, 2), 3), r.randint(-3, 3), insert_row=r.randint(0, 14), ids=[un()], **(dict(alt=True) if r.random() < .3 else {}))],
                lambda: [note(r.choice([N0, N1]), round(r.uniform(-2, 2), 3), r.randint(-4, 6), **dict(r.sample([("alt", True), ("comments", [N0, N1]), ("insert_row", r.randint(0, 12))], r.randint(0, 2))))], lambda: [drop(un(), round(r.uniform(-2, 2), 3), r.randint(-4, 6), ids=[un()], comments=[r.choice([N0, N1])], **(dict(insert_row=r.randint(0, 12)) if r.random() < .3 else {}))], lambda: [ouvre(r.choice([G, VIDE]), r.random() < .7)], lambda: [pris(un(), un()), bloc(r.choice([INFINI, AUX, VIDE]), r.randint(-6, 6), alt=r.random() < .3)], lambda: [("object.set_infinite", dict(id=r.choice([AUX, VIDE]), on=r.random() < .7))], lambda: [pris(un(), un()), bord(un(), r.choice(["start", "end"]), round(r.uniform(-2, 2), 3))], lambda: [aimant(un(), round(r.uniform(-5, 5), 3))], lambda: [("edit.undo", {})] * 2, lambda: [("edit.redo", {})]])()
        gestes = [x for g in gestes for x in (g, sel)]
        if graine % 8 == 0: gestes = [g for g in gestes if not {"comment", "comments"} & set(g[1])]      # temps verrouillé : sans la main, l'app Swift déplace quand même les commentaires
        yield "lâcher au hasard %d" % graine, "complet", [(c, json.loads(json.dumps(p))) for c, p in gestes]


def collages():
    """Copier, couper, coller, dans le même projet et d'un onglet à l'autre."""
    S, MIDI, KICK, AUX, INST, IMAGE, B, VIDE = ("000000%s-0000-4000-8000-0000000000%s" % (n, n) for n in ("64", "66", "68", "05", "69", "6A", "6D", "6B")); N0, N1 = ("000000A%d-0000-4000-8000-0000000000A%d" % (n, n) for n in (0, 1))
    tous = [S, MIDI, KICK, AUX, INST, IMAGE, B, G, VIDE, INFINI]; lu, sel, tete = ("object.list", {}), ("selection.get", {}), ("transport.state", {}); copie, coupe = ("clipboard.copy", {}), ("clipboard.cut", {}); colle = lambda **p: ("clipboard.paste", p); zcopie, zcoupe = ("timesel.copy", {}), ("timesel.cut", {})
    add = lambda l, s=0, d=1.5, **p: ("object.add", dict(path="<ici>/stereo.wav", lane=l, start=s, duration=d, **p)); ouvre = lambda i, o=True: ("group.expand", dict(id=i, expanded=o)); pris = lambda *i, **p: ("selection.set", dict(ids=list(i), **p)); ici = lambda l, t: ("caret.set", dict(lane=l, time=t)); z = lambda a, b, *l: ("timesel.set", dict(start=a, end=b, lanes=list(l)))
    neuf = [("tab.new", {})]; va = lambda n: ("tab.select", dict(index=n)); onglets, vide = ("tab.list", {}), ("selection.clear", {}); annuler = [("edit.undo", {})] * 4 + [("edit.redo", {})] * 4; note = lambda i: ("debug.move_drop", dict(comment=i, dt=0, dl=0)); grille = lambda m: ("project.set_grid_mode", dict(mode=m))
    yield "coller", "format-59", [("selection.clear", {}), copie, coupe, zcopie, zcoupe, colle(copied_plugins="x"), add(0, 1), add(1, 2), pris("$1", "$2"), copie, sel, ici(3, 5), colle(), sel, tete, ici(3, 7.5), colle(), tete, ici(0, 1.5), colle(copied_plugins="none"), pris("$1"), coupe, sel, ici(1, 4), colle(copied_plugins="copy"), sel, lu] + annuler
    for p in ({}, dict(copied_plugins="copy"), dict(copied_plugins="none")):
        for i in tous:
            yield "coller %s %s" % (i[6:8], p), "complet", [pris(i), copie, ici(20, 30), colle(**p), sel, tete, lu, ici(20, 40), colle(**p), ("edit.undo", {}), pris(i), coupe, ici(18, 40), colle(**p), sel, lu] + annuler
        yield "coller tout %s" % p, "complet", [("selection.all", {}), copie, ici(0, 40), colle(**p), sel, tete, lu, ici(3, 2), colle(**p), lu] + annuler
        yield "coller une zone %s" % p, "complet", [z(1, 3, 0, 1, 2, 3, 4, 5, 6), zcopie, colle(**p), tete, ("timesel.clear", {}), ici(12, 20), colle(**p), sel, z(30, 31, 14, 15), colle(**p), tete, lu, z(.5, 2.5, 0, 1, 2), zcoupe, ici(3, 6), colle(**p), lu] + annuler
        for m in ("bpm", "time"):
            yield "coller ailleurs %s %s" % (m, p), "complet", [grille(m), ("selection.all", {}), copie] + neuf + [ici(0, 1), colle(**p), sel, tete, lu, onglets, ici(20, 10), colle(**p), lu, ("edit.undo", {}), va(1), vide, sel, lu, ici(20, 30), colle(**p), lu, onglets]
            for i in tous:
                yield "coller ailleurs %s %s %s" % (i[6:8], m, p), "complet", [grille(m), pris(i), copie] + neuf + [("project.set_tempo", dict(bpm=75)), grille(m), ici(2, 3), colle(**p), sel, tete, ici(5, 9), colle(**p), lu]
    yield "coller zone ailleurs", "complet", [z(1, 3, 0, 1, 2, 3, 4, 5, 6), zcopie] + neuf + [colle(), sel, tete, ici(4, 9), ("timesel.clear", {}), ici(4, 9), colle(), tete, lu, va(1), ici(4, 9), colle(), lu]
    yield "coller dans un groupe", "complet", [ouvre(G), add(40, 0), add(41, 1), pris("$1", "$2"), copie, lu] + [x for l in range(14) for x in (ici(l, 2), colle(), sel, lu, ("edit.undo", {}))]
    yield "coller des commentaires", "complet", [ouvre(G)] + [x for n in (N0, N1, None) for x in (*([note(n)] if n else [("selection.all", {})]), sel, copie, ici(6, 9), colle(), sel, lu, ici(1, 2), colle(), coupe, sel, ("edit.undo", {}))] + neuf + [ici(0, 1), colle(), sel, lu]
    yield "coller après un autre projet", "complet", [pris(S), copie, ("tab.open", dict(path="<fichier>", discard=True)), ici(20, 5), colle(), sel, ("tab.open", dict(path="<fichier>")), ("tab.open", dict(path="<fichier>", discard=True)), onglets, ici(20, 5), colle(), lu]
    yield "onglets", "format-59", [onglets] + neuf + [onglets] + neuf + [("project.set_tempo", dict(bpm=90)), ("tab.move", dict(index=3, to=1)), ("tab.move", dict(index=3, to=4)), ("tab.move", dict(index=3)), ("tab.select", {}), ("tab.select", dict(index=9)), ("tab.select", dict(id="x")), ("tab.close", dict(index=1)), va(2), ("tab.close", dict(index=1)), ("tab.close", dict(index=1, discard=True)), onglets, ("tab.open", dict(path="/rien")), ("tab.open", {}), ("tab.open", dict(path="<fichier>")), ("project.open", dict(path="<fichier>")), onglets, ("tab.close", {}), ("tab.close", {}), onglets, ("app.set_dialog_policy", dict(policy="ask"))]
    for graine in range(TIRAGES):
        r = random.Random(4100 + graine); un = lambda: r.choice(tous + ["$1", "$2", "$3", SON]); choix = lambda: r.choice([{}, {}, dict(copied_plugins="copy"), dict(copied_plugins="none")]); gestes = ([("project.set_tempo_map", dict(points=VITE))] if graine % 3 == 0 else []) + [grille(r.choice(["bpm", "time"])), add(40, 0), add(41, 1), add(42, 2), ouvre(G), pris(S), copie] + (neuf + [("project.set_tempo", dict(bpm=97)), va(1)] if graine % 2 else [])
        for _ in range(16):
            gestes += r.choice([lambda: [pris(un(), un(), un()), r.choice([copie, copie, coupe])], lambda: [z(a := round(r.uniform(0, 9), 2), a + round(r.uniform(.1, 5), 2), *r.sample(range(14), r.randint(1, 6))), r.choice([zcopie, zcopie, zcoupe])], lambda: [note(r.choice([N0, N1])), copie], lambda: [("selection.all", {}), copie],
                *[lambda: [("timesel.clear", {}), ici(r.randint(0, 16), round(r.uniform(0, 12), 2)), colle(**choix())]] * 3, lambda: [ouvre(r.choice([G, VIDE]), r.random() < .7)], lambda: [("edit.undo", {})] * 2, lambda: [("edit.redo", {})], lambda: [("object.set_infinite", dict(id=r.choice([AUX, VIDE]), on=r.random() < .7))], *([lambda: [va(r.choice([1, 2])), vide]] * 2 if graine % 2 else [])])()
        yield "coller au hasard %d" % graine, "complet", [(c, json.loads(json.dumps(p))) for g in gestes for c, p in (g, sel)]


def marques():
    """Les marqueurs de la bande et d'un objet, les commentaires, et leur sélection."""
    S, MIDI, KICK, AUX, INST, B, VIDE = ("000000%s-0000-4000-8000-0000000000%s" % (n, n) for n in ("64", "66", "68", "05", "69", "6D", "6B")); INCONNU = "000000EE-0000-4000-8000-0000000000EE"
    L, M0, M1 = ("00000%d-0000-4000-8000-000000000%d" % (n, n) for n in (136, 137, 138)); MS, N0, N1 = ("000000%s-0000-4000-8000-0000000000%s" % (n, n) for n in ("8C", "A0", "A1"))
    rang = lambda c, **p: ("marker_lane." + c, p); m = lambda c, **p: ("marker." + c, p); o = lambda c, i, **p: ("object.%s" % c, dict(object=i, **p)); k = lambda c, **p: ("comment." + c, p); note = lambda c, i, **p: k(c, comment=i, **p)
    lus = [rang("list"), k("list"), m("selection"), ("selection.get", {})]; annuler = [("edit.undo", {})] * 5 + [("edit.redo", {})] * 5; ouvre = lambda v: ("group.expand", dict(id=G, expanded=v)); pris = lambda *i: ("selection.set", dict(ids=list(i))); clic = lambda *i, **p: m("select", items=list(i), **p)
    la = lambda l, i: dict(lane=l, marker=i); sur = lambda i, x: dict(object=i, marker=x); com = lambda i: dict(comment=i); zone = ("timesel.set", dict(start=1, end=3, lane=0, lane_count=2))
    yield "marques, lignes", "complet", [rang("list"), rang("create"), rang("create", name="Montage", color_index=9), rang("create", name=3), rang("create", color_index=None), rang("rename", lane="$1", name="Écoute"), rang("rename", lane="$1", name="Écoute"), rang("rename", lane=INCONNU, name="a"), rang("rename", lane="$1"), rang("rename", lane="x", name="a"),
        rang("set_visible", lane=L, visible=True), rang("set_visible", lane=L, visible=True), rang("set_visible", lane=INCONNU, visible=True), rang("set_color", lane="$2", color_index=4), rang("set_color", lane="$2"), rang("set_color", lane=INCONNU, color_index=1), rang("select", lane=L), rang("list"), pris(S), rang("list"), rang("select", lane="$1"), ("selection.get", {}), rang("list"),
        zone, rang("list"), rang("select", lane="$1"), ("selection.get", {}), rang("select"), rang("select", lane=None), rang("select", lane=INCONNU), rang("set_visible", lane=L, visible=False), rang("select", lane=L), rang("select", lane="$2"), ("selection.clear", {}), rang("list"), rang("remove", lane=L), rang("remove", lane=L), rang("remove", lane="$1"), rang("list")] + annuler + [rang("list")]
    yield "marques, bande", "complet", [rang("create", name="a"), rang("create", name="b"), m("add", at=2), m("add", at=-3, name="avant"), m("add", at=4, duration=.2, lane="$2"), m("add", at=6, duration=3, lane="$1", name="Refrain"), m("add", at=1, duration=-2), m("add"), m("add", at=1, lane=INCONNU), m("add", at="x"), rang("list"), m("move", lane="$1", marker="$3", at=3.5), m("move", lane="$1", marker="$3", at=-1),
        m("move", lane="$1", marker="$6", at=7, duration=.5), m("move", lane="$1", marker="$6", at=7.5, duration=0), m("move", lane="$1", marker="$6", at=8, duration=2), m("move", lane="$2", marker="$6", at=8), m("move", lane="$1", marker="$6", at=2.97, duration=1.02, snap=True), m("move", lane="$1", marker="$3", at=1.98, snap=True), ("project.set_snap", dict(enabled=False)), m("move", lane="$1", marker="$3", at=3.02, snap=True),
        m("set_color", lane="$1", marker="$3", color_index=5), m("set_color", lane="$1", marker="$3"), m("set_color", lane="$1", marker="$5", color_index=5), m("rename", lane="$1", marker="$3", name="Pont"), m("rename", lane="$1", marker=INCONNU, name="x"), m("set_lane", lane="$1", marker="$3", to="$2"), m("set_lane", lane="$1", marker="$3", to="$2"), m("set_lane", lane="$2", marker="$3", to="$2"), m("set_lane", lane="$2", marker="$3", to=INCONNU),
        m("remove", lane="$2", marker="$3"), m("remove", lane="$2", marker="$3"), rang("list")] + annuler + [rang("list")]
    yield "marques, objet", "complet", [o("add_marker", S, at=2), o("add_marker", S, rel=-3, name="derrière"), o("add_marker", S, at=2, rel=9), o("add_marker", S), o("add_marker", S, at=1, duration=2), o("add_marker", INCONNU, at=1), o("add_marker", KICK, at=2.5, name="k"), o("list_markers", S), o("list_markers", KICK), o("rename_marker", S, marker="$1", name="n"), o("rename_marker", INCONNU, marker="$1", name="n"),
        o("move_marker", S, marker="$1", at=3.1), o("move_marker", S, marker="$1", rel=-.5), o("move_marker", S, marker="$1", at=2.97, snap=True), o("move_marker", S, marker="$4", at=1), o("move_marker", INCONNU, marker="$4", at=1), o("move_marker", S, marker="$1"), o("move_marker", S, marker="$1", at=1, duration=1), o("set_marker_color", S, marker="$1", color_index=3), o("set_marker_color", S, marker=MS), o("set_marker_color", S, marker=INCONNU),
        o("remove_marker", S, marker=MS), o("remove_marker", S, marker=MS), o("list_markers", S)] + annuler + [o("list_markers", S)]
    for v in (False, True):
        yield "marques, commentaires %s" % v, "complet", [ouvre(v), k("create", **{"from": 2, "to": 5, "lane": 3, "text": "un"}), k("create", **{"from": 4, "to": 3, "lane": 3, "text": "**deux**"}), k("create", **{"from": -2, "to": 1}), k("create", **{"from": 2, "to": 2}), k("create", **{"from": 2}), k("create", **{"from": 1, "to": 3, "lane": 1, "parent": G}), k("create", **{"from": 1, "to": 3, "lane": -4, "parent": S}), k("create", **{"from": 1, "to": 3, "parent": None}), k("list"),
            note("set_text", N0, text="neuf"), note("set_text", N0, text="neuf"), note("set_text", INCONNU, text="neuf"), note("set_color", N0, color_index=7), note("set_color", N0), note("set_color", INCONNU), note("move", N0, at=3), note("move", N0, at=-1, duration=0), note("move", N1, at=2.5, duration=1.2, lane=3), k("list"), note("move", N1, at=1, parent=G, lane=1), note("move", N1, at=1.5, parent=None), note("move", N1, at=1.2, parent=S), note("move", N1, at=1, parent=VIDE), note("move", INCONNU, at=1), note("move", N1), k("list"),
            k("crop", ids=[N0, N1], edge="start", dt=.3), k("crop", ids=[N0, N1], edge="end", dt=-9), k("crop", ids=["$1", "$2"], edge="end", dt=4), k("crop", ids=["$1"], edge="start", dt=-9), k("crop", ids=[INCONNU], edge="end", dt=1), k("crop", ids=[], edge="end", dt=1), k("crop", ids=[N1], edge="haut", dt=1), k("crop", ids=[N1], edge="end", dt=0), note("remove", N0), note("remove", N0), note("remove", "$1"), k("list")] + annuler + [k("list")]
        bande = [rang("create", name="a"), rang("create", name="b"), rang("create", name="c")] + [m("add", at=t, lane="$%d" % (i % 3 + 1), **d) for i, (t, d) in enumerate(((1, {}), (2, {}), (3, dict(duration=2)), (4, {}), (5, {}), (6, {}), (4.5, dict(duration=3))))]
        yield "marques, sélection %s" % v, "complet", [ouvre(v)] + bande + [clic(), clic(la("$1", "$4"))] + lus + [clic(la("$2", "$8"), mode="extend"), clic(la("$1", "$7"), mode="extend"), clic(la("$3", "$9"), mode="toggle"), clic(la("$3", "$6"), mode="extend"), clic(la("$3", "$6"), mode="toggle")] + lus + [clic(la(L, M0), mode="extend"), clic(la("$1", "$4"), sur(S, MS), com(N1)), m("selection"), ("selection.get", {}), zone, m("selection"),
            clic(com(N0)), zone, clic(com(N1), mode="toggle"), ("selection.get", {}), zone, clic(com(N1), mode="toggle"), ("selection.get", {}), pris(B), clic(com(N1), mode="toggle"), ("selection.get", {}), m("selection"), clic(la("$1", "$4"), mode="toggle"), ("selection.get", {}), pris(S), clic(com(N1), mode="extend"), ("selection.get", {}), m("selection"), pris(KICK), clic(com(N1), mode="extend"), ("selection.get", {}), pris(KICK), clic(com(N0), mode="extend"), ("selection.get", {}), m("selection"),
            clic(la("$1", "$4"), la("$1", "$4"), la("$2", "$5")), m("set_lane", lane="$1", marker="$4", to="$3"), m("selection"), rang("remove", lane="$2"), clic(la("$1", "$7"), sur(S, MS), com(N0)), m("remove", lane="$1", marker="$7"), m("selection"), m("remove_selected"), m("remove_selected"), clic(la("$3", "$4"), sur(S, MS)), clic(la("$3", "$6"), mode="toggle"), ("selection.delete", {}), ("selection.delete", {}), clic(com(N1)), ("selection.delete", {}), clic(la("$9", "$9")), clic(3), clic({}), clic(la("$1", 3)), m("select", items=3), clic(mode="x"), rang("list")] + annuler + [m("selection")]
    for graine in range(TIRAGES):
        r = random.Random(5200 + graine); t = lambda a=-1, b=14: round(r.uniform(a, b), 3); rangs, marqs, objs, notes, n = ["$1", "$2"], [], [(S, MS)], [N0, N1], 2; gestes = [("project.set_grid_mode", dict(mode=r.choice(["bpm", "time"]))), ouvre(True)] + ([("project.set_tempo_map", dict(points=VITE))] if graine % 3 == 0 else []) + [rang("create", name="a"), rang("create", name="b")]
        qui = lambda: r.choice([lambda: la(*r.choice(marqs or [(L, M0)])), lambda: la(*r.choice(marqs or [(L, M0)])), lambda: sur(*r.choice(objs)), lambda: com(r.choice(notes))])()
        for _ in range(30):
            g = r.randint(0, 15); gestes.append([lambda: m("add", at=t(), lane=r.choice(rangs), **r.choice([{}, dict(duration=t(0, 4))])), lambda: o("add_marker", r.choice([S, KICK, G, B, AUX]), at=t(), name=str(n)), lambda: k("create", **{"from": t(0), "to": t(0), "lane": r.randint(0, 4), **r.choice([{}, dict(parent=G)])}), lambda: clic(*[qui() for _ in range(r.randint(1, 3))]), lambda: clic(qui(), mode="toggle"), lambda: clic(qui(), mode="extend"),
                lambda: m("move", **la(*r.choice(marqs or [(L, M0)])), at=t(0), duration=t(.1, 4), snap=r.random() < .5), lambda: (lambda x: o("move_marker", x[0], marker=x[1], at=t(), snap=r.random() < .5))(r.choice(objs)), lambda: note("move", r.choice(notes), at=t(), lane=r.randint(0, 5), **r.choice([{}, {}, dict(parent=G), dict(parent=None), dict(duration=t(.1, 5))])), lambda: k("crop", ids=r.sample(notes, r.randint(1, len(notes))), edge=r.choice(["start", "end"]), dt=t(-2, 2)),
                lambda: pris(*r.sample([S, KICK, B, MIDI, INST], r.randint(1, 2))), lambda: ("selection.get", {}), lambda: ("object.move", dict(id=r.choice([S, G, B]), start=t(0))), lambda: rang("set_visible", lane=r.choice(rangs), visible=r.random() < .7), lambda: k("list"), lambda: ("edit.undo", {})][g]())
            if g == 0: n += 1; marqs.append((gestes[-1][1]["lane"], "$%d" % n))
            if g == 1: n += 1; objs.append((gestes[-1][1]["object"], "$%d" % n))
            if g == 2: n += 1; notes.append("$%d" % n)
            gestes += [clic(), pris()] if g == 15 else [m("selection")]                # annuler fait lâcher à l'app Swift ce qui n'est plus là ; ici, refaire le rend
        yield "marques au hasard %d" % graine, "complet", gestes + annuler


def envois():
    """Les stems, les aux, les envois, et les routes qu'un geste rend impossibles."""
    S, MIDI, KICK, AUX, INST, IMAGE, B, VIDE = ("000000%s-0000-4000-8000-0000000000%s" % (n, n) for n in ("64", "66", "68", "05", "69", "6A", "6D", "6B")); INCONNU = "000000EE-0000-4000-8000-0000000000EE"
    MAIN, VOIX = ("0000000%d-0000-4000-8000-00000000000%d" % (n, n) for n in (1, 2)); P1, P2, REPERE = ("000000%s-0000-4000-8000-0000000000%s" % (n, n) for n in ("6E", "6F", "76"))
    st = lambda c, **p: ("stem." + c, p); e = lambda c, i, a=AUX, **p: ("send." + c, dict(id=i, aux=a, **p)); aux = lambda a, b, **p: ("aux.create", dict(start=a, end=b, **p)); pris = lambda *i: ("selection.set", dict(ids=list(i)))
    liste = lambda i: ("send.list", dict(id=i)); qui = lambda i: ("send.candidates", dict(id=i)); tous = [("aux.list", {})] + [liste(i) for i in (S, B, KICK, G, AUX)]; annuler = [("edit.undo", {})] * 5 + [("edit.redo", {})] * 5; cartes = ("send.selection", {})
    choix = lambda i, *a, **p: ("send.select", dict(id=i, auxes=list(a), **p)); stems = ("stem.list", {}); groupe = lambda *i: ("group.create", dict(ids=list(i)))
    yield "stems", "complet", [stems, st("add", name="Or"), st("add", name="", format="mono", color_index=12), st("add", name="x", format="quad"), st("add"), st("add", name="y", color_index=-2), stems, st("rename", id="$1", name="Argent"), st("rename", id="$1", name="Argent"), st("rename", id=MAIN, name="Tout"), st("rename", id=INCONNU, name="a"), st("rename", id="$1", name="  "),
        st("recolor", id="$1", color_index=4), st("recolor", id="$1", color_index=9), st("recolor", id="$1", color_hex="#12ab9F"), st("recolor", id="$1", color_hex="rouge"), st("recolor", id="$1"), st("recolor", id="$1", color_index=4), st("recolor", id=MAIN, color_hex="010203"), st("move", id="$1", index=1), st("move", id="$1", index=1), st("move", id="$1", index=3), st("move", id="$1", index=0), st("move", id="$1", index=4), st("move", id=MAIN, index=1), stems,
        st("mute", id="$1"), st("mute", id="$1"), st("mute", id="$1", muted=False), st("mute", id=MAIN), st("mute", id=MAIN, muted=False), st("set_gain", id="$1", db=3), st("set_output", id="$1", output="3-4"), st("set_output", id="$1", output="none"), st("set_output", id="$1", output="main"), st("set_output", id="$1", output="2-3"), st("set_output", id="$1", output="x"), st("set_output", id=MAIN, output="main"), st("set_output", id=MAIN, output="1-2"), st("set_output", id=MAIN, output="5-6"),
        st("route_to_main", id="$1", on=False), st("route_to_main", id="$1", on=True), st("route_to_main", id=VOIX, on=False), st("route_to_main", id=VOIX, on=True), st("route_to_main", id=MAIN, on=False), stems, st("remove", id=MAIN), st("remove", id="$1"), st("remove", id="$1"), st("remove", id=VOIX), stems] + annuler + [stems]
    yield "stems, objets", "complet", [st("assign", stem=VOIX, ids=[B, INST]), st("assign", stem=VOIX, ids=[B]), st("assign", stem=MAIN, ids=[S, B]), st("assign", stem=VOIX, ids=[G]), st("assign", stem=VOIX, ids=[KICK]), st("assign", stem=VOIX, ids=[IMAGE]), st("assign", stem=VOIX, ids=[IMAGE, B]), st("assign", stem=VOIX, ids=[KICK, B]), st("assign", stem=VOIX, ids=[]), st("assign", stem=INCONNU, ids=[B]), st("assign", stem=VOIX, ids=[INCONNU]), st("assign", stem=MAIN), pris(B, G), st("assign", stem=MAIN), stems] + annuler + [stems]
    for projet in ("complet", "format-56"):
        yield "envois, lire " + projet, projet, tous[:3] + [liste(INCONNU), qui(S), qui(AUX), qui(INCONNU), aux(1, 6, lane=20), aux(5, 9), aux(4, 4), aux(5, 2), aux(-3, 2, lane=21), aux(9.5, 11, lane=-2), aux(20, 22, lane=1), ("aux.list", {}), qui(S), qui("$1"), liste(S), liste("$1"), pris(S), ("debug.selection_send_scope", {})] + annuler
    place = lambda i, a=AUX, **p: e("set_position", i, a, **p)
    yield "envois, créer", "complet", [aux(0, 12, lane=20), aux(0, 12, lane=21), e("create", INST, "$1"), e("create", INST, "$1"), e("create", INST, "$2", position="input"), e("create", S, "$1", position="chain", index=1), e("create", S, "$2", after_plugin=P2), e("create", S, INCONNU), e("create", INCONNU), e("create", IMAGE), e("create", S, KICK), e("create", AUX), e("create", "$1", "$2"), e("create", "$2", "$1"), e("create", "$2", "$2"), e("create", KICK), e("create", G), e("create", B, "$1", follows_mix=False), e("create", B),
        e("create", MIDI, "$1", position="pre_fader"), e("create", MIDI, "$1", position="post_fader")] + tous + [qui("$1"), qui("$2"), e("set_level", S, db=-3), e("set_level", S, db=99), e("set_level", S, db=-99), e("set_level", S, db=-20), e("set_level", INST, db=-3), e("set_level", INST), e("set_level", "$2", "$1", db=-3), e("enable", S, enabled=False), e("enable", S, enabled=False), e("enable", S, enabled=True), e("enable", B, enabled=True), e("enable", "$2", "$1", enabled=True), e("enable", MIDI, enabled=True), e("enable", MIDI, "$1", enabled=False),
        e("remove", S), e("remove", S), e("remove", B), e("remove", INCONNU)] + tous + annuler
    yield "envois, place", "complet", [aux(0, 12, lane=20), e("create", S, "$1")] + [place(S, **p) for p in (dict(position="input"), dict(position="end"), dict(position="chain", index=0), dict(position="chain", index=2), dict(position="chain", index=99), dict(position="chain", index=-4), dict(position="chain"), dict(before_plugin=P1), dict(after_plugin=P1), dict(after_plugin=REPERE), dict(before_plugin=P1, after_plugin=P2), dict(before_plugin=INCONNU), dict(before_plugin="x"), dict(position="input", before_plugin=P1), dict(position="chain", after_plugin=P2), dict(position="pre_fader"), dict(position="post_fader"), dict(follows_mix=False), dict(follows_mix=True), dict(position="milieu"), dict(), dict(position="input", follows_mix=False))] + [
        place(S, "$1", before_plugin=P2), liste(S), place(S, before_plugin=P2), liste(S), place(S, "$1", after_plugin=P2), liste(S), place(B, position="end"), place(INST, position="end"), liste(S)] + annuler
    vers = lambda i, a, b: ("send.retarget", dict(id=i, aux=a, to=b))
    yield "envois, viser", "complet", [aux(0, 12, lane=20), aux(0, 12, lane=21), choix(S, AUX), vers(S, AUX, "$1"), cartes, vers(S, AUX, "$1"), vers(S, "$1", "$1"), vers(S, "$1", KICK), vers(S, "$1", INCONNU), e("create", S, "$2"), vers(S, "$1", "$2"), e("create", "$1", "$2"), e("create", "$2", AUX), vers("$2", AUX, "$1"), vers("$1", "$2", AUX), vers("$1", AUX, "$1"), vers(INCONNU, AUX, "$1"), vers(B, AUX, "$1"), liste(S), liste(B)] + annuler
    niv = lambda d, a=AUX, **p: ("send.adjust_level", dict(aux=a, db=d, **p))
    yield "envois, sélection", "complet", [aux(0, 12, lane=20), aux(0, 12, lane=21), aux(1, 11, lane=22), pris(S, B, KICK, IMAGE), niv(3), niv(-6, "$1"), niv(70, "$1"), niv(-5, "$1"), niv(100, "$1"), niv(3, KICK), niv(3, INCONNU), niv(2, ids=[S]), niv(2, ids=[INCONNU]), ("selection.get", {}), niv(0), e("reset_level", S), e("reset_level", S), e("reset_level", KICK), e("reset_level", INCONNU), e("reset_level", S, INCONNU), ("selection.get", {}), pris(S, B, KICK, IMAGE), niv(66, "$2"), ("send.reset_selected", {}), ("send.reset_selected", {}),
        cartes, ("send.copy", {}), ("send.paste", {}), ("send.remove_selected", {}), e("create", S), e("create", S, "$1"), e("create", S, "$2", position="chain", index=2), e("create", S, "$3", position="input"), choix(S, AUX), cartes, choix(S, "$2", mode="range"), choix(S, AUX, mode="toggle"), choix(S, "$3", mode="add"), choix(S, AUX, "$1", mode="toggle"), choix(S, mode="range"), choix(S, AUX, mode="x"), choix(S, INCONNU), choix(B, AUX), choix(B, AUX, mode="add"), choix(INST, AUX), choix(S), cartes, choix(S, "$2", AUX), ("send.copy", {}), cartes,
        pris(B, G), ("send.paste", {}), liste(B), liste(G), ("send.paste", dict(ids=[KICK, IMAGE, "$1", AUX])), ("send.paste", dict(ids=[])), ("send.paste", dict(ids=[INCONNU])), ("clipboard.copy", {}), cartes, choix(S, "$2", AUX), ("send.remove_selected", {}), cartes, choix(S, "$1"), ("send.deselect", {}), cartes, liste(S), ("edit.undo", {}), liste(S)] + annuler
    boucle = [aux(0, 12, lane=20), aux(0, 12, lane=21), e("create", INST, "$1"), e("create", "$1", "$2"), e("create", "$2", AUX)]
    for politique in ("ask", "assume_yes", "assume_no"):
        for reponse in ({}, dict(cut_routes=True), dict(cut_routes=False)):
            dire = [("app.set_dialog_policy", dict(policy=politique)), ("app.dialogs", dict(clear=True))]; fin = tous + [("app.dialogs", dict(clear=True))] + annuler + tous + [("app.set_dialog_policy", dict(policy="ask"))]; nom = "routes coupées %s %s" % (politique, reponse.get("cut_routes")); st2 = lambda c, **p: ("stem." + c, dict(p, **reponse))
            yield nom + ", stem", "complet", dire + boucle + [e("create", S), st2("assign", stem=VOIX, ids=["$1"]), liste(INST), st2("assign", stem=VOIX, ids=[INST]), st2("assign", stem=VOIX, ids=[AUX]), ("edit.undo", {}), ("edit.redo", {})] + fin
            yield nom + ", groupe", "complet", dire + boucle + [("group.create", dict(ids=[INST, "$1"], **reponse)), ("group.create", dict(ids=[S, AUX], **reponse)), liste(S)] + fin
            yield nom + ", supprimer", "complet", dire + boucle + [("object.delete", dict(ids=["$1"], **reponse)), liste(INST), ("object.delete", dict(ids=[INST], **reponse)), ("edit.undo", {}), ("edit.undo", {}), liste(INST), ("edit.redo", {})] + fin
            yield nom + ", suite", "complet", dire + boucle + [("batch", dict(commands=[{"cmd": "stem.assign", "params": dict(stem=VOIX, ids=["$1"])}, {"cmd": "object.move", "params": dict(id=INST, start=10)}], **reponse)), ("batch", dict(commands=[{"cmd": "stem.assign", "params": dict(stem=VOIX, ids=[AUX])}, {"cmd": "object.move", "params": dict(id=INCONNU, start=10)}], **reponse))] + fin
    for graine in range(TIRAGES):
        r = random.Random(7300 + graine); objets = [S, B, KICK, MIDI, INST, G, VIDE, IMAGE]; auxes = ["$1", "$2", "$3", AUX]; lieux = ["$4", VOIX, MAIN]; a = lambda: r.choice(auxes); o = lambda: r.choice(objets + auxes); db = lambda: round(r.uniform(-70, 15), 2)
        ou = lambda: r.choice([{}, dict(position="input"), dict(position="end"), dict(position="chain", index=r.randint(0, 6)), dict(before_plugin=P2), dict(after_plugin=P1), dict(follows_mix=r.random() < .5)])
        gestes = [("group.expand", dict(id=G, expanded=True))] + [aux(r.randint(0, 3), r.randint(5, 14), lane=20 + i) for i in range(3)] + [st("add", name="Or")]; coupe = lambda: dict(cut_routes=r.random() < .7)
        for _ in range(30):
            gestes.append(r.choice([lambda: e("create", o(), a(), **ou()), lambda: e("create", o(), a(), **ou()), lambda: e("create", r.choice(auxes), a()), lambda: e("set_level", o(), a(), db=db()), lambda: e("enable", o(), a(), enabled=r.random() < .6), lambda: place(o(), a(), **ou()), lambda: vers(o(), a(), a()), lambda: e("remove", o(), a()), lambda: pris(*r.sample(objets + auxes, r.randint(1, 4))), lambda: niv(db() / 4, a()), lambda: e("reset_level", o(), a()),
                lambda: choix(S, *r.sample(auxes, r.randint(1, 2)), mode=r.choice(["replace", "add", "toggle", "range"])), lambda: ("send.copy", {}), lambda: ("send.paste", {}), lambda: st("assign", stem=r.choice(lieux), ids=r.sample([S, B, INST, G] + auxes, r.randint(1, 2)), **coupe()), lambda: st("move", id=r.choice(lieux[:2]), index=r.randint(1, 2)), lambda: st("remove", id="$4", **coupe()) if r.random() < .2 else stems, lambda: ("edit.undo", {})])())
            if gestes[-1][0] == "edit.undo": gestes += [pris(), ("send.deselect", {})]
        yield "envois au hasard %d" % graine, "complet", gestes + tous + annuler


def automations():
    """Les courbes : poser, prendre, tenir, courber, redresser, copier un passage ; celle de la vitesse emporte l'objet."""
    B, KICK, INST, IMAGE, AUX, MIDI, FX = ("000000%s-0000-4000-8000-0000000000%s" % (n, n) for n in ("6D", "68", "69", "6A", "05", "66", "6E")); INCONNU = "000000EE-0000-4000-8000-0000000000EE"
    c = lambda nom, i=B, q="volume", **p: ("automation." + nom, dict(id=i, param=q, **p)); pose = lambda i, q, *pts: c("set_points", i, q, points=[dict(zip("tvc", x)) for x in pts]); liste = lambda i=B: ("automation.list", dict(id=i)); ouvre = lambda i, **p: ("automation.open", dict(id=i, **p))
    rangs = ("automation.rows", {}); zone = lambda a, b, *l: ("timesel.set", dict(start=a, end=b, lanes=list(l))); COPIER, COUPER, COLLER = (("edit." + x, {}) for x in ("copy", "cut", "paste")); annuler = [("edit.undo", {})] * 6 + [("edit.redo", {})] * 6; sel = lambda *i: ("selection.set", dict(ids=list(i))); get = ("selection.get", {})
    curseur = lambda l, t: ("caret.set", dict(lane=l, time=t)); tire = lambda i, q, k, t, v=None, neuf=True, fin=False: c("drag_point", i, q, index=k, t=t, new_gesture=neuf, end=fin, **({} if v is None else dict(v=v))); son = lambda i: [("object.get", dict(id=i)), liste(i)]
    yield "courbes, poser", "complet", [liste(), liste(SON), liste(INCONNU), ("automation.list", {}), pose(B, "volume", (0, -6), (.5, 99, 2), (1, -200)), pose(B, "volume", (0, -6), (.5, 99, 2), (1, -200)), pose(B, "pan", (.2, -3), (3, .5, -.5), (-1, 0)), pose(B, "send:" + AUX, (0, -70), (1, 9)), pose(B, "plugin:%s:mix/2:a" % FX, (0, 2)), pose(B, "video:%s:x" % FX, (0, -2)), pose(B, "chainInGain", (0, 0)), pose(B, {"type": "chainInGain"}, (0, 30)), pose(B, {"type": "send", "auxID": AUX}, (0, -3)), pose(B, {"type": "send"}, (0, 0)), pose(B, {"type": "rien"}, (0, 0)), pose(B, 3, (0, 0)), pose(B, "send:x", (0, 0)),
        ("automation.set_points", dict(id=B, points=[])), ("automation.set_points", dict(id=B, param="volume")), c("set_points", points=[{"t": 1}]), c("set_points", points=[{"t": 1, "v": 0}, 3]), c("set_points", points=3), liste(), ouvre(B), ouvre(B), ouvre(B, open=True), ouvre(INCONNU), rangs, pose(B, "volume"), pose(B, "volume"), rangs, pose(KICK, "volume", (0, 0)), pose(G, "pan", (0, 0), (2, 1)), pose(MIDI, "volume", (0, 1)), pose(AUX, "volume", (0, 1)), liste()] + annuler + [liste()]
    yield "courbes, prendre", "complet", [pose(B, "volume", (0, -6, .5), (.5, 0, -.3), (1, -20), (.25, 3)), pose(B, "pan", (.5, 0, .2), (.9, 1)), ouvre(B, open=True), rangs, c("select_points", indices=[0, 2]), rangs, c("select_points", indices=[7]), c("select_points", indices=[-1]), c("select_points", indices="x"), c("select_points", indices=[]), rangs, c("select_points", KICK, indices=[]), c("select_points", KICK, indices=[0]), c("select_points", indices=[0, 1, 3]), ("automation.straighten", dict(selection=True)), c("straighten"), c("straighten"), c("straighten", index=9), c("straighten", q="pan", index=0), ("automation.straighten", {}), zone(3, 4, 4, 5), rangs, get, zone(3, 3.3, 4), rangs, ("timesel.clear", {}), rangs, zone(0, 3, 4), rangs, ("selection.clear", {}), rangs, zone(3, 4, 4, 5), ("automation.straighten", dict(selection=True))] + annuler
    for q, a, b in (("volume", -12, 12), ("pan", -.5, .5), ("speed", -5, 7)):
        base = pose(B, q, (0, a), (.5, b), (.8, a, .4)); roue = lambda k, n, **p: c("wheel_curvature", B, q, index=k, steps=n, **p)
        yield "courbes, tenir " + q, "complet", [base, liste(), tire(B, q, 1, .6), tire(B, q, 1, .7, b + .2), tire(B, q, 1, .3, 200), tire(B, q, 1, .4, None, False), tire(B, q, 1, 5, a, False, True), tire(B, q, 0, -.5), tire(B, q, 0, .1, 0, True, True), tire(B, q, 9, 0), tire(B, q, -1, 0), c("drag_point", index=0)] + son(B) + annuler + son(B)
        yield "courbes, molette " + q, "complet", [base, roue(0, 1), roue(0, 2), roue(0, -2, new_gesture=False), roue(0, -1, new_gesture=False), roue(0, -1, new_gesture=False), roue(0, -1, new_gesture=False), roue(0, -3, new_gesture=False), roue(1, 50), roue(1, -7), roue(2, 3), roue(5, 1), roue(1, 0)] + son(B) + annuler + son(B)
    for i, decrit in ((B, "simple"), (SON, "boucle à l'envers"), (KICK, "dans un groupe"), (INST, "instrument")):
        regle = [("object.set_reversed", dict(id=i, reversed=True)), ("object.set_fades", dict(id=i, fade_in=.2, fade_out=.3))] if i == KICK else [("object.set_fades", dict(id=i, fade_in=.2, fade_out=.3)), ("object.add_marker", dict(id=i, rel=.4, duration=.3)), ("object.add_marker", dict(id=i, rel=-.2))]
        yield "courbes, vitesse " + decrit, "complet", [("group.expand", dict(id=G, expanded=True))] + regle + [pose(i, "volume", (0, 0), (.5, -6), (1.5, -12), (-1, 2)), pose(i, "speed", (0, 0), (.5, 12), (.8, -12, .5))] + son(i) + [pose(i, "speed", (0, 0), (.5, -12), (.8, -12, .5))] + son(i) + [tire(i, "speed", 1, .3, 5)] + son(i) + [tire(i, "speed", 1, 50, -12)] + son(i) + [tire(i, "speed", 2, .4)] + son(i) + [pose(i, "speed", (0, -48))] + son(i) + [pose(i, "speed")] + son(i) + annuler + son(i)
    yield "courbes, passage", "complet", [pose(B, "volume", (.1, -6, .5), (.5, 0, -.3), (.9, -20), (3, 3)), pose(B, "pan", (.5, 1, .2), (.9, -1)), pose(INST, "volume", (.2, 3), (1, -10), (1.5, 0)), pose(INST, "send:" + AUX, (.5, -10)), ouvre(B, open=True), ouvre(INST, open=True), rangs, COLLER, zone(3, 3.6, 7), rangs, COPIER, zone(9, 9.5, 3, 4), rangs, COLLER, get, rangs, COLLER, liste(INST), COUPER, liste(INST), zone(3, 4, 7, 8), COPIER, zone(9.2, 11, 3, 4), COLLER, liste(INST), zone(3, 4, 8), COPIER, zone(9.2, 11, 3), COLLER, liste(INST), rangs, ("selection.clear", {}), COPIER, curseur(7, 3.25), rangs, COLLER, liste(), ("edit.undo", {}), ("project.set_snap", dict(enabled=True)), curseur(7, 3.3), COLLER, liste(), curseur(7, 50), rangs, sel(KICK), COPIER, curseur(20, 1), COLLER,
        sel(B), COPIER, c("select_points", indices=[0]), COPIER, COUPER, liste(), curseur(20, 4), COLLER, zone(0, 1, 0), COPIER, COUPER, curseur(20, 8), COLLER, sel(KICK), COUPER, curseur(20, 11), COLLER, COUPER, COUPER] + annuler
    for graine in range(TIRAGES):
        r = random.Random(9100 + graine); objets = [B, KICK, INST, SON]; quoi = ["volume", "pan", "speed", "send:" + AUX]; o = lambda: r.choice(objets); q = lambda: r.choice(quoi); x = lambda a, b: round(r.uniform(a, b), 3)
        val = lambda p: x(-1, 1) if p == "pan" else x(-20, 20); pts = lambda p: [(x(-.5, 2.5), val(p), *r.choice([(), (), (x(-1, 1),)])) for _ in range(r.randint(1, 5))]
        def lance():
            i, p = o(), q(); return pose(i, p, *pts(p))
        # Une copie d'ici d'abord : sinon un collage reprend ce qu'une suite d'avant a copié.
        gestes = [("selection.set", dict(ids=[B])), ("edit.copy", {}), ("selection.clear", {}), ("group.expand", dict(id=G, expanded=True))] + [pose(i, p, *pts(p)) for i in objets for p in r.sample(quoi, 2)] + [ouvre(i, open=True) for i in r.sample(objets, 2)] + [rangs]
        for _ in range(30):
            def tenir():
                i, p, k = o(), q(), r.randint(0, 3); return [tire(i, p, k, x(0, 2), val(p), n == 0) for n in range(r.randint(1, 3))]
            gestes += r.choice([tenir, tenir, lambda: [lance()], lambda: [c("wheel_curvature", o(), q(), index=r.randint(0, 3), steps=r.randint(-6, 6))], lambda: [c("straighten", o(), q())], lambda: [zone(a := x(0, 11), a + x(.1, 3), *r.sample(range(0, 14), 3)), COPIER], lambda: [zone(a := x(0, 11), a + x(.1, 3), *r.sample(range(0, 14), 3)), COLLER, get], lambda: [zone(a := x(0, 11), a + x(.1, 3), r.randint(0, 14)), rangs, COUPER], lambda: [curseur(r.randint(0, 14), x(0, 12)), COLLER],
                lambda: [ouvre(o())], lambda: [("object.set_speed", dict(id=o(), ratio=x(.5, 2)))], lambda: [("object.trim", dict(id=B, start=x(2, 4), duration=x(.5, 2)))], lambda: [("edit.undo", {})], lambda: [("selection.clear", {})], lambda: [rangs]])()
            if gestes[-1][0] == "edit.undo": gestes += [("selection.clear", {})]
        yield "courbes au hasard %d" % graine, "complet", gestes + [rangs] + [liste(i) for i in objets] + annuler


def superposes(items):
    """Combien de fois deux objets d'une ligne sont l'un sur l'autre, crossfades et infinis à part."""
    n, fin = 0, lambda o: o["startTime"] + o["duration"]; vus = [o for o in items if not o.get("isInfinite")]
    for i, o in enumerate(vus):
        for q in vus[i + 1:]:
            g, d = sorted((o, q), key=lambda o: o["startTime"]); commun = min(fin(g), fin(d)) - d["startTime"]
            n += o["lane"] == q["lane"] and commun >= 1e-6 and not (fin(d) > fin(g) and abs(g["fadeOut"] - commun) <= 1e-4 and abs(d["fadeIn"] - commun) <= 1e-4)
    return n + sum(superposes(o["kind"].get("children", [])) for o in items)


def plat(points, rang):
    """Le passage que ce point ouvre n'a pas de pente."""
    apres = [q for q in points if q["t"] > points[rang]["t"]]
    return bool(apres) and min(apres, key=lambda q: q["t"])["v"] == points[rang]["v"]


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
    yield from zones(); yield from reunions(); yield from lachers(); yield from collages(); yield from marques(); yield from envois(); yield from automations()


def ranger(x):
    """Une zone glissée repose ses objets dans un ordre que l'app Swift tire au hasard : ils se comparent par ligne et début."""
    for v in x.values() if isinstance(x, dict) else x if isinstance(x, list) else (): ranger(v)
    for k in {"items", "children", "comments"} & set(x) if isinstance(x, dict) else ():
        if isinstance(x[k], list): x[k].sort(key=lambda o: (o.get("lane", 0), o["startTime"], o["duration"], o.get("text", "")))


def sans_reperes(x):
    """Un collage de l'app Swift laisse au repère d'un envoi l'aux d'origine, ou le refait sans le nom que le fichier d'essai lui donne."""
    for v in x.values() if isinstance(x, dict) else x if isinstance(x, list) else (): sans_reperes(v)
    if isinstance(x, list): x[:] = [p for p in x if not (isinstance(p, dict) and p.get("sendMarker"))]


def bac_perdu(projet):
    """Un plugin nomme un bac que le projet n'a pas."""
    texte = json.dumps(projet["items"]); return bool(set(re.findall(r'"linkID": "([^"]+)"', texte)) - {b["id"] for b in projet.get("fxLinks", [])})


def touche_deux_fois(x):
    """Coller un envoi dont la cible garde le souvenir d'une courbe : l'app Swift le note une deuxième fois."""
    for v in x.values() if isinstance(x, dict) else x if isinstance(x, list) else (): touche_deux_fois(v)
    if isinstance(x, dict) and "automationTouch" in x: x["automationTouch"] = [p for i, p in enumerate(x["automationTouch"]) if p not in x["automationTouch"][:i]]


def trop_long(objets): return any(max(o.get("fadeIn", 0), o.get("fadeOut", 0)) > o["duration"] + 1e-9 or trop_long(o["kind"].get("children") or []) for o in objets)


def main():
    voulus = 0; aller_retour.PRES = 1e-12; swift, rust = App(sys.argv[1], "Swift"), App(sys.argv[2], "Rust"); bad = gestes = 0
    try:
        vues = set(); sons(swift.home); sons(rust.home)
        a_jouer = [(s, 0) for s in suites() if not sys.argv[3:] or any(x in s[0] for x in sys.argv[3:])]; n = 0
        k, sur = map(int, os.environ.get("PART", "0/1").split("/")); a_jouer = a_jouer[k::sur]                   # PART=1/4 : la deuxième part sur quatre, pour en lancer plusieurs à la fois
        while a_jouer:
            (nom, projet, suite), essai = a_jouer.pop(0); n += 1
            for cmd in sorted({c for c, _ in suite if not c.startswith("debug.")} - vues):
                vues.add(cmd); d = diff(swift.ask("help", name=cmd), rust.ask("help", name=cmd))
                bad += bool(d); [print("help %s  %s" % (cmd, x)) for x in d]
            connus = open("%s/%s.objekat" % (FIX, projet), encoding="utf-8").read().upper()
            for app in (swift, rust):
                for _ in range(app.ask("tab.list")["count"] - 1): app.ask("tab.close", discard=True)
                ici = "%s/s%d" % (app.home, n); os.makedirs(ici); shutil.copy("%s/%s.objekat" % (FIX, projet), ici + "/a.objekat")
                app.ask("project.new"); app.ask("project.open", path=ici + "/a.objekat", repair_plugin_ids=False); app.ask("selection.clear")       # l'app Swift garde la zone et le point d'insertion du projet d'avant
            faux = 0; avant = None; rien = seuls = False; poses = {swift: [], rust: []}
            garde = False; perdu = {}
            for i, (cmd, p) in enumerate(suite):
                garde |= "keep" in p or cmd in ("timesel.group", "timesel.copy", "timesel.cut")
                def vu(app):
                    vrai = re.sub(r"\$(\d+)", lambda m: (poses[app][int(m[1]) - 1:] or ["000000EE-0000-4000-8000-0000000000EE"])[0], json.dumps(p).replace("<ici>", app.home).replace("<fichier>", "%s/s%d/a.objekat" % (app.home, n))); r = app.ask(cmd, **json.loads(vrai))
                    if cmd in ("object.add", "group.create", "midi.create_clip") and "id" in r: poses[app].append(r["id"])
                    if cmd in NEUFS and NEUFS[cmd] in r: poses[app].append(r[NEUFS[cmd]])
                    if cmd.startswith(("selection.", "object.split", "crossfade.sel", "timesel.", "caret.", "object.dup", "debug.timesel", "debug.trim_drop", "clipboard.")): r = {k: sorted(v, key=str) if isinstance(v, list) else v for k, v in r.items()}          # l'app Swift les rend au hasard
                    fait = app.ask("project.get_state"); la = json.dumps(fait)
                    for k in {"ids", "inspector_ids", "effective_ids", "comment_ids"} & set(r) if not cmd.startswith("selection.set") else (): r[k] = [x for x in r[k] if x in la]; r["count"] = len(r.get("ids", ()))
                    if cmd == "transport.state": [r.pop(k) for k in ("playhead", *(("cursor", "displayed", "position") if "hasard" in nom or "coller" in nom else ()))]      # elle oublie d'amener la tête au curseur après un blanc inséré, et déplace le curseur en retard
                    if ("coller" in nom or "courbes" in nom) and isinstance(r.get("caret"), dict): r["caret"].pop("time", None)          # le même retard
                    r.pop("engine_loop", None)
                    if "envois" in nom: touche_deux_fois(fait)
                    if cmd == "automation.rows" and "hasard" in nom: r.pop("selected_points"); r.pop("caret")     # elle lâche les points de la zone après un geste, la zone restant ; et le curseur, en retard, peut être hors d'une rangée
                    if r.get("selected_points"): r["selected_points"].sort(key=str)                             # un ensemble : sans ordre
                    if cmd == "app.dialogs": r = {"dialogs": [{k: v for k, v in x.items() if k != "at"} for x in r["dialogs"] if i > 1]}      # ce que l'ouverture a dit
                    if cmd == "debug.selection_send_scope": [r.pop(k, None) for k in ("new_ms", "reference_ms", "parents_checked")]
                    if "selection" in r: r["selection"] = [x for x in r["selection"] if x in la]                 # l'app Swift garde ceux qu'une annulation a enlevés
                    if cmd == "group.create" and "no group created" in r.get("error", ""):                       # fait, mais caché dans un groupe fermé : elle ne le retrouve pas
                        r = dict(id=app.ask("selection.get")["ids"][0], members=len(json.loads(vrai)["ids"])); poses[app].append(r["id"])
                    if cmd == "group.disband": r.pop("released", None)                                           # elle compte au mauvais étage un groupe imbriqué
                    if cmd == "midi.add_note" and NOTES in vrai: r = {}                                           # elle rend une autre note d'une prise partagée
                    if cmd in ("timesel.heal", "debug.move_drop") and "hasard" in nom and "error" in r: r["error"] = r["error"].split(":")[0]      # à plusieurs, elle donne la raison de l'un d'eux, tiré au hasard
                    if any(x in nom for x in ("zone", "lâcher", "insérer", "bloc", "bord", "verrou")): ranger(fait)
                    if "no such mark:" in r.get("error", ""): r["error"] = r["error"].split("{")[0]               # elle écrit les champs dans un ordre tiré au hasard
                    if "marques" in nom: fait.get("exportPrefs", {}).pop("deselectedRegions", None)               # elle oublie, en écrivant, une région décochée qui n'est plus là ; l'app Rust la garde, pour annuler
                    if "coller" in nom:
                        sans_reperes(fait); perdu[app] = bac_perdu(fait)
                        if suite[i - 1][0] == "tab.select": r.pop("comment_ids", None)                            # au retour dans un onglet, elle a lâché les commentaires (I-PRJ-02)
                    return normal(json.loads(unicodedata.normalize("NFC", re.sub(r'"(?=(%s|sons)/)' % re.escape(app.home[1:]), '"/', json.dumps([r, fait], ensure_ascii=False)).replace(app.home, "<ici>"))), connus)
                a, b = vu(swift), vu(rust); TRACE and print(i, cmd, b[1] == avant, a[0].get("error"), str(swift.ask("app.info").get("undo_depth")))
                if cmd == "debug.trim_drop" and p.get("edge") == "end" and b[0].get("dt") == 0: rien = True      # un bord droit qui ne bouge pas : l'app Swift pose un pas vide, et relit les notes
                if cmd == "clipboard.paste" and not a[0].get("ids", 1): seuls = True           # des commentaires seuls : pas de pas à eux, annuler défait aussi le geste d'avant
                if cmd == "clipboard.paste" and "error" in a[0] and "error" in b[0]: rien = True                # refusé : elle pose un pas vide
                if cmd == "group.eject" and "row of an infinite" in b[0].get("error", "") and "error" not in a[0]: break      # M-GRP-14 : l'app Swift l'y pose
                d = [x for x in diff(a, b) if "/fileSize: '(rien)'" not in x and not (garde and x.endswith("isExpanded: False | True"))]; gestes += 1     # l'app Swift l'oublie sur une copie, et replie un groupe pour un morceau qu'elle retire
                # Seize écarts voulus, où la suite s'arrête : ce pas vide ; ce collage de commentaires seuls ; un clip MIDI coupé par la zone, dans un groupe, qui arrive ouvert dans l'autre projet ; les commentaires sélectionnés, qu'elle lâche si un objet sélectionné part avec la zone coupée ; le côté Image, l'éditeur ou la séquence d'un objet coupé, qu'elle oublie si l'on change d'onglet avant d'annuler ; un collage plus bas que le clic, dans un groupe dont un enfant montre ses courbes ; un collage qui nomme un bac que l'annulation a retiré ; une copie d'objets disparus ; un groupe copié ouvert qu'elle replie ; un objet recouvert, puis rendu par l'annulation, qu'elle ne sélectionne plus ; une insertion qui replie au passage un groupe seul sur sa ligne ; un commentaire porté qu'elle perd avec son groupe recouvert ; l'envoi entre deux copies d'un glisser vise encore l'original (M-EDI-25) ; « copier » laisse liés les plugins d'une zone coupée en bout (M-EDI-24) ; une copie posée après celle d'un groupe ouvert change de
                # ligne ; le reste d'un objet recouvert garde un fondu plus long que lui (M-CRB-14).
                if cmd == "timesel.duplicate_time" and "nothing to duplicate" in b[0].get("error", "") and a[0].get("ids") and all(x.strip().startswith("/0/") for x in d): d = []      # rien ne s'est copié : elle répond l'original
                if cmd in ("send.set_level", "send.adjust_level") and b[1] == avant: rien = True        # un niveau déjà au plus bas : elle pose un pas vide (M-EDI-26)
                if d and re.match("timesel|object.ripple|debug", cmd) and superposes(a[1]["items"]) > superposes(b[1]["items"]): rien = True   # l'app Swift laisse deux objets l'un sur l'autre (M-EDI-09)
                if d and cmd == "automation.wheel_curvature" and plat(b[0]["points"], p["index"]): rien = True       # un passage plat ne se courbe pas (I-CRB-04)
                if cmd in MAINS and "error" not in b[0] and b[1] == avant:                   # une main qui ne change rien y laisse un pas vide (M-EDI-26) : on l'ôte, pour que les deux apps annulent ensemble
                    vrai = swift.ask("project.get_state")
                    if "error" not in swift.ask("edit.undo"):
                        fait = diff(vrai, swift.ask("project.get_state"))
                        if fait: swift.ask("edit.redo")
                        if TRACE: print("  ote", cmd, fait[:4])
                avant = b[1]
                double = cmd in ("object.duplicate", "timesel.duplicate_time")
                if d and (rien or cmd == "clipboard.paste" and all("/auxID: " in x or re.search(r"/children/\d+/(lane|pianoRollOpen): ", x) for x in d) or perdu.get(swift) and not perdu.get(rust) or any(c == "tab.select" for c, _ in suite[:i]) and all(re.search("/(imageSynoptics|editorLocks|midiSequences)", x) for x in d) or seuls and cmd in ("edit.undo", "edit.redo") or cmd.startswith("clipboard.") and "nothing selected" in b[0].get("error", "") or garde and cmd == "object.list" and len(a[0]["objects"]) < len(b[0]["objects"]) or p.get("alt") and all("/auxID: " in x or "/fade" in x and trop_long(a[1]["items"]) for x in d) or double and p.get("copied_plugins") == "copy" and all("/plugins/" in x or "/fxLinks" in x for x in d) or double and all(re.search(r"/items/\d+/lane: ", x) for x in d)
                          or cmd == "selection.get" and suite[i - 1][0] in ("edit.undo", "edit.redo", "timesel.cut") and all(set(a[0][k]) <= set(b[0][k]) for k in ("ids", "comment_ids"))
                          or p.get("insert_row") is not None and all(x.endswith("isExpanded: False | True") for x in d) or p.get("comments") and not a[0].get("comment_ids", 1) and b[0].get("comment_ids")
                          or all(re.search(r"/fade(In|Out): ", x) for x in d) and trop_long(a[1]["items"])):
                    voulus += 1; break
                if d and cmd in ("debug.timesel_translate", "debug.move_drop", "debug.move_infinite_block", "debug.trim_drop") and essai < 5:                  # l'app Swift pose ce qu'elle porte dans un ordre tiré au hasard : on rejoue
                    a_jouer.insert(0, ((nom, projet, suite), essai + 1)); faux = None; break
                if d:
                    faux += 1; print("  %s, geste %d : %s %s" % (nom, i, cmd, json.dumps(p)[:150])); [print("      " + x) for x in d[:8]]
                    break                                                                     # la suite partirait de deux projets différents
            if faux is None: continue
            bad += faux; print("%-20s %s" % (nom, "pareil" if not faux else "DIFFÉRENT"))
    finally: swift.stop(); rust.stop()
    print("%d écarts voulus" % voulus if voulus else "", "TOUT PAREIL, %d gestes" % gestes if not bad else "%d suites ou notices différentes" % bad); sys.exit(bool(bad))


if __name__ == "__main__": main()
