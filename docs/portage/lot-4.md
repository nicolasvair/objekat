# Lot 4 : plugins

2 janvier 2027. **Acceptée le jour même**, L4-5 compris. Plan : [plan_portage_rust.md](../plan_portage_rust.md), points 7 et 8.

**Fini quand** un projet avec plugins et instruments rend le même son dans les deux apps, au bit près pour les plugins qui n'ajoutent pas de hasard ;
qu'un projet enregistré par l'app Rust rouvre dans l'app Swift avec les mêmes réglages ; que les scénarios du point 6 sont verts ; et que tu as ouvert
et écouté tes propres plugins.

Toujours sans interface egui. Les fenêtres des plugins, elles, s'ouvrent (L4-2).

## 1. Garder, changer, abandonner

| Règles | Sort |
|---|---|
| M-PLG-01 à 13 | garder ; 02 à préciser : Audio Unit sur Mac seulement (L4-4) |
| S-PLG-01 à 08 | garder |
| S-PLG-10 à 16, M-AUD-14 (isolation) | garder, selon le système (L4-3) ; 17 (« tout sauf le monitoring ») : lot 8 |
| M-LIE-01 à 09, S-LIE-01 à 04 (FX link, canaux) | garder |
| M-LIE-10 à 13, S-LIE-05 (Melodyne) | lot 10 ; d'ici là le clip joue son fichier d'origine et ses retouches restent dans le projet, comme le veut M-LIE-12 |
| M-MIX-27 à 29, S-MIX-22 à 26 (clés) | garder ; remis du lot 3 |
| M-MID-48, 49, S-MID-01 à 03, 10, 11 (notes, branches d'instruments) | garder le son ; écrire les notes : L4-6 |
| M-CRB-07 à 09, M-EDI-24, 30 | garder ; remis du lot 2 |
| Plugins d'une entrée, clavier en direct | lot 8 |
| Synoptique, cartes, navigateur (I-PLG-01 à 12, 20 à 22) | lot 6 |

Aucune règle abandonnée.

Commandes : `plugin.*`, `fxlink.*`, `preset.*`, `chain.*`, `stem.latency`, `audio.set_plugin_isolation`, et les `debug.*` qui servent les scénarios.

## 2. Étapes, chacune poussée et verte

| Étape | Contenu |
|---|---|
| A | Chercher les plugins de la machine, en charger un, lire et poser ses réglages et son état ; effets intégrés ; plugin absent |
| B | Le son : chaînes, branches, latences, interrupteur, entrée / sortie / compensation, courbes ; notes et instruments |
| C | Éditer : insérer, déplacer, copier, retirer, annuler ; couper et coller un objet avec ses plugins ; changer un réglage pendant la lecture |
| D | FX link : bac partagé, réglages communs, détacher, divergences ; identifiants en double |
| E | Plugins d'un envoi, d'un stem, du Main ; sidechain ; mono et stéréo ; VU, niveau perçu |
| F | Fenêtres et presets |
| G | Isolation |

## 3. Les points délicats

- **L'instance fait foi de ses réglages.** Une main dans la fenêtre du plugin n'écrit rien dans le projet. L'état est lu à l'enregistrement, à la copie et
  pour l'annulation, et n'est posé que sur demande. L'app Swift fait ainsi, on garde.
- **Ne jamais recréer un plugin pour un geste sur son objet** : déplacer, rogner ou annuler garde l'instance.
- **Fil principal.** Un Audio Unit ne se crée que là, et les fenêtres y vivent. Le lot 3 a déjà séparé le fil du modèle du fil principal, pour
  les vraies cartes : il faut l'étendre aux plugins et à tous les lancements, sans que l'API attende. C'est aussi ce dont egui aura besoin au lot 5.
- **Le sommeil du moteur** (lot 3) : il ne dort que si la sortie est silencieuse et qu'aucune fenêtre de plugin n'est ouverte. Un plugin qui sonne
  encore garde le moteur éveillé.

## 4. Unités

| Module | Rôle | D'où il vient |
|---|---|---|
| `son/hote/plugins.cpp` | une instance : créer, état, réglages, calculer, fenêtre. Rien d'autre | `rack.h`, `OBJRustPlugins.h` |
| `son/hote/effets.cpp` | effets intégrés, mêmes formules | `effects.h` |
| `son::plugins` | qui vit, qui part, qui suit qui ; latences | `rack.h`, `loadPlan` |
| `son::isole` | processus à part, relance, pannes | `remote.h`, `OBJRustIsolated.h` |
| `edition::chaines`, `edition::liens` | règles pures : chaîne, branches, canaux, FX link | `SendChain`, `EditViewModel+Plugins`, `+FXLink` |
| `objekat` | commandes, presets, questions | `Commands+Plugins`, `+FXLink`, `+Presets` |

| Sujet | macOS | Windows | Linux |
|---|---|---|---|
| Formats | VST3, Audio Unit | VST3 | VST3 |
| Fenêtre | native | native | X11, ou XWayland |
| Isolation | reprise | à écrire (L4-3) | reprise, attente à adapter |

## 5. Preuves

| Preuve | Où |
|---|---|
| **Même son** que l'app Swift : effets intégrés, Audio Units d'Apple, plugin témoin, latences, clés, FX link | `meme_son.py`, Mac |
| **Aller-retour** : réglages et états après Swift → Rust → Swift | `aller_retour.py`, Mac |
| **Mêmes gestes** sur des objets qui ont des plugins | `memes_gestes.py`, Mac |
| **Lecture = export**, quel que soit le bloc | carte simulée, trois systèmes |
| **Plugin témoin** en VST3, compilé par la CI : effet, instrument, latence réglable, entrée de clé, mono seul, plantage et blocage sur demande | trois systèmes |
| **Aucun bloc manqué** quand on insère, retire ou règle pendant la lecture | carte simulée, et Mac |
| **Coût** : ouvrir un projet avec plugins, pas plus long que l'app Swift ; plafonds du lot 3 inchangés pour les gestes | Mac |
| **Tes plugins, leurs fenêtres, l'écoute** | **toi** |

## 6. Scénarios

Relevé des commandes que chacun appelle. Ceux qui demandent un Audio Unit d'Apple restent sur Mac ; les autres tournent sur les trois systèmes.

| Scénarios | Sort |
|---|---|
| `plugin_state_undo`, `plugin_hand`, `render_smoothing`, `render_latency_start`, `group_end_latency`, `gain_stage`, `crossings`, `undo_plugin_cache` | verts |
| `bridge_latency`, `bridge_sends`, `aux_to_aux`, `stem_meters`, `stem_plugin_state`, `send_plugins_reopen`, `sidechain`, `parking_leftovers`, `latency_tip` | verts ; menus exclus |
| `cable_channels`, `channel_picks`, `channel_width`, `insertion_width`, `fader_width`, `mono_fold`, `mono_parallel`, `mono_remove` | verts |
| `fxlink`, `fxlink_drag`, `fxlink_duplicate_ids`, `fxlink_reopen`, `fxlink_state_persistence`, `fxlink_state_sync`, `manual_link_migration`, `fx_tool` | verts ; raccourcis exclus |
| `presets`, `plugin_expert`, `plugin_meters`, `editor_locks`, `plugin_isolation` | verts ; menus exclus |
| `midi_release_tail`, `midi_parallel_instruments`, `group_midi_proof`, `group_instrument_doors` | verts, Mac |
| `cross_paste`, `tabs`, `tab_work`, `complex_latency`, `empty_undo`, `families`, `spec_mix` | leur part des plugins s'ajoute |
| `plugin_selection`, `send_clipboard`, `paste_new_tab` | leur part sans clic ni raccourci ; le reste au lot 5 ou 6 |
| autres `midi_*`, `input_*`, `record_*`, `mpe`, `reference_tuning`, `computer_keyboard`, `take_alignment` | lot 8 |
| `consolidate_*`, `export_*`, `flac_*` | lot 7 |
| `mapping_*` | lot 9 |
| `ara`, `ara_sound`, `video_*` | lot 10 |

## 7. Questions

| N° | Question | Proposition |
|---|---|---|
| L4-1 | Le C++ des plugins : garder ou réécrire ? | **Garder le minimum avec JUCE** : une instance et sa fenêtre. Qui la crée, la garde, la relie ou la relance passe en Rust. Même partage qu'au lot 3. |
| L4-2 | La fenêtre d'un plugin porte aujourd'hui des commandes d'Objekat (cadenas, preset, sidechain, entrée, sortie, égaliser). Les dessiner maintenant ? | **Non, au lot 6**, avec egui. Ce lot ouvre la fenêtre nue du plugin, à part, à sa place, et rend les touches qu'il n'utilise pas. Ces réglages marchent déjà par l'API. |
| L4-3 | L'isolation sur les trois systèmes ? | **Mac et Linux maintenant, Windows avant sa première version publiée.** Elle est éteinte au départ, et Windows demande une autre écriture. D'ici là, l'activer y est refusé, avec la raison. |
| L4-4 | Un projet du Mac avec des Audio Units, ouvert sous Windows ou Linux ? | Ils restent à leur place, éteints, réglages gardés (M-PLG-12), et reviennent sur le Mac. **Ne pas les remplacer par le VST3 du même nom** : leurs états ne sont pas garantis compatibles, le son changerait sans le dire. |
| L4-5 | Puis-je charger tes vrais plugins sur ce Mac pour les essais, sur des copies de projets ? | **Oui**, sans fenêtre à l'écran quand tu es là. Aucun nom de plugin ni de projet dans le dépôt. Un plugin peut afficher sa propre fenêtre de licence : je m'arrête et je te le dis. |
| L4-6 | Écrire des notes est au lot 8, mais les preuves des instruments en ont besoin. | Avancer seulement `midi.list_notes`, `update_note` et `delete_notes`. Le son de tout ce que le projet contient déjà (expressions, MPE, notes accordées) est fait ici. |
| L4-7 | À quelle app Swift se comparer ? | La même qu'au lot 3 (`371f573f`, format 62). |

## 8. Résultats

### Étape A : chercher, charger, régler

- **Comparé à l'app Swift** (`tools/portage/memes_plugins.py`, Mac) : catalogue identique (857 entrées, ordre compris) ; 33 plugins (effets d'Objekat et
  Audio Units d'Apple) posés dans les deux : mêmes réglages, mêmes textes, mêmes états à l'octet, et mêmes valeurs quand chacune rouvre le fichier de
  l'autre. Un seul écarté : il prend un port réseau, jamais deux fois le même.
- **Plugins tiers** : 8 au hasard, VST3 et AU, mêmes réglages et mêmes états. L'un d'eux a ouvert sa propre fenêtre d'alerte, dans les deux apps : essais
  arrêtés (L4-5), la réouverture croisée de ceux-là n'a pas été comparée.
- **Trouvé ainsi** : un plugin qui tient le fil principal empêchait l'app de s'arrêter. Elle finit maintenant seule au bout de 5 s.
- Sur Mac, le C++ est compilé comme celui de l'app Swift (contraction des multiplications) : un réglage de plugin en dépend au dernier bit. Le son des
  projets sans plugin reste le même au bit près dans les deux apps.
- **Plugin absent** : gardé à sa place, réglages intacts, dit `absent`.
- L'app Swift range son catalogue dans les préférences de son identifiant, même avec un dossier d'utilisateur jetable. Pour ces essais, lui donner une
  copie dont `CFBundleIdentifier` est différent, resignée (`codesign -f -s -`).

### Étape B : le son

- **Même son que l'app Swift, au bit près** (`tools/portage/meme_son.py`, Mac) : 14 cas écrits pour ce lot (effets d'Objekat, Audio Units d'Apple, gains
  d'entrée et de sortie, interrupteur, branches, canaux, latences, courbes, envois, stems, Main, notes seules, en boucle, de groupe, MPE, accordées) et
  300 projets tirés au hasard, dont la moitié garnis de plugins, de courbes et de clips de notes.
- **Lecture = export** : au bit près en carte simulée à 64, 480 et 1024 images, effets d'Objekat ; encore après 600 gestes sur des
  plugins pendant la lecture, sans une demande de mémoire sur le fil de la carte. Dans l'app (`tools/portage/lecture_plugins.py`, Mac), avec les Audio
  Units et les instruments : moins de 1 % d'écart, dû au filtre de sons plus rapide de la lecture ; aucun écart pour les notes.
- **Trouvé ainsi** : l'app Swift calcule ses propres effets sans fusionner les multiplications, et le reste de JUCE en les fusionnant. Sans cela, un
  chorus s'écarte peu à peu jusqu'à s'entendre. Repris à l'identique.
- **Scénarios du point 6** : aucun ne passe encore en entier. Ils s'arrêtent sur des commandes des étapes C à F, ou sur `--virtual-midi`, que l'app
  Rust refusait encore. À avancer du lot 8 pour `midi_release_tail`, `midi_parallel_instruments`, `group_midi_proof` et `group_instrument_doors`.
- **Coût** : un geste parmi 2 501 objets en lecture coûte pareil avant et après cette étape, mesuré tour à tour avec les binaires du lot 3 et de
  l'étape A. Les trois sont ce jour-là plus lents que les chiffres de la fiche du lot 3 (58 ms jusqu'à ce qu'il s'entende, contre 47) : cause non
  cherchée, elle n'est pas dans le code.
