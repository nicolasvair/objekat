# Projets d'essai du portage (docs/portage/lot-1.md, point 5)

Synthétiques : aucun son, aucun plugin n'existe. Lus par `rust/modele/tests/` et par `tools/scenario_project_roundtrip.py`.

- `complet.objekat` : chaque champ du format 62, sauf l’entrée MIDI d’un groupe, qui est dans `format-61`. L'app Swift l'ouvre et le réenregistre.
- `format-N.objekat` : un vieux projet, avec ce que son format a de particulier.
- `format-N.attendu.objekat` : le même, ouvert puis enregistré par l'app Swift de `main` (format 62) le 2 janvier 2027 (la notice en moins).
