# Moteur Rust, étape 0 — 23 décembre 2026

Question : faut-il lancer le prototype d'un moteur audio maison en Rust ? Outils et données : `tools/moteur-rust-etape0/`.
Base : main `f561dcfc`, moteur `41896d48`. Suite du `banc_latence_rust_2026-12-23.md`.

## Recommandation

**Oui, lancer le prototype, avec les seuils du §7, et rien de plus pour l'instant.**

- La latence est prouvée sur un graphe minimal (banc précédent).
- Le graphe réel est peu varié : 21 types de nœuds en tout sur 4 projets.
- On sait comparer deux moteurs au bit près (30 projets de référence).
- Le risque n'est pas le DSP. Il est dans le temps réel (enregistrement, monitoring), l'ARA et la durée de
  cohabitation des deux moteurs. Le prototype ne lève PAS ces trois risques.

## 1. Couverture — mesuré

Build Debug instrumenté (llvm-cov), 173 scénarios headless, 358 lancements, carte virtuelle.

| Sous-système Tracktion | Lignes compilées | Exécutées | % |
|---|---|---|---|
| lecture (`playback`) | 20 050 | 9 129 | 46 |
| modèle (`model`) | 33 921 | 7 076 | 21 |
| plugins (dont ARA) | 13 275 | 4 792 | 36 |
| graphe (`tracktion_graph`) | 4 864 | 1 993 | 41 |
| fichiers audio | 3 712 | 1 411 | 38 |
| utilitaires (engine + core) | 6 344 | 1 685 | 27 |
| MIDI | 4 067 | 587 | 14 |
| sélection, projet, surfaces de contrôle | 11 282 | 401 | 4 |
| étirement temporel, divers | 1 317 | 43 | 3 |
| **total** | **98 832** | **27 117** | **27** |

- 32 798 lignes sont dans des fichiers dont rien ne s'exécute : surfaces de contrôle, racks, modulateurs,
  clips step/launcher, presse-papiers, dawproject, synthé et sampler intégrés.
- Le pont `OBJEngineCore.mm` est exécuté à 79 % (7 902 / 9 957 lignes), 223 méthodes publiques sur 275.
- Ces chiffres comptent des lignes INSTRUMENTÉES (du code compilé). L'inventaire du 21 décembre comptait des
  lignes de FICHIER (134 k « touchées ») : les deux ne se comparent pas directement.
- Une ligne exécutée n'est pas une ligne à réécrire : une bonne part (modèle Edit, ValueTree, undo interne)
  n'a pas d'équivalent dans un moteur maison. 27 k est donc un plafond pour ce que les scénarios exercent.

### Ce que les scénarios n'exercent pas (non exécuté ≠ inutile)

- Fenêtres de plugin : 10 méthodes sur 18, l'éditeur ARA.
- Vraie carte son et vraies entrées (écartées volontairement), agrégat d'entrées, sortie MIDI matérielle.
- Programmes de plugin (`pluginCurrentProgram`), mesure de loudness, diagnostic de scan.
- 13 scénarios écartés : 10 demandent une fenêtre, 2 la vraie carte, 1 un ancien build. `nested_group_waveform`
  demande aussi une fenêtre : son lancement a été refusé.
- Sans appelant dans le code Swift (lu, donc retirables après vérification) : `createAux:` et `createGroupFolder:` sans
  lane, `addPlugin:toObjectID:` (2 formes), `removePlugin:fromObjectID:`, `movePlugin:toIndex:forObjectID:`,
  `renderClipToFileAsync:…`.

## 2. Graphe réel — mesuré

Copies de 4 projets, sans leur dialogue d'ouverture. Nœuds du plus gros graphe construit au chargement.

| Projet | Nœuds | dont dans les clips | Conteneurs de groupe | Lecteurs de clip | Plugins externes |
|---|---|---|---|---|---|
| A | 1 125 | 942 | 47 | 211 | 22 |
| B | 336 | 214 | 8 | 52 | 16 |
| C | 198 | 125 | 8 | 30 | 8 |
| D | 141 | 70 | 2 | 13 | 12 |
| **total** | **1 800** | | | | **58** |

