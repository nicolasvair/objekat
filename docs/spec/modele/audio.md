# Cartes son et transport : modèle

Interface : [../interface/audio.md](../interface/audio.md) · Son : [../moteur/audio.md](../moteur/audio.md)

- **M-AUD-01** Les choix de carte sont ceux de la machine, pas du projet.
- **M-AUD-02** Seul un choix fait dans le menu est mémorisé, jamais celui d'un script.
- **M-AUD-03** La sortie décide de la fréquence. L'entrée s'y aligne ou est refusée.
- **M-AUD-04** Une carte qui disparaît n'arrête pas l'application ; quand elle revient, elle est reprise.
- **M-AUD-05** Un seul tempo par projet, de 20 à 300, annulable. Grille en mesures : les objets et la boucle suivent le tempo. Grille en secondes : ils restent en place, seul le contenu MIDI s'étire.
- **M-AUD-06** La boucle de lecture appartient au projet mais pas à l'annulation.
