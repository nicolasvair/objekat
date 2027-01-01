# Portage en Rust : ce qui existe, et par quoi commencer

1er janvier 2027. **Base de travail, rien n'est décidé au-delà du point 1.** On précise ensuite domaine par domaine (point 7).
Volumes et dépendances relevés dans le code ; les avis et l'ordre sont des propositions.

## 1. Décidé

- L'interface passe de SwiftUI à Rust avec **egui**, pour macOS, Windows et Linux.
- Le rendu de la timeline reste **celui d'aujourd'hui**.
- **Priorité : légèreté, frugalité, performances.** Entre deux solutions, la plus légère l'emporte ; chaque lot se mesure
  (mémoire, processeur au repos et en lecture, temps d'ouverture, taille de l'app).
- **Dans la branche du portage, l'app Rust remplace directement l'app Swift** : pas de double version à faire vivre (P-01, P-10).

## 2. La règle du portage

Le comportement ne change pas : [docs/spec](spec/README.md) fait autorité (755 règles), et vaut pour l'app Rust. Ce document ne recopie
aucune règle. Il dit ce qui existe, ce qu'on garde, et ce qu'il faut décider. Une règle qui dépend du Mac est
précisée dans la spec, à sa place, quand on ouvre son domaine.

## 3. Ce qui existe

| Partie | Taille | Langage | Sort proposé |
|---|---|---|---|
| Moteur audio | 4 300 lignes | Rust | **garder** ; attente et horloge à adapter hors Mac |
| Hôte du moteur : plugins, cartes, isolation, ARA | 5 700 lignes | C++ / Objective-C, JUCE | **garder le C++**, sortir le propre au Mac |
| Logique : modèle, édition, annulation, projet | ~66 000 lignes (`EditViewModel`, `SoundObject`) | Swift | **réécrire** en Rust, sans interface |
| API de commandes | 23 000 lignes, plus de 500 commandes | Swift | **réécrire**, même contrat |
| Timeline et piano-roll | 27 000 lignes | Swift | réécrire |
| Inspecteur et synoptique | 17 000 lignes | Swift | réécrire |
| Barres, onglets, menus | 6 400 lignes | Swift | réécrire |
| Outils partagés : géométrie, formes d'onde, composants | 23 000 lignes | Swift | réécrire ce qui sert |
| Vidéo et effets image | 6 300 lignes | Swift, Metal | réécrire, plus tard |
| Export, contrôle MIDI/OSC, entrées | 9 300 lignes | Swift | réécrire |
| Textes fr, en, es | 1 660 entrées | catalogue Xcode | **garder**, convertir |

Environ 177 000 lignes de Swift, commentaires compris ; près de la moitié est dans des fichiers qui n'importent ni SwiftUI ni AppKit.

### Ce qui permet de juger le portage

| Atout | Pourquoi il compte |
|---|---|
| **L'API** : tout ce que fait l'interface passe par une commande (M-APP-03) | la même question peut être posée aux deux apps |
| **240 scénarios** Python, dont ~200 parlent de `--headless` | déjà écrits ; si l'app Rust répond à la même API, ils la jugent sans être réécrits |
| **187 tests** Swift de logique pure | à traduire avec chaque unité : ils disent les cas pénibles |
| **Le fichier de projet**, du JSON versionné (format 60) | les deux apps peuvent ouvrir le même projet |
| **Le moteur prend le document entier**, pas les gestes | il se branche sur un modèle Rust sans passer par 270 méthodes |

## 4. Ce que les prototypes ont montré (branche `proto/rust-ui`)

| Question | Réponse | Reste à voir |
|---|---|---|
| Timeline en egui, 2 500 objets | oui ; dessin repris de l'app, gestes testés sans fenêtre | sur un vrai Mac, à côté de l'app ; Windows trop lent sur la machine d'essai |
| Éditeur de plugin à côté d'egui | oui, sur les trois systèmes | avec des plugins du commerce |
| Fichiers déposés sous la souris | oui sous Linux | geste à essayer sur Mac et Windows |
| Lecture d'un projet, champs inconnus tolérés | oui, sur des projets synthétiques | un vrai projet |

Les prototypes restent jetables : on en reprend les idées et les tests, pas le code tel quel sans relecture.

## 5. Ce qui dépend du Mac

