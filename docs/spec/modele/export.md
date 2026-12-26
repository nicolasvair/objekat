# Export et marqueurs : modèle

Interface : [../interface/export.md](../interface/export.md) · Son : [../moteur/export.md](../moteur/export.md)

## Export

- **M-EXP-01** Formats, tous en stéréo : WAV et FLAC (16 ou 24 bits), MP3 (320 kbit/s constants), et, si le projet a une image, MP4 (H.264 ou H.265, son en AAC) ou MOV (ProRes 422, son en 24 bits non compressé). **[écart E-VID-08]**
- **M-EXP-02** Fréquences : 44,1 à 96 kHz ; 44,1 ou 48 kHz pour MP3, MP4 et MOV. Le dither est à part de la profondeur.
- **M-EXP-03** Par défaut : MP3 à 44,1 kHz, puis le dernier format utilisé.
- **M-EXP-04** En arrière-plan, on exporte une copie figée au lancement ; le projet reste modifiable. En direct, il est verrouillé : la fenêtre d'export le bloque (I-EXP-11).
- **M-EXP-05** Une vidéo passe par la file comme un son : son image est figée au lancement, le projet reste modifiable. **[écart E-VID-09]**
- **M-EXP-06** La file n'est pas gardée à la fermeture de l'application.
- **M-EXP-07** Un export remplace le fichier, n'y ajoute jamais. Annulé, il ne laisse rien.
- **M-EXP-08** Exporter ne change rien à ce qu'on entend. La portée IN–OUT est la boucle de lecture : la choisir sans boucle en crée une. Les derniers réglages d'export sont retenus.
- **M-EXP-13** Deux exports ne peuvent pas viser le même fichier : la file refuse le second, et un export de régions refuse deux régions qui donneraient le même nom. **[écart E-EXP-05]**
- **M-EXP-14** « Projet entier » va de zéro à la fin du dernier objet, puis laisse finir les queues jusqu'au silence, 10 secondes au plus. Un bus infini ne compte pas dans la fin. **[écart E-EXP-06]**

## Marqueurs

- **M-EXP-09** Une région dure au moins une seconde. Elle n'existe que dans la bande : un objet ne porte que des marqueurs. **[écart E-EXP-07]**
- **M-EXP-10** Un marqueur de la bande suit la couleur de sa ligne, sauf couleur choisie.
- **M-EXP-11** Les marqueurs d'un objet suivent sa matière : coupe, rognage, vitesse, inversion.