- **Jamais écouté.**

### Étape C : éditer

- **Mêmes gestes, même projet que l'app Swift** (`tools/portage/memes_chaines.py`, Mac) : 17 000 gestes au hasard sur les chaînes (poser, déplacer, copier, retirer,
  éteindre, mettre en parallèle, sélectionner, couper, coller, annuler, instruments et leurs branches), sur objets, clips, groupes, aux, envois et stems.
  Laissé de côté jusqu'à l'étape E : `monoFold`, que l'app Swift pose d'après la source.
- Les 33 900 gestes généraux des lots 2 et 3 (`memes_gestes.py`) restent pareils.
- **Les réglages suivent** (`memes_plugins.py`) : 33 plugins copiés, déplacés, coupés puis collés avec leur objet, annulés ; mêmes valeurs dans les deux
  apps. 9 des 33 relisent leur propre état autrement qu'ils ne l'ont écrit, les mêmes des deux côtés.
- **Trouvé ainsi** : deux instruments joués ensemble sonnaient en série, 6 dB trop fort : le défaut datait de l'étape B, aucun de ses essais ne portait
  de branches d'instruments. Corrigé, et ces branches entrent dans `meme_son.py` : 199 cas, même son au bit près. La queue d'un clip suit le plus long de
  ses instruments.
