#!/usr/bin/env python3
"""Ce que l'app Rust JOUE avec des plugins et des instruments, comparé à ce qu'elle exporte (docs/portage/lot-4.md).

    lecture_plugins.py APP_RUST [CAS ...]

Sur Mac, carte simulée, sans fenêtre : les cas à plugins de meme_son.py, sur des sons à la fréquence de la carte et sans aigus (la lecture a un filtre plus
rapide que l'export). Ni chorus ni phaser : leur phase court déjà quand la lecture part.
"""
import os, sys, time
import numpy as np
import aller_retour, meme_son as m

lancer = aller_retour.app_launch.launch
aller_retour.app_launch.launch = lambda app, *a, **k: lancer(app, *["--virtual-audio=bs:128" if x == "--no-audio" else x for x in a], **k)
m.SONS = {k: (v[0], 48000, 3) for k, v in m.SONS.items()}
SANS_PHASE = [m.gains_de_plugin, m.latences, m.courbes_de_plugin, m.apple, m.apple_courbes, m.notes, m.notes_en_boucle, m.notes_de_groupe, m.notes_mpe, m.notes_accordees]


def main():
    app = m.App(sys.argv[1], "Rust"); ou = app.home + "/essai"; os.makedirs(ou); m.sons(ou, bruit=0); mauvais = 0
    try:
        for n, cas in enumerate(SANS_PHASE):
            if sys.argv[2:] and cas.__name__ not in sys.argv[2:]: continue
            p = m.Projet(app, ou); cas(p); f = "%s/p%d/p.objekat" % (ou, n); os.makedirs(os.path.dirname(f)); f = app.ask("project.save_as", path=f).get("path", f); p.ecrire(f)
            voulu = m.rendre(app, f, f + ".wav") / (1 << 23); app.ask("wait_idle", timeout_ms=20000)
            app.ask("perf.audio_probe", action="reset"); app.ask("transport.play", seconds=0); time.sleep(len(voulu) / m.SR + .5); app.ask("transport.stop")
            app.ask("perf.audio_probe", action="dump", path=f + ".raw"); joue = np.fromfile(f + ".raw", "<f4").reshape(-1, 2); stats = app.ask("perf.audio_probe", action="stats")
            k = min(len(voulu), len(joue)) - 4800; ecart = np.abs(voulu[:k] - joue[:k]).max(); haut = np.abs(voulu).max(); bon = k > m.SR and haut > .001 and ecart < haut * .01
            mauvais += not bon; print("%-20s niveau %.3f, écart %.6f, blocs manqués %s  %s" % (cas.__name__, haut, ecart, stats.get("missed"), "pareil" if bon else "DIFFÉRENT, à partir de %.4f s" % (np.flatnonzero(np.abs(voulu[:k] - joue[:k]).max(1) > haut * .01)[0] / m.SR if ecart >= haut * .01 else 0)), flush=True)
    finally: app.stop()
    sys.exit(bool(mauvais))


if __name__ == "__main__": main()
