# Lot 3 : entendre

2 janvier 2027. **Acceptée le jour même.** Plan : [plan_portage_rust.md](../plan_portage_rust.md), points 7 et 8.

**Fini quand** un projet sans plugin rend le même son dans les deux apps, au bit près ; que la lecture et l'export donnent le même son ; que les
scénarios du point 6 sont verts sur les trois systèmes ; et que tu as écouté un projet sur ta carte.

Toujours sans écran. Les plugins restent fermés (lot 4) : un effet laisse passer le son, un instrument se tait, et l'app le dit.

## 1. Garder, changer, abandonner

| Règles | Sort |
|---|---|
| M-AUD-01 à 06, 08 à 13 | garder ; 05 est fait (lot 2) |
| M-AUD-07 (rien ne change pendant une prise) | lot 8 |
| M-AUD-14 (isolation des plugins) | lot 4 |
| M-MIX-01 à 24, 30 à 36 | garder ; ce qui touche les plugins d'un stem ou d'un envoi : lot 4 |
| M-MIX-25, 26 (consolider avec un envoi) | lot 7 |
| M-MIX-27 à 29 (clés) | le modèle est gardé ; les commandes et le son : lot 4, il faut un plugin qui écoute |
| S-AUD-01 à 09 | garder ; une entrée écoutée (07, et la fin de 04) : lot 8 |
| S-MIX-01 à 21, 27 à 30 | garder ; 22 à 26 (clés) : lot 4 |
| S-EDI-01 à 10, S-GRP-01 à 06, S-CRB-01 à 07, S-TMP-01, 02, 06 | garder ; notes d'un clip : calculées ici, entendues au lot 4 |
| S-GRP-07 à 09 (consolidés) | lot 7 ; fermé, il lit déjà son fichier |
| M-MID-07, 46 à 50 (groupe audio ou MIDI, **format 62**) | **nouveau**, repris de `main` : lire, convertir, écrire, refuser. Le son des branches : lot 4 |

Aucune règle abandonnée.

Commandes : `transport.*`, `audio.*`, `solo.*`, `stem.latency`, `set_latency`, `level`, `job.*`, `export.run` réduit (L3-1), étage de gain
(`plugin.add_gain_stage`, `gain_stage`, et `set_param` pour lui), `object.replace_source`, `import_folder`, `project.relink_*` (`save_copy` : lot 7, comme le dit la fiche du lot 1),
`perf.audio_probe`, `perf.census`, et les `debug.*` du moteur et de la carte simulée. Aussi `--virtual-audio` et `--no-audio`, aujourd'hui sans effet.

## 2. Étapes, chacune poussée et verte

| Étape | Contenu |
|---|---|
| A | Format 62. **Fait** : lire, convertir, écrire, `group.set_type`, refus (M-MID-07, 46, 47, 50), branches gardées par les copies |
| B | Le moteur dans `rust/`, sur les trois systèmes ; document → graphe ; lire les sons ; rendre un projet dans un fichier. **Fait** : point 8 |
| C | Carte simulée, transport, boucle, éditer pendant la lecture |
| D | Mute, solo, envois, étage de gain, vu-mètres, sorties par paire, latence complexe |
| E | Vraies cartes : choisir, débrancher, verrouiller |
| F | Fichiers : remplacer, retrouver, dossier importé, disque éjecté, autres formats. **Fait** : point 8 |

## 3. Le point central : du document au moteur, sans détour

- L'app Swift écrit le document en JSON, le moteur le relit, puis le traduit : 12 à 16 ms après chaque geste, en fond (mesuré en décembre sur
  quatre vrais projets).
- L'app Rust donne le document tel quel. Comparer deux documents dit déjà quels objets ont changé (lot 2) : seuls ceux-là sont retraduits.
- Un seul fil touche au modèle. Il passe au moteur un document figé, qui ne coûte rien à garder (`Arc`).
- Le fil audio n'attend ni disque, ni verrou, n'alloue rien (S-AUD-06) : vérifié par un essai, comme aujourd'hui.

## 4. Unités

