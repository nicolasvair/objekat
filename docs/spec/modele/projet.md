# Projet et fichiers : modèle

Interface : [../interface/projet.md](../interface/projet.md)

## Dossier

- **M-PRJ-01** Un projet est un dossier : `samples/`, `waveforms/`, et un fichier `.objekat` par version. Les anciens projets en `.json` s'ouvrent et gardent leur nom. Un dossier déplacé pendant que le projet est ouvert est suivi ; un dossier disparu n'est jamais recréé sans demande.
- **M-PRJ-02** Enregistrer sous un autre nom dans le même dossier crée une version qui partage les fichiers.
- **M-PRJ-03** Aucune version ni sauvegarde automatique.
- **M-PRJ-04** Un fichier importé reste où il est ; le projet y fait référence. Seuls sont écrits dans le projet : prises, consolidés, sons de vidéos, FLAC convertis, tables de couleur (LUT).
- **M-PRJ-05** Coller depuis un autre projet ne copie pas les fichiers.

## Format

- **M-PRJ-06** Le fichier est du JSON lisible, avec un numéro de format.
- **M-PRJ-07** Un projet ancien s'ouvre et est converti ; il n'est réécrit qu'à l'enregistrement.
- **M-PRJ-08** Les formats jusqu'à 24 ne s'ouvrent plus.
- **M-PRJ-09** Un projet d'un format plus récent que l'application s'ouvre après un avertissement. ⌘S ouvre alors « Enregistrer sous » : le fichier d'origine ne peut pas être écrasé.
- **M-PRJ-10** Enregistrer ne laisse jamais un fichier à moitié écrit.
- **M-PRJ-19** Un enregistrement qui échoue est toujours annoncé, avec sa raison. Le fichier déjà sur le disque reste entier et le projet reste modifié.

## Fichiers qui bougent

- **M-PRJ-11** Fichier introuvable : l'objet reste, muet, avec tous ses réglages.
- **M-PRJ-12** Fichier modifié par une autre application : rechargé sans rien demander, hors annulation. Vérifié à l'ouverture, au retour dans Objekat et au retour dans l'onglet ; pendant la lecture, il attend l'arrêt. Un objet Melodyne n'est pas rechargé, pour garder ses retouches.
- **M-PRJ-13** Disque éjecté : Objekat lâche ses fichiers, les objets deviennent muets et reviennent tous au rebranchement, Melodyne, consolidés et vidéos compris. Pendant un export, un rendu, un chargement ou un enregistrement qui lit ce disque, l'éjection est refusée.
- **M-PRJ-14** Rien n'est effacé pour de bon : le nettoyage met à la corbeille.
- **M-PRJ-15** Les WAV du dossier du projet se convertissent en FLAC à la demande seulement, pour archiver ou envoyer le projet. Un 16 ou 24 bits reste identique ; un 32 bits flottant devient un FLAC 24 bits, à un pas près. Un fichier que la conversion abîmerait reste en WAV. Les WAV d'origine restent en place.

## Onglets

- **M-PRJ-16** Un seul projet joue à la fois.
- **M-PRJ-17** Changer d'onglet est refusé pendant : export direct, préparation d'un export en arrière-plan, enregistrement, chargement.
- **M-PRJ-20** Un travail en cours continue dans son onglet et s'y applique, même si on est ailleurs. Un consolidé en cours d'édition est retrouvé ouvert.
- **M-PRJ-18** Copier-coller marche entre onglets : envois, clés et bacs suivent quand ils font partie de la copie. Un envoi dont la destination n'est pas copiée est retiré, avec ses plugins et sa courbe, et un message dit combien. Tout arrive sur le Main. Les notes MIDI gardent leurs mesures, pas leur durée en secondes. Exception : un groupe qui a son tempo le garde (M-TMP-15) **[écart E-TMP-03]**.

## Projet déposé dans un autre

- **M-PRJ-21** Le projet déposé devient un groupe ordinaire, copie de sa version enregistrée : le modifier ne change pas l'original, et l'inverse non plus. Ses fichiers restent à leur place (M-PRJ-05). Le dépôt est un seul pas d'annulation. **[écart E-PRJ-09]**
- **M-PRJ-22** Le groupe porte la carte de tempo du projet, même si elle est égale à celle de l'endroit. Tout y garde sa place à la seconde près, quelle que soit la grille. **[écart E-PRJ-09]**
- **M-PRJ-23** Les objets du Main sont directement dans le groupe. Chaque autre stem qui a des objets devient un sous-groupe, dans l'ordre des stems, avec son nom, sa couleur, ses plugins et son mute. Les plugins du Main vont sur le groupe. Un stem sorti directement sur la carte perd cette sortie ; un stem sans sortie devient un sous-groupe muet. Les deux sont signalés. **[écart E-PRJ-09]**
- **M-PRJ-24** Le groupe va du zéro du projet à la fin de son dernier objet. S'il contient un infini, ou si un stem ou le Main a des plugins, 10 secondes s'ajoutent pour les résonances. Un infini prend la durée du groupe et n'est plus infini (M-GRP-12) ; c'est signalé. **[écart E-PRJ-09]**
- **M-PRJ-25** Envois, clés, FX link et consolidés suivent, sans lien avec l'original. Un envoi ou une clé que la mise en groupes rend impossible est gardé, éteint, avec sa raison (M-MIX-22, M-MIX-29) ; c'est signalé. **[écart E-PRJ-09]**
- **M-PRJ-26** Les marqueurs deviennent ceux du groupe ; une région devient un marqueur à son début, à son nom. Les commentaires entrent dans le groupe. Une zone d'enregistrement perd son entrée. Restent dehors : entrées, liens de contrôleurs, scripts, réglages audio verrouillés, réglages d'export. **[écart E-PRJ-09]**
- **M-PRJ-27** Un projet ancien est converti au dépôt, sans être réécrit. Un projet trop ancien (M-PRJ-08), ou d'un format plus récent que l'application, est refusé avec la raison. **[écart E-PRJ-09]**
