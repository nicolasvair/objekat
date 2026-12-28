# MIDI et enregistrement : modèle

Interface : [../interface/midi.md](../interface/midi.md) · Son : [../moteur/midi.md](../moteur/midi.md)

## Clip MIDI

- **M-MID-01** Un clip MIDI garde toutes ses notes et expressions. Rogner ou couper masque ce qui sort de la fenêtre ; rouvrir le rend.
- **M-MID-02** Notes et expressions se comptent en temps musical. Grille en mesures : changer le tempo les déplace, comme tous les objets. Grille en secondes : rien ne bouge, ni le clip, ni sa durée, ni ses notes. **[écart E-MID-02]**
- **M-MID-03** Une note désactivée reste dans le clip, muette.
- **M-MID-04** Un clip a un ou plusieurs instruments, joués ensemble, ou est vide.

## Groupe instrument

- **M-MID-05** Un groupe peut porter un instrument. Il joue les clips vides qu'il contient.
- **M-MID-06** Un clip vide sans groupe instrument est muet, et le reste jusqu'à ce qu'il en trouve un.
- **M-MID-07** Un groupe instrument ne contient, à toute profondeur, ni audio, ni consolidé, ni aux, ni autre instrument, et n'a pas d'entrée audio.
- **M-MID-08** Un geste qui casserait cette règle est refusé en entier.
- **M-MID-09** Les effets d'un clip vide sont gardés mais éteints.

## Entrées

- **M-MID-10** Noms, paires, groupes et effets d'entrée appartiennent au projet. L'écoute et son niveau, non.
- **M-MID-11** Poser une entrée qui crée une zone y copie sa chaîne, une fois ; ensuite les deux sont indépendantes. Sur un groupe existant, même vide, rien n'est copié : il change seulement d'entrée. **[écart E-MID-04]**
- **M-MID-22** La liste et chaque groupe d'entrées sont indépendants : chacun a ses paires, ses noms et ses effets. Une même entrée peut donc être dans la liste et dans plusieurs groupes, mais dans une seule paire à chaque endroit. Grouper copie les noms, paires et effets du moment. Un groupe d'entrées n'en contient pas un autre. Ancien projet où deux paires partagent une entrée : la première reste dans la liste, la seconde devient un groupe, avec ses effets ; rien n'est perdu. **[écart E-MID-07]**
- **M-MID-23** Les effets se posent sur une entrée ou sur le groupe d'entrées. À la pose, ceux de l'entrée vont sur sa zone, ceux du groupe sur le groupe de la timeline (M-MID-11). **[écart E-MID-07]**
- **M-MID-24** Chaque entrée d'un groupe enregistre son propre fichier ; une prise de tout le groupe est un seul pas d'annulation. **[écart E-MID-07]** **[question Q-MID-02]**

## Zone d'enregistrement

- **M-MID-12** Une zone est un groupe qui a une entrée. Interdit à un infini, à un groupe en boucle, à un consolidé.
- **M-MID-13** On peut armer plusieurs zones, sur la même entrée ou sur des entrées différentes. L'armement et l'écoute ne sont pas enregistrés.

## Prises

- **M-MID-14** Enregistrer du son demande un projet enregistré ; une prise MIDI n'écrit pas de fichier et n'en a pas besoin. Le son va dans `samples/rec/`, en WAV 32 bits flottant.
- **M-MID-15** Le fichier garde tout, du départ à l'arrêt ; la zone n'en montre que sa fenêtre et ne s'agrandit jamais. Une prise faite entièrement hors de la zone est gardée, muette, dans sa partie grise.
- **M-MID-16** La dernière prise est en haut ; les précédentes descendent d'une ligne et sont mutées, ou restent audibles si la zone est en mode « ajouter ».
- **M-MID-17** En boucle : un seul fichier, une prise par tour, la dernière en haut. Le dernier tour compte même si l'arrêt le coupe : c'est lui qu'on entend. Une boucle de moins de 250 ms ne compte pas comme une boucle.
- **M-MID-18** Une prise = un pas d'annulation. En boucle, un pas par tour, 16 au plus : les premiers tours sont alors réunis.
- **M-MID-19** Annuler retire la prise du projet, pas le fichier du disque.
- **M-MID-20** Une prise MIDI devient un clip, même sans note.
- **M-MID-21** Carte débranchée ou erreur : ce qui a été enregistré est gardé.
