# Brancher le moteur Rust dans l'app (étape 10)

> Depuis le 28 décembre 2026 ce moteur est le seul : Tracktion a été retiré. Les comparaisons entre les deux moteurs, `--engine=` et
> `run_both_engines.py` sont de l'histoire ; les scénarios se passent avec `tools/run_scenarios.py`.

Les projets réels des essais portent des noms d'emprunt (CHENE, SAPIN, ERABLE, BOULEAU, FRENE, TILLEUL, HETRE, ORME, CEDRE, PEUPLIER), les mêmes dans tous les documents du moteur Rust.

24 décembre 2026. **État : 10.0 à 10.6, étapes 11 et 12 (ARA) faites.** Jamais écouté, fenêtres jamais vues.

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

**Depuis le 27 décembre 2026, Rust est le moteur par défaut** (voir la fin du document). Ce qui suit décrit l'étape 10.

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
| 10.4 (faite, seuil tenu à moitié) | Plugins : ajouter, régler, état, annuler, fenêtres ; dans l'app d'abord, isolés ensuite | état relu identique ; scénarios de plugins verts |
| 10.5 | Cartes, entrées, enregistrement, écoute, MIDI en direct | scénarios `record*`, `input*`, `midi_*` verts sur carte simulée |
| 10.6 (faite) | Passer les 190 scénarios sous les deux moteurs | vert sous Tracktion ⇒ vert sous Rust, hors export et ARA |

Export, rendus en tâche de fond, FX link, vu-mètres et sondes : étape 11. ARA : étape 12 (faite).

## Où en est 10.0

`main` (`39c9aa3a`) fusionné ; le moteur se compile avec l'app (phase « Rust engine », `tools/scripts/build-rust-engine.sh`, une tranche par architecture).
Interrupteur éteint : 65 références sur 65 identiques au bit près. **Compiler l'app demande maintenant Rust** (`cargo`) : à dire dans `INSTALL.md` à la fusion.

## 10.2 : ouvrir, lire, arrêter, sauter, boucler (24 décembre 2026)

`objekat --engine=rust`. Mesuré sur carte simulée, `tools/scenario_rust_engine.py` (`son`, `tete`, `boucle`), jamais écouté :

| | Résultat |
|---|---|
| 65 projets, 4 s, blocs de 256 | identiques au prototype **au bit près**, 0 anneau vide |
| CHENE, FRENE, SAPIN, avec leurs plugins | identiques au bit près |
| BOULEAU | −102 dB à temps de repos égal ; le prototype s'écarte de lui-même d'autant (plugins non répétables) |
| Tête de lecture | 0 échantillon d'écart avec l'horloge |
| Saut, arrêt, reprise, boucle posée, coupée, remise derrière la tête | conformes ; son de la boucle identique au bit près (blocs de 64 et 256) |

Où est quoi :
- `objekat/RustEngine/OBJRustEngine.mm` : remplaçant d'`OBJEngineCore`, par messages. Une méthode absente est notée une fois (`[RUST] pas encore branché : …`) et rend zéro ;
  la liste et les durées sont dans `perf.audio_probe` (`stats`), qui sert aussi à capturer la sortie (`reset`, `dump`).
- `tools/moteur-rust-proto/player.h` : le fil de la session et la file des gestes de transport. `session.h` et `host.cpp` sont **les mêmes** que ceux du prototype.
- `EditViewModel+RustEngine.swift` : photo du document sur le fil principal, JSON et traduction en fond. Appelé à la fin d'un chargement, puis à chaque changement du modèle (10.3).

Trouvé en route :
- L'avance d'un départ était fixe (256 échantillons) : CHENE, qui refait 8192 échantillons de latence, ratait ses 1024 premiers. Elle vaut maintenant une fois
  et demie le temps mesuré. Conséquence : un projet à grosse latence de plugins part plus tard après l'appui (CHENE, estimé : 0,1 s).
- En lecture, les fichiers passent par le filtre « moyen » de Tracktion ; le prototype prend « meilleur » hors ligne : `--best=0` pour comparer.

**Pas encore fait, à savoir avant d'essayer** :
- Ni vu-mètres, ni fenêtres de plugins, ni entrées, ni choix de carte, ni export.
- Changement de fréquence ou de bloc de la carte : écrit (le lecteur est refait), pas essayé.

## 10.3 : les gestes d'édition (24 décembre 2026)

Aucun geste n'appelle le moteur : le modèle est **observé** en entier (`withPerceptionTracking`), et le dernier état remplace celui qui attend.
Les plugins s'ouvrent un par un sur le fil principal, l'interface respire entre deux.

| Mesuré (`scenario_rust_engine.py gestes`, `rafale`), carte simulée | |
|---|---|
| Projets sans plugin construits par leurs gestes pendant la lecture | 19 sur 19 identiques à leur fichier au bit près, 0 anneau vide |
| Projets avec plugins construits de même | 46 sur 46 arrêtés au catalogue de plugins, absent : 10.4 |
| 20 gestes et annulations en lecture, CHENE, FRENE, SAPIN | 0 anneau vide ; état final égal au fichier, à la variation propre des plugins près |
| Fil principal par geste, FRENE et SAPIN | raccord 0,2 ms, 0,4 au pire |
| En fond par geste (JSON relu + traduit) | 9 ms ; CHENE 22 (états de plugins compris, écriture du JSON non mesurée ici) |
| Ouverture | 6 à 11 s, l'interface respire, mais le plugin le plus lent bloque 1,0 à 2,6 s à lui seul |

**Seuil manqué** : fermer les plugins qu'un geste a retirés bloque le fil principal 48 à 136 ms au pire, une fois. À faire en 10.4 : les garder un moment
(une annulation les reprendrait), puis les fermer un par un.
Pas mesuré : les clics pendant les gestes, dans l'app (mesurés sur le prototype à l'étape 8, même code). Pas observées : les séquences MIDI partagées (`midiSequences`).

## 10.4 : les plugins (24 décembre 2026)

L'**instance** fait foi de ses réglages, jamais le document. Elles vivent dans `tools/moteur-rust-proto/rack.h`, une par identifiant ; le moteur les emprunte.
Un plugin retiré reste 20 s en réserve (une annulation le reprend), puis se ferme, un par battement de 100 ms.

