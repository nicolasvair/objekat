# Cartes son et transport : moteur

Modèle : [../modele/audio.md](../modele/audio.md)

- **S-AUD-01** Bouger la boucle pendant la lecture agit tout de suite, sans saut de la tête.
- **S-AUD-02** Une tête placée après la fin de la boucle continue tout droit.
- **S-AUD-03** Le passage du point de boucle est à l'échantillon près.
- **S-AUD-04** Aucun rééchantillonnage silencieux entre l'application et la carte. Exception : une entrée prise sur une autre carte est calée en continu sur l'horloge de la sortie.
- **S-AUD-05** Changer de carte ou de fréquence garde le projet, les plugins et leurs réglages. En lecture, le son se coupe un instant puis reprend.
- **S-AUD-06** Le calcul audio n'attend jamais le disque, l'interface ni un verrou. Un fichier pas encore prêt donne du silence. Au-delà de 98 % de la charge possible, le son est coupé un court instant, et la pastille le signale (I-AUD-08).
- **S-AUD-07** Latence séparée : une entrée écoutée, et tout ce qu'elle traverse (son groupe, son stem, le Main), est calculée à la latence de la carte. Le reste est calculé en avance, à la latence de session. Un plugin à latence sur ce chemin ajoute la sienne à l'écoute. **[écart E-AUD-07]**
- **S-AUD-08** Séparer les latences ne change ni le son, ni la place d'une prise, ni l'alignement entre stems : seulement le retard de l'écoute, et la charge que la machine supporte. Un réglage fait en lecture s'entend avec le retard de la session. **[écart E-AUD-07]**
