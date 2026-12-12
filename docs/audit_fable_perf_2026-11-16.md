# Audit Objekat — performances (Fable 5.2, 2026-11-16)

Suite de `audit_fable_pont_modele_moteur_2026-11-16.md`, même règles : lecture seule, aucune
modification du code, mesures sur une instance sans fenêtre.

## Ce que valent les chiffres

- Build **Debug** (`-Onone`), seule build présente dans `DerivedData`. Les durées absolues sont
  pessimistes ; ce qui se transpose en Release, ce sont les **lois de croissance** et les
  **parts relatives** d'un profil.
- Instance `--headless --api --no-audio --no-recent` : **aucun coût d'affichage n'est mesuré**.
  Tout ce qui suit est du temps de thread principal côté modèle et moteur.
- Projets de test : N clips du même fichier (`tools/fixtures/bip.wav`) sur 24 lanes ; plugins de
  test `gainTester` et AudioUnits Apple (AUGraphicEQ, AUDelay). Aucun plugin tiers lourd.
- Profils pris avec `sample <pid>` (1 ms). « Vérifié » = mesuré et lu dans le code.

Coût d'une opération isolée selon la taille du projet (ms, sans plugin) :

| Opération | N=100 | N=300 | N=600 | N=1200 |
|---|---|---|---|---|
| `object.add` | 3,3 | 6,9 | 14 | 26 |
| déplacer un objet | 2,0 | 5,2 | 10,7 | 21 |
| changer un gain | 1,7 | 4,3 | 8,7 | 19 |
| annuler ce gain | 2,8 | 8,5 | 16,5 | 34 |
| couper un objet | 11,7 | 28 | 56 | 114 |

Tout est linéaire en N : un geste sur UN objet paie un parcours du projet entier, plusieurs fois.
Les constats 2, 3 et 4 en sont les trois causes identifiées.

---

## 1. Coller beaucoup d'objets : coût quadratique dans le calcul de la lane d'arrivée

- **Où** : `EditViewModel+Clipboard.swift:46-56` (`baseLaneForDisplay`), appelé par
  `pastePlacement` `:82` pour chaque objet collé (`paste()` `:345`) ; `:73-80` (`innermost`
  filtre tout `laneEntries` deux fois par objet) ; `EditViewModel+Overlaps.swift:18-19`.
- **Quoi** : `baseLaneForDisplay` refait un `items.reduce` complet pour chaque lane candidate, et
  il est appelé une fois par objet collé. Le collage de K objets dans un projet de N coûte donc
  K × lanes × N, alors que la table affichage → base est la même pour tout le lot.
- **Scénario** : tout sélectionner, copier, coller plus loin. Mesuré : 150 objets 0,43 s ;
  300 → 1,24 s ; 600 → 4,1 s ; 1200 → 56 s (77 s sur un premier essai). Ouvrir le même projet de
  1200 objets depuis le disque prend 3,5 à 7,6 s : le collage est 10 fois plus lent que le
  chargement du même contenu. Profil à 600 : 58 % dans `pastePlacement`
  (`baseLaneForDisplay` 47 %, `innermost` 11 %), 22 % dans `engineAddClip`, 14 % dans
  `resolveOverlaps`. À 1200, la fenêtre échantillonnée est à 100 % dans `pastePlacement`.