- **Un défaut de l'app Swift**, laissé tel quel (elle n'est plus corrigée) : deux instruments ensemble et, à côté, un autre bloc parallèle la font
  planter. La copie qui sert aux comparaisons est corrigée, d'une condition.
- **Scénarios verts en plus**, sur Mac : `midi_release_tail`, `midi_parallel_instruments`, `group_end_latency`, `stem_plugin_state`. `--virtual-midi` est
  accepté ; les commandes qui jouent dans cette entrée restent au lot 8. `run_scenarios.py --plugins` cherche d'abord les plugins de la machine, dans un
  dossier jetable. `group_midi_proof` : ses mesures de son passent, il lui manque `debug.engine_chain` (étape E) ; `group_instrument_doors` : les refus
  sont les bons, il manque le message dit à l'écran (lot 6), les entrées et les consolidés.
- **Refusé d'ici l'étape D**, avec la raison : tout geste de chaîne sur un FX link attaché.
- **Jamais écouté.**

### Étape D : FX link, divergences, identifiants en double

- **Mêmes gestes, même projet que l'app Swift** (`memes_chaines.py`, Mac) : 19 400 gestes au hasard, dont la moitié sur des FX links (créer, attacher,
  détacher, rattacher, ajouter, déplacer, retirer, mettre en parallèle, supprimer, annuler).
