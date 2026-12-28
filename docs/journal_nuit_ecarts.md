# Journal de la nuit : les écarts

## À lire d'abord

Tout est sur ton Mac, rien n'est publié ni ajouté à `main`. **Rien n'a été vu à l'écran ni écouté** : le son n'a été que comparé, sur des fichiers exportés, avec Tracktion et avec Rust.

**Fait** : tous les écarts sauf deux.
- Les 13 « délicats » sont réunis dans la branche **`feat/ecarts-tout`**. Chacun reste aussi seul sur sa branche `delicat/<numéro>`.
- On consolide une vidéo ; elle s'exporte dans la file. On débranche et rebranche un disque sans rien perdre. On change d'onglet pendant un travail.
- Couper en lecture ne s'entend plus. Un groupe en boucle se coupe sans décalage. Boucle, inversion et courbe de vitesse vont ensemble.
- Les envois suivent volume, pan et groupes. ⌘Z marche dans un consolidé ouvert et dans la fenêtre d'un plugin.
- Cadenas des réglages audio, calage des prises, extensions qui restent ouvertes.

**Pas fait**
- E-MIX-07, deux groupes qui s'envoient l'un à l'autre : Tracktion ne sait pas le jouer.
- E-MIX-04 : corrigé à part, sur une branche locale ; il manque un patch du moteur publié.

**Tests** : tout ce qui se lance sans fenêtre et sans vraie carte est passé avec les deux moteurs ; les échecs qui restent existaient déjà avant les délicats, sauf deux ou trois passagers qu'on n'a pas su reproduire. Détail tout en bas.

