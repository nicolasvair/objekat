# Journal de la nuit : les écarts

<!-- RESUME -->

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

### E-EDI-07 : couper en lecture sans silence (branche locale `delicat/E-EDI-07`, partie de `feat/ecarts`)
- **Peut casser** : le début de chaque son (le lecteur de fichier change), le contenu des groupes (leur lecteur interne change), les sons inversés ou compressés pas encore prêts. **On le verrait** : la sortie de la carte avec coupes comparée à la même lecture sans coupe, et un export coupé comparé à l'export entier.
- **Trouvé**, tout côté Tracktion : (1) à chaque coupe, environ 25 échantillons faux, le filtre du lecteur repartant à vide, plus un fondu de 10 ; (2) parfois un bloc entier de silence, les fenêtres se fermant avant que la carte ait pris le nouveau graphe ; (3) un groupe coupé : fondu de 40 échantillons, et un contenu remplacé trop tôt ; (4) un son inversé : 1 à 4 blocs de silence 600 ms après **toute** retouche, pas seulement une coupe.
- **Fait** : patch moteur 0065, et `endPlaybackEdit` attend au plus 100 ms que la carte ait pris le nouveau graphe. Nouvelle commande de test `audio.virtual.capture` (ce que la carte simulée joue).
- **Testé** : `scenario_live_cut.py`, 12 parties, deux moteurs. Ni vu ni écouté, pas de vraie carte.
- **À confirmer** : le patch change le tout début d'un son lu depuis son milieu (il lit maintenant ce qui précède au lieu de partir de rien), donc un export peut différer de l'ancien sur environ 25 échantillons à cet endroit.
- **Vu, pas corrigé** : le moteur Rust démarre la lecture d'un objet en boucle avec un petit trou (moins de 300 échantillons, dans les 100 premières ms). Sans rapport avec la coupe ; le test laisse ces 100 ms de côté.
- **Non-régressions** : 36 scénarios, deux moteurs : 34 verts ; `resample_quality`, trop long pour le lanceur, passe seul (307 sur 307, en direct et sur copie, deux moteurs). `midi_mute` sous Tracktion rate 2 à 5 comparaisons « bit pour bit », jamais les mêmes ; il en rate autant sans ce patch (2 et 3 sur deux passages).
- **Pour l'union** : le patch 0064 (E-MIX-18) touche aussi `ContainerClipNode` ; les deux branches moteur sont à réunir. `OBJVirtualAudioDevice.h` est aussi modifié par E-AUD-06 et E-MID-06.