- **Les réglages** : le dernier membre touché donne son état aux autres et à la définition, dans le projet comme à l'enregistrement. Un plugin qui annonce
  une valeur de lui-même n'est jamais pris pour une main, même des secondes après s'être ouvert : il faut qu'on le tienne.
- **Divergences et identifiants en double** : dits à l'ouverture, réparés seulement sur demande. L'alerte à l'écran vient au lot 6.
- **Scénarios verts sur Mac** : `fxlink_drag`, `manual_link_migration`, `undo_plugin_cache`, `fxlink_state_sync`, `fxlink_state_persistence`. Neuf :
  `fxlink_apple`, vert dans les deux apps, joué en CI avec un Audio Unit d'Apple. `fxlink` : 233 vérifications passent ; restent la consolidation (lot 7),
  ⌘R (lot 6) et les câbles (étape E). `fxlink_reopen` attend `object.render_isolated` (lot 7).
- **Dépendance nouvelle** : `miniz_oxide` (MIT), pour lire l'état compressé de certains plugins et dire quels réglages diffèrent.
- **Écarts voulus** : l'app Swift ne voit pas qu'une carte est dans un FX link quand une branche les sépare. ⌘D y pose alors les copies chez un seul
  membre, qui ne concorde plus avec les autres ; l'app Rust les pose hors du FX link, comme pour toute autre carte.