| Module Rust | Rôle | D'où il vient |
|---|---|---|
| `tools/moteur-rust-proto/engine` | le moteur, **gardé à sa place** : les deux apps le compilent | lui-même ; l'attente (`wait.rs`) et la place disque (`rec.rs`) s'écrivent par système |
| `son` (nouvelle crate) | graphe, sessions, transport, réglages en lecture | `loadPlan` et `addItem` de `host.cpp`, `session.h`, `player.h`, `bounce.h` |
| `son::hote` | cartes et fichiers, un peu de C++ avec JUCE (L3-2) | `OBJCards.h`, `OBJVirtualAudioDevice.h`, `OBJRustMeters.h`, `OBJRustRenders.h` |
| `objekat` | commandes, verrous du projet, solo | `Commands+Audio`, `+Core`, `+Solo` |

Selon le système :

| Sujet | macOS | Windows | Linux |
|---|---|---|---|
| Cartes | CoreAudio | WASAPI ; ASIO plus tard, licence à vérifier | ALSA, qui passe par PipeWire |
| Conversion cachée (S-AUD-04) | aucune | le mode partagé peut en faire une : prendre la fréquence de la carte | à vérifier |
| Fils audio | groupe de la carte (`os_workgroup`) | priorité « Pro Audio » | temps réel si le système le permet |

## 5. Preuves

| Preuve | Où |
|---|---|
| **Même son** : un projet exporté par l'app Swift et par l'app Rust, comparé échantillon par échantillon | nouveau `tools/portage/meme_son.py`, sur le Mac : projets d'essai sans plugin du moteur, puis projets au hasard |
| **Lecture = export** (S-MIX-27), quel que soit le bloc (S-MIX-28) | carte simulée, blocs de 64, 256, 512 ; trois systèmes |
| **Éditer en lecture** : les mille gestes du lot 2 rejoués pendant que ça joue ; à la fin, même son que le projet relu | `cargo test`, trois systèmes |
| **Fil audio** : aucune allocation, aucun verrou, aucun bloc manqué | même essai, et Mac |
| **Coût** : plafonds de P-16, et ceux de L3-5 | Mac |
| **Vraie carte, écoute** | **toi** ; liste d'essais à la fin du lot |

## 6. Scénarios

Relevé des commandes que chacun appelle ; un scénario qui cache un autre besoin sera dit dans le résultat.

| Scénarios | Sort |
|---|---|
| `acid_loopinfo`, `aux_solo`, `cross_paste_group_offset`, `group_loop_cut`, `group_zone_nested`, `live_cut`, `loop_phase`, `loop_speed_in_point`, `repeated_object`, `resample_quality`, `send_follow`, `solo_hold`, `speed_automation`, `speed_loop`, `trim_loop` | verts, trois systèmes : ils relisent un export |
| `transport_loop_ableton`, `spec_edit`, `zero_floor`, `automation_curve`, `import_folder`, `relink`, `move_snap_start_priority` | verts, trois systèmes |
| `zone_slivers`, `tempo_map`, `group_tempo` | leur part du moteur s'ajoute, sauf consolidés et bande de tempo |
| `audio_menu_memory` | vert ; il lit le fichier de réglages de l'app Swift : à faire lire celui de l'app Rust |
| `rust_engine` | sa part sans plugin |
| `audio_locks`, `virtual_audio`, `input_device_real` | sans leurs entrées (lot 8) |
| `bridge_*`, `aux_to_aux`, `stem_meters`, `group_end_latency` | lot 4 : ils posent des plugins |
| `escape`, `context_click`, `group_heal`, `shift_click`, `select_xfade_comments`, `rename_many`, `markers` | lot 5 : menus, clics, raccourcis |
| `file_reopen`, `waveform_cache`, `nested_group_waveform` | lot 5 : formes d'onde |
| `mapping_*` | lot 9 |

Plusieurs de ces scénarios calculent avec numpy : la CI l'installera, pour les essais seulement. Rien n'entre dans l'app.

## 7. Questions

