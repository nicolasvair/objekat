# Prototype du moteur Rust

Hors de l'app : aucun interrupteur, aucune interface. Sert à trancher les seuils du §8 de
`OBJEKAT - claude project/docs/etape0_moteur_rust.md`. Résultats : `OBJEKAT - claude project/docs/prototype_moteur_rust.md`.

```bash
./build.sh                                                   # arm64 ; « ./build.sh arm64 x86_64 » : universel
./verify.py --work DIR [--compat] [--hosts 2] [nom ...]      # son contre Tracktion (DIR : voir reference.py)
./compare_live.py derive PROJET.objekat SORTIE.objekat       # projet que les deux moteurs savent jouer
./compare_live.py run --app APP_RELEASE [--block 64] PROJET  # CPU en lecture, carte cadencée, aucun son
build/op-proto live PROJET --hosts=2 --kill-after=2 --count-allocs
../audio_state_guard.py run -- ./compare_live.py run --real --sr 96000 --app APP PROJET   # vraie carte, muette, à SA fréquence
./check_session.py --work DIR PARTIE...                      # transport, écoute, enregistrement, MIDI (parties : les fonctions du fichier)
```

- `objproto.h` : l'interface C. `engine/` : le moteur Rust (`lib.rs` graphe, `clip.rs` lecture, `dsp.rs`, `wait.rs` réveil).
  `map.rs` table horloge → timeline, `rec.rs` enregistrement, `midi.rs` notes et clavier.
- `session.h` : deux moteurs (gros bloc en avance, petit bloc sur la carte), transport, bascule de l'écoute. Résultats :
  `OBJEKAT - claude project/docs/enregistrement_moteur_rust.md`. `spy.c` : compte verrous et accès fichier du fil audio.
- `host.cpp` : JUCE (fichiers, AU, carte), l'hôte de plugins isolé, la mesure. `sinc_tables.c` : les tables de libsamplerate.

## L'avance

Aucun retard en sortie : chaque nœud est calculé en avance de la latence qui reste devant lui.
`entrée = sortie + latence de sa chaîne` ; `sortie = max(entrée du parent, entrée des auxes qu'il nourrit)`.
Une chaîne isolée compte un bloc de latence de plus. Cela ne vaut que pour ce qui se lit d'avance : une entrée
en direct ne peut pas être avancée.

## `--compat`

Reproduit trois particularités de Tracktion, pour prouver d'où vient l'écart. Éteint par défaut.

1. Un envoi pré-fader laisse passer un bloc entier après la fin de l'objet.
2. La tête de lecture est arrondie à un échantillon de source sur la grille des blocs : la phase d'un fichier
   rééchantillonné dépend du bloc (±½ échantillon). Le bloc de l'export est celui de la carte (`BLOCK` dans `verify.py`).
3. Boucle d'un clip à vitesse ≠ 1 : jouée depuis IN / vitesse (bug de Tracktion).

Sans `--compat`, la position est exacte : le son ne dépend ni du bloc ni du point de départ.

Deux défauts sont exclus et comptés (`KNOWN` dans `verify.py`) : le début d'export abîmé par la latence, et la fin
d'un groupe coupée de sa latence.
