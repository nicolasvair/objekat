# Lot I — Un commentaire se comporte comme un objet, par la logique des objets

Plan rédigé le 2026-12-09 par l'agent `archi`, à partir de `main` @ `f8f725d2`, dans le worktree
`.claude/worktrees/lot-I` (branche `feat/group-comments-as-objects`). Destinataire : un agent `exe`
sans contexte. À lire d'abord : le `CLAUDE.md` du dépôt (entrées « Markers, regions and comments »,
« A comment follows its lane »), le plan du lot D
(`docs/plan_retouches_2026-12-06_D_commentaires_groupe.md` du checkout principal, lecture seule),
`OBJEKAT - claude project/docs/command_api.md`.

Décision de l'utilisateur, mot pour mot : « je veux le même comportement qu'un objet classique,
donc tous ? j'aimerais idéalement réutiliser la logique des objets ».

**Statut (2026-12-09, après validation) : OPTION A retenue, réponses du §5 reçues (section « Décisions »
ci-dessous), codage en cours par étapes I1→I7 (+ ce que les réponses ajoutent). Format de session 43 inchangé.**

---

## 0. Décisions de l'utilisateur (2026-12-09) — elles remplacent les « défauts » du §5

Principe : « même comportement qu'un objet classique, réutiliser la logique des objets ».

