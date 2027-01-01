#!/usr/bin/env python3
"""Les deux apps devant les mêmes gestes : même réponse, et même projet après chacun (docs/portage/lot-2.md, point 5).

    memes_gestes.py APP_SWIFT APP_RUST [SUITE ...]

Sur Mac. Ni fenêtre, ni son, ni vraie carte ; dossier d'utilisateur jetable. Chaque suite part d'un projet d'essai. Les différences voulues sont
celles d'aller_retour.py. Dans un geste, « <ici> » est le dossier de l'app (les sons d'essai y sont) et « $1 » le premier objet que la suite a posé.
"""
import json, os, random, re, shutil, subprocess, sys, wave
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


def main():
    swift, rust = App(sys.argv[1], "Swift"), App(sys.argv[2], "Rust"); bad = gestes = 0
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
            for i, (cmd, p) in enumerate(suite):
                def vu(app):
                    vrai = re.sub(r"\$(\d+)", lambda m: poses[app][int(m[1]) - 1], json.dumps(p).replace("<ici>", app.home)); r = app.ask(cmd, **json.loads(vrai))
                    if cmd == "object.add" and "id" in r: poses[app].append(r["id"])
                    if cmd.startswith("selection."): r = {k: sorted(v) if isinstance(v, list) else v for k, v in r.items()}          # l'app Swift les rend au hasard
                    return normal(json.loads(json.dumps([r, app.ask("project.get_state")]).replace(app.home, "<ici>")), connus)
                d = diff(vu(swift), vu(rust)); gestes += 1
                if d:
                    faux += 1; print("  %s, geste %d : %s %s" % (nom, i, cmd, json.dumps(p)[:150])); [print("      " + x) for x in d[:8]]
                    break                                                                     # la suite partirait de deux projets différents
            bad += faux; print("%-20s %s" % (nom, "pareil" if not faux else "DIFFÉRENT"))
    finally: swift.stop(); rust.stop()
    print("TOUT PAREIL, %d gestes" % gestes if not bad else "%d suites ou notices différentes" % bad); sys.exit(bool(bad))


if __name__ == "__main__": main()
