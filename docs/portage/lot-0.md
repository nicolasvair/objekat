# Lot 0 : squelette, API, `--headless`, intégration continue

1er janvier 2027. **Accepté par l'utilisateur le 1er janvier 2027** : plafonds et choix L0-1 à L0-4, tels que proposés. Plan : [plan_portage_rust.md](../plan_portage_rust.md), points 7 et 8.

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