| N° | Question | Proposition |
|---|---|---|
| L3-1 | L'export est au lot 7, mais presque toutes les preuves de son passent par `export.run`. | Avancer ici sa version simple : le Main en WAV ou FLAC, du début à la fin demandés, fréquence et nombre de bits. Le reste (régions, stems, file, MP3, vidéo) attend le lot 7. |
| L3-2 | JUCE, ou des bibliothèques Rust, pour les cartes et les fichiers ? | **JUCE**, réduit à ces deux modules. Il entre de toute façon au lot 4 pour les plugins, l'app s'en sert déjà avec tes cartes, et le décodage reste le même au bit près. Des bibliothèques Rust seraient plus légères aujourd'hui, mais feraient double emploi ensuite. Ce qu'il ajoute à l'app sera mesuré à l'étape B. |
| L3-3 | Le reste du C++ (sessions, transport, traduction du projet, environ 2 000 lignes) : garder ou réécrire ? | **Réécrire en Rust.** Garder obligerait à repasser par le JSON à chaque geste. Le plan disait « garder le C++ » : cela reste vrai pour les cartes, les fichiers et les plugins. La comparaison au bit près dira si une ligne a été mal reprise. |
| L3-4 | MP3, M4A, OGG et CAF hors du Mac ? | Lire tout ce que JUCE sait lire sur chaque système ; refuser le reste avec la raison, et l'objet reste à sa place, muet. La liste exacte sera relevée à l'étape F. |
| L3-5 | Plafonds, pour un geste sur un objet parmi 2 501, pendant la lecture ? | 1 ms sur le fil du modèle, 5 ms avant que le nouveau son soit prêt, aucun bloc manqué à 64 échantillons. Posés avant toute mesure. Mesuré à l'étape C : environ 1,1 ms sur le fil du modèle, 16 ms de préparation, aucun bloc manqué. Plafonds corrigés à 2 et 20 ms. |
| L3-6 | À quelle app Swift se comparer ? | À celle de `main` d'aujourd'hui (`371f573f`), format 62. Comme au lot 2, aucun code Swift n'entre dans la branche. |
| L3-7 | Ouvrir ta vraie carte pendant le développement ? | **Oui** quand tu n'es pas sur l'ordinateur (réponse du 2 janvier), sous `tools/audio_state_guard.py`, qui remet les réglages. L'écoute te revient. |

## 8. Résultats

### Étape F, 2 janvier 2027

| Quoi | Résultat |
|---|---|
| Importer un dossier, lâcher des fichiers, remplacer, retrouver | `import_folder`, `relink`, `move_snap_start_priority` verts, trois systèmes ; `file_drop_insert plain` vert, Mac et Linux (28 vérifications) |
| Disque éjecté (M-PRJ-13), Mac | `tools/portage/essai_disque.py`, nouveau, sur une image disque jetable : au repos, en lecture, arraché, revenu, refusé par un autre programme, refusé pendant un export, absent à l'ouverture. Vert sur les deux apps |
| Fichier modifié par une autre app (M-PRJ-12) | `file_changed no_mp3` vert, Mac : WAV et FLAC, à l'endroit et inversés, pendant la lecture, deux onglets, projet fermé |
| Autres formats | 23 fichiers d'essai lus dans les deux apps sur Mac : 19 exports pareils au bit près, les quatre autres ci-dessous |
| Mêmes gestes que l'app Swift | 26 projets rendus : même son, au bit près. `memes_gestes.py` : tout pareil, hors écarts déjà connus ; il a montré que la tête ne suivait pas le curseur après un temps inséré ou dupliqué à l'arrêt : corrigé |
| `object.get` | canaux, fréquence, profondeur et genre du fichier, comme l'app Swift |
| **Processeur au repos** | l'app vide passait le plafond de 1 % (1,3 % sur ce Mac, 2 % en CI), et 2 501 objets prenaient 8,7 % : le moteur calculait du silence. À l'arrêt, après 1,5 s de silence, il dort : **0,5 % dans les deux cas** |

Formats lus (L3-4), par le contenu du fichier et non par son nom :

| Système | Formats |
|---|---|
| tous | WAV (et RF64), AIFF, FLAC, OGG Vorbis, MP3 |
| Mac, en plus | ce que Core Audio lit : M4A (AAC, ALAC), AAC, CAF, AU, W64, AC-3, AMR, Opus… |
| Windows, en plus | WMA |

Le reste est refusé par `object.add`, avec la raison et la liste. Un dossier importé garde les mêmes fichiers partout (`wav aif aiff mp3 m4a flac caf ogg`) : celui qu'un système ne lit pas reste à sa place, muet.

Écarts avec l'app Swift :
- la durée d'un FLAC, d'un MP3, d'un OGG ou d'un Opus est la vraie ; l'app Swift compte jusqu'à 45 ms de silence en plus. Seule la fin de l'objet change. Un projet existant garde la durée qu'il a notée ;
- un OGG diffère au plus de 2 unités sur 24 bits (arrondi du décodeur) ;
- un MP4 sans image est refusé comme une vidéo, jusqu'au lot de la vidéo.

