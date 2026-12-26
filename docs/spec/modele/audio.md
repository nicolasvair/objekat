# Cartes son et transport : modèle

Interface : [../interface/audio.md](../interface/audio.md) · Son : [../moteur/audio.md](../moteur/audio.md)

- **M-AUD-01** Les choix de carte sont ceux de la machine, pas du projet.
- **M-AUD-02** Seul un choix fait dans le menu est mémorisé, jamais celui d'un script. **[écart E-AUD-03]** La fréquence n'est jamais mémorisée : celle de la carte est prise au lancement.
- **M-AUD-03** La sortie décide de la fréquence. L'entrée s'y aligne ou est refusée. La fréquence est un réglage de la carte : la changer vaut pour les autres applications qui l'utilisent.
- **M-AUD-04** Une carte qui disparaît n'arrête pas l'application ; une autre carte de la machine prend la suite, la lecture continue dessus, et l'entrée revient à « Même carte que la sortie ». Quand la carte revient, on la rechoisit dans le menu.
- **M-AUD-05** Un seul tempo par projet, de 20 à 300, annulable. Grille en mesures : les objets et la boucle suivent le tempo. ⌘Z sur le tempo recale aussi la boucle. **[écart E-AUD-04]** Grille en secondes : rien ne bouge (M-MID-02).
- **M-AUD-06** Chaque onglet a sa boucle de lecture, gardée tant qu'il est ouvert. Elle n'est pas enregistrée dans le fichier, et ⌘Z n'y touche pas, sauf avec le tempo (M-AUD-05).
- **M-AUD-07** Pendant un enregistrement, on ne change ni carte, ni fréquence, ni taille de bloc : les lignes sont grisées avec la raison. **[écart E-AUD-05]**