| Mesuré, carte simulée, jamais écouté | |
|---|---|
| État relu après ouverture et enregistrement, CHENE (180 plugins) et BOULEAU (47) | identique, 0 plugin perdu |
| 68 projets de référence lus, et construits par leurs gestes | 68 sur 68 et 68 sur 68 |
| CHENE, FRENE, SAPIN, départ 0,05 à 3 s après l'ouverture | identiques au prototype au bit près |
| BOULEAU | -74 dB ; le prototype s'écarte de lui-même d'autant selon le temps de repos |
| 20 gestes en lecture, les quatre projets | 0 anneau vide ; raccord 0,2 à 0,3 ms, 0,6 au pire |
| Fermeture des plugins (seuil manqué en 10.3 : 48 à 136 ms) | **0,0 ms au pire** |
| Ouverture | 6 à 11 s ; le plugin le plus lent bloque encore 1,1 à 1,4 s à lui seul |
| Effets internes (`effects.h`) contre Tracktion | -115 dB ou mieux ; chorus : 2 échantillons à -57 dB (arrondi du retard) |
| Interrupteur éteint | références identiques au bit près |

**Seuil tenu à moitié.** L'état relu est identique. Les scénarios de plugins ne sont pas tous verts (`tools/run_both_engines.py`, app **Debug**, les commandes `debug.*` n'existant pas en Release) :
- Verts (10) : plugin_state_undo, undo_plugin_cache, presets, insertion_width, plugin_selection, editor_locks, paste_new_tab, send_clipboard, families, fxlink_state_sync.
- Rouges faute d'**export ou de consolidation** (12), non prouvés donc : channel_width, fxlink, fxlink_drag, gain_stage, send_plugins_reopen, mono_fold, mono_parallel, sidechain, midi_parallel_instruments,
  manual_link_migration, cross_paste, tabs. stem_plugin_state s'arrête aussi à l'export, tout ce qui précède est vert.
- Rouges faute d'une **sonde ou d'un vu-mètre** : channel_picks, fader_width, parking_leftovers, plugin_meters.
- Non concluants (rouges ou trop longs sous Tracktion aussi) : plugin_expert, fxlink_duplicate_ids, fxlink_state_persistence, mono_remove, fx_tool.

Conséquence : l'export est passé avant 10.5 ; résultat dans « L'export et les rendus ».

Trouvé en route :
- L'avance d'un départ se réglait sur le coût d'un bloc à l'arrêt (CHENE : 0,5 ms, contre 2,2 en lecture) : lecture juste après l'ouverture = 5 à 16 ms perdues. Chaque état a sa moyenne.
  Reste : un trou de 2 blocs vu une fois sur 28 départs (FRENE, saut vers un passage jamais joué).