- **21 types seulement.** `PluginNode` fait la moitié (906), presque tous des plugins MAISON (gain, fondu, canal).
  Dans un moteur maison ce sont des opérations dans la boucle du clip, plus des nœuds.
- Ensuite : `WaveNodeRealTime` 306, `CombiningNode` 104, `LatencyNode` 98, `TrackMutingNode` 84,
  `LatencyPrimingNode` 74, `ContainerClipNode` 65, `LevelMeasurerProcessingNode` 55, `BridgeTapNode` 28,
  `SummingNode` 26, `MidiNode` 11, `ObjAuxReturnNode` 10, `ConnectedNode` 9 ; les 8 autres, 5 ou moins.
- Contrôle : lecteurs de clip = clips audio du fichier de projet dans 3 projets ; il en manque 3 dans
  D, dont 3 sources sont introuvables.
- `OBJ_GRAPH_CENSUS` sous-compte : il ne voit pas les nœuds rangés dans `CombiningNode` (projet A : 183 au lieu
  de 1 125). Correctif de mesure : `census_inner.patch`, appliqué puis retiré, jamais commité dans le moteur.

## 3. Rendus de référence — mesuré

30 petits projets générés par script, un par fonction, rendus par l'API en 48 kHz / 24 bits sans dithering.

- **30 / 30 identiques au bit près** entre deux rendus en instances neuves, et 30 / 30 encore après avoir recréé
  tous les projets de zéro. Aucun n'est écrêté (crête maximale -2,8 dBFS) ni muet, les 30 empreintes sont distinctes.
- Contrôlé à part : clics alignés à l'échantillon malgré la latence, baisse de sidechain visible, répétition des
  boucles, queue des notes MIDI, bus infini, temps négatif.

- Le comparateur voit un décalage d'1 échantillon, un écart de 0,1 dB et un écart d'1 LSB sur chacun des 30.
- Tolérance retenue : **identique au bit près** pour Tracktion contre lui-même. Pour Rust contre Tracktion, ce
  sera impossible partout (sinc, courbes de fondu) : proposition -100 dBFS d'écart maximum, à fixer par projet.
- Les sources, les projets et les WAV se régénèrent ; seules les empreintes sont versionnées
  (`resultats/references.sha.txt`). Elles valent pour CETTE machine et cette version de macOS (plugins Apple).

### Ce qu'un rendu offline ne prouve pas

- L'échéance temps réel, les craquements, le transport en direct, la boucle à la volée, les déplacements en lecture.
- L'enregistrement, le monitoring, l'entrée MIDI, l'agrégat.
- L'échange du graphe pendant la lecture, le changement d'onglet, les VU, les fenêtres.
- Les plugins tiers : seuls des AU Apple sont dans les références.

### Bug de l'app ACTUELLE trouvé au passage : début d'export abîmé

- **Mesuré** : si un plugin a de la latence n'importe où dans le projet, le tout début de l'export est faux. Les
  objets SANS plugin sont touchés aussi.

| Cas (AUPeakLimiter = 96 échantillons de latence) | Échantillons faux | Premier son |
|---|---|---|
| 1 limiteur | 160 premiers | à 96 au lieu de 0 |
| 4 limiteurs en série | 128 premiers | à 128 au lieu de 0 |
| 4 limiteurs, export depuis 1 s | 128 premiers | (faux dès 0) |
| aucun plugin à latence | 0 | 0 |

- La suite est alignée et juste. La perte est toujours inférieure à un bloc de rendu.
- **Cause, lue dans le code** : `NodeRenderContext::writeAudioBlock` (`tracktion_NodeRenderContext.cpp`) lit
  `block.data.channels` et ignore `block.data.offset`. Le bloc entamé par la compensation est réécrit depuis son début.
