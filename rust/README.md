# Objekat en Rust

Plan : [docs/plan_portage_rust.md](../docs/plan_portage_rust.md). Lot en cours : [docs/portage/](../docs/portage/).

```
cd rust && cargo test && cargo build --release
target/release/objekat --headless --api --no-recent --socket=/tmp/o.sock
../tools/objekat_cli.py --socket /tmp/o.sock help
```

| Module | Rôle |
|---|---|
| `api` | lignes JSON, registre, `help`, erreurs, travaux ; ne connaît pas le document |
| `systeme` | ce qui change d'un système à l'autre ; aucune dépendance |
| `modele` | le document : lire, convertir, écrire sans rien perdre ; ne touche à aucun disque |
| `edition` | les gestes : un document et des paramètres donnent un nouveau document, ou un refus ; annuler et refaire |
| `objekat` | l'exécutable : arguments, session, commandes |

- Un seul fil touche au modèle ; un fil par client lit et écrit. Une commande qui attend rend une tâche (`Step::Wait`) au lieu de bloquer.
- Au repos, aucun réveil : pas de minuterie, chaque fil dort sur son entrée.
- Le document se lit en une passe. Ce qu'un type ne connaît pas est gardé en texte brut (`json::Reste`) et réécrit. Ses objets sont partagés (`Arc`) : une copie ne coûte presque rien.
- **Ajouter un champ au fichier** : une ligne dans `objet!`, la même clé dans l'app Swift, une ligne dans `notice.txt`. Un essai compare les clés des deux apps.
- Deux apps, mêmes réponses et mêmes gestes : `tools/portage/aller_retour.py` et `memes_gestes.py`, suivis de `APP_SWIFT APP_RUST`.
- Seule dépendance : `serde_json` (et `serde`, qu'il apporte), pour vérifier le JSON et parler à l'API. Les quelques fonctions du système absentes de `std` sont déclarées dans `systeme`.
