# Lot H — bouton d'envoi et fil d'un aux INFINI qui envoie (2026-12-09)

Branche `fix/infinite-aux-send-button` (worktree `lot-H`, depuis `main` f8f725d2). Plan d'archi, RIEN codé.

## 1. Compréhension

### Ce qui marche pour un aux borné (lot C)

- **Règle** : `SoundObject.showsSendButtons` (`objekat/SoundObject/SoundObject.swift:800`) = `!isAux || !sends.isEmpty`.
- **Offre** : `sendToolAuxes(forObjects:)` (`EditViewModel/EditViewModel+Aux.swift:227`) filtre par
  `showsSendButtons` puis `sendOfferAuxes` ; le recouvrement temps accepte déjà un émetteur ou un aux
  infini (`EditViewModel+Aux.swift:189`). `sendRows(forObjects:)` (`:266`) construit les colonnes.
  → **le modèle est déjà juste pour un aux infini** (AA7 du lot C l'assert : l'offre d'un A infini liste tous les aux).
- **Les trois sites de la timeline** :
  1. partition (`Timeline/TimelineView.swift:3063-3078`, `toolPartitionContext`) : calcule `t.sendRows`
     pour les blocs à l'écran filtrés par `showsSendButtons` — un aux infini qui envoie y est DÉJÀ ;
  2. bloc ordinaire (`TimelineView.swift:2892`, `soundBlock`) : `sendRows:` passé à `SoundBlockView`, qui pose
     `ToolSendLayer` (`Timeline/SoundBlockView.swift:283-287`) sur la portion visible ;
  3. bloc groupe (`TimelineView.swift:4009`, `groupBlock`) : idem (sans filtre, un groupe envoie toujours).
- **Hit-test** : `sendClipHits(at:)` (`Timeline/TimelineView+DragHandler.swift:2246-2265`) parcourt
  `laneEntries` filtrés par `showsSendButtons`, géométrie `absStart × pps` / `duration × pps` ;
  `sendRowHit` (`:2287`) en déduit la colonne via `sendColumnIndex` (`Timeline/SendColumns.swift:59`).
  Tous les gestes passent par `sendRowHit` : survol/focus (`TimelineView.swift:1754`), curseur
  (`:1561`), clic on/off + double clic (`TimelineView+TapHandler.swift:490`), drag de niveau
  (`TimelineView+DragHandler.swift:2302`), molette (`TimelineKeyHandler.swift:367`).
- **Fil** : `drawSendLinks` (`TimelineView.swift:1922-1980`) part de `clipRect(for:)` + `visibleSpan` +
  `sendColumnsLayout`, centre du bouton on/off de la colonne.

### Pourquoi la bande infinie n'a rien

- `itemBlock` (`TimelineView.swift:1823-1840`) aiguille un `isInfiniteBus` vers `infiniteBusBand`
  (`:1845-1869`) **sans** `sendRows` ; `InfiniteBusBandView` (`Timeline/InfiniteBusBandView.swift`) n'a
  ni paramètre `sendRows` ni `ToolSendLayer`. Les rangées calculées par la partition sont jetées.
- `sendClipHits` lit la fenêtre STOCKÉE (`startTime`/`duration`) d'un bus infini, qui n'a plus de sens :
  aujourd'hui un aux infini qui envoie (et tout GROUPE infini, `showsSendButtons` vrai) a des **molettes
  fantômes** invisibles mais cliquables sur son ancienne fenêtre, et rien ailleurs.
- `drawSendLinks` prend `clipRect`, qui pour un infini vaut `(0, contentWidth)` → portion visible
  `(scrollX, viewportWidth)` ; la bande, elle, est dessinée à `scrollX + 3`, largeur
  `max(80, viewportWidth − 6)` (`InfiniteBusBandView.swift:62-64, 189-191`). Le fil (visible seulement si
  l'aux infini est sélectionné, puisque le focus au survol ne passe jamais) part donc de colonnes
  absentes, décalées de 3 px.

### Position proposée (convention existante, pas d'invention)

Celle de `sendColumnsLayout` (`SendColumns.swift:44`) : les colonnes partent du **bord gauche de la
portion visible** du bloc, 60 px max chacune, tassées à gauche. Pour une bande posée sur la fenêtre, ça
veut dire : **à gauche de la bande** (bord gauche de l'écran + 3 px), exactement là où un aux borné très
long dont le début est hors écran montre déjà les siennes. Elles suivent le défilement (la bande ne
bouge pas à l'écran). Aucune autre convention n'est à inventer. (Question Q2 pour confirmer.)

## 2. Plan d'implémentation minimal

Principe : une seule définition de la géométrie de la bande, lue par la vue, le hit-test et le fil ;
`ToolSendLayer`, `sendColumnsLayout`, `sendRows`, `showsSendButtons` réutilisés tels quels.

1. **Géométrie pure de la bande** — nouveau `objekat/Timeline/InfiniteBusBandGeometry.swift`
   (groupes synchronisés Xcode : rien à ajouter au pbxproj), sans dépendance :
   `enum InfiniteBusBandGeometry { static let inset = 3.0; static let minWidth = 80.0;
   static func span(scrollX: Double, viewportWidth: Double) -> (x: Double, width: Double) }`
   = `(scrollX + inset, max(minWidth, viewportWidth − 2·inset))`.
   `InfiniteBusBandView` remplace son `inset`/`bandWidth` privés (`:62-64`) et l'offset (`:191`) par cette
   fonction (comportement identique, pixel pour pixel).
2. **Affichage** — `InfiniteBusBandView` gagne `var sendRows: [SendRow] = []` et pose, entre le maillage
   aux (`:116-121`) et le voile mute (`:123`), comme `SoundBlockView:283-291` :
   `if !sendRows.isEmpty { ToolSendLayer(rows: sendRows, blockWidth: bandWidth, blockHeight: blockHeight,
   leadingInset: 0, visibleX: 0, visibleWidth: bandWidth) }` (la bande est entièrement à l'écran par
   construction ; pas de fondu enchaîné possible : seule sur sa ligne).
   `infiniteBusBand(for:displayLane:)` reçoit `sendRows` de `itemBlock` et passe
   `(viewModel.activeTool == .toolAux && item.showsSendButtons) ? sendRowsFor(item.id, memo: sendRows) : []`
   — la même expression que le site 2 (`:2892`). La partition n'a rien à changer.
3. **Hit-test** — dans `sendClipHits` (`DragHandler.swift:2254-2257`), pour `e.item.isInfiniteBus` :
   `bx, bw` = `InfiniteBusBandGeometry.span(scrollX: scrollOffsetX, viewportWidth: viewportWidth)`
   au lieu de la fenêtre stockée (`by` inchangé). `sendVisibleSpan` rend alors `(0, bw)` en local → même
   disposition que l'affichage. Tous les gestes suivent sans autre retouche.
4. **Fil** — dans `drawSendLinks` (`TimelineView.swift:1930`), si le porteur est un bus infini, remplacer
   `cr.minX`/`cr.width` par le même `span(scrollX: scrollAnchor.x, …)` (lu dans la closure, comme
   aujourd'hui). `clipRect` n'est PAS modifié (il sert aussi aux halos, à la sélection, à la cible des fils).
5. **Doc** — CLAUDE.md, entrée « Aux to aux sends » : remplacer « an INFINITE aux … has no button layer yet »
   par une phrase sur la bande (colonnes à gauche de la bande, `InfiniteBusBandGeometry`).

Hors périmètre (non touché) : `clipRect`, halo de cible sur un aux infini, `infiniteBusBandHit` / drag de
bande (outil Sélection seulement), modèle, moteur, format.

### Questions à trancher avant exe

- **Q1 — groupes infinis.** Un groupe infini envoie (`showsSendButtons` vrai) et n'a, lui non plus, ni
  bouton ni fil, seulement les molettes fantômes. Le plan ci-dessus les corrige du même coup (même chemin,
  aucune ligne de plus). Recommandé : **oui, inclure**. Sinon il faut exclure explicitement les groupes
  infinis du hit-test (`&& !(isGroup && isInfiniteBus)`), ce qui les laisse sans envoi par l'outil Aux.
- **Q2 — position** : colonnes à gauche de la bande (convention ci-dessus) ? Défaut proposé : oui.

## 3. Plan de test

Headless (sans premier plan, sans view.*/input.*) :

- **T1 build** : `xcodebuild` Debug du worktree, 0 erreur, 0 nouvel avertissement.
- **T2 géométrie pure** : étendre `tools/test_send_columns.swift` (compilé avec `SendColumns.swift` +
  `InfiniteBusBandGeometry.swift`) : `span` = `(scroll+3, vw−6)`, plancher 80 px ; pour un point à
  `bx + 10` d'une bande à 2 envois → colonne 0, à `bx + 70` → colonne 1, à `bx + 130` → nil ; la
  disposition avec fenêtre `(0, bw)` = celle sans fenêtre (affichage ≡ hit-test). Plus les assertions
  existantes, inchangées.
- **T3 non-régression modèle** : `tools/scenario_aux_to_aux.py` complet (`--headless --api`), en particulier
  AA7 (émetteur infini, offre) et AA14 ; ajouter **AA14b** : A infini + `send.create A→B` →
  `send.list(A)` non vide et B dans `available_auxes` ; `send.remove` → plus d'envoi (la condition de
  `showsSendButtons` côté modèle ; le bouton lui-même n'est lisible par aucune commande).
- **T4 relecture** : grep — `InfiniteBusBandView`, `sendClipHits`, `drawSendLinks` lisent tous
  `InfiniteBusBandGeometry.span` ; plus aucun `inset`/`bandWidth` privé dans la bande.

À l'écran seulement (T-UI, par l'utilisateur) :

- U1 outil Aux : aux infini SANS envoi → bande nue ; « Send to… » vers B → colonne à gauche de la bande ;
  dernier envoi retiré → elle disparaît.
- U2 survol de la colonne : focus rouge, fil vers B partant du bouton on/off ; curseur main sur le bouton,
  ↕ sur la molette.
- U3 clic on/off, double clic (reset), drag de niveau (⇧ fin), molette : comme sur un aux borné ; ⌘Z.
- U4 défilement horizontal : la colonne et le départ du fil restent collés à la bande, sans décalage.
- U5 plus aucune molette fantôme sur l'ancienne fenêtre stockée de l'aux (cliquer là ne fait rien).
- U6 (si Q1 = oui) groupe infini sous l'outil Aux : colonnes vers les aux à portée, mêmes gestes.
- U7 outil Sélection : drag de bande (changer de ligne), renommage, mute : inchangés.
