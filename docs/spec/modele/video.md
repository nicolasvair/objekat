# Vidéo : modèle

Interface : [../interface/video.md](../interface/video.md) · Rendu : [../moteur/video.md](../moteur/video.md)

- **M-VID-01** Une image est un objet de la timeline, sans son, sans stem et sans envoi.
- **M-VID-02** Import de MP4 et MOV seulement, dans un projet enregistré. L'import est un seul pas d'annulation.
- **M-VID-03** La vidéo reste à sa place ; ses pistes audio sont extraites dans le projet, sans conversion chaque fois que c'est possible. Sinon, un WAV à la profondeur de la source : rien de perdu, rien d'inventé (un MP3 ou un AAC passe en 16 bits, pas en 24). **[écart E-VID-04]**
- **M-VID-04** Une image se ralentit, s'inverse et boucle comme un son, mais n'a pas de courbe de vitesse. Ces réglages ne touchent que l'image : les sons du même groupe ne suivent pas.
- **M-VID-05** Une image, ou un groupe qui en contient une, porte une chaîne d'effets image, avec branches, automatisable.
- **M-VID-06** Une LUT importée (`.cube`) est copiée dans le projet.
- **M-VID-07** Le datamosh revient à l'image propre : jamais, à la coupe, après un temps, une mesure ou quatre mesures.
- **M-VID-08** Consolider un groupe qui contient une image donne un seul fichier, image et son, qu'on peut rouvrir. ProRes 422 par défaut (LT, 422 ou HQ au choix) ; ProRes 4444 d'office s'il y a des trous ou des fondus à l'intérieur, pour garder la transparence. **[écart E-VID-03]**
- **M-VID-09** Zoom (largeur et hauteur, liées ou non), position et angle sont un effet image, Transformation : il se pose sur une image ou sur un groupe, et s'automatise comme les autres. **[écart E-VID-07]**
