# Tempo et mesures : moteur

Modèle : [../modele/tempo.md](../modele/tempo.md)

- **S-TMP-01** Notes et expressions sonnent à la place exacte que donne la carte de leur clip, rampes comprises, sans dérive, que la lecture parte du début ou du milieu. **[écart E-TMP-02]**
- **S-TMP-02** Le tempo ne change jamais un son : ni vitesse, ni hauteur.
- **S-TMP-03** Un plugin reçoit le tempo, la mesure et la position de la carte que suit son objet. Un groupe qui a son tempo le donne à ses propres plugins, à ceux de ses envois et à tout ce qu'il contient ; la position y part de sa mesure 1. Les stems, le Main et les entrées suivent le projet. **[écart E-TMP-02, E-TMP-03]**
- **S-TMP-04** Pendant une rampe, un plugin reçoit le tempo du début de chaque bloc audio, avec une position exacte. C'est la seule exception à S-MIX-28. **[écart E-TMP-02]**
- **S-TMP-05** Dans un groupe en boucle qui a son tempo, la position donnée aux plugins repart à chaque tour ; sans tempo propre, elle continue avec le projet. Les plugins ne redémarrent dans aucun des deux cas (S-GRP-05). **[écart E-TMP-03]**
- **S-TMP-06** Lecture, export, consolidation et plugins isolés suivent la même carte. **[écart E-TMP-02, E-TMP-03]**
- **S-TMP-07** Côté image, `bpm` (S-HYD-03) et les temps du datamosh (M-VID-07) suivent la carte de l'objet. **[écart E-TMP-02, E-TMP-03]**
- **S-TMP-08** Melodyne montre le tempo de la carte que suit son objet. Ses retouches et leur son ne changent pas. **[écart E-TMP-02, E-TMP-03]**