| Q | Réponse | Conséquence dans le plan |
|---|---|---|
| Q-I1 | Coupe fenêtre seule : les commentaires **font comme les enfants** — copiés dans les deux moitiés (copies à ids neufs à droite ; Réunir/heal rend l'original, ids compris) ; hors de la fenêtre de leur groupe ils sont **voilés/masqués et inactifs** comme les enfants | I5 = option (a). **Cela remplace la décision D2 « dessiné quand même »** du lot D : tout commentaire dont le début-fin sort de la fenêtre de son groupe est voilé et inerte (pas seulement après une coupe) |
| Q-I2 | ⌥⌫ sur des commentaires seuls : **OUI**, ripple comme un objet (leur durée est retirée, la suite recule) | I6.2 : `rippleDeleteSelectedObjects` accepte une sélection de commentaires seuls |
| Q-I3 | Le cutter **NE coupe PAS** les commentaires | inchangé (D6) |
| Q-I4 | Trim d'un objet dans une sélection mixte : **OUI**, les commentaires sélectionnés sont raccourcis aussi | I6.1 étendu : le rognage tenu par un objet rogne aussi les commentaires sélectionnés (même delta de bord) |
| Q-I5 | Magnétisme : **OUI**, les bords d'un commentaire sont des cibles | `CommentRules.commentsAreSnapTargets = true` |
| Q-I6 | ⌘A : **OUI**, prend aussi les commentaires | `CommentRules.selectAllTakesComments = true` |
| Q-I7 | Glisser des commentaires seuls entre deux rangées : **OUI**, insère une rangée comme un objet | I2.7 : l'insertion de lane s'applique aussi quand `ids` est vide |
| Q-I8 | Une rangée de commentaires seuls non sélectionnée **ne bloque PAS** le raccourcissement du groupe au ripple | `CommentRules.commentRowsBlockWindowChange = false` |

---

---

## 1. Compréhension

Depuis le lot D, un commentaire vit dans `EditViewModel.comments` (timeline) ou dans
`SoundObject.comments` d'un groupe, en temps ABSOLU, `lane` = rangée de BASE de son cadre. Il suit
déjà son groupe (déplacement, copie, coupe par la règle du début, ripple/insertion DANS le groupe,
dissolution, heal), entre dans le presse-papiers, dans la sélection mixte (⇧/⌘-clic), dans les
opérations d'une sélection temporelle (copier/couper/supprimer/dupliquer/translater), et dans le
déplacement mixte (`MoveDragState.carriedComments`).

Ce qui manque est toujours le même motif : **un chemin d'objet existe, et le commentaire n'y entre
que comme passager d'un objet** — jamais comme élément de premier rang. Concrètement :

| # | Comportement | Cause précise (fichier:ligne) |
|---|---|---|
| 1 | Le lasso ne prend pas les commentaires | `selectObjectsInDisplayLanes` (`EditViewModel+TimeSelectionClick.swift:112`) ne lit que `laneEntries` ; choix assumé dans l'en-tête de `EditViewModel+MixedSelection.swift:9-12` (crainte : ⌫ prendrait la branche annotations avant celle de la zone, `TimelineKeyHandler.swift:674` vs `:692`) |
| 2 | Plusieurs commentaires seuls : on ne glisse que celui qu'on tient | `beginMixedMoveFromComment` (`TimelineView+DragHandler.swift:1759`) exige `!selectedIDs.isEmpty` ; sinon `handleCommentDrag` (`:2590`) ne déplace qu'un id. `MoveDragState` exige un objet saisi (`grabbedID` lu dans `anchors`, `:1365`) |
| 3 | Une zone ne contenant que des commentaires ne se glisse pas | La translation ne démarre que sur le corps d'un OBJET dans la zone (`DragHandler.swift:765-866`) ; gardes `fragments.isEmpty` (`:792`), `hasOverlap` (`:823`), `inside.isEmpty` (`:830`). Un clic sur un commentaire part dans `commentZone` → `handleCommentDrag` (`:637`) avant tout |
| 4 | Ripple / insertion de temps ignorent la rangée des commentaires | Dans un conteneur : `owner.comments.splicedInTime` / `insertingTime` sur TOUTES les rangées (`EditViewModel+Ripple.swift:181-193`, `EditViewModel+InsertTime.swift:109-118`). À la timeline : rien sauf depuis la règle (`rippleComments` `Ripple.swift:364`, `insertComments` `InsertTime.swift:328`, toutes rangées). Les rangées sont nommées par `rippleRows(forLanes:)` (`Ripple.swift:100`) depuis `laneEntries` seulement : une rangée sans objet n'a pas de `RippleRow`, et `rippleContainerID(forLanes:)` (`:84`) ignore une rangée de commentaire dans une bande de groupe |
| 5 | La coupe « fenêtre seule » ne copie pas les commentaires | `_splitInternal` cas groupe, branche `windowOnly` (`EditViewModel+Cut.swift:1023-1033`) : les enfants sont COPIÉS dans la moitié droite, les commentaires PARTAGÉS par la règle du début. Le heal (`EditViewModel+GroupHeal.swift:417`) fait `l.comments + r.comments` sans recadrage |

Autres gestes d'objet encore manquants, trouvés en lisant les chemins d'objets (§5 pour ceux qui
demandent une décision) :

| # | Geste d'objet | Commentaire aujourd'hui | Où vit la logique objet |
|---|---|---|---|
| 6 | Rogner une sélection : toutes les poignées bougent ensemble | seul le commentaire tenu | `DragHandler.swift:868-880` (« Fade/trim/resize : … the whole selection ») |
| 7 | ⇧-clic sur un corps : étend la sélection au rectangle lanes × temps | ignore les commentaires du rectangle | `extendSelectionTo` (`EditViewModel+CanvasClick.swift:164`) |
| 8 | ↑/↓ sur une sélection : adopte le cadre qu'elle remplit | commentaires ignorés (décision D) | `selectedObjectsFrame` (`EditViewModel+Selection.swift:156`), `stepTimeSelectionLanes` (`:90`) |
| 9 | Magnétisme : les bords d'un objet attirent les autres | un commentaire n'est pas une cible ; son propre glisser ne s'aimante qu'à la grille (`snapTime`) | `snapTargets` (`EditViewModel.swift:~1790`), `snapObjectMove` (`EditViewModel+SelectionMoveSnap.swift:86`) |
| 10 | ⌘A | n'inclut pas les commentaires | `selectAll` (`EditViewModel+Selection.swift:7`) |
| 11 | Insertion de lane au glisser (bloc entre deux rangées) | n/a (commentaire seul) ; en mixte, les commentaires suivent `dl` et non la rangée insérée | `LaneInsertion`, `DragHandler.swift:1436-1455`, `commitMoveDrop(insertionRow:)` |
| 12 | ⌥⌫ sur une sélection d'objets : ripple de leur durée | commentaires seuls : simple suppression (Q-D5) | `rippleDeleteSelectedObjects` |
| 13 | Le cutter coupe l'objet | ne coupe jamais un commentaire (décision D6) | `handleCutDrag` |
| 14 | Le recouvrement (`resolveOverlaps`) rogne l'objet dessous | rien | **ne PAS copier** : un commentaire est posé PAR-DESSUS la matière, c'est sa raison d'être |

---

## 2. Options chiffrées

### Option A — Brancher les commentaires dans les chemins d'objets, par une abstraction mince (RECOMMANDÉE)

Principe : **on ne réécrit pas les gestes pour les commentaires, on fait entrer le commentaire
comme élément de premier rang dans les fonctions d'objets qui décident**. Trois outils, et c'est
tout :

1. **`TimelineFootprint`** (nouveau, pur) : `id`, `isComment`, `absStart`, `absEnd`, `displayLane`,
   `parentID`. `selectableFootprints` = `laneEntries` (hors bus infinis) ∪ `visibleComments`. Les
   TROIS règles rectangulaires des objets (lasso = contenu, ⇧-extension = intersection, cadre des
   flèches = enveloppe) sont réécrites UNE fois sur ces empreintes, puis séparent le résultat en
   `selectedIDs` + commentaires (dans `withMixedSelection`). Même idée pour le PÉRIMÈTRE du ripple
   (`rippleScope` lit des empreintes).
2. **Un geste de déplacement unique** : `MoveDragState` accepte un élément saisi qui est un
   commentaire et `ids` vide ; le relâchement est extrait de la vue vers le VM
   (`commitSelectionMove`), qui appelle `commitMoveDrop` pour les objets puis `applyCommentCarry`
   pour les commentaires — la même fonction pour un objet seul, un commentaire seul, plusieurs
   commentaires, une sélection mixte. La partie `.move` de `CommentDragState` disparaît.
3. **`RippleRow` pour les commentaires** : une rangée est nommée `(parent, lane de base)` qu'elle
   porte un objet ou un commentaire ; le ripple et l'insertion appliquent la règle du début
   (déjà écrite : `splicedInTime` / `insertingTime`) aux seuls commentaires des rangées touchées.

Coût estimé : **~12-14 fichiers Swift**, aucun dans le moteur, **aucun changement de format**
(reste 43), 2 portes API de debug + 2 paramètres. Volume ~+600/-250 lignes. Risque principal :
le geste de déplacement (fichier de 2 700 lignes, non vérifiable sans écran) — atténué en sortant
sa décision dans le VM, ce qui la rend testable headless (§4).

Ce que A NE fait PAS : un commentaire n'entre jamais dans `selectedIDs`, donc mute, solo, FX,
bake, inspecteur, recouvrement continuent de l'ignorer sans une ligne (la garantie de sécurité du
lot D est conservée).

