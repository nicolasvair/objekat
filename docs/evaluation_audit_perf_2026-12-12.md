# Évaluation de l'audit perf du 2026-11-16 (2026-12-12)

Audit évalué : `docs/audit_fable_perf_2026-11-16.md` (copié sur cette branche). Base : `main` 67428ec1.
Branche `perf/audit-eval`, non mergée, non poussée.

## Méthode

- Mesures **Release** (`-O`, ce que l'utilisateur lance) ET Debug, instance `--headless --api --no-audio`.
  Banc : `tools/bench_audit_perf.py` (N clips de `bip.wav` sur 24 lanes). Profils : `sample` 1 ms.
- Machine partagée avec d'autres sessions (builds) : les durées murales bougent de ×2. Les chiffres
  retenus sont des **p10 / médianes sur des centaines d'appels**, en passes A/B alternées.
- Projets à plat, sans route ; plugins de test `gainTester` (Debug) ou `AUDelay` Apple (Release).
- Pas mesuré : l'affichage (aucune fenêtre ouverte), les plugins tiers lourds.

## Tableau

| # | Constat de l'audit | Encore vrai ? | Verdict | Mesure | Risque | Suite |
|---|---|---|---|---|---|---|
| 1 | Collage : `baseLaneForDisplay` quadratique | Oui (40 % du collage à 600 obj.) | **Pertinent — appliqué** (bdf03d2e) | Collage, Release : 300 obj. 414 → 181 ms ; 600 : 4,2 s → 0,82 s ; 1200 : 18,9 s → 1,8–4,4 s (avec 4 et 5) | Nul (équivalence vérifiée : 3000 tirages × 706 lignes, 0 écart) | Reste : `resolveOverlaps` par objet collé (~29 % du collage à 1200), non traité |
| 2 | Chaque undo relit l'état de tous les plugins | Oui | **Pertinent — appliqué** (a18a3e13, décision utilisateur) : cache par plugin, relu seulement s'il a pu changer | Release, 300 obj. + 600 AUDelay : geste gain 9,1 → 1,6 ms (médiane) | Borné : les plugins qui changent seuls (hors périmètre, décision utilisateur) ; contrôle négatif du scénario OK ; interrupteur `perf.undo_state_cache` | Plan : `docs/plan_item2_undo_etats_plugins.md` |
| 3 | Synchro du pont : parcours complets même sans route | Oui | **Pertinent, gain modeste — non appliqué** | Release, 1200 obj. sans route : ~21 % du travail d'un geste (~0,8 ms) | Moyen : une sortie précoce doit reproduire exactement les conditions de route (sidechain, envoi vivant, porteur de plugins) ; une dérive = envoi non posé, audible | À faire avec un prédicat unique partagé avec `bridgeTopology`, pas une copie |
| 4 | `laneEntries` reconstruit à chaque écriture d'`items` | Oui (86 % d'un geste à 1200 obj., dont 80 % dans le tri final) | **Pertinent — appliqué en partie** (11ae802a) : tri des clés au lieu des entrées | Geste gain 1200 obj., Release : 10,0 → 3,8 ms (avec 1) ; Debug : 23,5 → 14,5 ms. Aussi : ajout 19 → 7 ms, déplacement 10 → 4, coupe 69 → 19 | Nul (même ordre : le tri Swift est stable, documenté) | Reste ~67 % d'un geste en copies de structures. La piste de l'audit (géométrie / pas géométrie) change l'invalidation : risque moyen, non fait |
| 5 | Chargement : notifications du plugin fenêtre | Oui (~57 % du 1er chargement en Release) | **Pertinent — appliqué** (décision utilisateur) : ad3149ad réappliqué (f5a896b3) + patch moteur `0056` (8ca88b1b) | Ouverture 1200 obj., Release : main 1,54 s → 0,21–0,28 s ; 2ᵉ ouverture 2,38 → 0,25–0,31 s | Faible : seule la fonction miroir de Tracktion, inutilisée par Objekat | 0056 publié sur le fork le 2026-12-13 |
| 6 | Tri des clips du moteur après un lot | Oui | **Non pertinent** | 0,4 % du chargement, quelques % d'un collage | — | Code Tracktion ; ne vaut pas un patch |
| 7 | `plugin.add` d'un AU coûte plus que le recharger | Le suspect (`rewireLinkGroups`) = **0** au profil | **Non pertinent en tant que tel** | Release : 8 ms à 40 obj. ; 25 ms à 1200 obj. = reconstruction des entrées (28 %, item 4) + snapshot d'undo (24 %, item 2) + instanciation de l'AU (~23 %) | — | Se règle par 2 et 4 |

## Avant / après, correctifs 1 + 4 + 5 mesurés ensemble (5 retiré depuis : sans lui, le collage à 1200 obj. = 1,8–4,4 s ; l'ouverture reste à ~1,5 s) (Release, ms, durée de la commande, médiane)

| Geste | 300 obj. main → branche | 1200 obj. main → branche |
|---|---|---|
| ajouter un objet | 5–6 → 2–3 | 19–20 → 7–8 |
| déplacer | 3 → 1 | 10 → 4 |
| gain | 2 → 1 | 10,0 → 3,8 (p10 sur ~700 appels) |
| annuler le gain | 4 → 2–3 | 16 → 10 |
| couper | 16–17 → 5–6 | 69 → 19–20 |
| coller tout le projet | 413 → 150 | 19 300 → 2 300 (attente comprise : 22 000 → 4 950) |
| ouvrir le projet (1re fois) | — | 1 520 → 1 060 |

