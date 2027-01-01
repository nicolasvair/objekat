#!/usr/bin/env python3
"""Les deux apps devant les mêmes gestes : même réponse, et même projet après chacun (docs/portage/lot-2.md, point 5).

    memes_gestes.py APP_SWIFT APP_RUST [SUITE ...]

Sur Mac. Ni fenêtre, ni son, ni vraie carte ; dossier d'utilisateur jetable. Chaque suite part d'un projet d'essai. Les différences voulues sont
celles d'aller_retour.py.
"""
import json, os, random, shutil, sys
from aller_retour import App, FIX, diff, normal

G, SON, INFINI, NOTES = ("000000%02X-0000-4000-8000-0000000000%02X" % (n, n) for n in (0x67, 0x64, 0x6C, 0x66))
VITE = [{"at": 0, "bpm": 90}, {"at": 8, "bpm": 180}, {"at": 8, "bpm": 60}]


def carte(r):
    """Une carte au hasard : rampes, sauts, mesures."""
    points, at = [], 0
    for _ in range(r.randint(1, 4)):
        points.append({"at": at, "bpm": r.choice([60, 97.5, 120, 180, 12, 400])}); at += r.choice([0, 2, 4, 7.5])
    return dict(points=points, signatures=[{"at": 0, "numerator": r.choice([3, 4, 7]), "denominator": r.choice([4, 8])}, {"at": r.choice([6, 9, 12]), "numerator": 5, "denominator": 4}])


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


def main():
    swift, rust = App(sys.argv[1], "Swift"), App(sys.argv[2], "Rust"); bad = gestes = 0
    try:
        vues = set()
        for n, (nom, projet, suite) in enumerate(suites()):
            if sys.argv[3:] and not any(s in nom for s in sys.argv[3:]): continue
            for cmd in sorted({c for c, _ in suite} - vues):
                vues.add(cmd); d = diff(swift.ask("help", name=cmd), rust.ask("help", name=cmd))
                bad += bool(d); [print("help %s  %s" % (cmd, x)) for x in d]
            connus = open("%s/%s.objekat" % (FIX, projet), encoding="utf-8").read().upper()
            for app in (swift, rust):
                ici = "%s/s%d" % (app.home, n); os.makedirs(ici); shutil.copy("%s/%s.objekat" % (FIX, projet), ici + "/a.objekat")
                app.ask("project.open", path=ici + "/a.objekat", repair_plugin_ids=False)
            faux = 0
            for i, (cmd, p) in enumerate(suite):
                def vu(app): return normal(json.loads(json.dumps([app.ask(cmd, **p), app.ask("project.get_state")]).replace(app.home, "<ici>")), connus)
                d = diff(vu(swift), vu(rust)); gestes += 1
                if d:
                    faux += 1; print("  %s, geste %d : %s %s" % (nom, i, cmd, json.dumps(p)[:150])); [print("      " + x) for x in d[:8]]
                    break                                                                     # la suite partirait de deux projets différents
            bad += faux; print("%-20s %s" % (nom, "pareil" if not faux else "DIFFÉRENT"))
    finally: swift.stop(); rust.stop()
    print("TOUT PAREIL, %d gestes" % gestes if not bad else "%d suites ou notices différentes" % bad); sys.exit(bool(bad))


if __name__ == "__main__": main()
