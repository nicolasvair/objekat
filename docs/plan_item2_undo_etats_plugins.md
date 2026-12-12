# Plan — item 2 : l'instantané d'undo ne relit que les plugins qui ont pu changer (2026-12-12)

Statut : **plan seul, rien codé.** À valider avant toute implémentation.

## Le problème mesuré

`currentSnapshot` → `itemsWithCapturedPluginStates` → `capturingPluginStates` relit l'état de CHAQUE
plugin (`getPluginStateXML` : flush + copie d'arbre + XML) à chaque geste annulable.
Release, 300 objets + 600 AUDelay : geste gain 1,3 → 12,8 ms, 90 % là. Un plugin lourd coûte bien plus.

## Le principe

Un **cache par plugin** du dernier `stateXML` lu, et un **ensemble « à relire »**. L'instantané d'undo
relit seulement les plugins marqués ; pour les autres, il reprend le XML en cache.
Sont marqués « à relire » :

1. **Pas de cache** : instance neuve, rechargée, reconstruite (le cache est lié à l'INSTANCE, pas seulement à l'id).
2. **Éditeur ouvert maintenant**, AU/VST (`_editorWindows`) ou fenêtre d'un built-in
   (`BuiltInPluginEditorWindowController`).
3. **Éditeur ouvert depuis le dernier instantané**, même refermé depuis (réglé puis fermé juste avant le geste).
4. **Un paramètre a bougé** : un écouteur `AutomatableParameter::Listener` sur chaque plugin, le modèle
   d'`OBJParamMirror`. Il couvre d'un coup les potards de l'app (inspecteur, synoptique), le MIDI mapping et
   les contrôleurs, l'OSC, les custom scripts, l'API, et les instances liées (le lien écrit leurs paramètres).
5. **L'arbre d'un built-in a bougé** (propriétés hors paramètres, ex. trims d'`ObjGain`) : écouteur sur son `state`.
6. **Écritures d'état explicites du moteur** : `applyPluginStateXML` (undo patché), les presets/programmes,
   `setPluginTrims`, la synchro d'état des groupes liés (`syncLinkedStateFrom` : les instances CIBLES).

Hors périmètre (décision utilisateur) : les plugins qui changent seuls, sans paramètre ni éditeur.

Restent des lectures COMPLÈTES, qui rafraîchissent le cache au passage : la sauvegarde, la copie
(presse-papiers), la consolidation, le cuire, les onglets (`parkProject`). Seul le chemin d'undo
(`currentSnapshot` : objets, stems, chaînes d'entrée) lit le cache.

## Où

- `OBJEngineCore.mm` : `_stateCache` (clé → XML + pointeur d'instance), `_stateDirty` (ensemble), les écouteurs
  (posés là où l'instance naît, retirés où elle meurt), une porte `getPluginStateXMLForUndo:` qui sert le cache
  ou relit. `getPluginStateXML:` inchangée, sauf qu'elle met le cache à jour.
- Swift : `capturingPluginStates(_:forUndo:)`, et `currentSnapshot` seul passe `forUndo: true`.
  Le compteur `pluginStateCaptureCount` et la ligne `[PERF] snapshot` restent, pour voir combien ont été relus.

## Le risque, et ce qui le borne

Le seul risque réel : une modification d'état qu'aucun des 6 signaux ne voit. Le cache garde alors l'état
d'avant, et si un undo reconstruit cet objet, son plugin est recréé avec l'état ancien. Le réglage est perdu.
Ce qui le borne : la liste ci-dessus, la lecture complète à chaque sauvegarde, et un interrupteur
(UserDefaults) pour revenir à la relecture totale.

## Tests (headless, Python)

- Non-régression : `scenario_plugin_state_undo.py` (built-in ET `--external` AU), `scenario_plugin_selection`,
  `scenario_families`, smoke.
- Nouveau `scenario_undo_plugin_cache.py`. Pour CHAQUE porte (API `plugin.set_param`, `mapping.inject`,
  trims, preset, membre d'un groupe lié, `applyPluginStateXML` par un undo) :
  régler → geste sans rapport (instantané) → régler encore → undo → la valeur attendue revient.
  Plus : rien touché → `[PERF] snapshot` dit 0 relu ; un plugin touché → 1 relu.
- Éditeur : sans fenêtre en headless, une commande debug simule « éditeur ouvert / fermé » ; une passe en UI
  mode avec un vrai AU, si tu l'autorises.
- Perf : 300 objets + 600 AUDelay, Release. Attendu : geste gain ~12,8 → ~1,5 ms.

## Ordre

1. Cache + porte `ForUndo` + `forUndo` Swift, interrupteur OFF par défaut : comportement inchangé, mesure.
2. Les signaux 1 à 6, un commit chacun, chacun avec sa ligne de scénario.
3. Interrupteur ON, mesure finale, tous les scénarios.
