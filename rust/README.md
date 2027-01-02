# Objekat en Rust

Plan : [docs/plan_portage_rust.md](../docs/plan_portage_rust.md). Lot en cours : [docs/portage/](../docs/portage/).

```
cd rust && cargo test && cargo build --release
target/release/objekat --headless --api --no-recent --socket=/tmp/o.sock
../tools/objekat_cli.py --socket /tmp/o.sock help
```

Sous Linux, il faut `libasound2-dev`. Sans `--virtual-audio` ni `--no-audio`, l'app ouvre la vraie carte.

| Module | Rôle |
|---|---|
| `api` | lignes JSON, registre, `help`, erreurs, travaux ; ne connaît pas le document |
| `systeme` | ce qui change d'un système à l'autre ; aucune dépendance |
| `modele` | le document : lire, convertir, écrire sans rien perdre ; ne touche à aucun disque |
| `edition` | les gestes : un document et des paramètres donnent un nouveau document, ou un refus ; annuler et refaire |
| `son` | du document au moteur, la lecture, l'export, les cartes ; JUCE, en C++, pour les fichiers et les cartes seulement |
| `objekat` | l'exécutable : arguments, session, commandes |

- Un seul fil touche au modèle (le principal, ou un autre quand de vraies cartes occupent celui-ci) ; un fil par client lit et écrit. Une commande qui attend rend une tâche (`Step::Wait`) au lieu de bloquer.
- Au repos, aucun réveil : pas de minuterie, chaque fil dort sur son entrée. Une carte ouverte appelle toujours ; à l'arrêt, après 1,5 s de silence, le moteur ne calcule plus rien (`Echange::dort`).
- Le document se lit en une passe. Ce qu'un type ne connaît pas est gardé en texte brut (`json::Reste`) et réécrit. Ses objets sont partagés (`Arc`) : une copie ne coûte presque rien.
- **Ajouter un champ au fichier** : une ligne dans `objet!`, la même clé dans l'app Swift, une ligne dans `notice.txt`. Un essai compare les clés des deux apps.
- Deux apps, mêmes réponses et mêmes gestes : `tools/portage/aller_retour.py` et `memes_gestes.py`, suivis de `APP_SWIFT APP_RUST`.
- Dépendances : `serde_json` (et `serde`, qu'il apporte), pour vérifier le JSON et parler à l'API ; `miniz_oxide` (et `adler2`), sous licence MIT, pour lire l'état compressé de certains plugins et dire en quoi deux membres d'un FX link diffèrent. Les quelques fonctions du système absentes de `std` sont déclarées dans `systeme`.
