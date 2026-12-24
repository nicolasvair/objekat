# MIDI et enregistrement : moteur

Modèle : [../modele/midi.md](../modele/midi.md)

- **S-MID-01** À l'arrêt, à un saut ou à un bord de clip, aucune note ne reste tenue.
- **S-MID-02** Démarrer au milieu d'une expression (pitch bend, contrôleur) envoie d'abord la valeur en cours.
- **S-MID-03** Un clip vide sonne comme si l'instrument du groupe jouait ses notes ; seul son mute compte, pas son volume.
- **S-MID-04** Une prise est calée sur ce qu'on entendait en jouant : latences d'entrée et de sortie retirées.
- **S-MID-05** Le fichier enregistré est l'entrée brute : ni effets, ni niveau d'écoute, ni rééchantillonnage.
- **S-MID-06** L'écoute d'une entrée passe par les plugins de l'entrée, ou du groupe quand c'est lui qui écoute.
- **S-MID-07** L'écoute d'un groupe ne s'entend que quand la tête de lecture est dans le groupe.
- **S-MID-08** L'écoute n'entre jamais dans un export.
- **S-MID-09** Un enregistrement en boucle n'a ni trou ni répétition au passage du point de boucle.
