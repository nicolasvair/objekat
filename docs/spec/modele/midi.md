# MIDI et enregistrement : modèle

Interface : [../interface/midi.md](../interface/midi.md) · Son : [../moteur/midi.md](../moteur/midi.md)

## Clip MIDI

- **M-MID-01** Un clip MIDI garde toutes ses notes et expressions. Rogner ou couper masque ce qui sort de la fenêtre ; rouvrir le rend.
- **M-MID-02** Notes et expressions se comptent en temps musical. Grille en mesures : changer le tempo les déplace, comme tous les objets. Grille en secondes : rien ne bouge, ni le clip, ni sa durée, ni ses notes. **[écart E-MID-02]**
- **M-MID-03** Une note désactivée reste dans le clip, muette.
- **M-MID-04** Un clip a un ou plusieurs instruments, joués ensemble, ou est vide.

## Groupe instrument

- **M-MID-05** Un groupe peut porter un instrument. Il joue les clips vides qu'il contient ; le plus proche au-dessus du clip gagne.
- **M-MID-06** Un clip vide sans groupe instrument est muet, et le reste jusqu'à ce qu'il en trouve un.
- **M-MID-07** Un groupe instrument ne contient, à toute profondeur, ni audio, ni consolidé, ni aux, ni autre instrument, et n'a pas d'entrée audio.
- **M-MID-08** Un geste qui casserait cette règle est refusé en entier.
- **M-MID-09** Les effets d'un clip vide sont gardés mais éteints.

## Entrées

- **M-MID-10** Noms, paires et effets d'entrée appartiennent au projet. L'écoute et son niveau, non.
- **M-MID-11** Poser une entrée sur la timeline copie sa chaîne dans le groupe, une fois ; ensuite les deux sont indépendants.

## Zone d'enregistrement

- **M-MID-12** Une zone est un groupe qui a une entrée. Interdit à un infini, à un groupe en boucle, à un consolidé.
- **M-MID-13** On peut armer plusieurs zones, à des entrées différentes. L'armement et l'écoute ne sont pas enregistrés.

## Prises

- **M-MID-14** Enregistrer demande un projet enregistré. Le son va dans `samples/rec/`, en WAV 32 bits flottant.
- **M-MID-15** Le fichier garde tout, du départ à l'arrêt ; la zone n'en montre que sa fenêtre et ne s'agrandit jamais.
- **M-MID-16** La dernière prise est en haut ; les précédentes descendent d'une ligne et sont mutées, ou restent audibles si la zone est en mode « ajouter ».
- **M-MID-17** En boucle : un seul fichier, une prise par tour, la dernière en haut. Une boucle de moins de 250 ms ne compte pas comme une boucle.
- **M-MID-18** Une prise = un pas d'annulation. En boucle, un pas par tour, 16 au plus : les premiers tours sont alors réunis.
- **M-MID-19** Annuler retire la prise du projet, pas le fichier du disque.
- **M-MID-20** Une prise MIDI devient un clip, même sans note.
- **M-MID-21** Carte débranchée ou erreur : ce qui a été enregistré est gardé.