### Option B — Un commentaire devient un `SoundObject` d'un nouveau `Kind` sans objet moteur

Mesuré aujourd'hui sur le worktree :

- **84 `switch` sur un `kind` dans 51 fichiers, dont 73 sans `default` dans 42 fichiers** : autant
  d'erreurs de compilation à traiter une à une (l'aux, plus simple, touchait 22 fichiers / 62 sites
  à son introduction ; `case .aux` en est aujourd'hui à 49 sites / 26 fichiers, `isAux` à 43 / 23).
  `.kind` est lu 567 fois dans 135 fichiers.
- **Moteur** : 160 appels `syncAdd*` / `addSoundObject` / `engineAddClip` / `removeFromEngine` /
  `syncPosition` à garder contre un objet sans clip ; `pushPatch`/`isPatchable`, stems, envois,
  solo, export, rendu de groupe, index vidéo.
- **Et surtout une liste d'EXCLUSIONS aussi longue que celle d'inclusions** : un objet sur une lane
  OCCUPE cette lane (le recouvrement rognerait le clip sous un commentaire — 50 sites
  `resolveOverlaps`/`placeClip`) ; il définit les rangées d'un groupe et sa fenêtre (`bakeSpan`,
  `isNeutralContentRoot`, enveloppe des enfants) ; `carveTimeRange` le COUPERAIT (contraire de la
  décision D3 « entier, du côté où il commence ») ; il entrerait dans le nom composé d'un groupe
  (`ComposedName`), dans la liste des sons, dans `object.list` (toutes les suites qui comptent les
  objets cassent), dans `selectedIDs` (mute/solo/FX/bake devraient l'exclure à 289 lectures dans
  58 fichiers).
- **Persistance** : format 43 → 44, migration de `comments` (timeline + groupes) vers `items` /
  enfants ; un ancien build ne sait plus décoder `type: "comment"` → **le projet entier ne s'ouvre
  plus** dans une version antérieure (le `Kind` lève une erreur sur un type inconnu).
- **API** : `comment.*` (6 commandes) deviennent des alias filtrés de `object.*`, `comment_ids`
  des réponses du presse-papiers à reprendre, `scenario_group_comments.py` (39 tests) et
  `scenario_markers.py` à réécrire.
- Ce qu'on supprimerait : le code propre aux commentaires du lot D, ~450 occurrences dans 42
  fichiers — mais il faudrait en réécrire autant en exclusions.

Estimation : **60-90 fichiers, plusieurs jours, régression probable dans le moteur**, et l'idée
de départ (« ne rien coder deux fois ») ne tient pas : B déplace le problème du côté des
exclusions. **Déconseillé.**

### Option C — Une sélection unifiée (`Set<SelectionItem>` = `.object(UUID) | .comment(UUID)`)

Remplacer `selectedIDs` + `selectedAnnotations(.comment)` par une seule sélection typée. Élégant,
mais 289 lectures de `selectedIDs` dans 58 fichiers, dont l'immense majorité DOIT ignorer les
commentaires (mute, FX…) : on écrirait `selection.objectIDs` partout pour revenir au point de
départ. Le gain réel (un seul `didSet` d'exclusivité) ne paie pas le coût. **Écartée** ; A en
garde la seule bonne idée, l'empreinte commune, mais localement.

### Recommandation

**A.** C'est la seule option qui réutilise la logique des objets *là où elle décide* (règles
rectangulaires, geste de déplacement, relâchement, lignes du ripple, copie de la coupe fenêtre
seule, recadrage du heal) sans hériter de ce qu'un commentaire ne doit pas faire (occuper une lane,
être coupé, sonner).

---

## 3. Plan d'implémentation (étapes commitables)