- Consolidation et autres rendus passent par le même code : touchés eux aussi, **par déduction**, pas mesuré.
- Non corrigé ici (hors périmètre). Correctif d'une ligne dans le moteur, donc un patch de plus à publier.
- Les références contiennent ce défaut. Pour comparer un autre moteur : `reference.py compare --skip N`.

## 4. Surface à porter — mesuré (lignes), difficulté estimée

275 méthodes publiques. `OBJEngineCore.mm` : 10 175 lignes de code, dont 4 494 dans ces méthodes, 1 926 dans des
aides propres à une famille et 1 754 dans des aides partagées. 20 identifiants `IDs::` écrits à la main.

| Famille | Méthodes | Lignes | Touchent Tracktion | Exécutées | Difficulté (estimée) |
|---|---|---|---|---|---|
| Plugins : chaîne, état, paramètres | 42 | 990 | 15 | 29 | forte |
| Diagnostic et sondes | 22 | 621 | 9 | 14 | faible, à refaire en partie |
| Enregistrement, entrées, monitoring | 32 | 486 | 6 | 30 | forte |
| Clips audio | 17 | 379 | 15 | 16 | moyenne |
| Sidechain, envois, aux | 15 | 308 | 12 | 13 | moyenne |
| MIDI : entrée, sortie, contrôle | 20 | 232 | 6 | 18 | moyenne |
| ARA | 13 | 228 | 2 | 11 | très forte, en dernier |
| Export et rendus | 19 | 204 | 4 | 17 | moyenne |
| Périphérique audio | 14 | 204 | 0 | 11 | faible (JUCE) |
| FX link | 12 | 156 | 2 | 11 | moyenne |
| Groupes | 6 | 136 | 5 | 5 | moyenne |
| Transport, boucle, tempo | 18 | 124 | 17 | 15 | moyenne |
| Stems et master | 10 | 119 | 7 | 10 | faible |
| Fenêtres de plugin | 18 | 111 | 1 | 8 | faible en C++, forte hors processus |
| Clips MIDI | 6 | 90 | 3 | 6 | moyenne |
| Automation | 5 | 59 | 3 | 5 | moyenne |
| Cycle de vie du graphe | 6 | 47 | 6 | 4 | remplacé, pas porté |

« Touchent Tracktion » = directement dans la méthode ; les autres passent par des aides. Détail : `resultats/surface.md`.

## 5. Corrections à l'inventaire du 21 décembre

- Les plugins maison ne se portent pas « presque tels quels » : leur état est un `ValueTree` Tracktion, 4 utilisent
  `AutomatableParameter`. Leur DSP est simple ; c'est leur enveloppe qui est à refaire.
- Du pont 0037, seul `tracktion_ObjBridgeCore.h` (389 lignes sur 1 627) est indépendant de Tracktion.

## 6. Scénarios — état de main

173 scénarios. Verts : 143, dont 2 (`selection_send_scope`, `time_lock`) qui n'échouaient que sous la charge.
30 restent rouges ou inachevés, relancés seuls sauf `fxlink_state_persistence` :

