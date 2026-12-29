# Écarts délicats : essais à faire à la main

Du moins risqué au plus risqué. Une fiche par écart : ce qui change, le danger, ce que la nuit doit prouver, ce que **toi** tu essaies.
Travaille sur une **copie** d'un vrai projet. Si un essai échoue, note l'heure et le dernier geste.

Suivi : ☐ pas essayé · ✅ bon · ❌ problème.

---

## 1. E-VID-03 — Consolider une vidéo

**Change** : consolider un groupe avec une image donne un fichier ProRes, image et son.
**Danger** : image décalée du son, couleurs changées, trou devenu noir au lieu de transparent.
**La nuit prouve** : première, dernière et une image du milieu identiques à l'aperçu ; durée juste ; rouvrir rend le groupe d'origine.

**Tes essais**
- ☐ Vidéo où l'on voit parler : consolider, vérifier la synchro au début **et à la fin**.
- ☐ Groupe avec un trou entre deux plans, posé au-dessus d'une autre vidéo : on doit voir l'autre dans le trou.
- ☐ Fondu entre deux plans à l'intérieur : même fondu après.
- ☐ Comparer les couleurs avant et après, sur un visage et dans les noirs.
- ☐ Rouvrir, changer un effet, refermer. Puis ⌘Z jusqu'au début.

**Fait par la nuit** (branche `delicat/E-VID-03`) : mêmes numéros d'image au début, au milieu et à la fin ; couleurs à moins de 2/255 (arrondi du ProRes) ; trous et fondus transparents ; consolidé dans un consolidé ; Hydra seul ; ⌘Z jusqu'au début puis tout refaire ; gestes au hasard comparés à une vidéo non consolidée ; arrêt pendant l'écriture ; nettoyage, copie, FLAC. **Change du plan** : deux fichiers du même nom, le `.wav` et un `.mov` complet, parce que le moteur ne sait pas lire le son d'un `.mov`. **Pas prouvé** : rien vu à l'écran (vignettes au-dessus de l'onde, réglage au menu), synchro à l'oreille.

## 2. E-VID-09 — Vidéo dans la file d'export

**Change** : on peut modifier le projet pendant l'export.
**Danger** : une modification faite pendant l'export se retrouve dans le fichier.
**La nuit prouve** : même fichier avec et sans modifications pendant l'export.

**Tes essais**
- ☐ Lancer un export d'au moins une minute, puis supprimer un plan, changer un effet, changer d'onglet. Le fichier doit montrer le projet d'avant.
- ☐ Mettre une vidéo et un son dans la file, les réordonner, annuler la vidéo en cours : le son sort quand même.
- ☐ Lire le projet pendant l'export : le son ne craque pas.

