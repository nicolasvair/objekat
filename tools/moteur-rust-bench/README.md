# Banc de latence Rust + C++

Jetable, hors app et hors Tracktion. Résultats et limites :
`OBJEKAT - claude project/docs/banc_latence_rust_2026-12-23.md`.

```bash
./build.sh                 # JUCE est lu dans le checkout voisin ../objekat (JUCE_DIR pour changer)
python3 run.py check       # même son au bit près, allocations, latence ajoutée, hôte tué
python3 run.py micro       # appel Rust -> C++, aller-retour nu entre processus
python3 run.py matrix      # la série complète, une ligne JSON par cas dans results/
python3 run.py report results/matrix-*.jsonl
```

- `engine.h` : l'interface C commune aux deux moteurs.
- `engine-rs/` : le graphe Rust. `engine_cpp.cpp` : son jumeau C++ (même arithmétique, même ordonnanceur).
- `plughost.cpp` : l'hôte de plugins. `bench.cpp` : le faux callback audio. `pingpong.cpp` : le réveil nu.
