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
| `modele` | le document (lot 1) |
| `objekat` | l'exécutable : arguments, session, commandes |

- Un seul fil touche au modèle ; un fil par client lit et écrit. Une commande qui attend rend une tâche (`Step::Wait`) au lieu de bloquer.
- Au repos, aucun réveil : pas de minuterie, chaque fil dort sur son entrée.
- Seule dépendance : `serde_json`, pour lire et écrire le JSON. Les quelques fonctions du système absentes de `std` sont déclarées dans `systeme`.
