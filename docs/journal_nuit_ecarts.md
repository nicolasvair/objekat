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
