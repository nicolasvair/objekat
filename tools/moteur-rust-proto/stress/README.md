# Stress du moteur Rust

Essayer de le faire tomber. `OBJ_STRESS_WORK` : un dossier où `reference.py build` a créé les projets (`projects/`). Les essais dans
l'app veulent aussi `OBJ_STRESS_APP`. Carte simulée, HOME cloné, aucune fenêtre.

| Script | Ce qu'il fait |
|---|---|
| `fuzz.py EXE GRAINE N JOBS` | projets abîmés au hasard, joués et modifiés en route, sans l'app (`op-proto`). Une graine se rejoue |
| `sizes.py EXE [cas]` | projets énormes, blocs et fréquences absurdes |
| `media.py rust\|tracktion [cas]` | fichiers son malades : vides, tronqués, NaN, 64 canaux, fréquence folle, 3 milliards d'images |
| `monkey.py rust\|tracktion GRAINE N SECONDES JOBS` | gestes au hasard dans l'app, tirés de la description que l'API donne d'elle-même |
| `abuse.py rust\|tracktion [cas]` | cartes extrêmes, fichiers retirés en lecture, onglets, sorties brutales, rafales, mémoire |

`fuzz.py` et `sizes.py` disent beaucoup plus sur un `op-proto` compilé avec le détecteur de mémoire (Rust nightly `-Zsanitizer=address`,
`-Cdebug-assertions -Coverflow-checks`, et `host.cpp` en `-fsanitize=address,undefined`) : c'est lui qui a trouvé la lecture du graphe détruit.
