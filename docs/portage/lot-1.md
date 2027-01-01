# Lot 1 : le modèle, lire et écrire un projet

1er janvier 2027. **Acceptée en entier, codée** : résultat au point 8. Plan : [plan_portage_rust.md](../plan_portage_rust.md), points 7 et 8.

**Fini quand** un projet ouvert puis enregistré sans y toucher garde tout (point 3), sur macOS, Linux et Windows ; que les deux apps lisent
le fichier l'une de l'autre ; et que les scénarios du point 6 sont verts.

Ce lot lit, montre et réécrit. Il ne modifie aucun objet (lot 2), n'ouvre aucun son (lot 3), ne charge aucun plugin (lot 4).

## 1. Garder, changer, abandonner

| Règle | Sort |
|---|---|
| M-PRJ-01 (dossier, suivi d'un dossier déplacé), 02, 03, 05 à 08, 10, 11, 19 | garder ; 05 ne sert qu'au lot 2 |
| M-PRJ-04 (chemins) | garder ; la forme d'un chemin sous Windows est à écrire (L1-5) |
| M-PRJ-09 (format plus récent) | garder ; préciser ce qu'« Enregistrer sous » écrit (L1-3) |
| M-PRJ-06 (JSON lisible) | garder, et y ajouter la règle du point 3 : **rien de ce que l'app ne comprend n'est perdu** |
| M-EDI-01 à 03 | garder : ce sont les données d'un objet |
| M-EDI-04 à 30 | lot 2 |
| M-PRJ-12, 13 (fichier modifié, disque éjecté) | lot 3 : il faut des sons ouverts |
| M-PRJ-14, 15 (nettoyage, FLAC), « Enregistrer une copie » (I-PRJ-08) | lot 7 |
| M-PRJ-16 à 18, 20 (onglets, coller entre projets) | lot 2 (L1-7) |

Commandes : `project.open`, `save`, `save_as`, `new`, `get_state`, `schema`, `load_status`, `missing_files`, `rescan_missing`, `set_snap`,
`set_time_lock`, `set_grid_mode` ; `object.list`, `object.get`, `object.list_markers`, `stem.list`, `comment.list`, `marker_lane.list` ;
`debug.save_menu`. L'argument `--project` est accepté.

## 2. Selon le système

| Sujet | macOS | Linux | Windows |
|---|---|---|---|
| Suivre un dossier déplacé (M-PRJ-01) | descripteur `O_EVTONLY`, `F_GETPATH` | descripteur `O_PATH`, `/proc/self/fd` | poignée du dossier, `GetFinalPathNameByHandleW` ; elle ne doit pas empêcher de le renommer |
| À la corbeille = disparu | `.Trash`, `.Trashes` | `Trash/files` | `$Recycle.Bin` |
| Disque absent ou fichier absent | `/Volumes/<nom>` non monté | `/media`, `/run/media`, `/mnt` | lettre de lecteur absente |
| Écriture jamais à moitié faite | `rename` | `rename` | `rename` de `std`, qui remplace aussi ; échoue si un autre programme tient le fichier : annoncé (M-PRJ-19) |

## 3. Le point central : l'aller-retour (P-06)

### Ce que fait l'app Swift

Mesuré sur ce Mac le 1er janvier 2027 : projets synthétiques ouverts puis réenregistrés par l'app de la branche, comparés valeur par valeur.

| Dans le fichier | Après l'app Swift |
|---|---|
| Projet de la mesure P-16, 2 501 objets, format 60 | rien de perdu ; seule la notice change, la vue et le panneau gauche s'ajoutent |
| Champ inconnu, à chacun des 10 niveaux essayés (document, stem, objet, `kind`, enfant, plugin, courbe, point, note, marqueur) | **perdu** |
| `channelMode` d'une valeur inconnue | **perdu** |
| Entier 9007199254740993 dans les données d'une extension | devient …992 |
| Objet d'un type inconnu | tout le projet est refusé |
| Format 61 avec une cible de courbe inconnue | tout le projet est refusé, et l'app dit que le format est plus récent |
| Format 24 | refusé (M-PRJ-08) |
| `stateXML` d'un plugin absent | même contenu, réécrit avec un en-tête XML |

### La règle proposée

1. **Tout niveau du fichier garde ses champs inconnus** : document, stem, objet, plugin, envoi, courbe, point, note, marqueur, effet image…
   Ils sont réécrits à la même place, avec la même valeur.
2. **Une valeur illisible dans un champ connu est gardée aussi** (un `channelMode` d'une version future). L'app joue la valeur par défaut, et
   réécrit l'originale tant que personne ne change ce réglage.
3. **Un type inconnu ne bloque plus l'ouverture** : objet, cible de courbe ou entrée de chaîne sont gardés tels quels, sans effet (L1-2).
4. **Un nombre garde sa valeur exacte** : un `Float` reste un `Float`, un entier au-delà de 2⁵³ reste entier.
5. **L'app Rust n'invente aucun champ** tant que les deux apps se partagent le format 60.

Ce n'est pas l'octet près : l'ordre des clés, les espaces et `1` ou `1.0` ne comptent pas.

### Ce qui change quand même, comme dans l'app Swift

Liste fermée ; l'essai d'aller-retour n'accepte rien d'autre.

- Conversions d'un ancien format (25 à 59) : gain de stem et palette (57), suivi du mix des envois (57), commentaires de groupe (43), lien
  manuel (32). Les trims et sorties de FX link (25) ne servent plus que pour les fichiers des consolidés.
- Réparations : envoi vers un aux disparu, repère d'envoi en double ou orphelin, consolidé resté ouvert dans le fichier.
- Ménage à l'écriture : valeur par défaut non écrite, courbe sans point, FX link et séquence MIDI que plus rien ne cite.
- Chemins : relatifs dans le dossier du projet, absolus ailleurs. Identifiants en majuscules. `_readme` réécrit, `version` aussi (L1-3).

Un champ inconnu disparaît seulement avec ce qui le porte.

### Comment

- Chaque type du modèle a ses champs, plus un `Reste` pour ce qu'il ne comprend pas, en texte brut : 8 octets quand il n'y a rien, ce qui est le cas courant.
- Le document se lit en une passe, sans arbre JSON intermédiaire du projet entier. Gain à mesurer, pas supposé.
- Identifiants sur 16 octets, pas en texte. États de plugins partagés, jamais recopiés ni relus : le texte du fichier est rendu tel quel.

## 4. Unités

| Module Rust | Rôle | Fichiers Swift d'origine |
|---|---|---|
| `modele::document` | le document, les stems, la vue, les réglages du projet | `EditViewModel+Types` (`ProjectDocument`), `AudioLocks`, `LeftPanelLayout`, `ExportProjectPrefs` |
| `modele::objet` | objet, envois, chaînes de plugins, FX links, consolidés | `SoundObject`, `FXLink`, `ChannelPick`, `ConsolidateDefinition`, `HeldLength` |
| `modele::courbes` | courbes, fondus, marqueurs, commentaires | `Automation`, `FadeCurve`, `Marker` |
| `modele::midi` | notes, MPE, expressions, séquences, entrées | `MidiExpressions`, `MidiSequenceWindow`, `RecordInputs`, `InputChains` |
| `modele::image` | effets image : lus et gardés, rien de plus | `VideoFacet`, `VideoTimeMap` (`VideoEffect`), `VideoCurves` |
| `modele::anciens` | conversions et réparations à l'ouverture | `SessionFormatGate`, `StemFormat57`, `LegacyGainMigration`, `LegacyManualLinkMigration`, `GroupComments`, `EditViewModel+SendPurge`, `+ConsolidateGuards` |
| `modele::chemins` | relatif, absolu, dossiers du projet | `ProjectPaths`, `ConsolidateFolders` |
| `modele::notice` | le texte `_readme`, mot pour mot | `SessionSchema` |
| `objekat::projet` | ouvrir, enregistrer, suivre le dossier, fichiers absents | `EditViewModel+Project`, `+ProjectLoad`, `+ProjectFolder`, `+MissingFiles`, `ProjectFolderAnchor` |
| `systeme` | dossier suivi, corbeille, disques | — |

- `modele` ne lit aucun disque et ne connaît ni l'API ni l'écran.
- **Partage** : le document est fait de morceaux partagés (`Arc`). Modifier un objet ne recopie que le chemin jusqu'à lui ; un pas d'annulation
  garde l'ancienne racine (L1-4). À poser dès ce lot, le lot 2 s'appuie dessus.
- Dépendance nouvelle : `serde`, sans sa macro ; `serde_json` l'apportait déjà. Il vérifie le JSON ; la lecture du document est à nous.

## 5. Preuves

| Preuve | Où |
|---|---|
| **Aller-retour, partout** : un projet synthétique qui porte chaque champ du format 60, et un champ inconnu à chaque niveau ; ouvert, enregistré, comparé valeur par valeur | `cargo test`, trois systèmes |
| **Anciens formats** : un projet par palier (25, 31, 42, 56, 59), et sa conversion par l'app Swift, rangés dans `tools/fixtures/projets/` | `cargo test`, trois systèmes |
| **Les deux apps** : même projet, même `get_state`, même `object.list` ; chacune ouvre le fichier de l'autre | `tools/portage/aller_retour.py`, sur le Mac |
| **Couverture** : les clés lues par Rust = celles des `CodingKeys` Swift ; un champ oublié serait gardé comme inconnu, donc sans bruit | test, sur le source Swift |
| **Vrais projets** : copie ouverte et réenregistrée, rien de perdu ; seul un compte sort du Mac (L1-6) | sur le Mac |
| **Coût** : `mesure_app.py` sur 2 501 objets, aux plafonds du lot 0 (ouverture 0,2 s, mémoire au repos 150 Mo), moteur absent | CI, indicatif, et Mac |

Tests Swift à traduire : `test_session_format_gate`, `test_legacy_gain_migration`, `test_manual_link_migration`, `test_control_mapping_codable`,
`test_input_chains_codable`, `test_record_inputs_codable`, `test_consolidate_format26`, `test_consolidate_folders`.

## 6. Scénarios

Relevé des commandes que chaque scénario appelle. **Presque tous fabriquent leur projet avec `object.add`** : ils attendent le lot 2 ou 3.

| Scénario | Entre dans `tools/portage/scenarios.json` |
|---|---|
| `api_addresses` | déjà : macOS, Linux ; **Windows** à ce lot (L0-4) |
| `project_roundtrip`, **à écrire** : ouvre, enregistre, relit, avec les projets du point 5 | macOS, Linux, Windows |
| `save_failure` | macOS, après une retouche : il change le tempo pour salir le projet, `project.set_snap` suffit. Linux : sans le disque plein (`hdiutil`), dit « not checked ». Windows : non (droits de dossier) |

Plus tard, faute de commandes : `project_moved` (son, consolidés, onglets : lot 7), `tabs` (plugins, export : lot 7), `group_comments` et
`markers` (lot 2, sauf leurs consolidés), `manual_link_migration`, `fxlink_duplicate_ids`, `fxlink_reopen`, `send_plugins_reopen` (lots 3 et 4),
`disk_cleanup` (lot 7), `file_reopen` et `waveform_open_spill` (lot 5). Le dossier déplacé est donc couvert à ce lot par `project_roundtrip`.

## 7. Questions

| N° | Question | Proposition |
|---|---|---|
| L1-1 | Un champ inconnu suit-il la copie, la coupe, le collage d'un objet ? | Oui, comme le reste de l'objet. Risque accepté : s'il contient un identifiant, la copie le partage. |
| L1-2 | Un objet d'un type inconnu : refuser le projet, comme aujourd'hui, ou l'ouvrir ? | L'ouvrir : l'objet est montré « type inconnu », muet, gardé tel quel ; on peut le déplacer et le supprimer, rien d'autre. |
| L1-3 | Un projet plus récent, enregistré sous un autre nom : quel numéro de format ? | Le sien, pas 60 : son contenu est resté le sien. L'avertissement et l'« Enregistrer sous » forcé restent. |
| L1-4 | Document partagé par morceaux, et annulation par anciennes racines ? | Oui : 50 pas coûtent ce qui a changé, pas 50 copies. |
| L1-5 | Un chemin d'un autre système (`/Users/…` sous Windows, `D:\…` sur Mac) ? | Gardé tel quel, fichier déclaré absent, réparable par « Chercher dans le dossier ». Les chemins relatifs s'écrivent toujours avec `/`. |
| L1-6 | Puis-je essayer l'aller-retour sur des **copies** de tes vrais projets, sur ce Mac ? | Oui ; ni nom ni contenu dans le dépôt, seulement « n projets, n différences ». Dis-moi quel dossier. |
| L1-7 | Les onglets, à quel lot ? | Le 2 : coller entre projets en dépend. Le document est dès maintenant une valeur à part, pas un état global. |
| L1-8 | Identifiants de plugins en double dans un fichier ? | Ce lot les détecte et les dit, sans rien changer ; la réparation vient au lot 4. |

## 8. Résultat

1er janvier 2027, sur ce Mac.

| Preuve | Résultat |
|---|---|
| `cargo test` | 69 essais verts, dont l'aller-retour complet, un champ inconnu à chaque niveau, les formats 25, 31, 42, 56, 59 |
| Les deux apps (`aller_retour.py`) | mêmes réponses, même fichier, chacune ouvre celui de l'autre : 8 projets synthétiques, dont celui de 2 501 objets |
| Scénarios | `api_addresses`, `project_roundtrip`, `save_failure` verts ; `save_failure` retouché, vert aussi sur l'app Swift (Debug) |
| 2 501 objets | ouverture 0,02 s (plafond 0,2), 8 Mo au repos (plafond 150), 0 % de processeur ; app vide : 2 Mo |
| Exécutable | 1,3 Mo |
| Vrais projets (L1-6), sur des copies | 5 projets, formats 55, 57 et 59 : 0 différence, sauf le numéro de format ; mêmes réponses que l'app Swift |

La comparaison des deux apps laisse de côté l'état des plugins chargés, que l'app Swift leur redemande (lot 4), et l'ordre des consolidés,
qu'elle écrit au hasard.

Décisions prises en codant :

- Un consolidé resté ouvert dans le fichier le reste : le refermer demande son fichier, lot 3.
- Liaisons MIDI/OSC, scripts, extensions, écoute, accordage : gardés en texte brut dans le document, sans module à eux. Chacun aura son type avec le
  lot qui s'en sert.
- Une valeur impossible (entrée de 5 canaux, canal négatif) compte comme illisible : ignorée, mais gardée. L'app Swift la jette.
- `object.get` : `channels`, `source_*` valent `null`, `engine_channel_mode` manque, jusqu'au lot 3. `load_status` : `fx_link_divergence*` valent
  `null`, et `absent` manque sur un plugin, jusqu'au lot 4. `output_absent` de `stem.list` est toujours faux sans carte.
- Un objet de type inconnu a `kind: "unknown"`. Un plugin sans couleur a `color_index: null` ; l'app Swift en tire une au hasard.
- Une image faite par une carte source (Hydra) porte le nom de son groupe, comme dans l'app Swift sans l'extension : lot 10.
- `repair_plugin_ids: true` est refusé si le fichier a des doublons (lot 4). `project.open` avec `async` répond `loading`, mais l'ouverture est
  déjà finie.
- Un identifiant absent d'un marqueur, d'une note ou d'un commentaire n'est pas inventé à l'ouverture ; il le sera à sa première modification (lot 2).
