# Brancher le moteur Rust dans l'app (étape 10)

24 décembre 2026. **État : 10.0 en partie, 10.1 mesuré ; aucun code de branchement.** La suite (10.2) après l'écoute des extraits de `ecoute-moteur-rust/`.

## Ce qu'on branche

`OBJEngineCore` : environ 270 méthodes, un seul point de création (`ObjekatSession.init`). L'interface l'appelle directement dans 62 fichiers Swift.
Le prototype, lui, prend un projet entier et compare deux états par identifiants (étape 8) : aucun code par type de geste.

## Choix proposé : passer le document, pas les gestes

| | A. Porter chaque méthode | B. Passer le document entier (proposé) |
|---|---|---|
| Un geste | sa méthode change un modèle C++ à part | l'app donne le projet, le moteur trouve ce qui a changé |
| Code | les 270 méthodes, avec leurs cas | traduction déjà écrite et prouvée (65 projets, rafales sur de vrais projets) |
| Risque | deux modèles qui divergent sans bruit | coût d'un passage à chaque geste, à mesurer en premier |

Ce qui ne passe **pas** par le document, et reste en appels directs : transport, boucle, gains en cours de glissement, réglages de plugins,
états et fenêtres de plugins, cartes son, entrées, enregistrement, MIDI en direct, vu-mètres.

### 10.1 : le passage, chronométré (24 décembre 2026)

Release, quatre vrais projets (copies), 16 gestes chacun, lecture en cours sur une carte simulée. Médiane / pire, en ms. Document **allégé** : les états de
plugins et les archives Melodyne passent par une référence, pas dans le texte (CHENE 4,6 Mo → 0,34 ; les autres 0,20 à 0,25).

| | Fil | CHENE | FRENE | SAPIN | BOULEAU |
|---|---|---|---|---|---|
| Photographier le document (copie Swift) | principal | 0 / 0 | 0 / 0 | 0 / 0 | 0,5 / 0,9 |
| L'écrire en JSON | libre | 6,8 / 8,3 | 4,3 / 6,4 | 4,3 / 5,0 | 5,3 / 6,0 |
| Le relire | libre | 4,9 / 9,6 | 3,8 / 5,4 | 4,4 / 7,2 | 5,2 / 9,6 |
| Le traduire en graphe | libre | 3,2 / 5,0 | 2,2 / 3,7 | 1,8 / 4,5 | 2,4 / 4,1 |
| Raccorder les plugins ouverts | principal | 0,6 / 1,0 | 0,4 / 1,1 | 0,5 / 0,8 | 0,4 / 0,8 |
| Monter le moteur suivant | fond | 1,0 / 1,9 | 0,9 / 1,6 | 1,1 / 1,6 | 1,2 / 1,9 |

0 plugin rouvert, 0 bloc manqué, 0 hors budget.

- **Tout sur le fil principal : seuil manqué** (11 à 15 ms en médiane, 8 permis).
- **Photographie et plugins seuls sur le fil principal : seuil tenu** (somme des pires ≤ 2 ms). Le reste va en fond : 12 à 16 ms avant de pouvoir basculer,
  en médiane. C'est le choix retenu. Il reste à le faire : aujourd'hui la relecture et la traduction du prototype tournent sur son fil principal.
- Réserve si un projet plus gros gêne : retrouver l'objet de premier niveau qui a changé (0,02 ms) et n'écrire que lui (0,1 à 0,2 ms, 2,7 au pire).
- Non mesuré : la relecture de l'état des plugins, que l'app fait déjà à chaque geste pour l'annulation, et un document sans plugins allégé à la volée.

Refaire : `essais/passage_app.patch` (commande de mesure, jamais commitée dans l'app) et `essais/compat_decoupe.patch` (chronomètres du prototype, et `--compat` en morceaux par `OP_BITS`).

## L'interrupteur

- Argument `--engine=rust`, lu une fois à la création de la session. Absent : `OBJEngineCore` d'aujourd'hui, sans une ligne de différence en route.
- Pas de réglage dans l'interface à cette étape. Les deux moteurs ne tournent jamais ensemble dans un même lancement.
- Une méthode pas encore branchée écrit son nom au journal, une fois, et rend une valeur neutre. Le compte de ces noms est l'avancement.

## Ordre

| | Contenu | Seuil, fixé avant le code |
|---|---|---|
| 10.0 | Fusionner `main` dans la branche. Compiler le moteur avec l'app, arm64 et Intel | interrupteur éteint : 65 références identiques au bit près, scénarios inchangés |
| 10.1 | Chronométrer document → moteur, sur quatre vrais projets | fil principal ≤ 8 ms par geste, 16 au pire ; sinon, objets changés seulement |
| 10.2 | Ouvrir, lire, arrêter, sauter, boucler | même son que le prototype au bit près ; tête de lecture à ± 1 bloc |
| 10.3 | Gestes sur objets, groupes, aux, stems, envois, automations, MIDI | rafales de l'étape 8 rejouées par les commandes de l'app : 0 bloc raté, 0 clic |
| 10.4 | Plugins : ajouter, régler, état, annuler, fenêtres ; dans l'app d'abord, isolés ensuite | état relu identique ; scénarios de plugins verts |
| 10.5 | Cartes, entrées, enregistrement, écoute, MIDI en direct | scénarios `record*`, `input*`, `midi_*` verts sur carte simulée |
| 10.6 | Passer les 173 scénarios sous les deux moteurs | vert sous Tracktion ⇒ vert sous Rust, hors export et ARA |

Export, rendus en tâche de fond, FX link, vu-mètres et sondes : étape 11. ARA : étape 12.

## Où en est 10.0

`main` (`39c9aa3a`) fusionné : le code de l'app est identique à `main` ; prototype revérifié, 65 références sur 65. Reste, avec 10.2 : compiler le moteur avec l'app, arm64 et Intel.

## Points à trancher par l'utilisateur

Le premier bloque 10.2.

1. **Départ du volume dans un groupe bouclé** : suivre la courbe dessinée (Rust), ou garder l'attaque plus forte d'aujourd'hui ? Seule différence audible de BOULEAU,
   deux objets, jusqu'à 21 dB sur l'attaque (`boucles_groupe_moteur_rust.md`). Les deux sont possibles.
2. **Plugins isolés** : tous par défaut, ou seulement ceux qui ont déjà planté ? Coût mesuré : `plugins_moteur_rust.md`.