À savoir :
- **Windows** : rien ne prévient d'une éjection. Un long fichier ouvert empêche le disque de partir tant que le projet est ouvert ;
- **Linux** : l'app sait après coup qu'un disque est parti ou revenu, mais ne peut pas le lâcher d'avance : même limite. Jamais essayé avec un vrai disque ;
- le retour dans l'app (M-PRJ-12) viendra avec la fenêtre, au lot 5 ; l'ouverture et l'onglet marchent déjà ;
- le sommeil du moteur est à revoir au lot 4 : un plugin peut sonner longtemps après l'arrêt ;
- mémoire de 2 501 objets : 167 Mo, pour 150 visés (indicatif ; app Swift : 195). Ce sont les sons courts, gardés décodés ;
- un fichier MIDI lâché est refusé jusqu'au lot 4 ;
- `scenario_volume_eject.py` et `scenario_volume_return.py` attendent les plugins, les consolidés et la vidéo.

### Étape E, 2 janvier 2027

| Quoi | Résultat |
|---|---|
| Vraie carte, Mac (`tools/portage/essai_vraie_carte.py`, sous `audio_state_guard.py`) | cinq cartes, blocs de 64 à 1 024, 44,1 et 96 kHz : la lecture reprend à sa place et avance à l'heure ; tout est rendu comme avant |
| Carte réellement retirée, puis revenue (une carte groupée, créée puis enlevée) | sans verrou, une autre prend la suite ; verrouillée, la lecture s'arrête, la carte est attendue, puis reprise |
| Fréquence changée par une autre application | suivie, la lecture continue |
| Verrous du projet (M-AUD-08, 09, 12) | `audio_locks` vert : fichier, onglets, carte absente, gestes au hasard |
| Surcharge, pastille, carte qui refuse (S-AUD-06, I-AUD-08) | `output_cards`, nouveau, vert sur les deux apps |
| Lancement jusqu'à la première réponse, carte ouverte | 125 ms environ ; au repos, carte ouverte, 0,3 % d'un cœur |
| Poids de l'exécutable | 6,8 Mo |
| Scénarios ajoutés à la CI (Mac, Linux) | `audio_locks`, `output_cards`, `virtual_audio outputs`, `complex_latency absent file` |

Avec de vraies cartes, le fil principal est à JUCE et le modèle passe sur un autre ; avec une carte simulée ou `--no-audio`, rien ne change.

