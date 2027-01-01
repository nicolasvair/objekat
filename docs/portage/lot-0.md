# Lot 0 : squelette, API, `--headless`, intégration continue

1er janvier 2027. **Fait, vérifié sur le Mac (point 9).** **Accepté par l'utilisateur le 1er janvier 2027** : plafonds et choix L0-1 à L0-4, tels que proposés. Plan : [plan_portage_rust.md](../plan_portage_rust.md), points 7 et 8.

**Fini quand** `scenario_api_addresses.py` est vert (13/13) sur l'app Rust, lancé par la CI sous macOS et Linux, et que l'app
compile et répond à `app.info` sous Windows.

## 1. Garder, changer, abandonner

| Règle | Sort |
|---|---|
| M-APP-02 (AGPLv3), 03, 04, 06 à 12, 14 | garder telles quelles |
| M-APP-01 (macOS 12, Apple Silicon et Intel) | garder, et y ajouter Windows et Linux quand P-08 est tranchée |
| M-APP-05, M-APP-13 (adresse de l'API) | garder ; l'adresse de chaque système est à écrire (point 2) |

Le contrat (`command_api.md`) ne change pas : une requête JSON par ligne, mêmes codes d'erreur, `help` fait foi, arguments `--clé=valeur`.
Une commande pas encore portée répond `unknown_command` : un scénario échoue franchement, jamais à moitié.

Dans ce lot : `help`, `app.info`, `app.dialogs`, `app.set_dialog_policy`, `wait_idle`, `batch`, `project.new`, `project.save_as` (un
projet vide). Arguments : `--headless`, `--api`, `--socket`, `--no-recent`, `--no-audio`, `--virtual-audio`, `--language`. Les deux arguments de carte sont
acceptés et sans effet jusqu'au lot 3.

## 2. Selon le système

| Sujet | macOS | Linux | Windows |
|---|---|---|---|
| Dossier de l'app | `~/Library/Application Support/Objekat` | `$XDG_DATA_HOME/Objekat`, sinon `~/.local/share/Objekat` | `%LOCALAPPDATA%\Objekat` |
| Adresse de l'API | `objekat.sock`, puis `objekat-<pid>.sock` | pareil | voir L0-1 |
| Arrêt demandé | SIGTERM | SIGTERM | à part : pas de SIGTERM |
| App livrée | `.app` universelle, signature ad hoc | binaire | `.exe` |

## 3. Unités

| Module Rust | Rôle | D'où il vient |
|---|---|---|
| `objekat-api` | lignes JSON, registre, `help`, erreurs, travaux | `CommandServer`, `CommandRegistry`, `JSONValue`, `JobRegistry`, `Quiescence` |
| `objekat-systeme` | dossiers, adresse, instances, signaux | `CommandServer` (adresses) |
| `objekat-modele` | vide dans ce lot, sans dépendance à l'écran ni au son | lot 1 |
| `objekat` | l'exécutable : arguments, `--headless` | `main.swift`, `HeadlessRunner`, `ObjekatSession` |

- Un seul espace de travail Cargo, `rust/`. Le moteur (`tools/moteur-rust-proto/engine`) y entre au lot 3.
- Un seul fil touche au modèle, comme aujourd'hui. Au repos, aucun réveil périodique.
- Dépendances : `serde_json`, et rien d'autre sans raison écrite. egui n'entre qu'au lot 5.
- Rien de Swift n'est supprimé dans ce lot : P-11 s'applique à une partie remplacée.

## 4. Preuves

### Scénarios : ce qui les retient hors du Mac

Relevé par lecture du code (commentaires et en-têtes exclus), pas par essai. Un scénario peut être dans plusieurs lignes.

| Obstacle | Nombre sur 240 | Réponse |
|---|---|---|
| **Rien**, sauf un `/tmp` écrit en dur pour 35 d'entre eux | **112** | dossier temporaire du système |
| Audio Units d'Apple comme plugins d'essai | 43 | un plugin témoin VST3 compilé par la CI (`essai-plugin/hote/temoin.cpp`), au lot 4 ; les scénarios propres aux AU restent sur Mac |
| Vidéos d'essai fabriquées en Swift | 28 | fixtures fabriquées une fois, au lot 10 |
| `~/Library` en dur | 22 | demander le dossier à `app.info` |
| « Aucune fenêtre ouverte », par Quartz et `lsof` | 22 n'ont que cela | une fonction commune ; sur Mac elle garde Quartz, ailleurs elle dit « non vérifié » |
| `afconvert`, `afinfo` | 13 | fichiers d'essai tout faits, lecture en Python |
| Image disque (`hdiutil`) | 3 | Mac seulement |

Les 178 du premier compte étaient surtout des chemins `.app` dans les en-têtes.

### Ce qu'il faut changer aux outils

1. `run_scenarios.py` : `--app` accepte aussi un exécutable seul. Aujourd'hui il fabrique un faux `.app` et un relais `/bin/sh`.
2. Une fonction commune dit le dossier temporaire, le dossier de l'app et la façon de lancer et d'arrêter.
3. `tools/portage/scenarios.json` : la liste des scénarios **attendus verts** sur l'app Rust, par système. La CI échoue si l'un rougit ; la
   liste ne fait que grandir. C'est la mesure d'avancement du portage.
4. Chaque scénario retouché doit rester vert sur l'app Swift.

Les outils changent ici, `main` aussi : on garde ces retouches petites pour que le lot 11 reste simple.

### Intégration continue

Un seul fichier, sur `portage/rust` : compiler et `cargo test` sur les trois systèmes, lancer la liste sur macOS et Linux, et garder l'app Mac à
télécharger. Deux vérifications de frugalité bloquantes : la taille de l'exécutable et le processeur au repos.

## 5. P-16 : l'app actuelle, et les plafonds

`tools/portage/mesure_app.py`, MacBook Pro M1 Pro, 16 Go, version 0.4.0 (2567), Release, **sans fenêtre**, carte simulée à 48 kHz. Projet
synthétique de 2 500 objets, 36 lignes, sans plugin. Deux tours, médiane ; d'autres programmes tournaient. 100 % = un cœur.

| | App actuelle | Plafond |
|---|---|---|
| Lancement, jusqu'à la première réponse | 3,0 s | **0,5 s** |
| Ouverture du gros projet | 0,21 s | **0,2 s** |
| Mémoire, projet vide | 27 Mo | **30 Mo** |
| Mémoire, gros projet au repos | 195 Mo | **150 Mo** |
| Mémoire, gros projet en lecture | 220 Mo | **180 Mo** |
| Processeur au repos, projet vide | 2,5 % | **1 %** |
| Processeur au repos, gros projet | 10 % | **2 %** |
| Processeur en lecture, gros projet | 38 % | **38 %** |
| Taille de l'app, Intel et Apple Silicon | 133 Mo | **80 Mo** |

- **Les 3 s de lancement** : l'app relit en entier le binaire des VST3 sans `moduleinfo.json` pour savoir s'ils sont ARA
  (`objVST3DeclaresARA`), et oublie la réponse en quittant. Avec un dossier utilisateur vide, donc sans plugins, elle démarre bien plus vite. Il suffit de garder la réponse.
- **Les 10 % au repos** sont stables dans le temps. Cause non cherchée.
- En lecture, 3 et 8 blocs en retard sur les deux tours : à refaire sur une machine calme avant d'en tirer un avis.
- La lecture garde le même plafond parce que le moteur est le même.

**Pas mesuré : l'app avec sa fenêtre**, donc ni la mémoire du dessin, ni la fluidité, ni le processeur de l'écran pendant la lecture. Ces plafonds-là
s'ajoutent avant le lot 5.

## 6. Questions tranchées

| N° | Question | Décision |
|---|---|---|
| L0-1 | Adresse de l'API sous Windows ? | Un port sur `127.0.0.1`, écrit dans un fichier du dossier de l'app. Python sous Windows n'ouvre pas de socket UNIX. Mais tout compte de la machine peut joindre un port : le fichier porte aussi un jeton, exigé à la connexion. |
| L0-2 | Les plafonds du point 5 ? | Ceux du tableau. Un dépassement se discute, il ne passe pas en silence. |
| L0-3 | Où vit le code ? | `rust/`, à la racine. |
| L0-4 | Scénarios sous Windows dès ce lot ? | Non : compiler, tests et `app.info`. Les scénarios y viennent au lot 1. |

## 7. Fait (1er janvier 2027)

Code : [`rust/`](../../rust/README.md). CI : `.github/workflows/portage-rust.yml`, verte sur les trois systèmes.

| Point | État | Vérifié par |
|---|---|---|
| `scenario_api_addresses.py` | **13/13** sur macOS et Linux ; 13/13 aussi sous Windows, lancé à titre indicatif (L0-4) | CI |
| `app.info` | répond sur les trois systèmes, et sur la moitié Intel de l'app Mac (par Rosetta) | CI |
| Les 8 commandes et les arguments du point 1 | mêmes champs, textes et codes d'erreur que le code Swift, et comparées en marche (point 9) | 30 tests unitaires, `verif_mac.py` |
| Adresse par système, port et jeton (L0-1) | règles M-APP-05, 15 et 16 ; `objekat_cli.py` s'y connecte ; sans le jeton, refusé | tests, et CI sous Windows |
| App Mac universelle, macOS 12, signée ad hoc | `tools/portage/app_mac.sh` ; à télécharger dans la CI (« Objekat-mac », 30 jours) | CI ; jamais lancée sous macOS 12 ni sur un vrai Intel |

**Ce qui diffère de l'app Swift**
- À l'arrêt demandé, l'app retire son adresse ; l'app Swift la laisse à la suivante (M-APP-16).
- `--socket=` vers un fichier qui n'est pas une adresse : refusé. L'app Swift l'efface.
- Un argument connu mais pas encore porté (`--project`, `--exec`, `--virtual-midi`, `--diag-*`) est refusé au lancement, code 2. Sans `--headless`, pareil : il n'y a pas de fenêtre.
- Deux apps lancées au même instant ne peuvent plus prendre la même adresse (un verrou, `objekat.lock`, dans le dossier de l'app).

**Ce qui manque**
- `project.save_as` écrit un projet vide au format 60, sans la notice `_readme` (facultative à la lecture). L'app Swift l'ouvre sans rien en dire. La notice vient au lot 1.
- Les travaux (`job.*`) existent et sont testés, mais aucune commande n'en ouvre : `job.status` répond `unknown_command`.
- `build` vaut `?` dans l'app de la CI, qui n'a pas l'historique ; `app_mac.sh` le remplit sur un dépôt complet.

**Mesures**, app vide, machines virtuelles de la CI. Celles d'un vrai Mac sont au point 9. L'app ne contient encore ni modèle, ni moteur, ni écran : à ne pas comparer à l'app actuelle.

| | macOS (arm64) | Linux | Plafond | En CI |
|---|---|---|---|---|
| Lancement | 0,04 s | 0,01 s | 0,5 s | indicatif |
| Mémoire, projet vide | 1,5 Mo | 2,5 Mo | 30 Mo | indicatif |
| Processeur au repos | 0,00 % | 0,00 % | 1 % | **bloquant** |
| Taille | 1,2 Mo (universelle) | 0,6 Mo | 80 Mo | **bloquant** |

Sous Windows : 0,5 Mo ; lancement, mémoire et repos ne sont pas mesurés (`mesure_app.py` ne sait pas encore le faire).

**Outils retouchés.** Un seul scénario : `scenario_api_addresses.py`, pour le rendre portable (dossiers, lancement et arrêt passent par
`tools/app_launch.py`) ; ses 13 vérifications sont les mêmes. Aussi `objekat_cli.py`, dont tous les scénarios dépendent, `run_scenarios.py`
(exécutable seul, `--liste`) et `mesure_app.py` (`--vide`, `--plafonds` ; sans eux, la mesure est la même). Relancés sur l'app Swift : point 9.
Les `/tmp` et `~/Library` en dur des autres scénarios sont laissés tels quels : chacun se retouche quand son lot le fait entrer dans la liste.

**À trancher**

| N° | Question | Proposition |
|---|---|---|
| L0-5 | Identifiant de l'app Mac en Rust ? | `org.labelpeche.objekat.rust`, déjà en place, pour ne pas se confondre avec l'app installée ; l'identifiant actuel au moment du remplacement. |

## 8. Les commandes de la vérification sur le Mac

Aucune de ces commandes n'ouvre de fenêtre ni n'écrit dans les projets récents. `SWIFT` est l'app Swift compilée, `RUST` celle que fabrique la première ligne.

```sh
tools/portage/app_mac.sh /tmp/rust-app                      # demande rustup et les outils Xcode
RUST=/tmp/rust-app/Objekat.app
SWIFT=/chemin/vers/objekat.app

# 1. L'app Rust sur un vrai Mac : 13/13, puis les plafonds (aucun DÉPASSÉ)
python3 tools/scenario_api_addresses.py "$RUST"
python3 tools/portage/mesure_app.py "$RUST" --work /tmp/mesure-rust --vide --plafonds

# 2. L'app Swift avec les outils retouchés : 13/13, 0 rouge, et des mesures proches du point 5
python3 tools/scenario_api_addresses.py "$SWIFT"
python3 tools/run_scenarios.py --app "$SWIFT" --work /tmp/scenarios api_addresses empty_undo spec_mix
python3 tools/portage/mesure_app.py "$SWIFT" --work /tmp/mesure-swift

# 3. Les deux apps côte à côte : mêmes réponses, même projet vide, même langue, et l'app Swift ouvre le projet de l'app Rust
python3 tools/portage/verif_mac.py "$RUST" "$SWIFT"
```

Si `empty_undo` ou `spec_mix` est rouge, le relancer avec les outils de `main` avant d'accuser les retouches.

`spec_mix` demande une app Swift en **Debug** : il appelle `debug.export_keeps_solo`, absente en Release. L'app Swift se compile avec Xcode 26.2 ; avec la 26.6, le compilateur renonce sur `RecordZoneOverlays.swift:90`.

## 9. Vérifié sur le Mac (1er janvier 2027)

MacBook Pro M1 Pro (`MacBookPro18,3`), 16 Go, macOS 15.8.1, Xcode 26.2. Tout sans fenêtre, sans vraie carte. D'autres programmes tournaient.

| Vérification | App Rust | App Swift |
|---|---|---|
| `scenario_api_addresses.py` | **13/13** | **13/13** |
| `verif_mac.py`, les deux côte à côte | **tout est bon**, 33 vérifications, du premier coup : mêmes réponses, même projet vide, même langue ; l'app Swift ouvre le projet de l'app Rust | |
| `empty_undo` | — | rouge, puis **502 vérifications, 0 échec** |
| `spec_mix` | — | rouge en Release, **113 vérifications, 0 échec** en Debug |

**Les deux rouges**, identiques avec les outils de `main` : ni les retouches ni l'app ne sont en cause.
- `empty_undo` : `AttributeError: 'str' object has no attribute 'get'`. Le scénario lisait comme un objet l'identifiant que rend `marker.add`. Une ligne corrigée ici ; **`main` a toujours le défaut**.
- `spec_mix` : `unknown command: debug.export_keeps_solo`. Cette commande n'est compilée qu'en Debug.

**Mesures** (médiane de deux tours, Release)

| | App Rust, vide | App Swift, vide | App Swift, 2 501 objets | Point 5 |
|---|---|---|---|---|
| Lancement | 0,02 s | 3,0 s | 3,1 s | 3,0 s |
| Ouverture | — | — | 0,21 s | 0,21 s |
| Mémoire au repos | 2,1 Mo | 27 Mo | 189 Mo | 27 et 195 Mo |
| Mémoire en lecture | — | 28 Mo | 216 Mo | 220 Mo |
| Processeur au repos | 0,00 % | 2,7 % | 11 % | 2,5 et 10 % |
| Processeur en lecture | — | 2,7 % | 44 % | 38 % |
| Taille | 1,2 Mo, universelle | 66 Mo, Apple Silicon seul | | 133 Mo, universelle |

- App Rust : aucun plafond dépassé. Elle ne contient encore ni modèle, ni moteur, ni écran.
- App Swift : proche du point 5, sauf le processeur en lecture, plus haut. Blocs en retard : 13 et 4. Cause non cherchée.
- La commande de `CLAUDE.md`, en Release, ne compile que pour le processeur du Mac : d'où 66 Mo et non 133.

**Pas vérifié** : macOS 12, un vrai Intel, l'app Swift avec sa fenêtre.