- **Un défaut de l'app Swift**, corrigé ici seulement : porter d'un coup vers un autre objet un plugin et un membre de FX link faisait disparaître le
  second. Il reste à sa place.
- **Jamais écouté.**

### Étape E : canaux, sidechain, gains, mesures, latence

- **Mêmes gestes, même projet que l'app Swift** (`memes_chaines.py`, Mac) : câbles, choix de canal, largeur d'un plugin, clé de sidechain, gains d'entrée et
  de sortie, fenêtres verrouillées, lectures de la chaîne jouée, mêlés aux gestes des étapes C et D. Le son des clés est comparé par `meme_son.py`.
- **Le chemin d'un plugin** : une entrée mono reçoit la gauche, la droite ou la somme ; une sortie mono va des deux côtés. Un câble dit combien de canaux il
  porte ; changer la largeur ne recrée pas le plugin et garde ses réglages.
- **Sidechain** : la clé est le son d'un objet ou d'un stem, alignée sur la latence. Refusée si elle ferait une boucle, avec la raison.
- **Mesures** : crête, niveau moyen et niveau perçu (BS.1770) avant et après chaque plugin. Rien ne reste d'une lecture à l'autre.
- **Scénarios verts sur Mac** : `bridge_latency`, `channel_picks`, `channel_width`, `fader_width`, `gain_stage`, `group_midi_proof`, `instrument_branches`,
  `mono_fold`, `mono_parallel`, `mono_remove`, `parking_leftovers`, `plugin_expert`, `plugin_meters`, `sidechain`, `tempo_plugins P G L V`.
- **Scénarios qui attendent un autre lot** : `cable_channels`, `crossings`, `channel_mode`, `bridge_sends` et `tempo_plugins K` (consolidation, lot 7) ; `latency_tip`, `render_smoothing`,
  `insertion_width`, `group_type` (entrées, lot 8) ; `editor_locks` (vidéo, lot 10) ; `tempo_plugins I` (étape G) et `A` (lot 10).
- **Un défaut trouvé et corrigé** : rouvrir un projet, ou passer à un onglet qui tient les mêmes plugins, pouvait garder un réglage jamais enregistré.
- **Écart voulu** : au départ de la lecture, le VU oublie ce qui s'est entendu avant.
- **Jamais écouté.**