| Cause | Scénarios |
|---|---|
| **À regarder : son qui diffère** | `voice_split` (écart jusqu'à 0,016 alors que « son inchangé »), `midi_mute` (réactiver une note ne rend pas la base au bit près), `record_loop_midi_playover` (note de la 1re passe non rejouée) |
| **À regarder : comportement** | `zone_menu` (⌘Z après consolidation, 4 échecs), `video_export` (export annulé qui finit réussi), `computer_keyboard` (2), `mapping_render_inert` (délai dépassé) |
| Connus avant cette session | `consolidate`, `group_heal`, `insert_time` |
| Scénario apparemment périmé | `ara` (69 contrôles verts puis paramètre refusé), `fx_tool`, `mix_batch`, `group_comments` (attend le format 43), `mono_remove`, `plugin_expert` (commande disparue) |
| `Settings.xml` modifié (seul échec), cause non établie : le script de mesure n'est pas exclu | `inputs`, `input_device`, `input_monitor`, `midi_record`, `record`, `record_multi_drop`, `record_zones` |
| Dû à la méthode de mesure | `virtual_audio` et `breath_eval` (isolation), `volume_eject` (lanceur intermédiaire), `nested_group_waveform` (fenêtre refusée), `disk_cleanup` (Corbeille illisible) |
| Trop long pour la limite | `bridge_sends` (900 s), `fxlink_state_persistence` (1 200 s, 56 lancements) : non conclu |

Aucune de ces causes n'a été creusée : le build de mesure est instrumenté et en Debug, et l'état de main AVANT
cette session n'a pas été rejoué. La couverture compte aussi ce que ces scénarios ont exécuté avant d'échouer.

## 7. Les trois voies

| | Statu quo | Tracktion hors processus | Moteur Rust |
|---|---|---|---|
| Plugin qui plante | emporte l'app | emporte le son, pas l'app (visé) | muet pour son hôte seul (mesuré au banc) |
| Un plugin isolé des autres | non | non | oui |
| Faible latence | acquise | acquise (l'audio ne traverse pas) | acquise au banc, pas sur un vrai graphe |
| Plusieurs documents, onglet pendant un rendu | non | non sans plusieurs moteurs | possible par conception (non prouvé) |
| Patchs du moteur (57 aujourd'hui) | à porter à chaque montée de version | idem | disparaissent à la fin |
| Travail | aucun | contrôle de 275 méthodes entre deux processus | réécrire graphe, clips, groupes, routage, automation, MIDI, enregistrement |
| État | en service | spécifié, rien codé | banc et étape 0 faits |

Tracktion hors processus reste le **repli** si le prototype échoue : il répond au besoin « ne plus perdre l'app »,
à celui-là seulement.

## 8. Prototype proposé

Contenu : N clips (sinc, fondu, gain, pan, vitesse), chaînes AU, stems, compensation de latence, un niveau de
groupe, un envoi. Universel arm64 + x86_64, macOS 12. Hors de l'app, sans interrupteur ni UI.

| Seuil | Continuer si |
|---|---|
| Son | écart ≤ -100 dBFS sur clip_brut, clip_44k, fondus, gain_pan_mute, chaine, latence, groupes, envois, stems |
| Alignement | 0 échantillon de décalage sur latence et groupe_latence |
| CPU | pas plus que Tracktion sur `dense` et sur une charge type projet A, même machine, même bloc |
| Temps réel | 0 bloc raté de plus que Tracktion à 64 échantillons, sur une vraie carte |
| Mémoire | 0 allocation dans les fils audio |
| Sandbox | un hôte tué ne fait perdre que ses objets, aussi avec des chaînes dépendantes |

Un seuil manqué : on s'arrête et on compare au repli. Sinon, l'étape d'après à trancher est l'enregistrement et le
monitoring, le plus gros risque restant, AVANT de porter le reste.

## 9. Limites de cette étape

- Mesures sur une seule machine (M1 Pro, macOS 15.8.1), rien sur Intel ni macOS 12.
- 4 projets ne représentent pas tous les usages : peu de MIDI (11 lecteurs MIDI en tout), pas d'ARA.
- Aucun temps de calcul mesuré ici : les scénarios tournaient à plusieurs en même temps.
- **Isolation incomplète, deux fuites.**
  - `census.py` a écrit dans le vrai `~/Library/objekat/Settings.xml` : 7 fiches ajoutées à la liste interne des
    plugins, 8 dates rafraîchies, aucun réglage ni plugin perdu (comparé à deux copies antérieures). Script corrigé.
  - macOS ne redirige pas les préférences (`UserDefaults`) avec un faux dossier personnel. Le cache de plugins de
    l'app a donc été réécrit. L'app se garde de toucher aux autres réglages en `--headless`, sauf ceux
    d'`ObjekatPreferences` ; pas de copie antérieure pour le prouver par comparaison.
- `disk_cleanup` passe par la vraie Corbeille de macOS : des fichiers `bip_wav_….wav` y sont sans doute encore
  (dossier illisible pour le script, pas vérifié).
