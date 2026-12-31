# Écarts et questions

## Écarts : décidés, pas encore dans le code

Ceux du système de design : [ecarts_design.md](ecarts_design.md). Dans l'ordre où les faire :

- **E-MID-08** Éditeur MPE : la note se manipule hors de sa courbe, et son bloc est là où elle commence à sonner (I-MID-26, 27, 30, 34, 35, M-MID-38).
- **E-MID-13** Éditeur hors de son bloc : sa vue est indépendante de la timeline, et le focus décide qui reçoit les touches (I-MID-24, 43).
- **E-MID-09** Grille de hauteur : demi-tons, intervalles, fréquences, avec un vrai aimant (I-MID-28, 31, 33, 36, 37).
- **E-MID-10** Intervalles justes de la note sélectionnée, en vert, avec aimant (I-MID-38, 39, I-SYS-19).
- **E-MID-11** Clip de référence et clips qui le suivent (I-MID-40, 41, M-MID-39 à 44, S-MID-10).
- **E-MID-12** Accorder la référence par les ressorts, dans l'extension « Intervalles justes » (I-MID-42, M-MID-45, M-CTL-18).

## Questions : à trancher

Aucune pour le moment.

## Mis de côté

Voulu, à étudier avant de décider :

- Accorder à la référence ce qu'on joue en direct au clavier (S-MID-10). Possible, puisque les accords sont connus d'avance ; demande de corriger la note dans le moteur, à l'attaque.
- Boucles jugées sur le trajet réel du son (M-MIX-19, M-MIX-20) : deux groupes pourraient s'envoyer l'un à l'autre, et un aux envoyer dans un groupe voisin. Demande de changer l'ordre de calcul du moteur ; des envois muets d'anciens projets se mettraient à sonner.
- Effets audio ajoutés par une extension. Un programme à part est trop lent pour le son ; pistes : un petit langage audio exécuté par Objekat, ou un assemblage des plugins internes.
- Images dans les stems : un stem pourrait recevoir des images en plus du son, pour exporter la vidéo par couches (change M-MIX-07). Pas prioritaire.
- Changer la durée d'un son sans changer sa hauteur (S-EDI-05). Le moteur actuel n'a aucune bibliothèque pour cela ; il en faudrait une compatible AGPLv3.
- Taille et cadence de l'image réglées par projet, comme pour l'audio, avec un choix « auto » selon les fichiers utilisés (I-VID-08).
- Une touche qui pose un marqueur au curseur, ou à la tête de lecture pendant l'écoute (I-EXP-08). Touche à choisir.

## Vérifications à faire

- S-EDI-09 : une édition pendant la lecture n'ajoute rien aux objets non concernés.
- I-TIM-05 : relire les refus du reste de l'app (piano-roll, courbes, vidéo, entrées).
- I-TIM-19, 33 à 37 : à regarder à l'écran (curseurs, formes d'onde, pastilles, nom, fichier introuvable).
- S-MID-04 : mesurer le calage d'une prise sur une vraie carte, dans les deux cas d'écoute.
- M-MID-21 : débrancher une vraie carte pendant une prise.
- M-PLG-04 : écouter plusieurs instruments superposés sur un clip MIDI.
- S-PLG-08 : écouter ce qui se passe quand un réglage change la latence d'un plugin pendant la lecture.
- I-PLG-18 : la barre d'espace avec de vrais plugins ouverts.
- I-AUD-17, S-PLG-10 à 17 : essayer l'isolation avec de vrais plugins, fenêtres ouvertes (place, passage devant, touches), et une entrée écoutée à petit buffer.
- I-LIE-07, M-LIE-09, S-LIE-03, S-LIE-04 : essayer les choix de canal sur un câble et écouter la somme.
- I-LIE-03 : regarder à l'écran le repère des objets qui partagent un bac.
- S-LIE-05 : écouter un clip Melodyne, en lecture puis exporté.
- M-AUD-04 : débrancher une vraie carte de sortie pendant la lecture ; le son doit continuer sur une autre carte. Le refaire avec les entrées ouvertes sur une troisième carte.
- M-AUD-08 : verrouiller un casque Bluetooth en sortie, ouvrir puis fermer son micro, l'éteindre, le rallumer ; il doit être attendu, puis repris, et s'entendre.
- S-AUD-06 : mesurer les verrous courts du moteur (`contextLock`, échange du graphe) pendant une lecture chargée.
- S-EXP-01, 02, 05, 06 : relancer `scenario_render_latency_start.py` et `scenario_loudness.py` ; vérifier l'écrêtage à 0 dBFS sur un fichier relu.
- S-VID-01, S-VID-02 : essayer sur une vraie machine, image et son ensemble, puis avec une machine trop chargée.
- S-VID-05 : relancer `scenario_video_export.py` et comparer l'aperçu et le fichier à l'œil.