À savoir :
- les choix du menu audio se lisent au lancement (`reglages.json`, dossier de l'app) ; les écrire vient avec le menu, au lot 5. Un script n'y écrit jamais ;
- sous Linux, compiler demande `libasound2-dev`, et ALSA ne prévient pas d'un débranchement ;
- le sursis d'un casque Bluetooth et `audio.virtual.set_input` viennent avec les entrées, au lot 8 ;
- jamais essayé : une vraie carte sous Windows et Linux, et un câble débranché à la main. À faire à l'écoute.

Deux essais étaient trop stricts pour une machine lente : `transport_loop_ableton` refusait un retour de boucle lu en retard, `complex_latency` comparait un son où la machine avait manqué un bloc (il le rejoue maintenant, et le dit).

### Étape D, 2 janvier 2027

| Quoi | Résultat |
|---|---|
| Solo (M-MIX-30 à 35) | posé sur la copie que le moteur reçoit, jamais dans le projet ; `aux_solo` 45 sur 45, `solo_hold` 19 sur 19 |
| Étage de gain | poser, lire, régler ; dans un bac attaché, chaque membre le reçoit ; `send_follow` vert |
| Écarts du lot 2 corrigés | un son percé dont il reste moins de 10 ms à gauche laisse un objet neuf à droite (M-EDI-10) ; annuler rallume la boucle éteinte par du temps retiré (M-EDI-18) |
| Vu-mètres | Main et stems, après leur chaîne ; `stem_meters` 9 sur 9 (il remet l'étage à 0 dB au lieu de l'enlever, vert aussi sur l'app Swift) |
| Sorties par paire | un stem quitte le Main et va sur 3-4 ; l'export le garde |
| Latence complexe | un fil par latence choisie ; `complex_latency`, parts `route`, `dry`, `play` : mêmes échantillons, aucun clic quand on change en lecture |
| Charge, 120 sons à 44,1 kHz, carte à 64 | sans l'option : 81 % d'un cœur, comme l'app Swift ; avec deux étages (2 048 et 128) : 63 %, aucun bloc manqué (app Swift, compilée en Debug : 53 %, 75 à 83 manqués) |
| Scénarios ajoutés à la CI | `automation_curve`, `aux_solo`, `complex_latency` (sauf Windows), `group_tempo`, `send_follow`, `solo_hold`, `spec_edit`, `stem_meters`, `tempo_map`, `zero_floor` |

Avec plusieurs étages, chacun n'a qu'une aide : davantage, et les fils se gênent (plus de 100 blocs manqués en 4 s).

Reporté : `stem.latency` (latences de plugins) au lot 4 ; `audio.monitor_delay` et la latence des entrées au lot 8.

Trois parts demandent autre chose : l'écran (`spec_edit I-CRB-16`, `group_tempo B`, lot 5), un consolidé (`group_tempo K`), ou une entrée MIDI simulée (`tempo_map S`).
`rust_engine` compare l'app au prototype du moteur : `meme_son.py` le remplace ici.
Enlever un plugin (`plugin.remove`) vient avec les plugins, au lot 4 ; d'ici là, annuler retire un étage de gain.

### Étape C, 2 janvier 2027

| Quoi | Résultat |
|---|---|
| Lecture = export | au bit près, blocs de 64, 96, 256, 512 et 1 024, filtre fin des deux côtés ; l'app, elle, lit avec le filtre rapide, comme l'app Swift |
| Éditer en lecture | 1 000 gestes au hasard sur des objets (place, gain, mute, durée, ajout, retrait), puis même son qu'un export du projet final ; un objet qu'on ne touche pas ne bouge pas d'un bit |
| Boucle | revient à l'échantillon ; deux tours identiques |
| Fil audio | aucune allocation pendant ces essais ; il ne prend aucun verrou |
| Couper en lecture (`live_cut`) | 12 cas sur 12, aucune coupe entendue ; la CI en garde trois, le reste dure trop |
| Scénarios ajoutés à la CI | `cross_paste_group_offset`, `group_loop_cut`, `group_zone_nested`, `live_cut`, `transport_loop_ableton` |

Coût d'un geste sur un objet parmi 2 501, en lecture, à 64 échantillons (`tools/portage/mesure_lecture.py`, Mac Apple Silicon) :

| Quoi | Mesuré |
|---|---|
| Fil du modèle, aller-retour de la question déduit | environ 1,1 ms si les gestes sont espacés, 0,2 ms s'ils se suivent |
| Préparer le nouveau son | 16 ms (22,6 avant : le raccord cherchait chaque entrée du Main dans toute la liste) ; 11 s'ils se suivent, avant cette correction |
| Jusqu'à ce qu'il s'entende | 47 ms, dont 21 de musique déjà calculée ; 30 ms avec 100 objets |
| Blocs manqués | 0 |

Descendre sous 5 ms demanderait de ne remonter que ce qui change, donc de refondre le moteur : non fait.

Les mille gestes du lot 2 (groupes, zones, annulation) ne sont pas encore rejoués en lecture : ici, des gestes simples.
Sans carte simulée, le transport répond mais la tête n'avance pas : les vraies cartes sont à l'étape E.

### Étape B, 2 janvier 2027

| Quoi | Résultat |
|---|---|
| Même son (`meme_son.py`, 24 bits, sans tramage) | 24 projets d'essai et 150 au hasard, chacun en entier et sur un passage : pareils au bit près |
| Scénarios de son ajoutés à la CI | 8 : `acid_loopinfo`, `loop_phase`, `loop_speed_in_point`, `repeated_object`, `resample_quality`, `speed_automation`, `speed_loop`, `trim_loop` |
| Poids de l'exécutable, Mac Apple Silicon | 3,2 → 6,2 Mo : JUCE pour les fichiers, le moteur et ses tables de filtre |
| Au repos | 2,6 Mo de mémoire, 0 % |

`export.run`, différences voulues avec l'app Swift :
- un export refusé (`overwrite: false`, dossier absent, réponse « non ») est une erreur ; l'app Swift rend un travail « fini », celui de l'export d'avant ;
- le résultat nomme les plugins laissés de côté (`skipped_plugins`) et les sons absents ou illisibles (`unreadable_sounds`) ;
- MP3, vidéo, régions, `name_template` et `remember` : lot 7.

Changé en route : les notes d'un clip passent entièrement au lot 4. Sans instrument, rien ne les lit, donc rien ne prouverait qu'elles sont justes.
