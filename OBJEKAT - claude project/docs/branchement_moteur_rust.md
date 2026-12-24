# Brancher le moteur Rust dans l'app (étape 10)

24 décembre 2026. **État : plan seulement, rien n'est codé.** À commencer après l'écoute des extraits de `ecoute-moteur-rust/`.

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

Mesuré, taille des projets sans l'état des plugins : SAPIN 0,18 Mo, FRENE 0,19, BOULEAU 0,25, CHENE 4,0 (sur 4,6). Le passage n'est pas chronométré.
Si CHENE est trop lent : passer les objets changés seulement, avec la même comparaison derrière.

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

## Points à trancher par l'utilisateur

Aucun ne bloque 10.0 et 10.1.

1. **Différences de son** : acceptées telles quelles, ou garder l'ancien départ de volume dans les groupes bouclés (BOULEAU) ?
2. **Plugins isolés** : tous par défaut, ou seulement ceux qui ont déjà planté ? Coût mesuré : `plugins_moteur_rust.md`.
