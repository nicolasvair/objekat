# Cartes son et transport : moteur

Modèle : [../modele/audio.md](../modele/audio.md)

- **S-AUD-01** Bouger la boucle pendant la lecture agit tout de suite, sans saut de la tête.
- **S-AUD-02** Une tête placée après la fin de la boucle continue tout droit.
- **S-AUD-03** Le passage du point de boucle est à l'échantillon près.
- **S-AUD-04** Aucun rééchantillonnage silencieux entre l'application et la carte. Exception : une entrée prise sur une autre carte est calée en continu sur l'horloge de la sortie.
- **S-AUD-05** Changer de carte ou de fréquence garde le projet, les plugins et leurs réglages. En lecture, le son se coupe un instant puis reprend.
- **S-AUD-06** Le calcul audio n'attend jamais le disque, l'interface ni un verrou. Un fichier pas encore prêt donne du silence. Au-delà de 98 % de la charge possible, le son est coupé un court instant, et la pastille le signale (I-AUD-08).
- **S-AUD-07** Une entrée écoutée, et tout ce qu'elle traverse (son groupe, son stem, le Main), est calculée à la latence des entrées. Le reste est calculé en avance, à la latence du Main, ou à celle du stem s'il sort directement sur la carte. Un plugin à latence sur le trajet de l'écoute ajoute la sienne à l'écoute. Option éteinte : M-AUD-10. **[écart E-AUD-07]**
- **S-AUD-08** Les latences choisies ne changent ni le son, ni la place d'une prise, ni l'alignement entre stems, sur une même paire ou sur deux : seulement le retard de l'écoute, et la charge que la machine supporte. Un réglage fait en lecture s'entend avec le retard du stem touché. **[écart E-AUD-07]**
- **S-AUD-09** Plusieurs stems sur la même paire s'additionnent. Si la carte n'a pas la paire choisie, le Main sort par 1-2, et un autre stem se tait ; l'app le dit, le choix est gardé, et la paire est reprise dès qu'elle revient. **[écart E-AUD-07]**