Règles communes : un commit par étape, build Debug après chaque étape, **aucun nouveau warning**
(compter la référence sur `f8f725d2` avant de commencer). Messages en français, préfixe `Lot I`,
pied `Co-Authored-By`. Ne pas pousser. Ne pas toucher au `CLAUDE.md` (le rapport propose l'entrée).
Les décisions encore ouvertes (§5) sont codées derrière une constante `CommentRules.*` (fichier
existant ou à créer à côté de `GroupComments.swift`) pour basculer en une ligne.

### I1 — L'empreinte commune ; lasso, ⇧-extension, flèches, ⌘A (comportements 1, 7, 8, 10)

1. Nouveau `objekat/EditViewModel/EditViewModel+Footprints.swift` :
   - `struct TimelineFootprint { id; isComment; absStart; absEnd; displayLane; parentID }` ;
   - `var selectableFootprints: [TimelineFootprint]` = `laneEntries` (hors `isInfiniteBus`, et le
     masque de voile, cf. I5) + `visibleComments` ;
   - `func splitSelection(_ fps:) -> (ids: Set<UUID>, comments: [UUID])` ;
   - `func applySelection(ids:comments:)` : écrit `selectedIDs` dans `withMixedSelection`, puis
     `selectedAnnotations = comments.map(.comment)` **directement** (PAS `selectAnnotations`, qui
     remet `timeSelection` à nil, `EditViewModel+Selection.swift:189`).
   - Les prédicats purs (`enclosed(in:lanes:)`, `intersects(...)`) dans un type sans modèle
     (`Shared/FootprintRules.swift`) pour le test Swift autonome.
2. `selectObjectsInDisplayLanes` (`TimeSelectionClick.swift:112`) : même règle (contenu
   entièrement, `absStart >= t1 && absEnd <= t2`, rangée ∈ lanes) sur les empreintes. Tous ses
   appelants en profitent (lasso, ⇧/⌘ du clic de zone, règle avec `select_objects`).
3. **Priorité de ⌫** (`TimelineKeyHandler.swift:674`) : la branche annotations n'est prise que si
   `timeSelection == nil` OU si la sélection d'annotations contient autre chose que des
   commentaires. Avec une zone ET des commentaires sélectionnés (le lasso), ⌫ / ⌥⌫ = la zone
   (`deleteTimeSelection` prend déjà les commentaires qui commencent dedans). Même ordre dans
   `selection.delete` (API, `performDeleteKeyOnAnnotations`). ⌘C/⌘X/⌘D donnent déjà la priorité
   à la zone (`EditViewModel+EditMenu.swift:85,118`) : rien à faire.
4. `extendSelectionTo` (`CanvasClick.swift:164`) : rectangle calculé sur objets ET commentaires
   sélectionnés, résultat = empreintes intersectées. Le ⇧-clic sur un COMMENTAIRE
   (`handleMarkBandClick`, `EditViewModel+Markers.swift:700`) : si la sélection contient des
   objets, il passe par le même `extendSelectionTo` (cible = l'empreinte du commentaire) ; sinon
   comportement actuel entre marques.
5. `selectedObjectsFrame` (`Selection.swift:156`) → enveloppe des empreintes sélectionnées (objets
   + commentaires) ; dans `stepTimeSelectionLanes`, `adopting` vide aussi les commentaires
   sélectionnés.
6. `selectAll` (`Selection.swift:7`) : ajoute les commentaires du même cadre (timeline à la
   racine ; ceux du groupe de contexte sinon) — derrière `CommentRules.selectAllTakesComments`
   (Q-I6).
7. API : `timesel.set` accepte `select_objects` SANS `from_ruler` (appelle
   `selectObjectsInDisplayLanes` après avoir posé la zone) — c'est la porte headless du lasso.
   `selection.get` répond déjà `comment_ids` ? sinon l'ajouter.
8. Réécrire l'en-tête de `EditViewModel+MixedSelection.swift` (la phrase « The rubber band does NOT
   pick comments up » devient fausse) et `AnnotationSel` si besoin.

### I2 — Un seul geste de déplacement (comportement 2, magnétisme 9)

1. `MoveDragState` (`DragHandler.swift:4`) : `grabbedID` reste, + `grabbedIsComment: Bool` (ou
   `enum Grab`). Pour un commentaire saisi, l'ancre de magnétisme vient de `carriedComments`
   (`startTime`, `duration`, `lane` d'affichage). `ids` peut être vide.
2. Magnétisme : `snapObjectMove(grabbedID:anchors:rawDt:)` (`SelectionMoveSnap.swift:86`) devient
   un enrobage de `snapMove(grabbedStart:grabbedDuration:excluding:rawDt:)` (même
   `ObjectMoveSnap.resolve`) ; `moveSnapExcluded` exclut aussi les ids des commentaires portés.
   Un commentaire glissé s'aimante donc aux bords d'objets, aux marqueurs, au caret, par ses DEUX
   bords — exactement comme un objet. (Les bords de commentaires comme CIBLES : Q-I5,
   `CommentRules.commentsAreSnapTargets`, une boucle de plus dans `snapTargets`, `excluding` par id.)
3. Garde du move (`DragHandler.swift:1365`) : l'ancre saisie est lue dans `anchors` OU dans
   `carriedComments` ; `grabbedDur` idem.
4. Relâchement : extraire `DragHandler.swift:1465-1510` dans
   `EditViewModel.commitSelectionMove(ids:anchors:grabbedID:grabbedDisplayLane:sourceGroupID:carried:isAltCopy:dt:dl:insertionRow:) -> MoveDropDecision?`
   (nouveau, `EditViewModel+MoveDrop.swift`) : `ids` vide → pas de `commitMoveDrop`, un
   `pushUndo` puis `applyCommentCarry` ; sinon l'enchaînement actuel. Sélection après ⌥-copie :
   `selectLaid`. La vue n'appelle plus que lui.
5. `commentCarryPlan` (`TimeSelectionComments.swift:64`) : avec `dl == 0`, le commentaire GARDE
   son cadre et sa rangée (règle de `handleCommentDrag`, `DragHandler.swift:2658` : relire le cadre
   depuis l'affichage pourrait re-domicilier une note seulement glissée de côté). Aujourd'hui la
   règle n'existe que dans le geste d'un commentaire seul ; elle passe dans la fonction commune.
6. Démarrage depuis un commentaire (`handleCommentDrag`, `:2590`) : pour la partie `.move`,
   TOUJOURS un `MoveDragState` (nouvelle `beginMoveFromComment(id)`, qui remplace
   `beginMixedMoveFromComment`) :
   - le commentaire n'est pas sélectionné → il devient la sélection (comme un objet, `select`) ;
   - `carried` = tous les commentaires libres sélectionnés (`selectedFreeCommentsForCopy`) ;
   - objets sélectionnés présents → `ids` comme aujourd'hui (l'objet le plus tôt sert de
     `sourceGroupID`), MAIS l'élément saisi pour le magnétisme est le COMMENTAIRE tenu (comme pour
     un objet : « les seules références sont les deux bords de l'élément saisi ») ;
   - ⌥ relu à chaque image (déjà le cas pour `MoveDragState`).
   Supprimer de `CommentDragState` : `isCopy`, `currentStart`, `targetDisplayLane`,
   `originDisplayLane` et la branche `.move` de `handleCommentDrag` ; `commentGhosts` et
   `commentPreviewOffsets` gardent seulement leur branche `moveDrag`. `CommentDragState` ne sert
   plus qu'au rognage (I6).
7. Insertion de lane (#11) : `insertion` n'est calculée que si `ids` non vide (comportement actuel
   pour un commentaire seul : pas de lane créée) ; en mixte, si une insertion a lieu, le plan des
   commentaires est calculé APRÈS `commitMoveDrop` sur la rangée insérée (Q-I7).
8. API : `debug.move_drop` (`Commands+Groups.swift:179`) accepte `comment` (uuid saisi, à la place
   de `id`) et `comments` (array, les commentaires portés), et passe par `commitSelectionMove`.

### I3 — La zone ne contenant que des commentaires se glisse (comportement 3)

1. Extraire le démarrage de translation (`DragHandler.swift:776-862`) dans le VM :
   `beginTimeSelectionTranslate(_ sel:, alt:, grabDisplayLane:, grabTime:) -> TranslatePlan?`
   (`fragments` ou `inside`, `zoneNotes`, ancres, élément saisi). Gardes : refus seulement si
   NI objet NI commentaire (`fragments.isEmpty && zoneNotes.isEmpty`, `inside.isEmpty && zoneNotes.isEmpty`) ;
   le `pushUndo` puis `popLast` si rien. Pour une zone sans objet, l'élément saisi est le
   commentaire (I2.1) et `ids` est vide.
2. Commit : `commitTimeSelectionTranslate(plan, dt:, dl:)` = `moveTranslatedItems` /
   `placeTranslatedFragments` (qui acceptent déjà des ancres vides avec des commentaires,
   `Clipboard.swift:1119`, `:1193`).
3. Saisie : dans `handleCommentDrag`, avant tout, si une `timeSelection` contient le point
   (même test `clickInRect` que les objets, `:771`) et que le commentaire saisi COMMENCE dans la
   zone, on démarre la translation (corps du commentaire = corps d'objet). Hors zone : I2.
   Les poignées de rognage d'un commentaire restent des poignées (comme un trim d'objet dans une
   zone).
4. Magnétisme de la translation : inchangé (c'est la ZONE qui s'aimante,
   `snapSelectionMove`).
5. API : `debug.timesel_translate {dt, dl, alt}` → `beginTimeSelectionTranslate` + commit, réponse
   `ids`, `comment_ids`. Debug seulement, comme `debug.move_drop`.

### I4 — Ripple et insertion de temps lisent la rangée des commentaires (comportement 4)

Règle (celle des objets, appliquée par le DÉBUT, déjà écrite dans `splicedInTime` /
`insertingTime`) : un commentaire dont la rangée `RippleRow(parent, lane)` est dans `rows` subit le
trou (commence dans le trou → supprimé ; après → recule) ou le blanc (à partir de `lo` → avance) ;
**un commentaire d'une rangée non touchée ne bouge pas**, au conteneur comme à la timeline.

1. `rippleRows(forLanes:)` (`Ripple.swift:100`) : nomme aussi les rangées SANS objet —
   `RippleRow(parent: commentAnchor(forDisplayLane: dl).parent, lane: …lane)` pour chaque lane
   de la zone qui n'a pas d'entrée. Une rangée vide sans commentaire ne change rien aux objets.
2. Périmètre : `rippleScope` lit `selectableFootprints` (I1) — une rangée de commentaire dans la
   bande d'un groupe ouvert donne ce groupe pour conteneur.
3. `onLanes` / `guard !onLanes.isEmpty` (`Ripple.swift:167`, `InsertTime.swift:65`) : compter aussi
   les rangées de commentaires du périmètre, sinon une zone sur des commentaires seuls « ne fait
   rien ».
4. Remplacer les deux blocs « container's OWN comments » (`Ripple.swift:181-193`,
   `InsertTime.swift:109-118`) par une fonction commune
   `rippleComments(in container:, rows:, transform:)` qui ne touche que les commentaires de
   `rows` dont le cadre est le conteneur OU un sous-groupe partiellement sélectionné (même descente
   que `collect`, `Ripple.swift:197`) ; les sous-groupes qui glissent entiers emportent les leurs
   par `shiftContent` (pas de double décalage).
5. Racine (`container == nil`) : la même fonction s'applique aux commentaires de la timeline dans
   `rows`. Conséquence : depuis la RÈGLE (toutes les rangées), `rippleComments(removing:)`
   (`:364`) et `insertComments(at:)` (`InsertTime.swift:328`) feraient double emploi → les
   restreindre aux commentaires de rangées que `rows` ne nomme PAS (au-delà de la dernière rangée
   dessinée), ou les supprimer si `rows` couvre tout. Vérifier `scenario_insert_time.py` et le
   ripple de `scenario_families.py`.
6. Rétrécissement / agrandissement de la fenêtre (`coversScope`) : une rangée qui ne porte QUE des
   commentaires n'est pas exigée (`CommentRules.commentRowsBlockWindowChange = false`) — un
   commentaire hors fenêtre est dessiné quand même. Q-I8 si l'utilisateur veut l'inverse.
7. ⌥⌫ sur des objets (`rippleDeleteSelectedObjects`) et ⌥ cutter (`object.ripple_cut`) passent
   par la même primitive : les commentaires de leurs rangées suivent sans code de plus.

### I5 — La coupe fenêtre seule copie les commentaires ; le heal les recadre (comportement 5)

**Dépend de Q-I1** (affichage des doublons). Implémentation proposée, miroir exact des enfants :

1. `Cut.swift:1023` (branche `windowOnly`) : `leftNotes = original.comments` (tous),
   `rightNotes = original.copiedComments(shiftedBy: 0)` (tous, ids neufs) — comme
   `leftChildren = splitChildren` / `rightChildren = makeCopy(...)`.
2. Heal (`GroupHeal.swift:417`) : recadrer comme les enfants (`healCropped`, à la jonction
   seulement) par la règle du DÉBUT : `l.comments` dont `startTime < junction` +
   `r.comments` dont `startTime >= junction` ; puis, pour chaque commentaire gardé à droite qui a
   un jumeau à gauche (même texte, début, durée, rangée, couleur), reprendre l'id du gauche — la
   coupe fenêtre seule puis le heal rendent alors exactement l'original, ids compris (la promesse
   écrite en tête de `GroupHeal.swift`). Fonction pure `healJoinedComments(l:r:junction:)` à côté
   de `healJoinedMarkers`, testée en Swift autonome.