- **Gravité** : perf (gel de l'interface pendant le geste).
- **Confiance** : vérifié (mesuré, profilé, lu). Le saut de 600 à 1200 (×13 au lieu de ×4) n'est
  pas expliqué par la seule formule ci-dessus.
- **Piste** : calculer une fois par collage la correspondance lane affichée → lane de base et les
  groupes ouverts, puis la réutiliser pour tout le lot.

Les deux autres appelants par geste (`TimelineView+DragHandler.swift:2362`, `:2423`) paient le même
prix à chaque appel ; je n'ai pas vérifié s'ils sont sur le chemin par image d'un glisser.

## 2. Chaque point d'undo relit l'état de TOUS les plugins du projet

- **Où** : `EditViewModel+UndoRedo.swift:58` (`pushUndo`) → `:111-135` (`currentSnapshot`) →
  `EditViewModel+Project.swift:682-730` (`itemsWithCapturedPluginStates`) →
  `OBJEngineCore.mm:8440-8470` (`getPluginStateXML:` : flush de l'état, copie de l'arbre,
  sérialisation XML, deux copies de chaîne).
- **Quoi** : le commentaire de `currentSnapshot` le dit lui-même (« sweeps the WHOLE project on
  every undoable gesture »). Le coût est proportionnel au nombre de plugins du projet, pas au
  geste.
- **Scénario** : 300 objets, 600 plugins de test. Un changement de gain passe de 4,3 ms (sans
  plugin) à 11,1 ms ; le profil d'une boucle de gains met **55 % du thread principal dans
  `pushUndo`** (`getPluginStateXML:` seul : 36 %). Le journal confirme :
  `[PERF] snapshot: 600 plugin state(s) re-read in 7 ms`. Avec 40 AudioUnits Apple : 3 ms, soit
  0,075 ms par AU léger. Ajouter un plugin paie le même balayage (53 % du profil d'ajout).
- **Gravité** : perf. Sur un vrai projet, c'est le coût par plugin qui décide : un plugin dont
  `getStateInformation` rend un gros bloc (sampler, UADx) coûte bien plus que 0,075 ms, à chaque
  geste annulable, y compris un simple déplacement.
- **Confiance** : vérifié pour les plugins légers ; l'ordre de grandeur avec des plugins tiers
  lourds n'est pas mesuré.
- **Piste** : ne relire que les plugins dont l'état a pu changer depuis le dernier instantané
  (éditeur ouvert, paramètre touché, automation), et réutiliser le `stateXML` déjà connu pour les
  autres.

## 3. La synchro du pont audio parcourt tout le projet après chaque écriture, même sans aucune route

- **Où** : `EditViewModel.swift:61` (le `didSet` d'`items` appelle `scheduleBridgeSync()`),
  `EditViewModel+Bridge.swift:119-128` et `:153` (`syncBridge`), `:60-104` (`bridgeTopology`,
  `bridgeNodes`), plus `pruneOrphanSends` et `deadSendCarriers`.
- **Quoi** : le commentaire du `didSet` promet « an unchanged topology costs one comparison ». En
  réalité la comparaison vient APRÈS trois ou quatre parcours complets de l'arbre, qui
  reconstruisent la topologie à chaque fois. Un projet sans send, sans sidechain et sans aux les
  paie quand même.
- **Scénario** : 1200 objets, aucune route, boucle de changements de gain : **93 % des
  échantillons du thread principal** sont dans la fermeture de `scheduleBridgeSync`
  (`bridgeTopology` environ les deux tiers, `deadSendCarriers` un quart). Avec 300 objets et
  600 plugins, la part tombe à 12 % parce que le constat 2 domine.
- **Gravité** : perf (latence de chaque geste, proportionnelle à la taille du projet).
- **Confiance** : vérifié (profilé, lu).
- **Piste** : sortir tôt quand le projet ne porte aucun send, sidechain ni plugin de pont, et ne
  planifier la synchro que pour les écritures qui peuvent changer une route.

## 4. `laneEntries` est reconstruit en entier à chaque écriture d'`items`, même sans changement de géométrie

- **Où** : `EditViewModel.swift:58` (`didSet`), `:1252-1268` (`rebuildLaneEntries`), `:1378`
  (`buildLaneEntries`).
- **Quoi** : un changement de gain, de pan ou de mute ne déplace aucune ligne, mais refait
  l'aplatissement complet et jette l'index spatial, l'index des crossfades et le cache des chemins
  audio.
- **Scénario** : même boucle de gains (300 objets, 600 plugins) : **27 %** du thread principal dans
  `rebuildLaneEntries`. Pendant l'ajout de plugins : 44 %.
- **Gravité** : perf. Côté écran, `laneEntries` est une propriété observée : la remplacer invalide
  toutes les vues qui la lisent (soupçonné, non mesuré faute de fenêtre).
- **Confiance** : vérifié pour le coût modèle ; soupçonné pour le coût d'affichage.
- **Piste** : distinguer les écritures qui touchent la géométrie (start, durée, lane, structure
  de groupe, état ouvert) des autres, et pour ces dernières remplacer l'entrée en place.

## 5. Chargement d'un projet : 40 % du temps part en notifications de propriétés du plugin de fenêtre

- **Où** : `OBJEngineCore.mm:3583` (`setWindowForKey:` → `ObjWindowFadePlugin::setWindow`,
  `OBJWindowFadePlugin.h:118`), `OBJEngineCore.mm:4488` (`updateFadeCurvesIn:` → `setCurves`,
  `OBJWindowFadePlugin.h:140`), appelés pour chaque objet par `installObjectChainTail`
  (`OBJEngineCore.mm:3532`) et `pushFadeCurveTree` (`EditViewModel.swift:2463`) ;
  `tracktion_Edit.cpp:545-551` (`MirroredPluginUpdateTimer::pluginChanged`).
- **Quoi** : chaque objet écrit 8 propriétés `CachedValue` une par une sur un plugin déjà accroché
  à l'arbre de l'Edit. Chaque écriture remonte tous les listeners des parents, appelle
  `Plugin::changed()`, puis `changedPlugins.addIfNotAlreadyThere`, une recherche linéaire dans un
  tableau qui grossit d'un plugin par objet chargé (quadratique sur la durée du chargement).
- **Scénario** : ouverture du projet de 1200 objets (3,5 à 7,6 s en Debug). Sur 2348 échantillons
  de `addTopLevelItemToEngine` : `setWindow` 518, `setCurves` 492, soit **43 %** ; dont 191 dans
  la seule recherche linéaire du timer miroir. `insertWaveClip` pèse 26 %. Après le chargement, le
  timer miroir se déclenche et bloque le thread principal 89 ms (mesuré une fois).
- **Gravité** : perf (temps d'ouverture, et temps de reconstruction après un undo structurel ou un
  collage, qui passent par le même `engineAddClip`).
- **Confiance** : vérifié (profilé, lu).
- **Piste** : poser fenêtre, fades et courbes dans l'état initial du plugin avant de l'insérer
  dans la liste, pour qu'aucun listener ne tourne pendant la construction.

## 6. Tri des clips du moteur après un ajout en lot

- **Où** : `tracktion_ClipOwner.cpp:125-162` (`ClipList::sortClips`), `juce_ValueTree.cpp:330-337`.
- **Quoi** : après un lot d'ajouts, le tri déplace les enfants un par un ; chaque `moveChild`
  notifie `valueTreeChildOrderChanged`, qui retrie le tableau d'objets en entier.
- **Scénario** : collage de 600 objets : 189 échantillons après la commande elle-même, soit 6 % en
  plus du temps du collage, sur le thread principal.
- **Gravité** : perf, mineure.
- **Confiance** : vérifié dans le profil ; le code du tri est celui de Tracktion, non patché.
- **Piste** : insérer les clips d'un lot dans l'ordre des temps de début, pour que le tri différé
  n'ait rien à déplacer.

## 7. Ajouter un AudioUnit coûte bien plus que le recharger

- **Où** : `EditViewModel+Plugins.swift:376-400` (`addPlugin` : `pushUndo`, `updateChainPlugins`,
  `compileRack`), `:1044-1071` (`rewireLinkGroups`, `syncAllPluginTrims`, parcours du projet
  entier, appelés par défaut par `syncPlugins`).
- **Quoi** : mesuré 35 à 38 ms par `plugin.add` d'un AU Apple (40 objets), alors que la réouverture
  du même projet instancie les 40 AU en 107 ms au total.
- **Scénario** : `plugin.add` sur 20 objets, deux fois.
- **Gravité** : perf, modérée (c'est un geste unitaire).
- **Confiance** : mesuré mais **non profilé** : je ne sais pas répartir les 36 ms entre
  l'instanciation, la recompilation de la chaîne et le recâblage global des liens. Il est aussi
  possible que l'ouverture rende la main avant la fin du chargement des AU, ce qui fausserait la
  comparaison.
- **Piste** : profiler ce chemin avant de décider ; le premier suspect est le recâblage global des
  liens à chaque compilation de chaîne.

## Chiffres relevés sans constat

- Annuler un collage de 1200 objets : 2,9 s, dont 80 % dans `removeFromEngine` (2,4 ms par objet).
- Couper un objet coûte 5 à 6 fois un déplacement (114 ms à N=1200) : non profilé.
- `edit.copy` de 1200 objets : 273 ms. `project.save_as` : 53 ms. Rien à signaler.
- `group.create` de 48 objets dans 1200 : 153 ms.

## Zones non couvertes

- **Tout l'affichage** : dessin de la timeline, zoom, scroll, invalidations SwiftUI. Les bancs
  `tools/bench_*.py` demandent une fenêtre, que les règles de l'audit interdisent. Le dernier
  relevé connu (CLAUDE.md, 24 septembre) donnait le zoom horizontal à 14,5 fps avec 480 objets.
- **Build Release** : aucune mesure. Les parts relatives des constats 2 à 5 devraient tenir, les
  durées non.
- **Plugins tiers lourds** (UADx, instruments, VST3) : ni le temps d'instanciation, ni le coût de
  leur relecture d'état dans l'instantané d'undo.
- Scan des plugins, cache de waveforms, enregistrement, vidéo, lecture (thread audio).
- Projets avec groupes imbriqués, sends et aux : les mesures portent sur des clips à plat.