| Sujet | Aujourd'hui | À trouver ailleurs |
|---|---|---|
| Plugins | VST3 et Audio Units | VST3 seul ; un projet avec des AU s'ouvre avec des plugins manquants |
| Melodyne (ARA, VST3) | oui | possible sous Windows, à vérifier ; pas de version Linux connue |
| Fils audio | `os_workgroup`, `mach_absolute_time`, `ulock` | équivalents par système |
| Isolation des plugins | `posix_spawn`, mémoire partagée | à réécrire pour Windows |
| Lecture des fichiers son | AVFoundation par endroits | bibliothèque Rust ou JUCE |
| Vidéo | AVFoundation, Metal, CoreImage | décodeur et effets à choisir : **le plus gros inconnu** |
| Hydra (codes d'images) | JavaScriptCore | autre moteur JavaScript |
| Adresse de l'API | socket UNIX | à définir pour Windows |
| Menus, panneaux, Finder, disques éjectés | AppKit | par système |
| Raccourcis, polices, couleurs | ⌘, SF, palette P3 | Ctrl, police à choisir, sRGB ou P3 |

## 6. À décider

Avec une proposition à chaque fois.

| N° | Question | Proposition |
|---|---|---|
| P-02 | Que devient `main`, l'app Swift, pendant ce temps ? | Corrections seulement. Toute nouveauté serait à refaire. |
| P-03 | Par où commencer ? | La logique sans interface, jugée par les scénarios ; l'interface vient sur une base prouvée. |
| P-04 | Mac d'abord, ou les trois ensemble ? | Mac d'abord pour juger contre l'existant ; les trois compilent et passent les tests dès le début. |
| P-05 | Qu'est-ce que la première version utilisable ? | Ouvrir, éditer, écouter, exporter un projet audio avec ses plugins. Sans vidéo, Melodyne ni scripts. |
| P-06 | L'app Rust enregistre-t-elle dans le même format ? | Oui, même format 60, et elle garde ce qu'elle ne comprend pas. Elle n'écrase un projet qu'une fois l'aller-retour prouvé. |
| P-07 | macOS 12 et Intel restent-ils visés (M-APP-01) ? | Oui si egui et wgpu le permettent : à mesurer tôt. |
| P-08 | Versions minimales de Windows et de Linux ? | Windows 10 et Ubuntu LTS ; X11, et Wayland par XWayland au début. |
| P-09 | Jusqu'où « le même rendu » hors du Mac ? | Mêmes mesures et couleurs ; autre police et symboles redessinés, la licence de SF l'impose. |

## 7. L'ordre proposé

Un lot est fini quand ses scénarios passent sur l'app Rust et que ses règles sont relues. Aucune durée n'est estimée.

| Lot | Contenu | Spec | Preuve |
|---|---|---|---|
| 0 | Squelette : API, `--headless`, intégration continue, scénarios lancés sur l'app Rust | application | un premier scénario vert |
| 1 | Modèle, lecture et écriture d'un projet | projet, édition (modèle) | aller-retour sans rien perdre |
| 2 | Éditer : déplacer, rogner, couper, copier, groupes, annuler | édition, groupes, courbes (modèle) | scénarios d'édition |
| 3 | Entendre : moteur, transport, cartes, mixage, envois | audio, mixage, moteur | même son que l'app, au bit près là où c'était exigé |
| 4 | Plugins : chaînes, réglages, fenêtres, FX link, isolation | plugins, liens | scénarios de plugins |
| 5 | Interface : timeline, stems, transport, onglets, menus | système, timeline, édition, mixage (interface) | côte à côte avec l'app |
| 6 | Inspecteur et synoptique | plugins, liens, mixage (interface) | côte à côte |
| 7 | Export, marqueurs, consolidés | export, groupes | fichiers comparés |
| 8 | MIDI, piano-roll, enregistrement | MIDI | scénarios, puis vraie carte |
| 9 | Contrôle externe, scripts, extensions | contrôle | scénarios |
| 10 | Vidéo, Hydra, Melodyne | vidéo, liens | à définir |

Les lots 0 à 4 n'ont pas d'écran : ils se vérifient seuls. L'écran et l'écoute reviennent à l'utilisateur, aux lots 3, 5 et 6.

## 8. Comment préciser un domaine

Une séance par domaine, dans l'ordre des lots. Une fiche courte `docs/portage/<domaine>.md` répond à :

1. **Garder, changer, abandonner** : les règles de la spec relues une à une ; un changement s'écrit dans la spec.
2. **Selon le système** : ce qui diffère sur Windows et Linux.
3. **Unités** : les modules Rust et les fichiers Swift dont ils viennent.
4. **Preuves** : scénarios et tests qui disent que c'est fini.
5. **Questions** : numérotées, avec une proposition.

**Première séance : trancher les questions P restantes, puis la fiche du lot 0.**

## 9. À vérifier avant de s'engager

- Le prototype sur un vrai projet et un vrai écran, et `essai-plugin` avec les plugins réellement utilisés.
- Combien de scénarios passent sans rien supposer de macOS (chemins, Audio Units, CoreAudio). Le nombre « ~200 » est un compte de
  mots dans les fichiers, pas un essai.
- La vidéo : aucun essai n'a été fait hors du Mac.
- Deux numéros sont en double dans la spec, `M-CTL-17` et `M-MID-24` : à corriger avant de s'y référer.