3. Voile : `PlacedComment` gagne la plage de masque de son porteur (`clipLo/clipHi` de la
   `LaneEntry` du groupe, `EditViewModel+Types.swift:448`) ; `CommentsOverlay` dessine sous le
   voile ce qui sort de la fenêtre, et `commentZone` / `commentHit` refusent un point voilé
   (`isUnmasked`) — exactement la règle d'un enfant. **Ceci renverse la décision D2** (« dessiné
   quand même, sans masquage ») : seulement si Q-I1 = (a).

### I6 — Les autres gestes d'objet (6, et selon §5 : 12, 13)

1. Rognage multiple (#6) : `CommentDragState` porte `ids: [UUID: (start, duration)]` = tous les
   commentaires sélectionnés si le tenu en fait partie ; même `dt` pour tous, même plancher
   `minDuration`, magnétisme sur le bord TENU seulement (règle du trim d'objet) ; un undo.
   Fonction VM `cropComments(_ anchors:, edge:, dt:)` + porte `comment.crop {ids, edge, dt}`.
   En sélection mixte, un trim d'OBJET rogne-t-il aussi les commentaires ? Q-I4.
2. ⌥⌫ sur des commentaires seuls (#12) et cutter (#13) : selon Q-I2 / Q-I3. Par défaut : inchangé.

### I7 — Documentation

Commentaires de tête : `TimelineComment` (`Marker.swift:134`), `MixedSelection`, `CommentDragState`,
`MoveDragState.carriedComments`, `EditViewModel+Ripple.swift` (en-tête, les rangées de
commentaires). `command_api.md` : `timesel.set select_objects`, `debug.move_drop comment/comments`,
`debug.timesel_translate`, `comment.crop`, priorité de `selection.delete`. Le rapport final propose
l'entrée `CLAUDE.md`.

---

## 4. Plan de test

### 4.1 Conditions

- Build Debug à chaque étape (schéma `objekat`), 0 nouveau warning ; Release une fois à la fin.
- Instance **headless**, une instance FRAÎCHE par suite :
  `…/objekat.app/Contents/MacOS/objekat --headless --api --no-audio --no-recent --socket=/tmp/oi.sock`.
  `CGWindowListCopyWindowInfo` sur le pid à la fin : aucune fenêtre. **Jamais l'app au premier
  plan, jamais `view.*` / `input.*`.**
- Les portes `debug.*` n'existent qu'en Debug : lancer le build Debug.

### 4.2 Swift autonome — `tools/test_group_comments.swift` (étendu, même en-tête `swiftc`)

- U7 `FootprintRules` : contenu / intersection / enveloppe, objets et commentaires mêlés, bornes
  exactes (un commentaire qui touche la borne droite est contenu ; dépasse de 1e-9 : non).
- U8 `healJoinedComments` : jonction, jumeau repris avec l'id gauche, commentaire modifié après la
  coupe NON fusionné, commentaire à cheval sur la jonction gardé une fois (à gauche).
- U9 `commentCarryPlan` avec `dl == 0` : cadre et rangée inchangés (si rendu pur ; sinon en §4.3).
- U10 règle du ripple par rangée sur des listes : rangée touchée / non touchée, trou / blanc.

### 4.3 Scénario API — `tools/scenario_group_comments.py`, T40 et suivants

Fixture du fichier (groupe ouvert, commentaire C dans la bande) + commentaires de timeline D, E
sur une lane sans objet.

- **T40 lasso** : `timesel.set {lanes, start, end, select_objects:true}` → `selection.get` liste
  les objets contenus ET `comment_ids` des commentaires contenus ; un commentaire à cheval sur la
  borne n'est pas pris ; un commentaire dans un groupe plié n'est pas pris.
- **T41 ⌫ après lasso** : `selection.delete` coupe la ZONE (un objet partiellement couvert est
  rogné, pas supprimé) et supprime les commentaires qui y commencent ; un undo restaure tout.
- **T42 ⇧-extension** : `selection.click {id, shift:true}` après un objet sélectionné → les
  commentaires du rectangle entrent.
- **T43 flèches** : sélection de commentaires seuls → `timesel.step_lane` adopte leur cadre ;
  objets ET commentaires lâchés, aucun ne bouge.
- **T44 déplacement de commentaires seuls** : `debug.move_drop {comment: D, comments:[D,E], dt:1, dl:1}`
  → D et E avancent de 1 s et descendent d'une rangée ; UN undo ; `alt:true` → copies (ids neufs),
  originaux intacts, copies sélectionnées.
- **T45 entrée dans un groupe** : même chose avec `dl` qui vise la bande du groupe ouvert → les
  deux changent de cadre (`parent` = groupe), `start` absolu inchangé hors `dt`.
- **T46 `dl == 0`** : un commentaire de la bande d'un groupe glissé de côté garde `parent` et `lane`.
- **T47 plancher à zéro** : `dt` très négatif → le plus tôt s'arrête à 0, l'écart est conservé.
- **T48 zone de commentaires seuls** : `timesel.set` sur D/E + `debug.timesel_translate {dt:2, dl:0}`
  → ils bougent ; `alt:true` → copies ; zone sans rien → `invalid_state`/refus, aucun undo.
- **T49 ripple par rangée, timeline** : objets lane 0 et commentaire D lane 0 après le trou, E
  lane 3 après le trou ; `timesel.set lanes [0]` + `timesel.ripple_delete` → D recule, E immobile ;
  commentaire commençant DANS le trou sur lane 0 : supprimé.
- **T50 ripple par rangée, groupe** : C sur la rangée 0 de la bande, C2 sur la rangée 1 ; ripple
  sur la seule rangée 0 → C recule, C2 immobile ; ripple sur toute la bande → les deux (non-
  régression T11).
- **T51 insertion par rangée** : symétrique de T49/T50 avec `timesel.insert_time`.
- **T52 règle** : ripple et insertion depuis la règle (`from_ruler:true`) → chaque commentaire
  décalé UNE fois (pas de double emploi), y compris sur une lane vide sous les objets.
- **T53 zone de commentaires seuls en ripple** : zone sur la lane de D/E seulement → la zone
  supprime ce qui commence dedans et fait reculer ce qui suit ; un undo.
- **T54 coupe fenêtre seule** (selon Q-I1) : `tool.set cut` + coupe d'un groupe portant C avant le
  milieu et C3 après → les deux moitiés portent les deux (ids distincts), `comment.list` montre
  `masked` pour ceux hors fenêtre (si (a)) ; `group.heal` → un seul groupe, C et C3 avec leurs ids
  d'ORIGINE.
- **T55 rognage multiple** : `comment.crop {ids:[D,E], edge:"end", dt:0.5}` → les deux
  s'allongent ; plancher `minDuration` ; un undo.
- **T56 ⌘A** (si Q-I6 oui) : `selection.all` → `comment_ids` du cadre.
- **T57 magnétisme** : `debug.move_drop {comment, dt}` avec `snap` (si la porte le permet) ou
  `timesel.snap_probe` : le bord d'un commentaire se pose sur le bord d'un objet voisin.
- **T58 sécurité** : sélection lasso mixte → `object.set_mute`, `solo.set`, `object.set_gain`
  n'affectent pas les commentaires (non-régression T25 sur le chemin du lasso).

### 4.4 Non-régression (chacune sur une instance fraîche)

`scenario_group_comments.py` T1-T39, `scenario_markers.py`, `scenario_families.py` (ripple,
flèches, coupe), `scenario_insert_time.py`, `scenario_group_heal.py`,
`scenario_group_loop_cut.py`, `scenario_group_move_snap.py`, `scenario_move_snap_start_priority.py`,
`scenario_caret_move_snap.py`, `scenario_zero_floor.py`, `scenario_insertion_width.py`,
`scenario_cross_paste.py`, `scenario_consolidate.py`, `smoke.jsonl` ; Swift autonomes
`test_group_comments`, `test_object_move_snap`, `test_selection_move_snap`, `test_lane_insertion`,
`test_insert_time`, `test_zero_floor`, `test_cut_selection`. i18n : aucune chaîne visible ajoutée
(`xcstrings.py check` propre).

### 4.5 Ce qui reste pour l'écran (à lister dans le rapport, non exécuté)

Le geste réel de la main : saisir un commentaire parmi plusieurs et les voir partir ensemble,
fantômes ⌥, aperçu d'une zone de commentaires seuls, curseurs, voile des commentaires (I5),
ressenti du magnétisme sur un commentaire.

---

## 5. Questions produit (à trancher AVANT I5/I6 ; I1-I4 n'en dépendent que par les défauts notés)

- **Q-I1 — Coupe fenêtre seule : les doublons à l'écran.** Si chaque moitié porte une copie de
  tous les commentaires (comme les enfants), chaque note est dessinée deux fois au même endroit,
  puisqu'un commentaire hors fenêtre est dessiné sans voile (décision D2).
  (a) voiler et rendre inertes les commentaires hors de la fenêtre de leur porteur, comme les
  enfants — **recommandé**, mais renverse D2 (un commentaire laissé avant le in après un trim
  serait voilé) ;
  (b) copier, et ne dessiner un commentaire hors fenêtre que si aucune pièce sœur ne le porte —
  règle d'affichage spéciale, déconseillé ;
  (c) garder le partage actuel (pas de copie) — le comportement 5 reste différent d'un objet.
- **Q-I2 — ⌥⌫ sur des commentaires seuls** : la durée d'un commentaire devient-elle un passage
  à retirer (ripple de sa rangée, comme un objet) ? Le lot D avait répondu non (Q-D5). Défaut : non.
- **Q-I3 — Cutter** : le lot D a décidé « le cutter ne coupe PAS les commentaires ». « Tous »
  le remet-il en cause ? Défaut : non (le cutter traverse le commentaire).
- **Q-I4 — Trim d'un objet dans une sélection mixte** : les commentaires sélectionnés sont-ils
  rognés du même delta ? Défaut proposé : oui pour un rognage tenu par un commentaire (I6.1), non
  pour un trim tenu par un objet (un trim d'objet dépend de la matière source, sans équivalent).
- **Q-I5 — Magnétisme** : les bords d'un commentaire deviennent-ils des cibles pour les objets
  et les autres commentaires ? Défaut proposé : oui.
- **Q-I6 — ⌘A** prend-il les commentaires du cadre ? Défaut proposé : oui.
- **Q-I7 — Insertion de lane** : glisser des commentaires seuls entre deux rangées doit-il ouvrir
  une rangée, comme un objet ? Défaut proposé : non (une rangée vide n'est pas utile à une note) ;
  en mixte, les commentaires suivent la rangée insérée.
- **Q-I8 — Fenêtre du conteneur au ripple** : une rangée qui ne porte que des commentaires,
  non sélectionnée, empêche-t-elle le conteneur de rétrécir ? Défaut : non.

---

## Addendum — ⌥⌫ sur une sélection mixte (décision de l'utilisateur, 9 décembre 2026)

« Comme un objet » : en sélection mixte (objets + commentaires), ⌥⌫ retire en ripple les objets ET
les commentaires sélectionnés — la durée de chaque commentaire est retirée aussi (même ordre du dernier
au premier, même portée : l'entrée la moins profonde touchée, objets et commentaires ensemble). Exemple
validé : O 0–1 s, C 2–4 s, X à 6 s ; O et C sélectionnés → X arrive à 3 s. Remplace Q-D5 pour ce cas
(les commentaires portés par un groupe sélectionné partent avec lui). Code : `rippleDeleteSelectedObjects`
(commentaires libres sélectionnés = portions de plus) ; test T58.
