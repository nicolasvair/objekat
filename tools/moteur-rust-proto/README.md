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
./invariants/invariants.py --work DIR --count 20 [--reduce]  # ce qui ne doit pas changer le son, sur des projets au hasard
./sanitize.sh tsan && ./stress/tsan.py 0 8 2 [--app|--rt]    # courses entre fils ; temps réel du fil de la carte
./stress/mutants.py --work DIR --n 60                        # ce que les tests ne surveillent pas (stress/README.md)
```

- `objproto.h` : l'interface C. `engine/` : le moteur Rust (`lib.rs` graphe, `clip.rs` lecture, `dsp.rs`, `wait.rs` réveil).
  `morph.rs` passage d'un graphe à l'autre pendant la lecture, `map.rs` table horloge → timeline, `rec.rs` enregistrement, `midi.rs` notes et clavier.
- `session.h` : deux moteurs (gros bloc en avance, petit bloc sur la carte), transport, bascule de l'écoute. Résultats :
  `OBJEKAT - claude project/docs/enregistrement_moteur_rust.md`. `spy.c` : compte verrous et accès fichier du fil audio.
- `host.cpp` : JUCE (fichiers, AU, carte), l'hôte de plugins isolé, la mesure. `sinc_tables.c` : les tables de libsamplerate.

## L'avance

Aucun retard en sortie : chaque nœud est calculé en avance de la latence qui reste devant lui.
`entrée = sortie + latence de sa chaîne` ; `sortie = max(entrée du parent, entrée des auxes qu'il nourrit)`.
Une chaîne isolée compte un bloc de latence de plus. Cela ne vaut que pour ce qui se lit d'avance : une entrée
en direct ne peut pas être avancée.

## `--compat`

Reproduit des particularités de Tracktion, pour prouver d'où vient l'écart. Éteint par défaut.

1. Un envoi pré-fader n'est pas coupé à la fin de l'objet, mais à la fin du bloc où elle tombe.
2. La tête de lecture est arrondie à un échantillon de source sur la grille des blocs : la phase d'un fichier
   rééchantillonné dépend du bloc (±½ échantillon). Le bloc de l'export est celui de la carte (`--block` de `verify.py`, 512 par défaut).
3. MIDI : extinctions 0,1 ms plus tôt, notes reprises 0,1 ms plus tard, notes en avance au tour d'un groupe bouclé, expressions en avance
   dans un objet bouclé à IN > 0. Détail : `midi_moteur_rust.md`.

`--midi-log=CHEMIN` écrit les messages reçus par les instruments (`render`) ; `--start=S` part d'ailleurs ; `--stall=N` endort l'hôte un bloc sur N.
Parties MIDI de `check_session.py` : `size resume stuck alike late`. Vrais projets : `../moteur-rust-etape0/essais/reel_midi.py`.

Modifier pendant la lecture : ordre `HORLOGE edit FICHIER` du `--script` de `session`. Parties : `same joint neutral seam voices notes` (geste par
geste), `burst clicks` (rafales, chemin d'une COPIE de vrai projet : elles écrivent à côté, puis effacent), `mixed` (avec transport et prise), `leak`.

Isoler les plugins sans latence ajoutée : `--isole=N` (`render` et `session`), `remote.h`. Pannes et gestes, dans le `--script` de `session` : `kill HÔTE`,
`crash RANG`, `hang RANG`, `touch RANG RÉGLAGE VALEUR` (rang : dans `names`). Parties : `isole panne panne3 etat touche`. `--hosts=N` est l'ancienne voie, une chaîne par hôte et un bloc de latence.

Sans `--compat`, la position est exacte : le son ne dépend ni du bloc ni du point de départ.

Un défaut est exclu et compté (`KNOWN` dans `verify.py`) : la fin d'un groupe coupée de sa latence. Les références doivent
venir d'une app qui a les patchs moteur 0060 et 0061 (début d'export, boucle × vitesse).
