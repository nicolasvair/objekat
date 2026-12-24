# Export et marqueurs : modèle

Interface : [../interface/export.md](../interface/export.md) · Son : [../moteur/export.md](../moteur/export.md)

## Export

- **M-EXP-01** Formats, tous en stéréo : WAV et FLAC (16 ou 24 bits), MP3 (320 kbit/s constants), MP4 (image et son, si le projet a une image).
- **M-EXP-02** Fréquences : 44,1 à 96 kHz ; 44,1 ou 48 kHz pour MP3 et MP4. Le dither est à part de la profondeur.
- **M-EXP-03** Par défaut : MP3 à 44,1 kHz, puis le dernier format utilisé.
- **M-EXP-04** En arrière-plan, on exporte une copie figée au lancement ; le projet reste modifiable. En direct, il est verrouillé.
- **M-EXP-05** Un MP4 ne passe pas par la file.
- **M-EXP-06** La file n'est pas gardée à la fermeture de l'application.
- **M-EXP-07** Un export remplace le fichier, n'y ajoute jamais. Annulé, il ne laisse rien.
- **M-EXP-08** Exporter ne change rien au projet.

## Marqueurs

- **M-EXP-09** Une région dure au moins une seconde.
- **M-EXP-10** Un marqueur suit la couleur de sa ligne, sauf couleur choisie.
- **M-EXP-11** Les marqueurs d'un objet suivent sa matière : coupe, rognage, vitesse, inversion.
- **M-EXP-12** Une région traversée par la coupe d'un objet donne deux régions du même nom.