- Une boucle posée juste après « lecture » s'inscrivait avant le départ, avec l'état « arrêté », et rendait tout muet. Elle ne passe plus avant le dernier geste.
- Un vrai projet se compare avec les licences des plugins (`OREF_VENDORS=1`, mis d'office) : sans elles l'app et le prototype ne jouent pas les mêmes plugins.
- « Forcer » une synchro de FX link, chez Tracktion, veut dire ne pas attendre, pas renvoyer quoi qu'il arrive.

**Pas fait** : fenêtres de plugins écrites mais **jamais vues** ; vu-mètres par plugin et réduction de gain, mesure du gain compensé, contrôleurs (`setAutomationOverride`, 10.5), ARA (12, fait depuis), plugins isolés dans l'app.
Pitch Shift reste sans effet, comme sous Tracktion : l'app est compilée sans étireur.

## L'export et les rendus (24 décembre 2026)

Un rendu est une **session à part** (`tools/moteur-rust-proto/bounce.h`) : sa propre horloge, ses propres instances de plugins, faites depuis une copie figée (le document et l'état
des instances). La lecture continue. Côté app : `objekat/RustEngine/OBJRustRenders.h` ; formats, crêtes et sonie communs aux deux moteurs : `objekat/OBJRenderTap.h`.
Pour rendre un objet, un groupe ou un consolidé, on retouche le **document**, jamais le graphe (`photographForRustRender`).

**Le solo** n'est pas dans le modèle, donc pas dans le document : le moteur l'ignorait. `underListening` pose sur la copie donnée au moteur ce que `AudibilitySnapshot` a décidé (muets,
envois coupés, fenêtres ouvertes), et la liste `listening.wetOnly` : les objets entendus par leurs seuls envois (solo d'un aux), dont le nœud coupe la sortie directe. Rien n'en va dans un fichier.

| Mesuré, hors ligne ou carte simulée, jamais écouté | |
|---|---|
| Export des 68 projets | tous sortis ; écarts avec Tracktion = ses défauts connus (0 hors seuil avec `--compat`) |
| Rendu isolé et consolidé, 16 projets | identiques, hors défauts connus et taille de bloc |
| Solo de chaque objet, d'un enfant de groupe, d'un aux, 15 projets | identiques, hors défauts connus ; un filtre finit de sonner quand son groupe est ouvert par le solo (Tracktion le coupe), une courbe à -69 dB |
| Export pendant la lecture | identique au bit près à l'export à l'arrêt ; 0 anneau vide |
| Annuler un export | 0,02 s, aucun fichier laissé ; le suivant est bon |
| FLAC 24 bits | mêmes échantillons que le WAV |
| Lecture et gestes, 68 projets | 68 sur 68 et 68 sur 68 |
| Interrupteur éteint | 68 exports identiques au bit près |

**Trouvé et corrigé** : rouvrir un projet pouvait remettre un plugin à ses réglages d'origine (8 fois sur 16 dans `scenario_mono_fold`), et l'enregistrement suivant l'aurait écrit. Un document
d'avant la réouverture recréait l'instance sans son état. Une instance que personne n'a déclarée reçoit désormais l'état du chargement (`Rack::hold`). 16 sur 16 depuis.

**Scénarios**, `tools/run_both_engines.py`, app Debug, 41 passés sous les deux moteurs :
- **Verts sous les deux (26)** : channel_width, fxlink_drag, gain_stage, send_plugins_reopen, midi_parallel_instruments, manual_link_migration, cross_paste, tabs, stem_plugin_state, aux_solo,
  consolidate_feedback, consolidate_variant, export_prefs, export_preview, export_queue, flac_archive, flac_renders, loudness, render_latency_start, render_smoothing, reverse_then_render, solo_hold,
  fxlink_state_sync, plugin_state_undo, presets, undo_plugin_cache.
- **Rouges faute d'une sonde de la structure de Tracktion (8)**, le son restant à y prouver en 10.6 : mono_fold (ses contrôles de son sont verts), fxlink (1 contrôle), mono_parallel, sidechain (5), channel_picks, export_sends_keys (la lecture ; l'export est vert),
  nested_consolidate_overlap (aucun défaut de modèle, l'agencement du moteur seul), consolidate_instance_level (plugin d'essai `objKeyProbe`).
- **export_regions** : l'avancement du lot recule un instant entre deux régions. Défaut de l'**app** (`exportJob` reste à 1 après la région finie), vu ici parce que les rendus sont courts ; non corrigé.
- **Rouges sous Tracktion aussi (6)** : consolidate, consolidate_during_render (rendu trop court pour son chronomètre : 0,4 s ; arrêt en 0,23 à 0,29 s), export_background, mapping_render_inert, fxlink_duplicate_ids, plugin_expert.

Essais : `tools/moteur-rust-etape0/essais/` (`rendus_objets.py`, `solos.py`, `export_en_lecture.py`, `compare_series.py`).

## 10.5 : cartes, entrées, enregistrement, écoute, MIDI (24 décembre 2026)

Code : `RustEngine/OBJRustInputs.h`. Ce que les deux moteurs partagent (carte simulée, appairage des canaux, MIDI virtuel) est sorti d'`OBJEngineCore.mm` vers
`OBJCards.h`, `OBJCardHelpers.h`, `OBJCardIvars.h`, `OBJMidiShared.h`. **Carte simulée seulement : jamais écouté, micro jamais ouvert.**

- **Écoute** : un ensemble dit en entier (`syncListening`) ; la session fait la différence quand elle est au repos (`settle`).
- **Contrôleur sur une automation** : la courbe tenue est retirée du document du moteur, le paramètre retombe sur sa valeur propre. Il faut un aller de document pour l'entendre.
- **Départ d'une prise depuis l'arrêt** : il attend que le moteur ait reçu le document (l'ancienne prise vient d'être rendue muette). Un arrêt pendant l'attente fait partir la prise, puis la coupe.

| Mesuré | |
|---|---|
| Place d'une prise, blocs de 64 à 1024 | 0 échantillon d'écart, fil principal occupé 100 ms ou non |
| `scenario_record` | 550 contrôles sur 553 |
| Scénarios d'entrées, de prise, MIDI, contrôleurs sous Rust | 40 verts sur 42 au dernier passage ; rouges expliqués ci-dessous |
| Moteur éteint | 68 exports sur 68 identiques au bit à la référence |
| Son, moteur allumé | 68 sur 68 |
| Gestes en lecture | 68 sur 68, sauf un passage sur huit à 66 (**doute ouvert**, voir plus bas) |
| `verify.py --compat`, avec et sans hôtes | 0 hors seuil |

**Trouvé et corrigé dans le moteur**
- Au bloc de 512 et plus, un changement de trajet attendait une avance de 4 blocs que la session ne prend jamais : `rec.stop` gelait l'app. Aucun essai ne lisait à plus de 256.
- Un plugin que le nœud cessait d'appeler gardait sa traîne et la rejouait au départ suivant. Il tourne maintenant jusqu'à 2 s de silence, 30 s au plus ; à l'arrêt, elle s'entend, comme sous Tracktion.
- Un volume changé pendant qu'un objet dormait y glissait en 50 ms au réveil. Il est à sa valeur, sauf en aval d'une entrée, où ce fondu ouvre l'écoute.
- Les prises portent leur référence BWAV (`bext`), écrite à la fermeture : une prise sauvée d'un plantage ne l'a pas.

**Rouges expliqués** : record (3 : fil principal bloqué exprès 100 à 250 ms, le départ attend donc d'autant ; rien n'est coupé), midi_mute (3, muet natif de Tracktion ; ses contrôles de son sont verts),
record_loop_proof (3) et record_loop_midi_playover (P10), défauts propres à Tracktion ; midi_record (1, le scénario écrase sa variable `before`) ;
computer_keyboard (3 : 2 rouges sous Tracktion aussi, 1 vu-mètre, étape 11).

**Pas prouvé** : `group_midi_proof` (sonde `debug.engine_chain`, et des notes non entendues **non analysées**) et `bridge_latency` (22, le plugin d'essai n'a pas d'entrée de clé sous Rust), à reprendre en 10.6 ;
une prise par une vraie carte ; la carte choisie, ni lue ni écrite dans `Settings.xml` sous Rust.
**Doute ouvert** : un passage de `scenario_rust_engine.py gestes` a donné 66 sur 68, projets inconnus (sortie non gardée) ; 7 passages suivants à 68, dont 2 sous charge. Toujours garder la sortie complète.

Pièges : `OBJ_SKIP_REAL_CARD=1` à chaque passage, sinon `inputs` et `audio_device` ouvrent la vraie carte. `record` dure 11 min, `input_chains` 75 s, `group_midi_proof` plus de 170 s (`--limit`).

## 10.6 : les scénarios sous les deux moteurs (24 décembre 2026)

Critère : vert sous Tracktion ⇒ vert sous Rust, sinon expliqué. **Tenu.** Carte simulée ou absente : jamais écouté, rien vu à l'écran.

| Mesuré | |
|---|---|
| Scénarios passés | 185 sur 190 |
| Rouges sous Rust à la fin | 29 : 27 aussi rouges sous Tracktion, 2 sous Rust seul (plugin_meters, export_regions), tous expliqués ci-dessous |
| Rejoués sous Rust sur l'app finale | 120 verts sur 120 (les autres rejoués à part) |
| `scenario_bridge_sends`, toutes sections | 0 rouge des deux côtés |
| Moteur éteint | 68 exports sur 68 identiques au bit à la référence |
| `scenario_rust_engine.py` : son, gestes, rafale, boucle | 68 sur 68 ; 68 sur 68, cinq fois de suite ; verts |
| `verify.py --compat`, avec et sans hôtes ; `check_session.py` | 0 hors seuil ; 0 problème |

**Défauts du moteur Rust trouvés et corrigés**
- Le son d'une vidéo `.mp4` sortait deux fois (+6 dB, ou en écho si sa piste commence tard) : l'objet image était lu comme un son.
- Un envoi ou une clé que les règles refusent s'entendait.
- Un changement de tempo en mode BPM ramenait le début de tous les objets à 0.
- Un fichier son réécrit sur le disque n'était jamais relu.
- Un effet interne recréé pendant un geste (coupe, par exemple) repartait de ses réglages par défaut : envoi à 0 dB au lieu de -12.
- Un même identifiant de plugin sur deux objets était joué deux fois.
- Les plugins d'un envoi supprimé n'étaient pas rendus.
- La valeur affichée d'un réglage interne automatisé ne suivait pas sa courbe.

**Scénarios adaptés, pas affaiblis** : ce qui lit l'intérieur de Tracktion (lecteurs, rangs, moitiés du repli, liste de 20 plugins) passe par `Tally.probe` ou un équivalent,
sauté sous Rust, où l'export ou la lecture sur carte simulée fait la preuve. Rejoués aussi sous Tracktion : toujours verts.

**Rouges expliqués, propres à Rust** (scénario entier ou contrôles en plus)
- ~~plugin_meters (15) et un des trois rouges de computer_keyboard~~ : verts depuis l'étape 11.
- record (3) et export_regions (1) : voir 10.5 et « L'export et les rendus ».
- waveform_open_spill (1, son rouge propre) : les plugins s'ouvrent après le chargement, la phase « plugins » guettée n'a pas lieu ; ses contrôles de fichiers sont verts.

**Rouges des deux côtés, mêmes libellés**
- Demandent une fenêtre : modifiers, navigation, reveal, shortcut_catalog_ui, vertical_snap, zoom_out, group_move_snap_drag, waveform_cache.
- S'arrêtent tôt, **rien de prouvé au-delà** : mix_batch, fx_tool, mono_remove, plugin_expert (en Debug, `plugin.gain_reduction` inconnu), nested_group_waveform, volume_eject.
- Le reste : breath_eval, computer_keyboard (2), consolidate, export_background, group_comments, group_heal, insert_time, video_export, virtual_audio, zone_menu ;
  midi_record (le scénario écrase sa variable `before`, voir 10.5).

**Limites et différences**
- Un objet accepte plus de 20 plugins sous Rust : le refus `chainFull` est propre à Tracktion.
- Une note déjà commencée quand son instrument arrive reste muette, sous les deux moteurs. Sous Rust l'instrument s'ouvre en fond : lire à l'instant où on le pose peut perdre la première note.

**Pas prouvé** : audio_device et input_device_real (vraie carte), ara (étape 12), gain_migration (demande une app au format 24, absente), canvas_nested (demande l'interface).

**Doute de 10.5 (`gestes`, 66 sur 68)** : pas revenu en 5 passages, dont un sous charge. Cause toujours inconnue.

Lanceur : `tools/run_both_engines.py`. Des scénarios lancés ensemble se font rater entre eux le contrôle « Settings.xml » : les rejouer seuls.

## Étape 11 : vu-mètres et sondes (24 décembre 2026)

**Comment** : chaque plugin, chaque stem et le Main note un niveau par bloc, **daté à l'horloge où le bloc s'entend** (`engine/src/meter.rs`) : le graphe
calcule en avance, le dernier niveau écrit n'est pas encore sorti. L'interface lit le plus fort de ce qui s'est entendu depuis sa dernière lecture (une seconde au plus). Un anneau
de 1024 mots atomiques par vu-mètre ; ils vivent dans l'app et survivent aux moteurs. Un rendu n'en reçoit pas, donc n'en alimente aucun. Afficher un
vu-mètre ne touche pas au graphe. Côté app : `OBJRustTaps.h` (ce qui est mesuré), `OBJRustMeters.h` (les méthodes).

Mêmes conventions que Tracktion : plugin en valeur efficace, après ses trims ; stem en crête, après son gain ; Main en crête, **avant** son fader.
La sonie autour d'un plugin (gain compensé) et l'écoute de son entrée utilisent le même calcul sous les deux moteurs, sorti d'`OBJPluginProbe.h` vers `OBJProbeMeasure.h`.

| Mesuré | |
|---|---|
| Niveaux contre Tracktion, 68 projets (`tools/compare_meters.py`), par demi-seconde, bords tolérés à 60 ms | médiane 0,000 dB partout |
| Main, 413 mesures | 95 % sous 0,11 dB, pire 2,09 (`midi_tour`) |
| Stems, 28 mesures | pire 0,00 dB |
| Plugins, 652 mesures | 95 % sous 0,18 dB, pire 0,84 |
| Coût, banc optimisé, 404 vu-mètres allumés contre éteints, 6 paires alternées | 0,8 % d'un cœur, soit 0,002 % chacun |
| Coût, app Release, 400 vu-mètres, 4 paires alternées | 0,2 % d'un cœur, sous le bruit de mesure |
| Allocations du moteur et verrous sur les fils audio | 0 et 0 |
| Moteur éteint | 68 exports sur 68 identiques au bit |
| son, gestes, rafale, boucle ; `verify --compat` avec et sans hôtes ; `check_session` ; compat macOS 12 | 68 sur 68, 68 sur 68, verts ; 0 hors seuil ; 0 problème ; vert |
| Scénarios concernés, 22, sous les deux moteurs | `plugin_meters` vert ; un seul rouge propre à Rust hors `record` : `input_chains`, corrigé depuis, ci-dessous |

La comparaison des 68 projets a été faite avant un dernier réglage de la lecture (une seconde de mémoire au lieu d'un quart) ; 20 projets rejoués après : mêmes écarts.

**`son` sur machine chargée** (VLC, WebTorrent, charge 15 à 20) : 66 sur 68 à trois passages sur cinq environ, jamais les mêmes projets, un anneau vide à chaque fois.
L'app d'avant cette étape fait pareil (66 puis 68). C'est peut-être aussi l'explication du 66 sur 68 de `gestes` en 10.5 : pas prouvé.

**Défaut corrigé après cette étape : une copie de plugin aux réglages d'usine** (`input_chains`, H6 ; antérieur à l'étape 11, jamais vu sous Tracktion).
Cause : le document part en fond. Un document demandé juste **avant** le retrait d'un plugin arrivait juste **après** ; `Rack::lend` n'y trouvait plus la clé et ouvrait une instance
neuve, sans état. La copie lisait ensuite les réglages de celle-là. Lire l'état plus tôt changeait seulement l'ordre d'arrivée, d'où sa disparition sous la sonde.
Correction (`rack.h`) : un document en retard reprend l'instance encore en réserve ; sinon il n'ouvre rien, et un nouveau document est demandé si la clé revient. Ni attente, ni lecture ajoutée.
Même chemin pour les autres gestes : le couper-coller était touché aussi.

| `tools/scenario_late_document.py`, 20 tours par geste | avant | après |
|---|---|---|
| Zone déposée depuis une entrée tout juste fermée | 3 fausses | 0 |
| Couper puis coller | 5 fausses | 0 |
| Supprimer puis annuler, dupliquer, couper en deux, déplacer le plugin | 0 | 0 |

`input_chains` : 6 passages sous Rust et 1 sous Tracktion, 157 contrôles, 0 rouge.

Le pire écart (`midi_tour`) n'est pas analysé. Rouges restants de `computer_keyboard` (2) et `plugin_expert` (1) : les mêmes sous Tracktion. `record` : 4, tous « cold stall » (3 en 10.5, le 4e rouge d'alors étant Settings.xml) : pas une régression.
Même prise de 1,803 s aux deux dates, soit 0,207 s d'écart pour un seuil de 0,202 : quelques millisecondes de chronométrage.

**Défauts trouvés et corrigés**
- Un stem détaché du Main s'entendait encore dans le Main en lecture. L'export, lui, le garde sous les deux moteurs (déjà signalé comme étrange dans `scenario_sidechain.py`).
- Le vu-mètre du Main était lu après son fader.
- Une image ramenée à 0 par un changement de tempo en mode BPM (l'app relisait une position que ce moteur n'a pas) : corrigé d'après le code, **pas essayé**.

**Différence** : une chaîne a toujours deux canaux sous Rust. `debug.plugin_input` y lit donc `channels` = 2 pour un signal mono (gauche et droite identiques) ;
une sonie en mono pourrait se lire jusqu'à 3 dB plus haut, à l'entrée comme à la sortie : la compensation n'en change pas. Estimé, pas mesuré.

### Ce qui reste dans `missingCalls`

À la fin de l'étape 11, 74 méthodes d'`OBJEngineCore` n'étaient pas portées ; la famille ARA l'est depuis l'étape 12. Appelées sous Rust, elles sont comptées et ne font rien.

| Famille | Méthodes | Pourquoi |
|---|---|---|
| Gestes déjà portés par le document | création, déplacement, fenêtre, fondus, volume, vitesse, sens, boucle et notes d'un objet ; groupes, aux, stems et leurs gains ; ajout, ordre, état allumé et trims des plugins ; envois, clés, automation ; `beginBridgeSync` et suite, `beginPlaybackEdit` et suite | le moteur lit le résultat dans le document : rien à faire, rien ne manque |
| Diagnostics de l'intérieur de Tracktion | `bridgeReport`, `parallelismCensus`, `chainLayoutForObjectID`, `diagnosVST3Load`, `diagnosePlugin…`, `diagnosticScanPlugins` | décrivent des pistes, des lecteurs et des formats que ce moteur n'a pas |
| Entretien de Tracktion | `releaseStalePlaybackGraph`, `releaseAudioReadersForPaths`, `relocateSourceFilesFrom` | ce moteur ne garde ni vieux graphe ni lecteur ouvert par chemin ; les chemins viennent du document |
| Méthodes de classe | `exportPeakResolution`, `isVirtualAudio`, `isVirtualMidi`, `setVirtualAudio`, `setVirtualMidi`, `setAudioDisabled` | servies par `OBJEngineCore` lui-même : absentes en apparence seulement |

**Pas prouvé** : rien n'a été vu à l'écran ni écouté ; les vu-mètres pendant l'écoute d'une vraie entrée.

## Après l'étape 12 : l'app d'essai (25 décembre 2026)

`ecoute-moteur-rust/ESSAI.md` (hors git) : une app Release par moteur, quatre copies de vrais projets, la liste de ce que l'utilisateur doit écouter et voir.

- **Défaut corrigé** : un objet enregistré **deux fois** sous le même identifiant, dans le même groupe ou sur la timeline (ERABLE, 2 groupes de kick), était joué deux fois : +6 dB. Tracktion
  n'en joue qu'un ; Rust aussi désormais (`isRepeated`, `host.cpp`). `tools/scenario_repeated_object.py` : vert sous Tracktion, rouge avant, vert après. Le geste qui a écrit ces doublons n'est pas cherché.
- **Attaque des notes** (UADx Anthem, 11 notes) : 0,0 ms sous Rust, 1,3 ms de retard sous Tracktion. Le reste de l'écart de ERABLE est le hasard du synthé et des réverbes.
- Mesuré après la correction : `son` et `gestes` 68 sur 68, `verify --compat` avec et sans hôtes 0 hors seuil. Moteur éteint : non rejoué, aucun code commun touché.

## Points à trancher par l'utilisateur

1. ~~Départ du volume dans un groupe bouclé~~ : **tranché le 24 décembre 2026, on suit la courbe dessinée** (comportement de Rust). BOULEAU perd de l'attaque
   sur deux objets, jusqu'à 21 dB (`boucles_groupe_moteur_rust.md`) ; remonter le début de la courbe la rend. L'ancien départ ne vit que dans `--compat`.
2. **Plugins isolés** : tous par défaut, ou seulement ceux qui ont déjà planté ? Coût mesuré : `plugins_moteur_rust.md`.

## Étape 12 : ARA, Melodyne (24 décembre 2026)

**Comment** : la source Melodyne d'un objet est un plugin de plus, en tête de la chaîne de son clip. Il ignore ce qui entre et rend Melodyne à la tête de lecture ;
canal, effets, gain, fenêtre et fondus s'appliquent après, comme sous Tracktion. Sans instance (source éteinte, Melodyne absent, archive refusée), l'objet joue son fichier.
L'hôte reste en C++, sur les classes de JUCE : `tools/moteur-rust-proto/ara.h` (documents, archives, instances), `objekat/RustEngine/OBJRustAra.h` (les méthodes de l'app).
Le moteur ne gagne que deux champs dans `OPTick` : l'instant exact de la tranche et si la lecture tourne. Le format de session ne change pas.

- Un document ARA par session d'app et par plugin, un fichier partagé par ses objets, une instance par objet. Un objet retiré joue jusqu'à ce que le graphe le lâche, puis se ferme.
- Un rendu ouvre ses propres instances, depuis l'archive figée au départ, et attend la fin de l'analyse. Le document de lecture, lui, part sans les archives : l'instance fait foi.

| Mesuré | |
|---|---|
| `scenario_ara` entier | Rust 212 contrôles, 0 rouge ; Tracktion 211, 0 rouge (un contrôle dépend du plugin tiré au sort) |
| Objets rendus seuls contre Tracktion, 48 et 44,1 kHz (`tools/scenario_ara_engines.py`) | **identiques au bit** (fichiers 24 bits) |
| Export du projet entier contre Tracktion | écart -138,5 dBFS (un pas de 24 bits), 0 échantillon de décalage |
| Sessions croisées (faite par l'un, ouverte et ré-enregistrée par l'autre) | mêmes notes, même son, 7 archives sur 7 gardées |
| Archive vraiment relue | posée sur un autre fichier, elle rend ses notes à elle ; sans elle, celles du fichier |
| Lecture contre export, carte simulée | -138,5 dBFS, 0 anneau vide |
| 60 gestes au hasard pendant la lecture, puis lecture contre export ; boucle de 0,75 s, 5 tours | -138,5 et -138,2 dBFS ; 0 anneau vide |
| Instances après fermeture du projet | 42 ouvertes, 42 fermées |
| Non-régressions : moteur éteint ; son, gestes, rafale, boucle ; `verify --compat` avec et sans hôtes ; `check_session` ; compat macOS 12 | 68 exports sur 68 identiques au bit ; 68 sur 68, 68 sur 68, verts ; 0 hors seuil ; 0 problème ; vert |
| Scénarios de copie, onglets, FX link, consolidation, envois, sidechain, export, sous les deux moteurs | mêmes résultats partout, sauf `export_regions` (1, défaut de l'app déjà connu) |
| Annuler un geste avec 40 archives périmées à relire | 1,5 s, contre 4,2 s sous Tracktion (app Debug, un passage) |

**Départ au milieu d'un fichier** : Melodyne lit son fichier en retard et rend un son faux ou absent les premières millisecondes, sous les deux moteurs. Mesuré en rebouclant la sortie
sur une entrée simulée : 16 à 21 ms sous Tracktion, 21 à 32 ms sous Rust, quand le passage n'est pas encore en mémoire ; rien ensuite, et rien à l'export.

**Différences avec Tracktion**
- « Archive périmée » se dit objet par objet ; Tracktion marque tous les objets à chaque retouche.
- Tracktion rend au bloc de la carte, et la dernière milliseconde de Melodyne en dépend (-72 dBFS entre 256 et 512) : comparer à 512.

**Essais** : `--no-audio` n'empêche pas Tracktion d'ouvrir la vraie carte (défaut déjà noté dans `app.info`) ; `scenario_ara.py` prend maintenant une carte simulée.
Il attend aussi la fermeture de l'instance précédente avant de comparer deux tailles d'archive : Melodyne y écrit une quinzaine d'octets de plus tant qu'elle vit.

**Pas prouvé** : une vraie **retouche** de note (il faut la main dans la fenêtre de Melodyne ; aucun projet retouché trouvé sur la machine), la fenêtre, la sélection qui la suit, l'écoute
à l'arrêt dans la fenêtre, le transport demandé par Melodyne. Codé, jamais essayé. Rien n'a été écouté. Autre plugin ARA que Melodyne : Auto-Tune Pro se pose, son son n'est pas comparé.

## Comparaison des deux moteurs et stress (25 décembre 2026)

App Release, carte simulée 48 kHz / 256, M1 Pro. Rust / Tracktion, passages 2 et 3 de trois.

| Projet | CPU à l'arrêt (% d'un cœur) | CPU en lecture | Mémoire (Mo) | Export de 30 s |
|---|---|---|---|---|
| SAPIN | 27 / 57 | 115 / 127 à 139 | 1936 / 1345 | 7,5 / 7,7 s |
| BOULEAU | 59 / 96 | 60 / 112 | 1810 / 1828 | 4,0 / 7,2 s |
| CHENE | 35 / 111 | 100 / 152 | 4050 / 1535 | 10,5 / 13,5 s |
| ERABLE | 36 / 93 | 57 / 96 | 660 à 757 / 660 | 6,2 / 6,5 s |

Montée en charge (un passage) : 1000 clips 196 / 286 %, 500 clips avec compresseur et EQ 169 / 280 %, geste médian 5 / 31 à 46 ms.

**Mémoire** : Rust garde chaque fichier son entier et décompressé (flottant 32 bits) ; Tracktion lit le disque au fil de l'eau. CHENE : 88 fichiers = 2582 Mo, écart 2515 Mo.
Réglé ensuite : voir « Longs fichiers lus par morceaux », plus bas.

**Processeur** (CHENE, échantillonnage) : en lecture le code de Tracktion prend 105 % d'un cœur, celui de Rust 2 %. Dont 48 points à l'attente active de ses fils
(`waitForFinalNode`, `process`, `processNextFreeNode`), 35 au rééchantillonnage fait à chaque passage, 10 à toucher les fichiers mappés. À l'arrêt, l'attente active reste (23 %), et des plugins que Rust laisse
dormir tournent encore. Le temps passé DANS les plugins est du même ordre.

**Ce que le stress a cassé, corrigé** (outils : `tools/moteur-rust-proto/stress/`)

| Déclencheur | Défaut |
|---|---|
| Modifier, puis lancer ou déplacer la lecture aussitôt | un nœud endormi au raccord lisait l'ancien graphe, déjà détruit (`op_morph_end`) |
| Changer la taille de bloc juste après un geste, gros projet | l'ancien lecteur était détruit pendant qu'un raccord se préparait (`~Session`). Ancienne app : 2 morts sur 3 |
| Fichier son à la fréquence absurde, ou vitesse hors bornes | table du filtre dépassée, ou mémoire géante. Hors de 1/256 à 256, le clip se tait, comme sous Tracktion |
| Un NaN ou un infini dans un fichier ou venant d'un plugin | rendait muet tout le reste de l'export |
| Carte à plus de 4096 échantillons par bloc | arrêt net ; servie en plusieurs fois |
| Plus de 65 535 éléments | arrêt net ; limite à 16 millions |
| Boucle de lecture sous 2 ms environ sur un instrument | le synthé d'Apple plante (messages valides) ; la boucle dure au moins 5 ms |
| Hauteur, vélocité ou contrôleur hors de 0 à 127 | partaient tels quels ; ramenés aux bornes |
| `object.adjust_pan` et le rognage de groupe, deux fois le même identifiant (API seulement) | l'app meurt sous les DEUX moteurs ; corrigé dans l'app |

**Tenu** : 1000 projets abîmés sous détecteur de mémoire sur la version finale (environ 4000 en tout) ; une vingtaine de séances de gestes au hasard dans l'app ; 88 000 gestes en 25 s ; fichiers tronqués ou
supprimés en lecture ; onglets et exports mêlés ; blocs de 1 à 16384. Non-régression : `verify --compat` 0 hors seuil, `son` 68 sur 68, `gestes` 68 sur 68.

**Reste** : (le fichier de plus de 2^31 images, muet jusque-là, joue depuis la lecture par morceaux.) `perf.xruns` compte des rappels lents avec 200 clips (45 à 59) sans bloc manqué, cause non cherchée.
Vraie carte, plugins tiers et longues heures : pas dans ce stress.

## Longs fichiers lus par morceaux (25 décembre 2026)

Un WAV ou AIFF de plus de 4 Mo une fois décodé reste sur le disque (`engine/src/disk.rs`) ; les sons courts et les formats compressés restent en mémoire.
Pages de 65 536 images, trois fils par disque, demandées 2 s d'avance en lecture et 8 s au rendu ; 128 Mo gardés au plus en usage courant.
Page absente : un rendu l'attend, la session attend 0,75 bloc puis joue du silence, le fil de la carte n'attend jamais. Un départ attend ses premières pages 400 ms au plus.

**Mesuré** (Release, carte simulée, plugins réels ; 2 passages, CHENE 3 fois ; fichiers déjà dans le cache du système, donc PAS une ouverture à froid)

| Projet | Mémoire en lecture, avant → après | Ouverture | Processeur en lecture | Export 30 s |
|---|---|---|---|---|
| CHENE | 4030 → 1705 Mo (Tracktion 1535) | 14,3 à 15,3 → 13,4 à 13,8 s | 100 à 105 → 100 à 102 % | 10,7 → 10,9 s |
| SAPIN | 1935 → 1330 Mo | 6,6 à 7,3 → 6,0 s | 102 à 105 → 102 à 103 % | 7,6 → 7,8 s |
| ERABLE | 740 → 650 Mo | 3,6 à 3,8 → 3,2 à 3,4 s | 57 à 63 → 58 à 65 % | 6,3 → 6,3 s |
| BOULEAU | 1809 → 1785 Mo | 6,5 → 6,4 s | 59 → 59 % | 4,0 → 4,0 s |

Aucun bloc manqué. Avec un disque ralenti de 50 ms par lecture (`OP_DISK_MS`), CHENE ne manque pas de bloc, mais 2199 pages ont été remplacées par du silence en trois sauts.

**Trouvé en route**

| Défaut | Correction |
|---|---|
| Un départ ou un saut prévu plus loin que ce qui était prêt : l'anneau rejouait le son d'un tour plus tôt (50 à 60 ms, défaut ANTÉRIEUR à ce travail) | fondu de 256 échantillons, puis silence jusqu'à l'atterrissage (`op_ring_rewind`) |
| L'éjection normale d'un disque était refusée : son fichier restait ouvert | l'objet qui a rendu son fichier perd son chemin dans la copie donnée au moteur (`withoutLetGoFiles`) ; un son que plus rien ne joue se referme aussitôt (`Player::sweep`) |

**Vérifié** : 207 comparaisons au bit près avec l'ancienne version, tout sur disque : 0 différence ; `verify --compat` 0 hors seuil ; `son` et `gestes` 68 sur 68, seuil normal et tout sur disque ;
200 projets abîmés sous détecteur de mémoire ; disque éjecté, arraché, rebranché ; arraché pendant un export : l'export échoue avec un message ; fichier réécrit sur place.
**Pas vérifié** : un vrai disque externe lent, une ouverture à froid, l'écoute. `scenario_volume_eject.py` veut l'app Debug (`debug.volume_eject_state`) : pas passé, `stress/unplug.py` couvre l'éjection.

## Chasse aux bugs par d'autres méthodes (25 décembre 2026)

**Méthode** : relations qui doivent toujours tenir (`invariants/`), fils (ThreadSanitizer, `sanitize.sh`, `stress/tsan.py`), temps réel (RealtimeSanitizer, `stress/tsan.py --rt`), mutations du code
(`stress/mutants.py`), relecture ciblée des bords app / moteur. Mode d'emploi : `stress/README.md`.

**Trouvé, reproduit, corrigé** (un commit chacun)

| Souci | Méthode | Sous Tracktion |
|---|---|---|
| Pendant une prise, déplacer un bord de la boucle n'arrivait pas au moteur : la prise tournait dans l'ancienne boucle | relecture, `tools/scenario_rust_loop_rec.py` | suit tout de suite (joué) |
| Changer de carte, de fréquence ou de tampon en lecture perdait la boucle | idem | pas joué |
| Groupe bouclé : l'échantillon d'après OUT s'entendait à chaque tour (0,48 pour une impulsion de 0,5) | relations | pas joué ; `--compat` ne le fait pas |
| Note jouée en direct hors du canal 1 (MPE) : son extinction automatique partait sur le canal 1 | relecture | par canal (code lu) |
| Pédale, molette ou pression tenue quand l'écoute se coupe : restait enfoncée | relecture | pédales relâchées (code lu) |
| Courbe de volume ou de panoramique : départ au milieu d'un pas de grille (-60,5 dBFS au pire, sans doute inaudible) | relations | pas comparé |
| Plus de 255 gestes de transport pendant une prise : son départ devenait 0 | relecture | pas joué |
| Plus de 1024 messages MIDI dans un bloc : des extinctions se perdaient (cas extrême, test unitaire seulement) | relecture | pas comparé |
| Ne plus écouter une entrée posée après le Main : arrêt net (banc d'essai seulement, l'app a toujours un Main) | gestes sous TSan | sans objet |
| `perf.audio_probe` lisait un graphe que l'autre fil détruisait (commande de diagnostic) | TSan | sans objet |

**Mesuré** : TSan, 48 séances et 24 suites d'ouvertures de documents, plus rien que des faux positifs connus (std non instrumentée) et une lecture sans effet dans `op_morph_prepare`. RTSan, 30 séances : le fil de la
carte n'alloue ni ne verrouille. Relations : 160 graines × 12 et 700 graines MIDI × 3.
Mutations : 88 jugées, 51 vues, 2 qui ne compilent pas, 35 survivent. Celles lues sont surtout sans effet sur le son, ou dans la lecture sur disque, que le juge n'exerçait pas (ajouté depuis à `mutants.py`, pas
relancé). Deux vrais trous de test comblés : l'anneau après un geste tardif, la courbure d'une automation (que `--compat` fait calculer par l'hôte, donc jamais comparée).

**Laissé** : une courbe de panoramique garde un reste sous -91 dBFS sur 450 échantillons selon le départ ; la note d'un clip qui finit pile au bord d'un bloc s'éteint un échantillon trop tôt.
**`gestes midi_bords`, l'échec intermittent : trouvé et corrigé** (25 décembre). Deux chemins ouvraient les plugins en attente : l'arrivée du document (ordre du projet) et `tendPlugins`, dix fois par seconde (ordre
des identifiants, tirés au hasard). Selon qui passait le premier, l'ordre changeait d'une ouverture à l'autre, et certains synthés ne sonnent pas pareil premiers ou suivants dans le processus. Les deux suivent
maintenant l'ordre où le projet déclare ses plugins (`Held::rank`). Test : `op-proto rack` (avant : `a k m z` ; après : `z m a k`).
Preuve : hors de l'app et sans moteur, deux instances de DLSMusicDevice nourries à l'identique donnent les deux sons vus dans l'app, au bit près (-40,2 dBFS dès l'échantillon 52891).
Fréquence en Release, 70 passages alternés chacun : 5 avant cette session, 6 avec ses corrections, 0 après celle-ci. Les corrections précédentes n'y étaient pour rien.

