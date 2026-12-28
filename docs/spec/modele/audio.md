# Cartes son et transport : modèle

Interface : [../interface/audio.md](../interface/audio.md) · Son : [../moteur/audio.md](../moteur/audio.md)

- **M-AUD-01** Les choix de carte sont ceux de la machine, pas du projet, sauf réglage verrouillé (M-AUD-08).
- **M-AUD-02** Seul un choix fait dans le menu est mémorisé, jamais celui d'un script. **[écart E-AUD-03]** La fréquence n'est jamais mémorisée : celle de la carte est prise au lancement, sauf si elle est verrouillée (M-AUD-08).
- **M-AUD-03** La sortie décide de la fréquence. L'entrée s'y aligne ou est refusée. La fréquence est un réglage de la carte : la changer vaut pour les autres applications qui l'utilisent.
- **M-AUD-04** Une carte qui disparaît n'arrête pas l'application ; une autre carte de la machine prend la suite, la lecture continue dessus, et l'entrée revient à « Même carte que la sortie ». Quand la carte revient, on la rechoisit dans le menu. Exception : une carte verrouillée (M-AUD-08).
- **M-AUD-05** Un seul tempo par projet, de 20 à 300, annulable. Grille en mesures : les objets et la boucle suivent le tempo. ⌘Z sur le tempo recale aussi la boucle. **[écart E-AUD-04]** Grille en secondes : rien ne bouge (M-MID-02).
- **M-AUD-06** Chaque onglet a sa boucle de lecture, gardée tant qu'il est ouvert. Elle n'est pas enregistrée dans le fichier, et ⌘Z n'y touche pas, sauf si elle a bougé avec le tempo (M-AUD-05) ou avec le temps inséré ou supprimé (M-EDI-18).
- **M-AUD-07** Pendant un enregistrement, on ne change ni carte, ni fréquence, ni taille de bloc : les lignes sont grisées avec la raison. **[écart E-AUD-05]**
- **M-AUD-08** Chaque réglage du menu audio (sortie, entrée, fréquence, taille de bloc) peut être verrouillé au projet : il est enregistré dans le fichier et repris à l'ouverture. Si la carte verrouillée est absente, le projet l'attend, sans en prendre une autre : il s'ouvre et se modifie, mais ne joue pas. Elle est reprise dès qu'elle revient ; retirer le verrou permet d'en choisir une autre. **[écart E-AUD-06]**
- **M-AUD-09** L'onglet affiché décide des réglages audio : changer d'onglet applique ses verrous, et rend les réglages de la machine là où il n'y en a pas. Si la carte, la fréquence ou la taille de bloc change, la lecture s'arrête. **[écart E-AUD-06]**

## Latence séparée

- **M-AUD-10** Deux latences : celle de la carte son, pour ce qu'on joue ou chante, et celle de la session, plus grande, pour tout le reste. La seconde n'est jamais plus petite que la première. Option éteinte, une seule taille sert à tout. **[écart E-AUD-07]**
- **M-AUD-11** La latence de session appartient au Main ; les stems qui vont vers lui la suivent. Un stem détaché qui a sa propre sortie peut avoir la sienne. Latence et sortie sont enregistrées dans le projet, avec le stem ; ouvert avec l'autre moteur, le projet les garde sans s'en servir. **[écart E-AUD-07]**
