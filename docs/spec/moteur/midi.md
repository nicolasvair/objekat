# MIDI et enregistrement : moteur

Modèle : [../modele/midi.md](../modele/midi.md)

- **S-MID-01** À l'arrêt, à un saut ou à un bord de clip, aucune note ne reste tenue. Les notes s'arrêtent au bord d'un clip, et l'instrument laisse sonner leur relâchement (S-CRB-03). Le bord d'un groupe, lui, coupe tout net, résonance comprise (S-MIX-06).
- **S-MID-02** Démarrer au milieu d'une expression (pitch bend, contrôleur) envoie d'abord la valeur en cours.
- **S-MID-03** Un clip vide sonne comme si l'instrument du groupe jouait ses notes ; son mute et son solo comptent, comme ceux des sous-groupes entre lui et l'instrument. Son volume, son pan, ses fondus et ses effets sont sans effet, comme le volume et les effets de ces sous-groupes.
- **S-MID-11** Chaque instrument reçoit toutes les notes, et son son ne passe que par sa branche ; les branches s'additionnent, latences compensées (S-PLG-03), avant les effets communs. Une branche sans instrument est silencieuse. **[écart E-MID-15]**
- **S-MID-04** Une prise est calée sur ce qu'on entendait en jouant : latences d'entrée et de sortie retirées. Vrai que l'on s'écoute par l'entrée ou par le groupe, dont les latences diffèrent.
- **S-MID-05** Le fichier enregistré est l'entrée brute : ni effets, ni niveau d'écoute, ni rééchantillonnage.
- **S-MID-06** L'écoute d'une entrée passe par les plugins de l'entrée, ou du groupe quand c'est lui qui écoute. Si les deux écoutent, on entend les deux additionnés. Les prises du groupe continuent de jouer. L'écoute d'un groupe d'entrées additionne ses entrées, chacune avec ses effets, puis passe par les effets du groupe.
- **S-MID-07** L'écoute d'un groupe ne s'entend que quand la tête de lecture est dans le groupe.
- **S-MID-08** L'écoute n'entre jamais dans un export.
- **S-MID-09** Un enregistrement en boucle n'a ni trou ni répétition au passage du point de boucle.
- **S-MID-10** Une note qui suit la référence sonne à sa hauteur corrigée dès son attaque, en lecture comme à l'export. La jouer en direct, au clavier, ne la corrige pas.