| Synthé (AU) | Se répète | Premier = suivant | Messages, Rust | Messages, Tracktion |
|---|---|---|---|---|
| DLSMusicDevice (Apple) | oui | **non** | exacts | extinctions 4 à 5 échantillons plus tôt |
| Twin 2, One (FabFilter) | oui | **non** | exacts | pareil |
| SID, SN76489, PAPU, RP2A03 (SocaLabs) | oui | oui | exacts | pareil |
| bx_oberhausen (Plugin Alliance), DX7 V (Arturia) | oui | oui | exacts | pareil |
| Zyklop (Dawesome) | **non** | sans objet | exacts | pareil |

Deux lectures par synthé et par moteur ; « exacts » : à l'échantillon près, par un espion posé sur Core Audio (`stress/espion_au.c`) ; colonnes 2 et 3 : `stress/synthes.cpp`. Synthés à leurs réglages d'ouverture.
En VST3 (moteur Rust seul, hors ligne, deux rendus) : bx_oberhausen et DX7 V se répètent, Zyklop non, ChopSuey reste muet ; messages identiques, avancés de la latence du plugin (37 et 32 échantillons).
Reste : une instance qui a déjà joué ne revient pas à son état d'origine (DLSMusicDevice), même remise à zéro ; et machine saturée, un bloc de carte silencieux (1 passage sur 70 avant, 1 sur 70 après).

