# Étape 0 du moteur Rust : outils de mesure

Rapport : `OBJEKAT - claude project/docs/etape0_moteur_rust.md`. Tout tourne en `--headless --no-recent`, dans un
dossier personnel factice, avec la carte virtuelle ou sans audio. Donner un `--work` court, hors du dépôt.

| Script | Rôle |
|---|---|
| `reference.py` | 30 projets de référence : `build`, `render`, `compare`, `selftest` |

Build instrumenté : `xcodebuild … -configuration Debug CLANG_COVERAGE_MAPPING=YES CLANG_COVERAGE_MAPPING_LINKER_ARGS=YES`.

Comparer deux versions de l'app :

    ./reference.py build   --app A.app --work W
    ./reference.py render  --app A.app --work W --tag A
    ./reference.py render  --app B.app --work W --tag B
    ./reference.py compare --work W A B            # identique au bit près
    ./reference.py compare --work W --tol -100 --skip 4096 A B
