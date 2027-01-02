# Lot 2 : éditer et annuler

1er janvier 2027. **Acceptée en entier le 1er janvier 2027, faite le 2.** Plan : [plan_portage_rust.md](../plan_portage_rust.md), points 7 et 8.
Décidé d'avance : le **format 61** (carte de tempo) se porte en premier.

**Fini quand** les scénarios du point 6 sont verts sur macOS, Linux et Windows ; qu'une même suite de gestes donne le même projet dans les
deux apps ; et que mille gestes au hasard, tous annulés, rendent le projet de départ.

Toujours sans écran, sans son et sans plugin chargé. Un plugin du fichier se copie et se déplace avec son objet, sans être ouvert.

## 1. Garder, changer, abandonner

| Règles | Sort |
|---|---|
| M-TMP-01 à 17, 19 à 21 | **nouveau**, repris de `main` (L2-1) ; ce que reçoivent les plugins, l'image et Melodyne : lots 3, 4, 10 |
| M-EDI-04 à 29 | garder ; 23 : sans ARA, lot 10 |
| M-GRP-01 à 15, 27, 28 | garder |
| M-GRP-16 à 26, M-TMP-18 (consolidés) | un consolidé fermé s'édite comme un objet ; l'ouvrir, le faire ou le défaire : lot 7 |
| M-CRB-01 à 20 | garder ; 07, 08 (valeurs d'un plugin) : lot 4 ; 12, écriture en direct : lot 9 |
| M-PRJ-16 à 18, 20 (onglets, coller entre projets) | garder |
| M-MID-02 (les notes suivent le tempo) | garder ; éditer les notes : lot 8 |
| M-EDI-30 (réglage dans la fenêtre d'un plugin) | lot 4 |
| E-PRJ-09, E-MID-14, E-MID-15 (spec de `main`, pas codés) | pas dans ce lot |

Aucune règle abandonnée. Rien ne dépend du système, sauf les dossiers des sons importés, réglés au lot 1.

Commandes : `object.*`, `group.*`, `crossfade.*`, `timesel.*`, `caret.*`, `clipboard.*`, `selection.*`, `marker.*`, `marker_lane.*`, `comment.*`,
`automation.*`, `stem.*`, `aux.*`, `send.*`, `tab.*`, `edit.undo`, `edit.redo`, le tempo de `project.*`, et les gestes `debug.*` qu'appellent les
scénarios. Sauf : `object.render_isolated`, `stem.latency` et `set_latency` (lot 3), `object.replace_source` et `import_folder` (lot 3).

## 2. Étapes, chacune poussée et verte

| Étape | Contenu |
|---|---|
| A | Format 61 : lire, écrire, `tempo_map`, `set_tempo_map`, tempo d'un groupe |
| B | `object.add`, sélection, annulation, réglages d'un objet |
| C | Déplacer, rogner, couper, chevauchements, crossfades, aimant |
| D | Groupes, boucle, infini, vitesse |
| E | Zones de temps, insérer, refermer, dupliquer, réunir |
| F | Copier, coller, onglets |
| G | Courbes, marqueurs, commentaires, stems, aux, envois |

Ce qui glisse d'une étape à l'autre :

- **A et C → E** : la boucle de lecture et la zone de temps suivent le tempo (M-AUD-05).
- **C → E** : `object.split_at_caret` et `debug.move_snap` lisent le curseur. L'aimant est écrit et testé ; `caret_move_snap` attend donc E.
- **C → plus tard** : ce qu'une coupe fait des correspondances MIDI et OSC, et du solo. `mapping_on_cut` est vérifié, sans effet.
- **A → B à F** : `time_signature`, `tempo_map` et `group_tempo` créent des objets ; leur part de l'étape A est dans `memes_gestes.py`.

## 3. Le point central : un geste, un document

- Chaque geste est une fonction pure : un document et des paramètres donnent un nouveau document, ou un refus avec sa raison. Ni API, ni écran,
  ni moteur dedans. L'interface du lot 5 et le moteur du lot 3 s'y branchent tels quels.
- **Annuler** : garder l'ancienne racine (`Arc`, posé au lot 1). Un pas ne coûte que ce qui a changé. Un geste qui ne change rien se voit à
  la comparaison, et ne crée pas de pas (M-EDI-26).
- **Un glisser continu** part toujours du document du début du geste : pas d'erreur qui s'accumule, et un seul pas.
- **Ligne affichée et ligne du modèle** sont deux types différents : les confondre, le bug le plus fréquent de l'app Swift, ne compile plus.
- **Qui doit être rafraîchi** : la comparaison de deux documents le dit. C'est ce que liront le moteur et l'écran.

## 4. Unités

| Module Rust | Rôle | Fichiers Swift d'origine |
|---|---|---|
| `modele::tempo` | carte, temps ↔ noires, mesures, passages | `TempoMap` (`main`) |
| `edition` (nouvelle crate) | tous les gestes | ci-dessous |
| `edition::tempo` | ce qui suit la carte | `EditViewModel+Tempo`, `+GroupTempo` (`main`) |
| `edition::historique` | 50 pas, refaire, geste en cours | `+UndoRedo` |
| `edition::place` | zéro, chevauchement, lignes, aimant | `+Overlaps`, `+MoveDrop`, et les unités pures des tests du point 5 |
| `edition::coupe` | couper, rogner, réunir, crossfades | `+Cut`, `+GroupHeal`, `+Crossfade`, `+CrossfadeFrame` |
| `edition::temps` | zones, insérer, refermer, dupliquer | `+Ripple`, `+InsertTime` |
| `edition::groupes` | groupes, boucle, infini, vitesse | `+Groups`, `SpeedWarp` |
| `edition::copie` | presse-papiers, entre projets, identifiants neufs | `+Clipboard`, `CrossProjectImport` |
| `edition::courbes`, `reperes`, `bus` | automations ; marqueurs et commentaires ; stems, aux, envois | `+Automation`, `+Markers`, `+Stems`, `+Aux`, `BridgeScope` |
| `systeme::son` | durée, fréquence et canaux d'un fichier son, lus dans son en-tête | — (AVFoundation) |
| `objekat` | onglets, commandes | `Workspace`, `CommandAPI` |

## 5. Preuves

| Preuve | Où |
|---|---|
| **Les deux apps, mêmes gestes** : une suite de commandes jouée des deux côtés, projets comparés après chacune | `tools/portage/memes_gestes.py`, sur le Mac |
| **Tout annuler, tout refaire** : gestes au hasard, graine fixe, le projet revient au départ puis à l'arrivée | `cargo test`, trois systèmes |
| **Toujours vrai** après chaque geste : pas de chevauchement hors crossfade, aucun morceau sous 1 µs, identifiants uniques, envois et clés valides | même essai |
| **Coût** : 2 501 objets, un geste sur un objet sous 1 ms, un pas d'annulation sous 100 Ko, 50 pas sous 20 Mo (L2-6) | CI, indicatif, et Mac |

Tests Swift à traduire : `tempo_map` (`main`), `caret_snap`, `comment_carve`, `comment_overlap`, `crossfade_grab`, `crossfade_pairs`, `cut_selection`,
`drag_rise_limit`, `group_comments`, `insert_time`, `lane_compaction`, `lane_insertion`, `loop_retrim`, `object_move_snap`, `selection_move_snap`,
`speed_warp`, `vertical_lane_snap`, `zero_floor`, `automation_curve_shape`, `automation_transform`, `bridge_scope`, `send_chain`, `send_position`,
`cross_project_import`, `plugin_id_uniqueness`, `stem_reorder`, `tab_reorder`.

## 6. Scénarios

Relevé des commandes que chacun appelle ; un scénario qui cache un autre besoin sera dit dans le résultat.

| Scénarios | Sort |
|---|---|
| `automation_clipboard`, `caret_move_snap`, `comment_as_object`, `crossfade_grab`, `duplicate_time`, `duplicate_time_infinite`, `escape`, `group_heal`, `group_move_snap`, `infinite_menu_shift`, `move_snap_start_priority`, `object_add_group`, `rename_many`, `select_xfade_comments`, `selection_send_scope`, `speed_drag`, `time_join_aux`, `time_lock` | verts, trois systèmes |
| `zone_slivers` | vert, sans sa lecture du moteur (`debug.engine_layout`, lot 3), dite « not checked » |
| `audit_tempo_marks`, `object_loop_tempo`, `selection_snap` | verts : `midi.create_clip` et `midi.add_note` avancés à ce lot |
| `time_signature`, `tempo_map`, `group_tempo` de `main` | verts, moins ce qui demande le son ou l'écran |
| `markers`, `group_comments`, `empty_undo`, `tabs` | plus tard : transport (3), plugins (4), consolidés (7) ; leur part d'édition est couverte par `memes_gestes.py` |
| `reveal` | lot 5 : il regarde la vue |

## 7. Questions

| N° | Question | Proposition |
|---|---|---|
| L2-1 | P-02 dit de rattraper `main` à la fin. Que prendre pour le format 61 ? | Seulement le tempo : ses règles, ses trois scénarios et sa notice, copiés de `main`. Aucun code Swift n'entre dans la branche. Le reste attend le lot 11. |
| L2-2 | À quelle app Swift se comparer ? | À celle de `main`, compilée à part : celle de la branche en est restée au format 60. |
| L2-3 | `main` peut encore changer de format pendant le portage. | Je te le signale, et on le porte au début du lot suivant, comme ici. |
| L2-4 | `object.add` demande la durée du fichier, mais le lot 2 n'ouvre aucun son. | Lire l'en-tête des WAV, AIFF et FLAC. Les autres formats sont refusés avec la raison jusqu'au lot 3. |
| L2-5 | Une courbe ou un envoi vers un plugin : sans le plugin, son nom et ses unités manquent. | Éditer les points de 0 à 1 ; le nom et l'unité valent `null` jusqu'au lot 4. |
| L2-6 | Plafonds du coût ? | Ceux du point 5, posés avant toute mesure : à corriger si la première les contredit. |
| L2-7 | Si l'app Swift enfreint la spec ? | La spec gagne dans l'app Rust. L'écart est noté dans la fiche, et je te le signale pour `main`. |

## 8. Résultats

| Étape | Preuve, sur le Mac, contre l'app Swift de `main` |
|---|---|
| A | `memes_gestes.py` : 22 suites, 320 gestes de tempo, pareil après chacun. `aller_retour.py` : pareil sur les sept projets d'essai. |
| B | `memes_gestes.py` : 16 suites et 416 gestes de plus (poser, sélectionner, régler, enlever, dont 240 au hasard), pareil après chacun. |
| C | `memes_gestes.py` : 84 suites et 1907 gestes de plus (déplacer, rogner, couper, recouvrir, croiser, dont 1462 au hasard), pareil. Mille gestes au hasard en `cargo test` : toujours vrai après chacun, tout annulé, tout refait. `crossfade_grab` vert. |
| D | `memes_gestes.py` : 53 suites et 1567 gestes de plus (grouper, dissoudre, entrer, sortir, boucler, infini, vitesse, clip MIDI, dont 1151 au hasard), pareil hors écarts ci-dessous. Les mille gestes au hasard en font autant. `object_add_group` et `object_loop_tempo` verts. |
| E, première moitié (zones, curseur, boucle, insérer, refermer, dupliquer) | `memes_gestes.py` : 96 suites et 3048 gestes de plus, dont 2060 au hasard, pareil hors écarts ci-dessous. Les gestes de zone entrent dans les mille gestes au hasard. `test_insert_time` et `test_comment_carve` traduits. `duplicate_time` vert. |
| E, réunir et éclater | `memes_gestes.py` : 58 suites et 1550 gestes de plus, dont 1155 au hasard, pareil. Réunir et éclater entrent dans les mille gestes au hasard. Parties « réunir » de `test_midi_content_window`, `test_midi_expressions` et `test_group_comments` traduites. |
| E, le lâcher d'un glisser (`debug.move_drop`, `move_infinite_block`, `move_snap`, `trim_drop`, `snap_time`) | `memes_gestes.py` : 84 suites et 4114 commandes de plus, dont 3465 au hasard, pareil hors écarts ci-dessous. Le lâcher entre dans les mille gestes au hasard. `test_lane_insertion`, `test_nested_drop_target` et la part « déplacer » de `test_zero_floor` traduits. `time_lock`, `time_signature`, `group_move_snap` et `caret_move_snap` verts. |
| F (copier, couper, coller, onglets) | `memes_gestes.py` : 168 suites et 6821 commandes de plus, dont 4854 au hasard, pareil hors écarts ci-dessous ; essayé aussi sur 1300 suites de collages au hasard. Copier et coller entrent dans les mille gestes au hasard. `test_cross_project_import` traduit, sauf ce qui regarde les fichiers des consolidés (lot 7). `PART=1/4` joue une part des suites, pour en lancer plusieurs à la fois. |
| G, marqueurs et commentaires | `memes_gestes.py` : 67 suites et 4983 commandes de plus, dont 4574 au hasard, pareil hors écarts ci-dessous ; essayé aussi sur 400 suites au hasard. Poser un marqueur, écrire, déplacer et rogner un commentaire entrent dans les mille gestes au hasard. `comment_as_object` et `selection_snap` verts. |
| G, stems, aux et envois | `memes_gestes.py` : 104 suites et 4897 commandes de plus, dont 3246 au hasard, pareil hors écarts ci-dessous ; essayé aussi sur 200 suites au hasard. Portée, boucles et rangs : toute la table `bridge_scope_cases.json`. Stems, aux et envois entrent dans les mille gestes au hasard : aucun envoi impossible après un geste. `test_send_position` et `test_send_chain` traduits, sauf leur part de lecture de fichier (lot 1). `time_join_aux` et `selection_send_scope` verts. |
| G, courbes, et copier, couper, coller comme au clavier | `memes_gestes.py` : 73 suites et 5096 commandes de plus, dont 4593 au hasard, pareil hors écarts ci-dessous ; essayé aussi sur 250 suites au hasard. Les courbes entrent dans les mille gestes au hasard. `test_automation_curve_shape`, `test_automation_transform`, `test_automation_rows_in_zone` et les cas 7 à 11 de `test_speed_warp` traduits, moins le cran d'un glisser, le ⇧ et le dessin du cadre (lot 5) et ce que reçoit le moteur (lot 3). `automation_clipboard`, `audit_tempo_marks`, `duplicate_time_infinite`, `speed_drag` et `zone_slivers` verts ; `tempo_map` (M G C P T R) et `group_tempo` (N C T) aussi, sur le Mac. |

Écart voulu : l'app Swift arrondit à 5 décimales les temps des expressions MIDI en écrivant ; l'app Rust garde le nombre exact (M-PRJ-28).

Écarts de l'étape B :

- **FLAC** : l'app Swift compte le dernier bloc entier, même à moitié plein ; un son de 1,5 s y mesure 1,567 s. L'app Rust lit la vraie durée.
- **Sélection** : un objet disparu (annuler sa pose) n'est plus sélectionné ; l'app Swift garde son identifiant.
- **Fondu droit** : changer la courbure d'un fondu droit ne change rien, donc ne fait pas de pas d'annulation (l'app Swift en fait un).
- `object.add` refuse ce qui n'est ni WAV, ni AIFF, ni FLAC (L2-4) .

Écarts de l'étape C :

- **Un objet posé en travers d'un crossfade** : l'app Swift peut y laisser deux objets superposés, ou un fondu orphelin. L'app Rust refait ou
  referme le crossfade, et règle ce qui se recouvre encore (M-EDI-09, M-CRB-16). **À corriger dans `main`.**
- **Taille du fichier** : la copie d'un son garde `fileSize` ; l'app Swift l'oublie.
- **Ne garder qu'un côté d'un groupe ouvert** : il reste ouvert ; l'app Swift le replie.
- **Calculs** : pareils à 1e-12 près, le dernier chiffre pouvant changer.

`object.move` ne règle pas ce qu'il recouvre : c'est la règle de l'API, dans les deux apps. Un seul groupe ouvert par ligne : la règle existait
dans le code, elle est maintenant dans la spec (I-GRP-04).

Écarts de l'étape D :

- **Grouper un seul côté d'un crossfade** : l'app Swift laisse un fondu orphelin sur l'autre ; l'app Rust le referme (M-CRB-16).
  **À corriger dans `main`.**
- **Sortir d'un groupe sur la ligne d'un infini** : refusé (M-GRP-14) ; l'app Swift l'y pose. **À corriger dans `main`.**
- **`midi.create_clip` sur une place prise** : il gagne, comme tout ce qu'on pose (M-EDI-09) ; l'app Swift laisse les deux superposés.
  **À corriger dans `main`.**
- **Réponses fausses de l'API Swift**, le projet étant juste : `group.create` dans un groupe fermé dit « no group created », `group.disband`
  compte mal un groupe imbriqué, `midi.add_note` rend une autre note quand la prise était partagée.

Écarts de l'étape E :

- **Fondu plus long que l'objet** : ce qui reste d'un objet recouvert peut en garder un dans l'app Swift ; l'app Rust le raccourcit (M-CRB-14).
  **À corriger dans `main`.**
- **« Copier les plugins » en dupliquant du temps** : si la zone finit dans l'objet, l'app Swift laisse la copie liée à l'original ; l'app
  Rust la rend indépendante (M-EDI-24). **À corriger dans `main`.**
- **Dupliquer un groupe ouvert et un objet plus bas** : l'app Swift pose la copie du second sur une autre ligne. **À corriger dans `main`.**
- **Une zone glissée là où elle ne peut pas aller** : rien ne change ; l'app Swift laisse les coupes faites aux bornes. **À corriger dans `main`.**
- **Temps verrouillé** : la zone reste avec son contenu ; l'app Swift la déplace seule.
- **Ordre** : l'app Swift pose ce qu'une zone emporte dans un ordre tiré au hasard, et le résultat en dépend quand ça se recouvre. L'app Rust
  suit l'ordre de l'écran.
- **Réponse fausse de l'API Swift** : `timesel.duplicate_time` sur un objet caché dans un groupe fermé rend l'original comme si c'était la copie.
- **Insérer un blanc** : l'app Swift n'amène pas la tête de lecture au curseur.
- **Grouper une zone d'un groupe ouvert** : ce qui reste du groupe demeure ouvert ; l'app Swift le replie.
- **Réunir deux plugins** dont les gains, la compensation ou le mono diffèrent : ils ne sont pas les mêmes, donc rien n'est collé. L'app Swift
  ne les compare pas et perd ceux de droite. **À corriger dans `main`.**
- **Réunir un clip MPE qui suit la référence et un clip qui ne la suit pas** : refusé jusqu'au lot 5 quand le projet a une référence, le temps
  d'avoir le calcul des accords.
- **Réunir une courbe de plugin qui n'existe qu'à droite** : à gauche, elle tient le réglage écrit dans le projet, sinon sa première valeur.
  L'app Swift demande au plugin ; l'app Rust n'en a pas encore.
- **Crossfade ouvert au plus large** : il reste un crossfade au geste suivant ; un arrondi pouvait le défaire.
- **Un commentaire porté avec des objets** ne disparaît jamais. L'app Swift le perd si son groupe est recouvert au même moment.
  **À corriger dans `main`.**
- **Une copie en glissant** : les envois entre objets copiés ensemble visent les copies (M-EDI-25) ; l'app Swift garde l'original pour cible.
  **À corriger dans `main`.**
- **Un bord droit qui ne bouge pas** ne fait pas de pas d'annulation ; l'app Swift en fait un, vide. **À corriger dans `main`.**
- **Insérer une ligne** ne replie aucun groupe ; l'app Swift peut en replier un au passage.
- **Un infini dans un groupe** ne recouvre pas ses voisins ; dans l'app Swift, si.
- **Annuler** rend sélectionné l'objet qu'un autre avait recouvert, s'il l'était ; l'app Swift l'oublie.
- **Temps verrouillé** : `debug.move_drop` laisse les commentaires à leur heure, comme la main (I-TIM-25) ; celui de l'app Swift les avance.
- **Un son recouvert en son milieu, dont un côté est trop court pour rester** : le bord gardé est sans fondu, comme à une coupe (M-CRB-14). Les
  deux apps le font ; l'app Rust gardait l'ancien fondu.

Écarts de l'étape F. Dans l'app Swift, **à corriger dans `main`** :

- **Coller ailleurs, puis annuler** : des **commentaires collés seuls** n'ont pas leur pas ; annuler défait aussi le geste d'avant.
- **Un collage refusé** pose un pas d'annulation vide.
- **Coller après avoir annulé** : si le FX link du presse-papiers a disparu du projet, la copie nomme un bac absent. L'app Rust le remet, comme
  une définition de consolidé ou une séquence MIDI disparue.
- **Changer d'onglet après une coupe, puis annuler** : l'objet revient sans son côté Image, sa fenêtre d'éditeur ou sa séquence MIDI (I-PRJ-02).
- **Changer d'onglet** lâche les commentaires sélectionnés ; les objets, non (I-PRJ-02).
- **Coller plus bas que le clic, dans un groupe dont un enfant montre ses courbes** : la copie tombe deux lignes trop bas.
- **Un envoi collé avec son aux** vise la copie (M-EDI-25) ; quelques cas gardent l'original pour cible.
- **Copier des objets disparus** mais restés sélectionnés vide le presse-papiers.
- **Couper une zone** lâche les commentaires sélectionnés ailleurs, si un objet sélectionné part avec elle.
- **Par l'API** : le point d'insertion arrive en retard ; `project.open` vide le presse-papiers, l'interface le garde (l'app Rust aussi) ; un
  projet jamais enregistré rend ses chemins sans leur « / ».

Un clip MIDI coupé par une zone, dans un groupe, arrive fermé dans un autre projet ; l'app Swift l'y ouvre. Corrigé au passage dans l'app Rust :
une zone qui coupe le début d'une prise en boucle relisait la séquence au lieu de garder ce que le clip montrait.

Écarts de l'étape G, marqueurs et commentaires :

- **Un marqueur posé dans une bande vide** : sa ligne naît du même geste, donc d'un seul pas (M-EDI-26) ; l'app Swift en fait deux.
  **À corriger dans `main`.**
- **Un réglage remis à la même valeur** (temps, nom, couleur) ne fait pas de pas ; l'app Swift en fait un.
- **Refaire** rend sélectionnée une marque revenue avec lui, comme un objet ; l'app Swift l'oublie.
- **Une région décochée à l'export, puis supprimée**, le reste si on annule ; l'app Swift l'oublie en écrivant le fichier.

Écarts de l'étape G, stems, aux et envois :

- **Un aux créé sur une place prise** : il gagne, comme tout ce qu'on pose (M-EDI-09) ; l'app Swift laisse les deux superposés.
  **À corriger dans `main`.**
- **Baisser un envoi déjà au plus bas** ne fait pas de pas (M-EDI-26) ; l'app Swift en fait un, vide. **À corriger dans `main`.**
- **Coller un envoi** sur un objet qui se souvient de sa courbe : l'app Swift note ce souvenir deux fois.

Écarts de l'étape G, courbes :

- **Un geste qui ne change rien** (point reposé, molette au bout, passage vide collé sur du vide) ne fait pas de pas (M-EDI-26) ; l'app Swift en
  fait un, vide. **À corriger dans `main`.**
- **Un passage plat** ne se courbe pas à la molette (I-CRB-04) ; celle de l'app Swift le courbe. **À corriger dans `main`.**
- **Une courbe de vitesse hors d'un clip audio** est refusée (M-CRB-12) ; l'API Swift la pose. **À corriger dans `main`.**
- **Un crossfade** suit quand la courbe de vitesse change la durée d'un des deux objets (M-CRB-19). **À corriger dans `main`.**
- **Points pris par une zone** : ils se lisent dans la zone, qui reste juste après un geste ; l'app Swift les lâche et garde la zone.

Trouvés par les mille gestes, sur quatre-vingts autres tirages, et présents dans les deux apps. Corrigés dans l'app Rust, **à corriger dans `main`** :

- **Un objet posé, ou une coupe, en plein crossfade** laissait deux morceaux l'un sur l'autre. L'objet de droite gagne, comme partout (M-EDI-09).
- **Un commentaire écrit tout entier avant zéro** naissait avec une durée négative : refusé, comme un commentaire vide.
- **Un groupe percé au bord d'un enfant** gardait un morceau d'une fraction de microseconde (M-EDI-10), ou un fondu plus long que lui (M-CRB-14).

Corrigé le 2 janvier dans l'app Rust seulement (l'app Swift garde ces défauts jusqu'à son remplacement, décision de l'utilisateur) ; 590 tirages de
mille gestes ne laissent plus rien l'un sur l'autre, et `cargo test` rejoue les huit tirages qui ont servi :

- **Insérer, refermer ou dupliquer du temps** là où le tempo varie : un aux ou un groupe garde ses mesures, donc s'allonge. Il s'arrête au suivant.
- **Refermer des lignes d'un groupe ouvert** : ramené sur son voisin, le groupe gagne.
- **Glisser une zone ou un bord** dans un crossfade, ou porter un bloc hors d'un : le crossfade se referme, celui de droite gagne.
- **Éclater un côté d'un crossfade** : il se referme (M-CRB-16).
- **Un clip MIDI, un aux ou un groupe** posé là où le tempo est plus rapide ne garde pas un fondu plus long que lui (M-CRB-14).
- **Un commentaire porté** hors d'un groupe coupé par le même geste n'existe plus deux fois.

`selection_send_scope` était plus vieux que deux règles, et rouge aussi sur l'app Swift : il évite maintenant la ligne d'un infini, et dit le
stem d'un groupe fait d'objets de plusieurs stems.

À trancher plus tard : au-delà de **512 lignes**, les deux apps posent tout sur la même.

À trancher plus tard : M-CRB-20 dit que chaque objet garde **50 ms** à lui hors d'un crossfade ; les deux apps en gardent 10, comme pour un
reste recouvert (M-EDI-10).

À trancher plus tard : un infini qui **entre dans un groupe** le reste, dans les deux apps, alors que M-GRP-12 le réserve au premier niveau.

Repoussés avec ce qu'ils regardent : `debug.tempo_drag` (bande de tempo), `test_drag_rise_limit`, `test_vertical_lane_snap` et les largeurs en pixels
de `test_lane_insertion` au lot 5 ; `debug.file_drop` au lot 3, donc `move_snap_start_priority`. `tempo_map` (S), `group_tempo` (B, K, S) et
`zone_slivers` attendent encore ce qu'ils lisent du moteur, d'un export, des consolidés ou de la bande de tempo.

Repoussés au lot 5, avec les menus : `selection.context_action`, `context_click`, `click`, donc les scénarios `group_heal` et
`infinite_menu_shift`, qui demandent le menu, et `select_xfade_comments`, qui clique. `escape` demande le solo (lot 3) et `rename_many` le
raccourci (lot 5). `edit.copy`, `edit.cut` et `edit.paste` ignorent encore les plugins (lot 4) et les notes (lot 5).

Repoussés depuis l'étape F : `cross_paste` demande les plugins, `cross_paste_group_offset` la lecture et un export, `tab_work` les consolidés. Un
consolidé collé ailleurs attend le lot 7 pour savoir où sont ses fichiers ; un clip MPE qui suit la référence, le lot 5 (refusé d'ici là). Un
dossier déplacé entre la copie et le collage n'est pas suivi par le presse-papiers.

Repoussés depuis les envois : `stem.set_latency`, `stem.latency`, `stem.level` et la paire absente d'une carte au lot 3 ; `send_clipboard`, `send_follow`
et `aux_to_aux` aux lots 3 et 4 (plugins, export) ; `test_stem_reorder` (pixels) au lot 5.

Coût, API comprise, 2 501 objets (L2-6) :

| Geste sur un objet | Temps | 50 pas d'annulation |
|---|---|---|
| Gain | 0,06 ms | 0,6 Mo |
| Poser | 0,15 ms | 0,7 Mo |
| Enlever | 0,18 ms | trop peu pour se voir |
| Déplacer | 0,09 ms | 0,8 Mo |
| Rogner | 0,08 ms | 0,1 Mo |
| Couper | 0,11 ms | 0,3 Mo |
| Poser sur un autre | 0,19 ms | 0,8 Mo |
| Grouper | 0,17 ms | 0,9 Mo |
| Dissoudre | 0,16 ms | trop peu pour se voir |
| Entrer, sortir | 0,25 et 0,30 ms | 0,3 Mo au plus |
| Boucler | 0,06 ms | trop peu pour se voir |
| Vitesse | 0,10 ms | 0,3 Mo |
| Rendre infini, tout en haut | 0,30 ms | 38 Mo |
| Annuler | 0,06 ms au plus ; une zone, 0,08 ms | |
| Réunir | 0,5 ms | 0,7 Mo |
| Éclater | 0,33 ms | 0,4 Mo |
| Marqueur, commentaire : poser, déplacer | 0,07 ms au plus ; aimanté, 0,11 ms | 2,1 Mo au plus |
| Stem : ranger un objet, renommer, ajouter | 0,25, 0,23 et 0,36 ms | 0,8 Mo au plus |
| Aux créé | 0,29 ms | trop peu pour se voir |
| Envoi : créer, niveau, place | 0,46, 0,45 et 0,28 ms | trop peu pour se voir |
| Envoi : niveau de 200 objets à la fois | 3,4 ms | 11,6 Mo |
| Déplacer, annuler, quand 200 envois sont posés | 0,28 et 0,42 ms | |
| Courbe : poser 40 points, tenir un point, celui d'une vitesse, molette | 0,25, 0,18, 0,13 et 0,19 ms | 0,5 Mo au plus |
| Lire les rangées de 200 objets ouverts | 1,4 ms | |
| Copier un objet | 0,10 ms | |
| Coller, couper un objet | 0,22 et 0,39 ms | 0,9 Mo au plus |
| Tout copier, tout coller (1 043 objets en haut) | 7 et 85 ms ; 47 ms ailleurs | |
| Changer d'onglet | 0,13 ms | |
| Lâcher : ailleurs dans le temps, sur une autre ligne, en copie | 0,20 à 0,37 ms | 1,0 Mo au plus |
| Insérer une ligne tout en haut | 0,57 ms | 41 Mo (tout descend) |
| Zone d'une ligne : effacer, répéter, glisser | 0,6 à 1,3 ms | 1,5 Mo au plus |
| Zone d'une ligne : refermer, insérer, dupliquer | 1,6 à 2,2 ms | 1,2 Mo au plus |
| Zone de toutes les lignes | 8 à 30 ms | 60 Mo au plus (refermer : tout se déplace) |

Changer le tempo déplace tout : 0,75 ms et 2 Mo par pas pour 1 043 objets, soit 104 Mo pour 50 pas. Un infini neuf aussi, quand
toutes les lignes sont sous la sienne. Le plafond de 20 Mo vise les gestes sur un objet.

`main` prépare un **format 62** (pas encore commité le 2027-01-01). Le lot 2 reste au 61 ; le 62 se porte au début du lot 3 (L2-3).