**Soupçons NON reproduits** : fin de fichier d'une prise si le disque se fige au moment exact du stop (`rec.rs`) ; boucles de moins de 32 par bloc (`Runs`) dépassées dans de très gros blocs.

**Pas couvert** : vraie carte, écoute, Intel, plugins tiers, fenêtres ; Miri, loom et la couverture de code (téléchargements nécessaires) ; la cause des rappels lents de `perf.xruns`.

**Non-régression** (état final, ouverture des plugins corrigée) : `verify --compat` 0 hors seuil ; tests Rust 17 sur 17 ; `op-proto rack` ok ; app Release : `son` 68 sur 68, `gestes` 68 sur 68, `tete` 1 sur 1 ;
app Debug : `boucle` 1 sur 1, `scenario_rust_loop_rec.py` ok, `midi_bords` 12 sur 12. `check_session` (0 problème) et TSan datent d'avant cette correction, qui ne touche que le fil principal de l'app.
Relations, 22 graines de plus dont 10 tout sur disque : un écart, le reste de panoramique ci-dessus. TSan, 15 séances de plus : 0 alerte.

## Passage sur `main`, avec Hydra (25 décembre 2026)

`claude/chasse-bugs-rust-d956fa` et `feat/hydra` réunies sans conflit ; `feat/hydra` apporte avec elle les 8 premiers commits du système de design, pas les suivants. Format de session 56. Le moteur Rust reste éteint sans `--engine=rust`.
**Mesuré** : `verify --compat` 0 hors seuil ; `son` et `gestes` 68 sur 68 ; 58 scénarios sous les deux moteurs, aucun vert sous Tracktion et rouge sous Rust.
Rouges sous les deux, tous connus d'avant : video_export, consolidate, export_background, group_heal, midi_record, zone_menu. `export_regions` et `export_queue` ont été rouges sous Tracktion seul (avancement qui recule ; projet encore en chargement).
`late_document` cherchait un réglage par son nom anglais : corrigé, 7 sur 7. `volume_eject` : vert sous Tracktion ; sous Rust son témoin cherche un fichier mappé, qui n'existe pas (`stress/unplug.py` le remplace).
**Pas vérifié** : l'écran, l'écoute, et un build Intel.

## Moteur par défaut (27 décembre 2026)

- À la demande de l'utilisateur, **avant l'écoute** : Rust joue par défaut, un interrupteur « Moteur Rust » dans Réglages… (⌘,) rend Tracktion. Pris au lancement suivant.
- Ordre : `--engine=rust|tracktion`, puis le réglage (`pref.audioEngine`), puis Rust. Code : `Shared/AudioEngineChoice.swift`. `app.info` répond `audio_engine`.
- Les outils d'essai nomment toujours leur moteur. Un scénario lancé à la main sans `--engine=` suit le réglage ; `ENGINE=rust|tracktion` choisit pour ceux qui le lisent, Tracktion sinon.
- Essai : `tools/scenario_engine_choice.py`.
- **À surveiller** : si l'app se fige au départ d'une prise, la prise perd environ 0,3 s ; petit trou possible au départ d'un objet en boucle ; vraie carte et vrais plugins peu essayés.
- La taille du tampon choisie sous Tracktion vit dans `Settings.xml`, que ce moteur ne lit pas : la première fois, il prend celle de la carte, jusqu'à ce qu'on la choisisse dans le menu.
