# Écarts et questions

## Écarts : décidés, pas encore dans le code

Ceux du système de design : [ecarts_design.md](ecarts_design.md).

Tempo, dans l'ordre où les faire ; chaque étape sert seule :

- **E-TMP-02** Courbe de tempo et changements de mesure du projet : le modèle et la place des notes sont faits (`project.set_tempo_map`), restent l'interface (I-TMP-01 à 05), le dessin de la grille et l'aimant (M-TMP-05), et ce que reçoivent les plugins, l'image et Melodyne (S-TMP-02 à 08).
- **E-TMP-03** Tempo propre à un groupe : le modèle et la place des notes sont faits (`group.set_own_tempo`), restent l'interface (I-TMP-06 à 10) et ce que reçoivent les plugins, l'image et Melodyne (S-TMP-03, S-TMP-05 à 08).
- **E-PRJ-09** Déposer un projet dans un autre (I-PRJ-09 à 11, M-PRJ-21 à 27). Demande E-TMP-03.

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
- Donner au projet le tempo d'un groupe, à l'endroit où il est posé, pour que la règle suive ses mesures (I-TMP-09).
- Une touche qui pose un marqueur au curseur, ou à la tête de lecture pendant l'écoute (I-EXP-08). Touche à choisir.
- Multicanal (quad, 5.1, 7.1.4). Spec à cadrer avant tout code : objets mono ou stéréo placés dans l'espace, avec seulement les stems et le Main multicanaux, ou multicanal partout, fichiers et plugins compris ; panner et son automation ; conversions de largeur (objet stéréo dans un stem 5.1, plugin stéréo sur un signal 5.1) ; sorties, VU, sonie, export (change M-EXP-01, M-MIX-01, S-MIX-10). Côté moteur, chantier moyen ; première étape possible seule : passer à N canaux, son stéréo identique au bit près.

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