## Chiffres sans constat (Release, après correctifs)

- Annuler un collage de 1200 objets : 40–300 ms (l'audit : 2,9 s en Debug).
- Couper un objet à 1200 obj. : 69 → 19 ms (item 4).

## Ce qui n'est pas couvert

- L'affichage (zoom, scroll, invalidations SwiftUI de `laneEntries`) : aucune mesure avec fenêtre.
- Plugins tiers lourds (UADx, instruments) : l'item 2 y est sûrement pire, non mesuré.
- Projets avec groupes imbriqués, envois, aux.

## Tests des correctifs

Build Debug et Release. Headless, chaque scénario sur une instance neuve : smoke, `scenario_families`
313 OK, `cross_paste` 40, `paste_new_tab` 46, `cross_paste_group_offset` 4, `send_clipboard` 69,
`midi_clipboard`, `automation_clipboard`, et pour l'item 5 (rendu audio réel) `export_preview` 83,
`aux_solo` 45, `bridge_sends` 1774 OK / 1 FAILED (`B3 fold`, qui échoue à l'identique sur `main` : préexistant). `scenario_bridge_sends`
exige `APP_LOG`, sinon il plante en U3 (défaut du scénario). Rien vu ni entendu à l'écran.

## Item 5 — étude du patch moteur (2026-12-12, suite)

Ce qui reste après le correctif app (ad3149ad) : chaque écriture d'une propriété d'un plugin appelle
`Plugin::changed()`, puis `Edit::MirroredPluginUpdateTimer::pluginChanged`. Celui-ci :
- ajoute le plugin à une liste en la parcourant d'abord (`addIfNotAlreadyThere`, linéaire) ; la liste
  grandit d'un plugin par objet chargé, donc le coût total est quadratique ;
- 500 ms plus tard, pour CHAQUE plugin de la liste, parcourt TOUS les plugins de l'Edit pour leur
  envoyer une mise à jour « miroir » (plugins changés × plugins de l'Edit).

Ce mécanisme de miroir est une fonction de Tracktion qu'Objekat n'utilise pas : aucun `masterPluginID`
dans l'app ni dans les patchs. Profil Release (1200 objets, avec ad3149ad) : ~44 % de l'ouverture.

Prototype (diff : notes de session, `proto_item5_mirror_timer.diff`, 2 changements dans `tracktion_Edit.cpp`) :
1. un ensemble pour savoir si le plugin est déjà dans la liste (O(1)) ;
2. pas de diffusion si aucun plugin de l'Edit n'est miroir.

Mesure Release, 1200 objets, 2 passes A/B :

| | main | app seul (ad3149ad) | app + patch moteur |
|---|---|---|---|
| 1re ouverture | 1 540 ms | 1 070 ms | **280 ms** |
| 2e ouverture | 2 380 ms | 1 690 ms | **310 ms** |
| collage de 1200 objets | 19 300 ms | 1 360 ms | 1 100 ms |

Ce que ça implique :
- un patch `0056` dans `engine-patches/3.5`, la publication du fork (`publish-engine-forks.sh`) et la
  mise à jour du gitlink : la procédure habituelle des patchs moteur ;
- risque faible : seule la fonction miroir est touchée, et elle n'est pas utilisée. Le point à surveiller :
  un plugin détruit puis un autre créé à la même adresse avant le timer ne serait pas ajouté à la liste.
  C'est sans effet tant qu'il n'y a aucun miroir, mais la version finale devrait l'éviter (par
  exemple, sortie immédiate de `pluginChanged` quand aucun miroir n'existe) ;
- tests : smoke, `scenario_families`, les scénarios de liens FX (qui ne passent pas par ce miroir),
  et un rendu (`export_preview`).


## Suite (décision utilisateur, 2026-12-12 soir) : items 2 et 5 appliqués

- Item 5 : f5a896b3 (correctif app réappliqué) + 8ca88b1b (gitlink → `b8b1b91acfd`, branche moteur LOCALE
  `objekat-perf-0056`, patch `engine-patches/3.5/0056-*`). Release 1200 obj. : ouverture 0,82 → 0,21 s
  (machine calme ; main 1,54 s). Publié sur le fork le 2026-12-13 (`objekat-patches-3.5` = `b8b1b91acfd`).
- Item 2 : a18a3e13. Release 300 obj. + 600 AUDelay : geste gain 9,1 → 1,6 ms.
  Scénario `tools/scenario_undo_plugin_cache.py` : 13 OK ; cache qui ignore le marquage → 7 échecs (le test voit un cache périmé).
- Trouvé en passant, antérieur (identique sur main, sans cache) : l'undo d'un paramètre ne revient pas pour
  les AU Apple (DLS, AUDelay) et pour certains paramètres du Pro-Q 4 (index 0, 2) en headless. Non traité.
- Non-régression (Debug, instance neuve par scénario) : smoke, families 313, cross_paste 40, paste_new_tab 46,
  cross_paste_group_offset 4, send_clipboard 69, midi/automation_clipboard, export_preview 83, aux_solo 45,
  undo_plugin_cache 13, fxlink, fxlink_drag 95, fxlink_state_sync 73, plugin_selection 132, plugin_state_undo 5+10,
  stem_plugin_state 43, fxlink_duplicate_ids 112, manual_link_migration 31, fxlink_state_persistence : tout passe.
  Un échec isolé de persistance (c1) sous forte charge, sur 0056 seul : rejoué 3/3 propre sur 0056 et sur main.