**Fait par la nuit** (branche `delicat/E-VID-09`) : image et son identiques à l'octet, le projet modifié au hasard pendant l'attente ou l'écriture, onglet changé ; vidéo annulée, le son derrière sort ; régions ; rien ne traîne dans le dossier. **Pas prouvé** : la lecture qui craque ou non pendant l'export (à l'oreille), la fenêtre d'export.

## 3. E-MIX-18 et E-MIX-19 — Les envois suivent volume, pan et groupes

**Change** : un envoi suit le volume et le pan de l'objet et de ses groupes, sauf si son bouton le coupe.
**Danger** : un ancien projet qui ne sonne plus pareil.
**La nuit prouve** : niveaux mesurés pour chaque point de prise, avec et sans suivi, à 0, 1 et 2 groupes ; les anciens envois d'avant volume gardent leur son.

**Tes essais**
- ☐ Exporter un vrai projet avec l'ancienne version, puis avec la nouvelle, et comparer à l'oreille les réverbes.
- ☐ Le message à l'ouverture liste bien les objets dont la réverbe a changé, et pas les autres.
- ☐ Voix dans un groupe, réverbe dehors : baisser le groupe baisse la réverbe. Couper le suivi : elle ne bouge plus.
- ☐ Fondu de sortie sur le groupe : la réverbe s'éteint avec lui.
- ☐ Bouger volume et pan en lecture : pas de clic.

**Fait par la nuit** : codé dans les deux moteurs, branche locale `delicat/E-MIX-18` (patch moteur 0064, publié).
Prouvé sur exports : 3 points de prise × suivi ou non × 0, 1, 2 groupes, valeurs et courbes, bords et fondus, groupe en boucle, aux dans le groupe du dessus, plugins sur l'envoi, solo de l'aux, groupe muet, export en arrière-plan ; un projet au format 56 ; gestes au hasard défaits et refaits.
Pas prouvé : l'absence de clic en lecture, l'aspect du bouton et du message.
Changé par rapport au plan : un ancien projet peut aussi sonner autrement là où un envoi porte des plugins (ils passent maintenant avant le volume) ou sort d'un groupe qui a un fondu ou coupe l'objet ; le message liste ces objets.

## 4. E-GRP-07 — Couper un groupe en boucle

**Change** : le contenu garde son ordre ; ce qui précède le nouveau bord reste là, caché.
**Danger** : le morceau de droite joue le motif décalé.
**La nuit prouve** : le son est le même avant et après la coupe, à toute position, dans un groupe imbriqué aussi.

**Tes essais**
- ☐ Boucle de batterie, 4 tours : couper au milieu du 3ᵉ. Rien ne change à l'oreille.
- ☐ Ouvrir le morceau de droite : les objets sont dans le même ordre que l'original.
- ☐ Tirer les deux bords du morceau, le recouper, déplacer sa partie droite.
- ☐ Changer la vitesse d'un enfant, puis couper.

**Fait par la nuit** : codé, branche `delicat/E-GRP-07`.
Prouvé sur exports, deux moteurs : coupe à toute position, IN avant, dans et après le bord, deux enfants, sous-groupe coupé par son parent, enfant à vitesse 1,5, recoupes, bords tirés, morceau déplacé, tête retirée, objet posé dedans, projet rouvert ; 20 coupes au hasard, annulées puis refaites. Le contenu des deux morceaux est identique, dans le même ordre.
Pas prouvé : l'aspect du morceau de droite ouvert.
Ajouté au plan : poser un objet au milieu d'un groupe en boucle ne troue plus son contenu ; dissoudre un morceau de droite rend le motif entier.

## 5. E-PRJ-04 — Disque débranché puis rebranché

**Change** : Melodyne, consolidés et vidéos reviennent sans rouvrir le projet.
**Danger** : plantage, retouches Melodyne perdues.
**La nuit prouve** : sur une image disque montée puis éjectée ; pas sur un vrai disque.

**Tes essais**
- ☐ Projet sur un disque externe avec un clip Melodyne retouché, un consolidé et une vidéo : éjecter depuis le Finder, rebrancher. Tout rejoue, retouches comprises.
- ☐ Débrancher le câble **sans** éjecter, pendant la lecture : l'app ne plante pas.
- ☐ Éjecter pendant un export : refusé, avec la raison.
- ☐ Enregistrer le projet disque absent, puis rebrancher.

**Fait par la nuit** : codé, sur `delicat/E-PRJ-04` (partie de `delicat/E-VID-03`).
- Prouvé sur une image disque qui porte tout le projet, avec les deux moteurs : éjectée au repos, arrachée au repos et en lecture, absente à l'ouverture. Au retour, son et images identiques : clip simple, Melodyne seul et dans un groupe, consolidé, exemplaire inversé et accéléré, exemplaire en boucle, vidéo, consolidé avec image.
- Prouvé : disque absent, enregistrer sur ce disque est refusé et annoncé ; enregistrer un projet du Mac dont les sons sont sur le disque garde tout. Annuler et refaire marchent par-dessus un aller-retour.
- Pas prouvé : un vrai disque, un vrai câble. Des retouches faites à la main dans Melodyne : l'essai relit l'analyse, pas une note déplacée. L'aperçu vidéo n'a été vu par personne.

## 6. E-PRJ-06 — Changer d'onglet pendant un travail

**Change** : consolider, éditer un consolidé ou importer une vidéo n'empêche plus de changer d'onglet.
**Danger** : le résultat arrive dans le mauvais projet.
**La nuit prouve** : chaque travail fini dans son onglet, l'autre fichier de projet inchangé octet pour octet.

**Tes essais**
- ☐ Consolider un long groupe, passer dans l'autre onglet, y couper et déplacer, revenir : le consolidé est dans le premier.
- ☐ Même chose avec un import vidéo.
- ☐ Ouvrir un consolidé, le modifier, changer d'onglet, revenir : il est resté ouvert, avec les modifications.
- ☐ Fermer l'onglet pendant le travail : que se passe-t-il, est-ce clair ?
- ☐ Deux onglets qui sont deux versions du **même** projet.

**Fait par la nuit** : sur les deux moteurs, `scenario_tab_work.py`.
- Prouvé : consolidation, fermeture d'un consolidé, recalculs en chaîne et import vidéo finissent dans leur projet ; l'autre fichier, enregistré de nouveau, est identique octet pour octet ; le son est celui du même travail sans changement d'onglet.
- Prouvé : un consolidé ouvert, même dans un autre, est retrouvé ouvert avec ses modifications ; enregistrer, fermer, abandonner, ⌘Z marchent après le retour.
- Prouvé : trois suites de 26 gestes au hasard sur deux projets, avec et sans changement d'onglet, donnent les mêmes projets et les mêmes sons, puis tout annuler et tout refaire aussi.
- Prouvé : deux versions du même projet ne se mélangent pas. Le même objet n'est pas consolidé dans les deux en même temps : la seconde demande est refusée, avec un message.
- Fermer l'onglet pendant le travail est **refusé**, avec un message. Le résultat est posé au retour dans l'onglet, pas avant.
- Pas prouvé : l'écran (messages, points sur les onglets, consolidé retrouvé ouvert), et de vrais plugins lourds dans l'onglet quitté.
- Changé par rapport au plan : éjecter un disque et nettoyer le dossier attendent aussi le travail d'un autre onglet.

## 7. E-EDI-04 — Un réglage dans un plugin devient un pas de ⌘Z

**Change** : bouger un bouton dans la fenêtre d'un plugin s'annule seul.
**Danger** : trop de pas, ou un ⌘Z qui remet le plugin dans un état faux.
**La nuit prouve** : un geste = un pas, avec plusieurs plugins Audio Unit et VST3 ; état relu après annuler et refaire.

**Tes essais**
- ☐ Avec **tes** plugins habituels : tourner un bouton, déplacer un objet, tourner un autre bouton, puis trois ⌘Z. Chaque pas défait un seul geste.
- ☐ Changer de preset dans la fenêtre du plugin, puis ⌘Z.
- ☐ Ouvrir une fenêtre sans rien toucher : aucun pas ajouté. Attention aux plugins qui bougent seuls (analyseurs, LFO).
- ☐ Plugin dans un FX link : ⌘Z le remet sur tous les objets.
- ☐ Noter les plugins qui n'annoncent pas leurs changements.

**Fait par la nuit** : sur les deux moteurs, sans fenêtre (le plugin annonce ce que sa fenêtre lui fait annoncer).
- Prouvé : un geste = un pas ; bouton, déplacement, bouton puis trois ⌘Z ; ⌘Z juste après le geste ; preset ; fenêtre ouverte sans toucher ; plugin qui bouge seul ; FX link (tous les objets reviennent) ; bus, groupe, consolidé ouvert ; gestes au hasard, tout annuler puis tout refaire = même projet.
- Avec : trois effets d'Apple, Pro-Q 4 (AU et VST3), ValhallaVintageVerb (AU et VST3), Faraday Limiter (VST3), EchoBoyJr (VST3).
- Pas prouvé : une vraie souris dans une vraie fenêtre. Devil-Loc n'expose aucun réglage : à essayer à la main, avec les UAD.
- Commence par un VST3 FabFilter, lecture arrêtée : tourner, enregistrer, rouvrir.

## 8. E-AUD-06 — Cadenas des réglages audio

**Change** : carte, entrée, fréquence et taille de bloc peuvent être liées au projet.
**Danger** : l'app ne joue plus sans qu'on comprenne pourquoi, ou change ta carte toute seule.
**La nuit prouve** : sur carte simulée seulement.

**Tes essais**
- ☐ Verrouiller l'Apollo, fermer, l'éteindre, rouvrir : le projet s'ouvre, se modifie, ne joue pas, et le dit. L'allumer : elle est reprise.
- ☐ L'éteindre pendant la lecture d'un projet verrouillé, puis d'un projet qui ne l'est pas.
- ☐ Retirer le cadenas carte absente : on peut en choisir une autre.
- ☐ Deux onglets, 44,1 et 48 kHz verrouillés : passer de l'un à l'autre en lecture.
- ☐ Exporter carte absente : l'export doit marcher.
- ☐ Après tout ça, Réglages Système ▸ Son : rien n'a changé tout seul, sauf la fréquence de la carte verrouillée.
- ☐ Le cadenas presque transparent se voit-il assez ?

**Fait par la nuit** : sur carte simulée, sur les deux moteurs. Aucune vraie carte touchée.
- Prouvé : les quatre réglages écrits et repris ; ancien projet sans cadenas ; onglets à 44,1 et 96 kHz et onglet libre ; carte retirée en lecture (silence, dit, aucune autre prise), projet modifié, exporté (même fichier) et enregistré sans elle, reprise à son retour ; ouverture sans elle ; cadenas retiré ; entrée absente ; suites de cadenas, d'onglets et de débranchements au hasard, puis réglages de la machine rendus.
- Pas prouvé : une vraie carte qui met du temps à revenir (cinq essais, un par seconde), une carte Bluetooth, le menu et le cadenas à l'écran, les Réglages Système.
- Commence par l'Apollo éteinte pendant la lecture d'un projet verrouillé.

## 9. E-MID-06 — Calage des prises

**Change** : une prise tombe juste, que tu t'écoutes par l'entrée ou par le groupe.
**Danger** : toutes les prises décalées de quelques millièmes de seconde.
**La nuit prouve** : décalage mesuré sur carte simulée, à 64, 256 et 1024, avec et sans plugin à latence dans le groupe.

**Tes essais**, sur l'Apollo
- ☐ Câble de la sortie vers l'entrée, enregistrer un clic du projet : la prise doit tomber sur le clic, en zoomant au maximum. À 64 puis à 1024.
- ☐ Même essai en s'écoutant par le groupe, avec un plugin à latence dedans.
- ☐ Jouer vraiment avec un clic, par l'entrée puis par le groupe : la prise sonne comme ce que tu as joué.
- ☐ Clavier MIDI : les deux mêmes essais.
- ☐ En boucle, trois tours : le 2ᵉ et le 3ᵉ sont calés comme le 1ᵉʳ.

**Fait par la nuit** : sur carte simulée, sur les deux moteurs, à 64, 256 et 1024.
- Audio, déjà juste : le clic revenu par le câble tombe à l'échantillon près, sans écoute, par l'entrée, par le groupe, par les deux, avec 20 ms de latence dans le groupe et dans l'entrée, à l'arrêt, en lecture et sur trois tours de boucle.
- MIDI, corrigé sous Tracktion : les notes tombaient trop tard de la latence de sortie de la carte, tampon non compris (2 ms sur la carte simulée, 20 ms avec une sortie lente ; bien plus sur du Bluetooth). Elles tombent maintenant à moins de 0,6 ms du clic entendu, sur les deux moteurs.
- Pas prouvé : une vraie carte, qui peut annoncer une latence fausse ; un vrai clavier, qui a son propre retard.
- Commence par le clavier MIDI, au casque, puis avec une sortie Bluetooth.


## 10. E-EDI-07 — Couper pendant la lecture, sans silence

**Change** : une coupe en lecture ne s'entend plus.
**Danger** : clic, son doublé, plugins relancés, plantage.
**La nuit prouve** : avec la coupe et sans, le son est le même, sur 100 coupes à des moments au hasard.

**Tes essais**
- ☐ Son tenu (nappe, note longue) : le couper 10 fois en lecture, juste devant la tête, puis juste derrière. Rien ne s'entend.
- ☐ Même chose avec une réverbe longue sur l'objet.
- ☐ Avec un clip MIDI et un instrument : la note tenue.
- ☐ Sur ton projet le plus lourd, à la plus petite taille de bloc.
- ☐ ⌘Z en lecture juste après.

**Fait par la nuit** : codé, branche locale `delicat/E-EDI-07` (patch moteur 0065, publié). Seul le moteur Tracktion était en faute ; le Rust était déjà exact.
Prouvé sur la sortie de la carte simulée, à l'échantillon près contre la même lecture sans coupe : environ 300 coupes par moteur, devant et derrière la tête, blocs de 64, 256 et 1024 ; son simple, vitesse 1,07, fichier 44,1 kHz, boucle, son inversé, groupe, groupe dans un projet de 150 groupes, ⌘Z après chaque coupe. Et sur export : 25 coupes donnent le même fichier.
Pas prouvé : la note MIDI tenue, une réverbe (le plugin du morceau droit est une copie neuve, sa queue ne passe pas la coupe), une courbe de vitesse, une vraie carte, un gros projet réel.

## 11. E-GRP-06 — Boucle, inversion et courbe de vitesse ensemble

**Change** : un clip peut porter les trois à la fois.
**Danger** : tour qui dérive, clic à la jointure, forme d'onde différente du son.
**La nuit prouve** : les 8 combinaisons, 10 tours, à l'échantillon près contre un calcul fait à part.

**Tes essais**
- ☐ Boucle de batterie : inverser. Les tours restent calés sur la grille.
- ☐ Ajouter une courbe de vitesse qui descend : elle suit le bloc, elle ne recommence pas à chaque tour.
- ☐ Tirer les bords, déplacer les repères bleus, couper au milieu d'un tour.
- ☐ La forme d'onde montre-t-elle bien ce qu'on entend ?
- ☐ Consolider le tout : même son.

**Fait par la nuit** : codé, branche locale `delicat/E-GRP-06` (partie de `delicat/E-EDI-07` ; patch moteur 0066, publié).
Prouvé sur des exports relus, deux moteurs, contre un calcul Python à part : les 8 combinaisons sur 10 tours (et à 0,5, 1,07 et 1,5) ; bords tirés, repères déplacés, coupes, zones supprimées ou collées, clip recouvert, dans un groupe, dans un groupe en boucle, sous le zéro, enregistré puis rouvert, consolidé et rouvert ; lecture sur la carte simulée ; 6 séries de 30 gestes au hasard, tout annulé puis tout refait : même projet, même son. Le modèle de la forme d'onde dit la même place du fichier que le calcul, au repos et pendant qu'on tire un bord.
Pas prouvé : le dessin lui-même (rien n'a été regardé), l'écoute, une vraie carte. Les 48 échantillons de fichier de chaque côté d'une jointure de tour (96 pour un consolidé et aux bouts du fichier) sont laissés de côté : les deux moteurs y arrondissent le saut.

## 12. E-EDI-06 — ⌘Z dans un consolidé ouvert

**Change** : ⌘Z défait un seul pas, sans refermer.
**Danger** : le plus sournois. Le contenu, les autres exemplaires et le projet peuvent ne plus dire la même chose, et l'enregistrement garde l'erreur.
**La nuit prouve** : suites de gestes au hasard, puis tout annuler : projet identique à celui d'avant l'ouverture ; tout refaire : identique à la fin.

**Tes essais**
- ☐ Trois exemplaires. En ouvrir un, faire 5 gestes, 2 ⌘Z : les deux autres suivent en direct.
- ☐ Tout annuler, puis encore un ⌘Z : que se passe-t-il à l'ouverture, est-ce naturel ?
- ☐ Fermer avec « Partout », puis ⌘Z. Recommencer avec « Variante ».
- ☐ Un consolidé **dans** un consolidé : modifier le plus profond, ⌘Z à chaque étage.
- ☐ Toucher un plugin à l'intérieur, puis ⌘Z.
- ☐ Échap après des ⌘Z : la question ne vient que s'il reste des modifications.
- ☐ Enregistrer, rouvrir le projet : même son, mêmes exemplaires.

**Fait par la nuit** : codé, branche locale `delicat/E-EDI-06`. Tout annuler puis encore un ⌘Z referme l'objet, comme avant l'ouverture ; ⌘⇧Z le rouvre. Seize suites de gestes au hasard, identiques à l'aller et au retour, sur les deux moteurs.

## 13. E-CTL-04 et E-CTL-05 — Extensions qui restent

**Change** : une extension peut ajouter un outil ou un panneau permanent ; absente, ce qui vient d'elle reste dans le projet, grisé.
**Danger** : une extension qui plante bloque l'app, une touche volée à Objekat, des données perdues.
**La nuit prouve** : extension tuée en plein travail ; projet ouvert, enregistré et rouvert sans elle, données identiques.

**Tes essais**
- ☐ L'outil d'exemple : le prendre avec sa touche, s'en servir, en sortir avec Échap.
- ☐ Le panneau : le laisser ouvert en travaillant, fermer et rouvrir l'app.
- ☐ Retirer l'extension, ouvrir le projet, enregistrer, la remettre : rien n'est perdu.
- ☐ Deux extensions qui veulent la même touche.
- ☐ Le geste est-il celui que tu imaginais ? C'est le moment de le dire, avant d'en écrire d'autres.

**Fait par la nuit** : codé, branche locale `delicat/E-CTL-04`. Deux exemples à copier dans le dossier des extensions : `tools/example-tool-extension` (touche N, numérote les objets cliqués) et `tools/example-panel-extension` (une liste à cocher, gardée dans le projet). Prouvé sur les deux moteurs, sans fenêtre : extension tuée, bloquée ou incohérente ; projet enregistré sans elle, mêmes données au retour ; deux extensions pour une touche. Pas prouvé : le bouton, la fenêtre du panneau et le vrai clic, jamais vus.

## 14. E-AUD-07 — Sorties et latence complexe

**Change** : le Main et les stems choisissent leur sortie. Avec « Latence complexe », les entrées, le Main et les stems sortis sur la carte ont chacun leur latence.
**Danger** : prises mal calées, clic quand on allume ou coupe une écoute, stems décalés entre eux.
**À prouver au moment de coder**, sur carte simulée : option allumée ou éteinte, même son exporté et même place des prises ; retard de l'écoute égal à celui affiché.

**Tes essais**, sur l'Apollo
- ☐ Projet lourd, carte à 32 ou 64, Main à 1024 : la lecture ne craque pas et tu t'entends sans retard gênant.
- ☐ Chanter à travers un groupe avec plugins, en lecture puis à l'arrêt. Allumer et couper l'écoute en lecture : pas de clic.
- ☐ Survoler le haut-parleur : le retard annoncé correspond à ce que tu sens. Poser un limiteur sur le Main : il est désigné.
- ☐ Enregistrer un clic par câble : la prise tombe sur le clic.
- ☐ Stem sorti sur 3-4 (casque), avec une autre latence : il reste calé sur le Main.
- ☐ Bouger un volume en lecture, Main à 1024 : le petit retard est-il acceptable ?
- ☐ Changer la latence du Main, puis celle des entrées, en lecture.
- ☐ Main sur 3-4, puis ouvrir le projet sur les haut-parleurs du Mac : il sort par 1-2 et le dit.

**Fait** : codé le 29 décembre 2026, option éteinte par défaut. Prouvé sur carte simulée (`tools/scenario_complex_latency.py`, `scenario_take_alignment.py … complex:N`, `tools/moteur-rust-proto/check_latences.py`). Jamais écouté, jamais vu à l'écran. Changer une latence coupe le son quelques millisecondes et arrête les queues de réverbération ; sorties, latences et option sont refusées pendant un enregistrement.

## 15. E-MID-07 — Groupes d'entrées

**Change** : dans l'onglet Entrées, une paire prend la place de ses deux entrées, et plusieurs entrées peuvent faire un groupe, avec son écoute et ses effets.
**Danger** : une entrée entendue deux fois ou pas du tout, des effets perdus en groupant, une prise au mauvais endroit.

**Tes essais**
- ☐ Sélectionner plusieurs entrées, ⌘G ; puis la même chose au clic droit. Ouvrir, fermer, renommer (⌘R), dissoudre.
- ☐ Lier 1-2 dans la liste et 2-3 dans le groupe.
- ☐ Écouter le groupe, puis une seule de ses entrées. Mettre un effet sur l'entrée, un autre sur le groupe.
- ☐ Glisser le groupe sur la timeline : le fantôme, puis le groupe ouvert, une zone par ligne.
- ☐ Son [ o ] arme tout, son haut-parleur fait tout entendre. Enregistrer, puis annuler : tout part d'un coup.
- ☐ Un ancien projet où 1-2 et 2-3 étaient réunies ensemble : seule 1-2 reste.

**Fait** : codé le 29 décembre 2026, format 59. Prouvé sur carte simulée (`tools/scenario_input_groups.py`). Jamais écouté, jamais vu à l'écran. Rien ne s'entend dans un groupe neuf tant qu'on ne l'a pas demandé ; un groupe d'entrées ne se pose pas sur un groupe existant.