**À confirmer** (d'abord ce qui change le son)
- Les réverbes d'anciens projets changent de niveau : les envois suivent maintenant volume, pan et groupes. Leurs plugins passent avant le volume.
- Un projet avec une courbe de vitesse bouge de quelques millisecondes. Un son lu depuis son milieu change sur ses 25 premiers échantillons.
- Inverser un clip en boucle retourne chaque tour à sa place.
- Dissoudre un morceau de groupe en boucle donne le motif au premier tour entier, donc un peu après son bord.
- Ouvrir un consolidé compte pour un pas de ⌘Z. Une fois refermé, un seul ⌘Z annule tout ce qu'on y a fait.
- Tourner un bouton dans un plugin est un pas ; un contrôleur ou une automation, non. Ouvrir ou fermer un cadenas ne s'annule pas.
- Une vidéo consolidée fait deux fichiers, un son et une image. Les anciennes gardent leur son seul, tant qu'on ne les rouvre pas.
- Un travail fini pendant qu'on est dans un autre onglet se pose au retour. Ouvrir un projet relance ses panneaux d'extension.
- Une prise est calée sur le son du projet entendu en jouant.

**À essayer**, sur une copie de projet : `feat/ecarts-tout`. Si quelque chose gêne : `feat/ecarts`, sans les délicats.

**À écouter et regarder d'abord**
1. Un ancien projet avec des réverbes, puis un avec une courbe de vitesse.
2. Couper pendant la lecture, dans un clip, un groupe, un groupe en boucle.
3. Ouvrir un consolidé, tourner un bouton de plugin, ⌘Z plusieurs fois, fermer, ⌘Z.
4. Une vidéo consolidée, puis exportée. Un disque débranché.
5. Une prise avec ta vraie carte : jamais essayée.

**Vu, pas corrigé** (travail perdu ou son changé)
- Un geste fait dans un consolidé pendant qu'il se ferme est accepté, puis perdu sans rien dire.
- Un son sorti d'un consolidé et posé sur un autre exemplaire le coupe ; posé sur l'objet ouvert, il l'efface.
- Une ancienne version d'Objekat perd les données des extensions en enregistrant.
- À l'arrêt, certains VST3 (Pro-Q 4) perdent un réglage venu d'un contrôleur ; un plugin isolé (Rust) le perd aussi depuis sa fenêtre.
- Avec deux consolidés ouverts l'un dans l'autre, ou un exemplaire inversé ou à une autre vitesse, le son ouvert n'est pas celui une fois fermé.
- Boucles : petit trou au départ de la lecture (Rust), attaque adoucie de moins de 1 ms à la coupe d'un groupe en boucle (Tracktion), dérive d'un échantillon environ par tour sous une courbe de vitesse.
- Enregistrement avec Rust : si l'app se fige un instant au départ, la prise perd environ 0,3 s.
- Avec un tampon de 64, la lecture saute parfois un tout petit morceau, déjà avant. Vu sur la carte simulée seulement : à écouter avec la tienne.
- Quitter l'app pendant un rendu ou un import reste possible.

---

## Référence : déjà rouge avant de commencer

Mesuré sur `feat/systeme-design` + `main`, avant tout changement (Tracktion / Rust ; « délai » = plus de 170 s).

- **Les deux moteurs** : api_addresses, breath_eval, consolidate, export_background, fx_tool, group_comments, group_heal, insert_time, mix_batch, mono_remove, nested_group_waveform, plugin_expert, rust_engine, rust_loop_rec, video_export, volume_eject, waveform_open_spill, zone_menu, computer_keyboard, input_device, midi_record, virtual_audio.
- **Un seul** : export_regions (Rust), input_monitor (Tracktion).
- **Délai** : ara_engines, bridge_sends, diag_log, fxlink_state_persistence, group_midi_proof, midi_mute, resample_quality, selection_send_scope, record ; sous Tracktion seulement : ara, cable_channels, fxlink_duplicate_ids, mapping_render_inert, record_loop_proof.
- **Tests Swift** : 40 ne se compilaient plus ou vérifiaient d'anciennes règles. Réparés au lot 8.

## Fait, lot par lot

Chaque son a été comparé sur un fichier exporté, sous les deux moteurs. Rien n'a été regardé ni écouté.

### 1. Perte de travail
- **E-APP-02** Une question devient un paramètre ; sans réponse la commande refuse. (E-APP-03 et 04 étaient déjà dans `main`.)
- **E-PRJ-01, 02** Projets d'avant le format 25 refusés, projet plus récent jamais écrasé.
- **E-PRJ-07** Coller entre onglets dit combien d'envois sont retirés.
- **E-PRJ-08** Annuler l'ouverture dans un nouvel onglet ferme cet onglet.
- **E-PLG-01** Un plugin absent garde sa place, ses réglages, ses courbes.
- **E-GRP-01, 02, 10** Matière avant zéro gardée ; dé-consolider ou abandonner demande avant. Fenêtres pas vues.
- **E-MID-03** Un refus d'enregistrer dit pourquoi ; disque plein : prise gardée. Le vrai disque plein n'a pas été provoqué.
- **E-AUD-05** Carte, fréquence, bloc verrouillés pendant une prise. Grisés pas vus.

### 2. Exports
- **E-EXP-01, 02** Le fichier ignore le solo et sort en pleine qualité. **E-EXP-03** Un son introuvable est dit avant.
- **E-EXP-04** Un export direct tient sa fenêtre et verrouille le projet. **E-EXP-05** Jamais deux exports vers un même fichier.
- **E-EXP-06** « Projet entier » laisse finir les queues. **E-EXP-07** Un objet ne porte que des marqueurs.
- **E-MIX-03** Prouvé : l'export sonne comme la lecture.
- **E-MIX-04** À part, en local (voir « Pas fait »).

### 3. Mixage
- **E-MIX-01, 02, 12, 13** Solo tenu, solo sans objet, refus et noms de stem. **E-MIX-09, 20, 21** Le mute se rouvre en 5 ms, une source exclue pilote encore.
- **E-MIX-05** Un stem n'a plus de gain à lui : les anciens deviennent des étages de gain (format **57**, le seul numéro de plus).
- **E-MIX-06** Un instrument prend une clé. **E-MIX-08, 17** Consolider avec un envoi pris avant le fader pose la question.
- **E-MIX-10, 11** Neuf couleurs et une libre ; une seule échelle de VU. **E-MIX-14** La forme d'onde suit volume et gain. **E-MIX-15, 16** Un geste qui coupe une liaison le demande.

### 4. Édition
- **E-EDI-01, 02, 03, 05** Reste de 10 ms, boucle qui suit le temps supprimé, « refaire » gardé, ⌥⌘D sans zone.
- **E-GRP-03, 04, 05, 08, 09, 11, 12** Nouveau groupe, refus de ⌘G, dissolution, infinis, vitesse et fondus.
- **E-TIM-01 à 05, E-CRB-01, 02** Refus dits, aimant à 5 px, double-clic, zoom, cases de valeur, noms d'automation.

### 5. MIDI, audio, plugins
- **E-MID-01, 02, 04** Vélocités dans le piano-roll, grille de secondes, entrée sur un groupe existant.
- **E-AUD-01 à 04** Tempo au glisser et à la molette, pastille orange, choix d'un script oubliés, ⌘Z sur le tempo.
- **E-PLG-02, 03, 04** Carte glissable, refus dits, interrupteur dans la barre de fenêtre.
- **E-LIE-01 à 05** « Détacher », Melodyne et vitesse, grisés, question Lier / Copier / Rien, insertion en stéréo.

### 6. Interface, API, contrôle
- **E-SYS-01 à 04**, **E-APP-01**, **E-CTL-01, 02, 03, 06, 07**, restes du système de design. Pas relus pour le design : les menus AppKit des stems, des envois, du navigateur de plugins et des repères.

### 7. Vidéo
- **E-VID-01, 02, 08** H.265, ProRes, taille, cadence, qualité. **E-VID-04** Son à sa profondeur et à son départ. **E-VID-05** Autant d'images qu'il y en a.
- **E-VID-06** Vitesse, inversion, boucle dans le synoptique. **E-VID-07** Effet Transformation et ses poignées. Aucun fichier regardé à l'œil.

### 8. Tests cassés et vérifications
Tests réparés. Défauts trouvés en vérifiant, tous corrigés :
- Un instrument rallumé par ⌘Z restait muet.
- Moteur Rust : un fichier introuvable continuait de jouer s'il avait déjà été ouvert.
- Deux contrôleurs du même nom : les liens de l'absent agissaient sur l'autre.
- L'aide des touches était incomplète.

Prouvé en plus : prise lisible après un plantage ; même charge avec 100 et 1 000 objets (Release : 57 et 56 % avec Tracktion, 9 et 15 % avec Rust) ; départ au milieu d'une courbe ; instruments superposés ; clip inversé ; écrêtage.
Reste dans `questions.md` ce qui demande un œil, une oreille ou une vraie carte.

## Pas fait

- **E-MIX-07** (deux groupes qui s'envoient l'un à l'autre) : Tracktion calcule un groupe d'un seul tenant. Le permettre demande de le découper dans le moteur ; un seul des deux moteurs saurait le jouer.
- **E-MIX-04** : la correction existe, mais demande le patch 0063 qui n'est pas sur le fork. Branche gardée en local.

## À confirmer

Choix que la spec ne tranchait pas. Le plus réversible a été pris.

**API et projets**
- `app.set_dialog_policy`, demandé explicitement, répond encore pour tout un script.
- Bacs FX link divergents à l'ouverture par l'API : signalés, pas refusés.
- Une région d'objet d'un ancien fichier devient un marqueur à son début.
- Un export direct lancé par un script, fenêtre fermée, ne l'ouvre pas ; le projet est verrouillé pour les commandes et ⌘Z, pas pour les autres gestes de la main.
- Un objet muet dont le fichier manque déclenche quand même la question.

**Mixage**
- S+N sur un stem déjà confirmé le retire du solo.
- Gain d'un ancien stem au-delà de ±24 dB : plusieurs étages ; à -96 dB ou moins : étage muet.
- La question « ce geste coupe une liaison » vient juste après le geste ; « Annuler le geste » le défait.
- Un objet collé dont l'envoi ne peut pas atteindre son aux : envoi éteint avec sa raison, sans question. Pareil à l'ouverture d'un ancien projet.
- Supprimer une source de clé ou un aux ne demande rien.

**Édition**
- ⌥⌘D sans zone coupe un objet non sélectionné à cheval sur la fin, sur les mêmes lignes ; laisse les infinis.
- Un groupe en boucle dissous donne son motif une seule fois.
- Un nouveau groupe prend la ligne libre la plus proche, en dessous d'abord.
- Poser quelque chose sur la ligne d'un infini : le geste entier est refusé.
- La longueur rendue par la vitesse est oubliée après une coupe ou un recadrage.
- Les bords des commentaires attirent l'aimant ; ceux d'un infini, non.

**MIDI, audio, plugins**
- Tempo : 8 points de souris par BPM, un cran de molette = 1 BPM.
- La pastille orange s'éteint quand on ouvre le menu.
- « Rien » garde les étages de gain, les envois, l'instrument et Melodyne.
- Le choix Lier / Copier / Rien retenu se change dans le menu OBJEKAT.
- Coller entre deux projets ne demande rien : plugins copiés.

**Contrôle et interface**
- Un solo par contrôleur ne s'annule pas et ne marque pas le projet modifié.
- La recherche de plugins ne peut pas être abandonnée.
- La place des fenêtres de scripts suit leur titre.
- L'aide des touches nues s'affiche quand E est tenu (il n'y a pas de menu Aide).
- Deux contrôleurs du même nom ne sont distingués que s'ils ont été vus branchés ensemble depuis l'ouverture de l'app.

**Vidéo**
- Plage sans image : taille et cadence de la première image du projet. En régions, chaque fichier prend celles de sa première image.
- ProRes fait depuis la même image 8 bits que l'aperçu. Son d'un MOV toujours en 24 bits.
- Transformation : zoom de 0 à 800 %, cadenas fermé au départ. Un groupe qui la porte devient une seule image.

## Les délicats

Chacun est sur sa branche `delicat/<numéro>`, partie de `feat/ecarts`. La fiche `essais_delicats.md` dit ce qui est prouvé.

### E-VID-03 Consolider une vidéo
**Plan.** Le rendu du consolidé écrit le son, puis le moteur d'export compose l'image du contenu seul, sur la même plage. Les exemplaires portent l'image comme une vidéo ordinaire : coupe, vitesse, inversion, effets la suivent sans code à part.
**Ce qui peut casser, et comment on le verrait.** Image décalée (code-barres lu dans l'image : même numéro avant et après). Trou noir (une autre vidéo derrière : on doit la voir). Couleurs (écart moyen par image). Fichiers laissés après un arrêt (dossier listé).
**Fait.** Voir la fiche. Une vidéo sans son ne se consolidait pas du tout sous Tracktion : elle reçoit un silence. Le lecteur vidéo perdait la transparence du ProRes 4444 : corrigé. Le moteur Rust prenait un consolidé avec image pour une image muette : corrigé.
**À confirmer.** La règle dit « un seul fichier » ; il y en a deux (`.wav` lu par les moteurs, `.mov` complet à côté). Un seul demanderait un patch du moteur. Les consolidés faits avant gardent leur son seul ; les rouvrir et fermer (✓) écrit l'image.

### E-PRJ-04 Disque débranché puis rebranché
Branche partie de `delicat/E-VID-03` (l'image d'un consolidé vient de là).
**Plan.** Au départ du disque, tout objet lâche son fichier après avoir écrit son état dans le projet ; au retour, tout est relancé par la même porte que le chargement d'un projet, Melodyne et consolidés compris. L'aperçu vidéo et les vignettes ferment leurs lecteurs et ne rouvrent rien tant que le fichier manque.
**Ce qui peut casser, et comment on le verrait.** Retouches perdues, son décalé (export comparé échantillon par échantillon avant et après). Fichier resté ouvert, donc éjection refusée (fichiers ouverts comptés). Plantage au débranchement forcé en lecture. Projet changé par l'aller-retour (documents comparés).
**Fait.** Voir la fiche. Trouvé en chemin : une vidéo dont la lecture restait sans réponse au débranchement gardait son fichier ouvert et empêchait l'éjection suivante, une fois sur trois ; corrigé. Autre cause, plus rare : macOS garde ouvert pour toujours un `.mov` dont on lit le son par `AVAudioFile` ; l'app ne lit plus un `.mov` ainsi (durée au retour, largeur du synoptique, sonothèque). Un exemplaire en boucle plus long que son fichier était raccourci au retour ; corrigé. L'éjection est aussi refusée pendant un import vidéo.
**À confirmer.** Melodyne réécrit ses données à chaque relecture : après un rebranchement, le projet peut s'afficher modifié alors que rien n'a changé.

### E-PRJ-06 Changer d'onglet pendant un travail
Branche partie de `delicat/E-PRJ-04` (la consolidation d'une image vient de là).
**Plan.** Chaque projet a son propre « travail en cours » (`DocumentWork`) : ce qui tourne, et les résultats qui attendent d'être posés. L'onglet qu'on quitte l'emporte ; le rendu ou l'import continue, et son résultat est posé quand l'onglet revient devant. Un consolidé ouvert repart avec l'onglet et revient ouvert.
**Ce qui peut casser, et comment on le verrait.** Résultat posé dans le mauvais projet (l'autre fichier enregistré de nouveau : identique octet pour octet). Résultat perdu ou refusé à tort au retour (projet comparé au même travail sans changement d'onglet). Son changé (exports comparés). Deux versions du même projet, donc les mêmes objets, qui se mélangent (testé à part). Onglet fermé pendant le travail (refusé, avec un message).
**Fait.** Voir la fiche.
**À confirmer.** Le résultat est posé au retour dans l'onglet, pas pendant qu'on est ailleurs : le projet reste donc « à finir » jusque-là. Fermer l'onglet avant est refusé, avec un message. Les recalculs en chaîne : celui qui tourne finit, les suivants attendent le retour. Dans deux versions du même projet, le même objet ne se consolide pas deux fois en même temps : le second est refusé avec un message. Éjecter un disque et nettoyer le dossier du projet attendent aussi la fin du travail d'un autre onglet. Quitter l'app pendant un travail reste possible, comme avant.

### E-VID-09 Vidéo dans la file d'export
**Plan.** L'export d'une vidéo compose déjà depuis un index des images qui ne lit plus le projet. Il suffit de le geler avec la copie du son, au moment de l'ajout, et de le donner au rendu à son tour.
**Ce qui peut casser, et comment on le verrait.** Un changement qui passe dans le fichier : comparer les octets d'image et de son à ceux d'un export où rien n'a bougé. Mauvaise image sur un autre élément : régions et file mélangées.
**Fait.** Voir la fiche. Le test qui vérifiait le refus est remplacé.

### E-GRP-07 : couper un groupe en boucle (branche `delicat/E-GRP-07`)
- **Peut casser** : le morceau de droite joue le motif en retard ; un enfant en double ou perdu ; la boucle s'en va si on tire le bord. **On le verrait** : le son exporté avant et après la coupe, soustrait échantillon par échantillon, n'est plus nul.
- **Fait** : le morceau de droite reçoit tout le contenu, dans son ordre, décalé d'un nombre entier de tours ; son point IN tombe au plus un tour avant son bord. Retirer la tête garde maintenant le même objet (son numéro, ses assignations de contrôleur).
- **Trouvé en chemin** : poser un objet au milieu d'un groupe en boucle trouait son contenu dans le morceau de gauche ; corrigé.
- **Testé** : `scenario_group_loop_cut.py` (91 mesures, deux moteurs, sans tolérance aux jointures), 20 coupes au hasard annulées puis refaites. Ni vu ni écouté.
- **À confirmer** : dissoudre un morceau de droite donne le motif entier, au premier tour complet, donc un peu après son bord.

### E-EDI-07 : couper en lecture sans silence (branche locale `delicat/E-EDI-07`, partie de `feat/ecarts`)
- **Peut casser** : le début de chaque son (le lecteur de fichier change), le contenu des groupes (leur lecteur interne change), les sons inversés ou compressés pas encore prêts. **On le verrait** : la sortie de la carte avec coupes comparée à la même lecture sans coupe, et un export coupé comparé à l'export entier.
- **Trouvé**, tout côté Tracktion : (1) à chaque coupe, environ 25 échantillons faux, le filtre du lecteur repartant à vide, plus un fondu de 10 ; (2) parfois un bloc entier de silence, les fenêtres se fermant avant que la carte ait pris le nouveau graphe ; (3) un groupe coupé : fondu de 40 échantillons, et un contenu remplacé trop tôt ; (4) un son inversé : 1 à 4 blocs de silence 600 ms après **toute** retouche, pas seulement une coupe.
- **Fait** : patch moteur 0065, et `endPlaybackEdit` attend au plus 100 ms que la carte ait pris le nouveau graphe. Nouvelle commande de test `audio.virtual.capture` (ce que la carte simulée joue).
- **Testé** : `scenario_live_cut.py`, 12 parties, deux moteurs. Ni vu ni écouté, pas de vraie carte.
- **À confirmer** : le patch change le tout début d'un son lu depuis son milieu (il lit maintenant ce qui précède au lieu de partir de rien), donc un export peut différer de l'ancien sur environ 25 échantillons à cet endroit.
- **Vu, pas corrigé** : le moteur Rust démarre la lecture d'un objet en boucle avec un petit trou (moins de 300 échantillons, dans les 100 premières ms). Sans rapport avec la coupe ; le test laisse ces 100 ms de côté.
- **Non-régressions** : 36 scénarios, deux moteurs : 34 verts ; `resample_quality`, trop long pour le lanceur, passe seul (307 sur 307, en direct et sur copie, deux moteurs). `midi_mute` sous Tracktion rate 2 à 5 comparaisons « bit pour bit », jamais les mêmes ; il en rate autant sans ce patch (2 et 3 sur deux passages).
- **Pour l'union** : le patch 0064 (E-MIX-18) touche aussi `ContainerClipNode` ; les deux branches moteur sont à réunir. `OBJVirtualAudioDevice.h` est aussi modifié par E-AUD-06 et E-MID-06.

### E-GRP-06 : boucle, inversion et courbe de vitesse ensemble (branche locale `delicat/E-GRP-06`, partie de `delicat/E-EDI-07`)
- **Pourquoi cette base** : E-EDI-07 change le lecteur de fichier du moteur (patch 0065), dont ce travail a besoin.
- **Peut casser** : tout ce qui calcule où un clip lit son fichier : bords, coupes, zones, clips recouverts, consolidés, forme d'onde, vignettes vidéo. **On le verrait** : l'export comparé, échantillon par échantillon, à un calcul fait à part.
- **Trouvé** :
  - (1) boucle refusée en inversé et sous une courbe, par le modèle et par les deux moteurs ;
  - (2) Tracktion : sous une courbe de vitesse, le son était en retard sur la courbe, d'environ 130 échantillons × (vitesse − 1) ;
  - (3) Tracktion : un clip inversé puis groupé, annulé ou fermé aussitôt laissait un faux fichier inversé, et le son se jouait **à l'endroit** jusqu'à la fermeture ;
  - (4) consolider un clip à courbe de vitesse appliquait la courbe deux fois ;
  - (5) Tracktion : rouvrir puis fermer un consolidé en boucle cuisait la boucle dans son fichier ;
  - (6) supprimer ou copier une zone d'un clip inversé ou à courbe ignorait l'inversion et la courbe ;
  - (7) réparer le lien d'un clip en boucle, ou refermer un consolidé en boucle, coupait les tours ;
  - (8) après un bord gauche tiré, une vidéo en boucle ne montrait pas le tour qu'on entend.
- **Fait** : une seule règle pour tous, `Shared/ClipReading.swift` : la boucle replie la source consommée, pas le temps. Patch moteur 0066 pour (2) et (3). Bouton Boucle actif en inversé. Nouvelle commande de test `debug.waveform_reading`.
- **Testé** : `scenario_loop_reverse_speed.py`, 13 parties, 374 vérifications par moteur, toutes vertes sur les deux. `test_clip_reading.swift`, 200 000 vérifications contre une marche pas à pas dans le fichier. Ni vu ni écouté.
- **À confirmer** :
  - inverser un clip en boucle retourne chaque tour à sa place ; courbes et marqueurs ne bougent pas (sans boucle, tout est retourné comme avant) ;
  - éteindre la boucle garde le bord gauche et raccourcit à la matière qui reste, dans les deux sens ;
  - changer la courbe garde le nombre de tours, donc change la longueur ;
  - glisser le contenu d'un clip en boucle déplace le motif dans le fichier ;
  - le patch change de quelques millisecondes au plus le son des projets qui ont une courbe de vitesse ;
  - un clip à courbe **déjà consolidé** garde la double application : seuls les nouveaux sont justes.
- **Vu, pas corrigé** :
  - une boucle dont la durée n'est pas un nombre entier d'échantillons est arrondie : jusqu'à un demi-échantillon de dérive par tour, deux moteurs, comme avant ;
  - une courbe de vitesse posée sur un consolidé : l'ouvrir la montre à vitesse 1 avec la longueur de la courbe, et son recalage après un changement de contenu ignore la courbe ;
  - couper un clip partage ses courbes : tirer ensuite un morceau au-delà de la coupe ne retrouve pas la courbe de l'autre (règle de toutes les courbes) ;
  - une image dont les repères de boucle dépassent le fichier ne raccourcit pas son motif comme le son.
- **Non-régressions** : 63 scénarios, deux moteurs. Rouges, tous dans la liste de référence ci-dessus : `consolidate`, `group_heal`, `insert_time`, `nested_group_waveform`, `waveform_open_spill`, `export_regions` (Rust) ; pour les deux premiers, les mêmes vérifications échouent sur l'app du 25 décembre. `ara` dépasse le délai sous Tracktion, comme avant. Pas jouables par ce lanceur : `waveform_cache` et `canvas_nested` (il leur faut une fenêtre ou une scène). `export_queue`, `group_loop_cut` et `video_group_sync`, ratés ou trop longs à cinq de front, passent seuls. Tests Swift : `cross_project_import` et `video_model` ne se compilent pas, leur ligne de compilation oublie des fichiers sans rapport avec ce travail.
- **Pour l'union** : le patch 0066 est posé sur 0065 et touche `tracktion_WaveNode.cpp`. Tout calcul de `sourceOffset` ou de bornes de boucle passe par `takeMatter(of:from:)` ; `loopAnchoredRetrim`, `adopt` et `splitSourceOffsets` n'existent plus. `sourceOffset` peut être négatif (clip en boucle inversé). `tools/sound_object.files` a deux lignes de plus.

### E-MIX-18 et 19 : les envois suivent volume, pan et groupes (branche locale `delicat/E-MIX-18`)
- **Peut casser** : le niveau des réverbes d'un ancien projet ; un aux en solo rendu muet par le volume de ses groupes ; un fondu de groupe lu au mauvais tour d'une boucle. **On le verrait** : l'envoi seul (export avec moins export sans) doit être égal au son direct de l'objet, à l'échantillon près.
- **Fait** : trois points de prise, un bouton « Suivre le volume et le pan », le message à l'ouverture avec la liste. Un envoi qui ne suit pas part au-dessus du volume dans la vue du signal.
- **Testé** : `scenario_send_follow.py` (69 mesures, deux moteurs), anciens scénarios d'envois adaptés à la nouvelle règle. Ni vu ni écouté.
- **À confirmer** : les plugins d'un envoi passent maintenant avant le volume, donc un compresseur sur un envoi réagit autrement dans un ancien projet. Le message le dit.

### E-EDI-04 Un réglage dans un plugin est un pas de ⌘Z
Branche partie de `feat/ecarts`.
**Plan.** La fenêtre d'un plugin ouverte est écoutée. Le plugin dit « une main prend ce bouton, une valeur bouge, elle lâche » : quand elle a lâché depuis 0,3 s, le réglage d'avant devient un pas. S'il ne dit que « une valeur a bougé », c'est un pas seulement si un clic vient d'être vu dans sa fenêtre. Le jugement est une règle seule, sans moteur (`Shared/PluginHand.swift`).
**Ce qui peut casser, et comment on le verrait.** Trop de pas (plugin qui bouge tout seul, ouverture sans toucher : nombre de pas compté). Pas mélangés avec un déplacement d'objet (trois ⌘Z, valeurs relues à chacun). Réglage faux après ⌘Z (tous les paramètres relus, fichier du projet comparé). FX link qui se désaccorde (chaque instance relue). Pas ajouté par l'annulation elle-même.
**Trouvé en route.** ① Certains VST3 (Pro-Q 4) n'apprennent une valeur qu'en jouant : à l'arrêt, leur état disait encore l'ancienne, et un enregistrement du projet perdait le réglage. Ils l'entendent maintenant avant la lecture de leur état, quand la main vient de leur fenêtre. ② Moteur Rust : une instance ajoutée à un FX link juste après un réglage recevait l'ancien ; corrigé.
**Fait.** Voir la fiche. Pas vu à l'écran, pas entendu.
**À confirmer.** Un réglage venu d'un contrôleur ou de l'automation ne fait pas de pas, comme avant ; et le défaut ① reste pour lui sur ces VST3, à l'arrêt. Un plugin isolé (moteur Rust) n'a pas la correction ①. Les effets internes font aussi un pas par geste, ce qu'ils ne faisaient pas. Un changement qu'un plugin n'annonce pas part avec le pas suivant.

### E-AUD-06 Cadenas des réglages audio
Branche partie de `delicat/E-EDI-04`. Commencée la nuit, finie le 27 décembre.
**Plan.** Le projet porte ses cadenas (format 57). Une règle seule, sans moteur (`Shared/AudioLocks.swift`), dit la prochaine chose à faire pour que l'onglet affiché ait ses réglages ; `AudioLockKeeper` la fait et garde ceux de la machine pour les rendre. La carte verrouillée qui s'en va est fermée avant que JUCE n'en ouvre une autre.
**Ce qui peut casser, et comment on le verrait.** Une autre carte prise à la place (carte ouverte relue après le débranchement). Réglages de la machine perdus (relus après chaque projet). Ouverture qui marque le projet modifié. Prise coupée. Choix d'un projet écrit dans les préférences (`Settings.xml` comparé).
**Fait.** Voir la fiche. Pas vu, pas entendu, pas essayé sur une vraie carte.
**À confirmer.** Fermer ou ouvrir un cadenas ne s'annule pas par ⌘Z, mais marque le projet modifié. Une fréquence ou un bloc que la carte n'offre pas : dit, et la carte garde les siens. Une fréquence changée ailleurs pendant qu'elle est verrouillée est suivie, pas combattue.

### E-MID-06 Calage des prises
Branche partie de `delicat/E-AUD-06` (elle touche la même carte simulée).
**Plan.** Mesurer avant de corriger. Audio : un clic du projet revient par la carte simulée. MIDI : un joueur simulé pose une note au moment où chaque clic sort de la carte.
**Ce qui peut casser, et comment on le verrait.** Toutes les prises décalées : chaque écart est mesuré, à trois tailles de bloc et avec une sortie lente.
**Trouvé.** La façon de s'écouter et la latence du groupe ne changent rien, ni en audio ni en MIDI. L'audio était juste. Le MIDI, sous Tracktion, retirait une latence de sortie là où il en faut deux moins un tampon ; corrigé. Rust était juste.
**Fait.** Voir la fiche. Rien d'entendu, aucune vraie carte.
**À confirmer.** « Calée sur ce qu'on entendait » est lu comme : sur le son du projet entendu en jouant. Le retard de sa propre écoute n'est pas ajouté à la prise.

### E-EDI-06 : ⌘Z dans un consolidé ouvert (branche locale `delicat/E-EDI-06`, partie de `feat/ecarts`)
- **Pourquoi cette base** : aucune dépendance avec E-GRP-06 ni les autres délicats.
- **Peut casser** : toute annulation, dans un consolidé ouvert ou non ; ouvrir, fermer, abandonner un consolidé ; les autres exemplaires. **On le verrait** : projet comparé champ par champ à chaque pas, sons comparés à l'export.
- **Trouvé** :
  - (1) un pas d'annulation ne disait pas quel objet était ouvert : c'est pour cela que ⌘Z devait tout abandonner ;
  - (2) la commande `edit.undo` ne passait pas par ⌘Z et laissait un objet « ouvert » sur un projet revenu avant l'ouverture ;
  - (3) après plus de 50 gestes dans un consolidé, fermer puis ⌘Z rendait un groupe détaché, à moitié modifié ;
  - (4) enregistrer puis ⌘Z laissait le projet marqué « enregistré » : on pouvait le fermer sans être prévenu ;
  - (5) dans un consolidé ouvert, un geste qui ne change rien pouvait compter pour un pas et vider le « refaire » (lu dans le code : les commandes d'essai, elles, étaient déjà justes).
- **Fait** : chaque pas d'annulation garde les objets ouverts, et les rend avec le reste. `edit.undo` et `edit.redo` passent par la porte de ⌘Z. Les cinq points sont corrigés. Format inchangé (57), moteur inchangé.
- **Testé** : `scenario_undo_in_consolidate.py`, 11 parties, 342 vérifications par moteur, vertes sur les deux ; avant le changement, rouge dans 8 parties sur 10 (Tracktion) et 7 (Rust), hors gestes au hasard. Dont 16 suites de 22 à 28 gestes au hasard, à un ou deux étages. Non-régression : 84 scénarios par moteur. Rouges : ceux de la référence, plus `stem_plugin_state` (Tracktion), rouge aussi sans ce travail, et `export_queue`, rouge de temps en temps avec comme sans (un onglet choisi pendant un chargement) ; `empty_undo` s'arrête sur une erreur du scénario, une copie réparée est verte. `group_move_snap_drag`, `modifiers` et `navigation` demandent une fenêtre : pas passés. Ni vu ni écouté.
- **À confirmer** :
  - ouvrir est un pas : une fois tout annulé, encore un ⌘Z referme l'objet tel qu'il était, sans question ; ⌘⇧Z le rouvre avec ses pas ;
  - après « Partout » ou « Variante », un seul ⌘Z rend l'objet fermé comme avant l'ouverture (règle d'avant, gardée) ;
  - ⌘Z pendant le rendu de fermeture arrête ce rendu, l'objet reste ouvert ;
  - un ⌘Z après un enregistrement marque toujours le projet modifié, même s'il revient à l'état enregistré.
- **Vu, pas corrigé** :
  - un bouton de plugin tourné n'est pas un pas : il part avec le geste d'avant, et si rien d'autre n'a été fait, ⌘Z referme l'objet ; ⌘⇧Z rend le réglage. C'est E-EDI-04 ;
  - un geste fait dans le contenu pendant le rendu de fermeture est accepté puis perdu sans rien dire ;
  - un son sorti du contenu et posé sur un autre exemplaire le coupe, et le morceau reste un groupe sans lien après l'enregistrement ; posé sur l'objet ouvert lui-même, à deux étages, il l'efface ;
  - à deux étages ouverts, ou avec un exemplaire inversé ou à une autre vitesse, le son ouvert n'est pas celui une fois fermé ;
  - `group.create` dans un groupe replié crée le groupe mais répond « no group created » ;
  - une valeur remise à l'identique compte pour un pas la première fois, parce que l'objet retient quel réglage a été touché.
- **Pour l'union** :
  - E-EDI-04 touche aussi `undo`, `redo`, `pushUndo` : garder les deux ; `dropIdleUndoPoints` n'a plus `!isEditingConsolidate` ;
  - E-PRJ-06 : garder UNE seule fonction `rewriting(_ session:)`, celle d'ici, qui réécrit aussi `openingPoint` ; elle passe aussi sur `EditSnapshot.sessions`. `teardownLiveMirroring` devient interne dans les deux ;
  - `undoDepthAtOpen` et `shiftSessionUndoDepths` n'existent plus : `sessionUndoDepth(_:)` ; `ConsolidateEditSession` est dans `EditViewModel+Types.swift` ;
  - rejouer `scenario_undo_in_consolidate.py` après l'union, surtout avec E-EDI-04 et E-GRP-06.

### E-CTL-04 et E-CTL-05 : des extensions qui restent (branche locale `delicat/E-CTL-04`, partie de `feat/ecarts`)
- **Pourquoi cette base** : aucune dépendance avec les autres délicats.
- **Plan** : garder le mécanisme d'aujourd'hui (une extension = un programme à part, qui parle à Objekat par l'API). Un outil = un lancement par clic. Un panneau = un programme qui tourne tant qu'il est ouvert. Ce que l'extension garde est écrit par Objekat dans le projet.
- **Peut casser** : les touches, Échap, annuler et refaire, l'enregistrement, les onglets, les panneaux d'extension existants. **On le verrait** : projet comparé champ par champ, JSON des extensions comparé avant et après.
- **Trouvé** :
  - (1) un programme arrêté pouvait encore écrire dans le projet ouvert juste après : ses phrases déjà envoyées étaient exécutées ;
  - (2) `object.add` lit le fichier avant de poser l'objet : si le projet changeait entre les deux, l'objet tombait dans le suivant.
- **Fait** :
  - un outil dans la barre, avec sa touche (tenue, ou ⇧ pour verrouiller) ; un panneau permanent, coché dans le menu Extensions, rouvert avec le projet ;
  - les données de l'extension sont dans le projet et s'annulent avec les objets ; un clic de l'outil d'exemple = un seul ⌘Z ;
  - extension absente : bouton, panneau et ligne de menu grisés avec son nom ; ses données sont réécrites telles quelles ;
  - les touches d'Objekat gagnent toujours. Deux extensions pour la même touche : la première par nom de dossier l'a, l'autre garde son bouton et sa bulle dit pourquoi ;
  - extension bloquée : Échap l'arrête, de force après 2 s. Changer de projet ou d'onglet l'arrête et coupe sa liaison : (1) et (2) corrigés ;
  - format inchangé (57), clé facultative `extensions` ; moteur inchangé. Exemples : `tools/example-tool-extension`, `tools/example-panel-extension`.
- **Testé** : `scenario_extensions_stay.py`, 11 parties, 179 vérifications par moteur, vertes sur les deux : extension tuée, sourde, incohérente, retirée puis remise ; 60 gestes au hasard annulés puis refaits, six autres tirages verts. Le scénario a été écrit après le code, pas avant : il n'a pas été vu rouge au départ, sauf pour (1), (2) et deux défauts qu'il a trouvés. Non-régression : 73 scénarios par moteur. Rouges : ceux de la référence, plus `empty_undo` (erreur du scénario, déjà notée), `reveal` et `shortcut_catalog_ui` (demandent une fenêtre : pas passés), `canvas_nested` (demande un autre lancement : pas passé). `mapping_osc`, `spec_media`, `export_queue` et `group_loop_cut`, rouges une fois en charge, sont verts relancés. Tests Swift : 168 verts sur 173, les 5 autres sont rouges aussi sans ce travail. Debug, Release, macOS 12 : bons. Pas vu à l'écran : bouton, fenêtre du panneau, menu, bulles, vrai clic.
- **À confirmer** :
  - Geste et aspect : un clic, pas de glisser ; bouton après ceux d'Objekat ; grisé à 40 % ; la fenêtre du panneau absent dit seulement pourquoi.
  - Échap arrête aussi le travail en cours de l'outil. Un clic pendant ce travail est refusé avec une bulle, pas mis en attente.
  - Une seule lettre de a à z. Un lien de contrôle du projet sur cette touche gagne sur l'extension.
  - Ouvrir ou fermer un panneau marque le projet modifié, hors annulation. Échap ne le ferme pas.
  - Un panneau dont le programme s'arrête reste grisé : le fermer et le rouvrir le relance.
  - Des changements envoyés par l'extension hors d'un `batch` font plusieurs pas.
  - Sécurité : un projet ne nomme qu'un dossier d'extension, jamais un programme ; l'ouvrir relance le panneau laissé ouvert, seulement si l'extension est installée. Chaque extension ne lit et n'écrit par cette voie que ses données, 1 Mo et 32 niveaux au plus.
- **Vu, pas corrigé** :
  - une version d'Objekat d'avant ouvre le projet, mais perd les données des extensions en l'enregistrant ;
  - un panneau bloqué n'est pas détecté : il reste ouvert sans répondre, l'app continue ;
  - une extension lancée par le menu n'est toujours pas arrêtée quand on change de projet ; un outil qui écrit sans avoir montré son jeton garde quelques instants après l'arrêt ; un `batch` déjà commencé va au bout ;
  - un nombre entier au-delà de 2^53 perd ses derniers chiffres ;
  - le scénario `spec_media`, d'avant, réécrit la liste des plugins connus dans les préférences (mêmes 1060 plugins, autres dates et ordre).
- **Pour l'union** :
  - `EditSnapshot` gagne `extensionData` : à garder avec les ajouts de E-EDI-06, qui touche les mêmes copies faites à la main dans `EditViewModel+Consolidate.swift`, et de E-EDI-04 ;
  - `ActiveTool` gagne un cas : tout `switch` ajouté ailleurs doit le connaître ;
  - `JSONValue.swift` rejoint `tools/sound_object.files` ;
  - rejouer `scenario_extensions_stay.py` après l'union.

## L'union : `feat/ecarts-tout`

Partie de `feat/ecarts`, moteur sur la branche locale `delicat/tout` (patchs 0064, 0065 et 0066, publiés depuis sur le fork). Les 13 délicats y sont, aucun n'a été laissé dehors.

- **Choix faits en réunissant** : un fichier relancé qui est resté le même n'est pas recadré (E-PRJ-04), sinon sa boucle est respectée (E-GRP-06). Une courbe de vitesse peut aller avec une boucle, jamais avec une image. ⌘Z pendant la fermeture d'un consolidé vidéo arrête aussi l'écriture de l'image : aucune des deux branches ne le faisait seule.
- **Croisements** : `scenario_crossings.py`, vert sur les deux moteurs. Dans un consolidé ouvert : bouton de plugin, extension, clip inversé en boucle, changement d'onglet, tout annuler, tout refaire, fermer, enregistrer, rouvrir. Un groupe en boucle qui contient un clip en boucle, inversé, sous une courbe, avec un envoi : cinq coupes, bords tirés, tête supprimée. Une image consolidée en boucle, inversée, accélérée.
- **Suite complète** : 210 scénarios joués par moteur, plus `scenario_crossings.py`. Verts : 197 avec Tracktion, 195 avec Rust. Tests Swift : 176 sur 176 (3 demandent un film donné à la main). Tests du moteur Rust : 17 sur 17. Debug, Release, macOS 12 : bons. Traductions : comme avant (rien de nouveau ne manque). `scenario_undo_in_consolidate.py` avec ses 17 suites au hasard : vert, deux moteurs.
- **Rouges, tous rejoués sur l'app d'avant les délicats avec le même résultat** :
  - le test attend une ancienne règle ou un ancien format : `consolidate` (une vérification), `group_comments`, `group_heal`, `insert_time`, `mix_batch`, `selection_send_scope` ; `empty_undo` s'arrête sur une erreur à lui ;
  - la façon de lancer ou la machine : `breath_eval` (préférences déjà écrites), `computer_keyboard`, `export_background` et `virtual_audio` (journal et carte simulée du lanceur), `midi_record` (dates du cache de plugins dans les préférences) ;
  - `mapping_render_inert` : délai dépassé avec Tracktion seulement ;
  - Rust seulement : `export_regions` (l'avancement recule), `volume_eject` (son contrôle ne vaut que pour Tracktion), `record` (voir plus bas).
- **Test changé** : `consolidate` compte neuf commandes `consolidate.*` au lieu de huit ; la neuvième est venue avec l'image des consolidés.
- **Rouges une fois, verts ensuite**, tous sur une machine chargée : `loop_speed_in_point` (Tracktion, sons FLAC faux ; 28 passages verts depuis, cause non trouvée), `ara_engines` (Tracktion, une source sur sept), `spec_mix`, `video_export_queue` (Rust), `input_monitor`.
- **Rouge de temps en temps, même au calme** : `live_cut`, avec des blocs de 64 (3 lancements sur 8 avec Tracktion). La lecture se décale en route (un bloc sauté, semble-t-il), coupe ou pas. L'app d'avant les délicats le fait aussi, sans qu'on touche à rien (vérifié en lui ajoutant la seule commande qui garde le son joué). Cause non cherchée : le moteur ou la carte simulée.
- **Pas joués** : `audio_device` et `input_device_real` (vraie carte, interdit) ; `rust_engine` (demande le prototype recompilé) ; onze qui ouvrent une fenêtre : `reveal`, `shortcut_catalog_ui`, `group_move_snap_drag`, `modifiers`, `navigation`, `waveform_cache`, `canvas_nested`, `zoom_out`, `vertical_snap`, `nested_group_waveform`, `waveform_open_spill`.
- **Vu, pas corrigé** : avec Rust, si l'app se fige un instant au départ d'une prise, la prise perd environ 0,3 s (déjà avant). Avec Tracktion, le morceau de droite d'un groupe en boucle coupé s'ouvre sur 40 échantillons. Une courbe de vitesse sur un clip en boucle : jusqu'à 0,7 échantillon de décalage par tour après une coupe, deux moteurs.
