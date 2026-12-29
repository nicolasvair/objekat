# Stress du moteur Rust

Essayer de le faire tomber. `OBJ_STRESS_WORK` : un dossier où `reference.py build` a créé les projets (`projects/`). Les essais dans
l'app veulent aussi `OBJ_STRESS_APP`. Carte simulée, HOME cloné, aucune fenêtre.

| Script | Ce qu'il fait |
|---|---|
| `fuzz.py EXE GRAINE N JOBS` | projets abîmés au hasard, joués et modifiés en route, sans l'app (`op-proto`), « Latence complexe » une fois sur deux. Une graine se rejoue |
| `latences.py GRAINE N JOBS [son\|prises\|retard\|coutures\|direct] [--reduit]` | « Latence complexe » : projets, blocs, latences, sorties, écoutes et gestes au hasard ; même son, mêmes places de prises et retard annoncé qu'option éteinte. `coutures` : les défauts déjà trouvés, un par un. `direct` : à l'heure, seul sur la machine |
| `sizes.py EXE [cas]` | projets énormes, blocs et fréquences absurdes |
| `media.py [cas]` | fichiers son malades : vides, tronqués, NaN, 64 canaux, fréquence folle, 3 milliards d'images |
| `monkey.py GRAINE N SECONDES JOBS` | gestes au hasard dans l'app, tirés de la description que l'API donne d'elle-même. Une fois sur deux (toujours avec `OBJ_LATENCE=1`), « Latence complexe » : latences, sorties, écoutes, groupes d'entrées, prises |
| `abuse.py [cas]` | cartes extrêmes, fichiers retirés en lecture, onglets, sorties brutales, rafales, mémoire |
| `unplug.py [cas]` | un disque (image créée puis retirée) éjecté, arraché en lecture ou pendant un export ; un fichier réécrit sur place |
| `op-proto rack` | les plugins s'ouvrent dans l'ordre du projet (`rack.h`) |
| `synthes.cpp` | un synthé AU sans moteur : se répète-t-il, l'ordre d'ouverture s'entend-il |
| `espion_au.c` | le journal de tout ce que l'app fait à ses instruments AU, message par message |
| `tsan.py GRAINE N JOBS [--app\|--rt]` | courses entre fils (ThreadSanitizer, après `./sanitize.sh tsan`) : la session d'`op-proto`, ou `--app` : le lecteur de l'app. `--rt` (RealtimeSanitizer, sur `build/op-proto`) : ce qui alloue ou verrouille sur le fil de la carte |
| `mutants.py --work DIR [--n 60] [--seed 0] [--jobs 3] [--files …] [--at fichier.rs:ligne]` | change un signe du moteur à la fois et passe tous les tests : un `SURVIT` est une ligne que rien ne surveille, ou un changement sans effet. Le moteur d'origine n'est pas touché |

À côté : [`../invariants/invariants.py`](../invariants/invariants.py) `--work DIR --seed 0 --count 20 [--only bloc,saut,notes] [--reduce]` : des projets au hasard dont le son ne doit PAS
changer quand on change ce qui ne compte pas (taille des blocs, départ, décalage, coupe, ordre, groupe neutre, tours déroulés…). Pas de référence à écrire, pas besoin de Tracktion.

La lecture sur disque se force par l'environnement : `OP_STREAM_MB=0` (tout sur disque), `OP_STREAM_KEEP_MB=0` (rien gardé), `OP_DISK_MS=50` (disque lent), `OP_STREAM_STATS=1` (compteurs d'`op-proto`).

`fuzz.py` et `sizes.py` disent beaucoup plus sur un `op-proto` compilé avec le détecteur de mémoire (`-Zsanitizer=address`, que le Rust stable accepte avec `RUSTC_BOOTSTRAP=1`,
`-Cdebug-assertions -Coverflow-checks`, et `host.cpp` en `-fsanitize=address,undefined`) : c'est lui qui a trouvé la lecture du graphe détruit.
