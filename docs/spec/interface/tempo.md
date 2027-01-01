# Tempo et mesures : interface

Modèle : [../modele/tempo.md](../modele/tempo.md) · Son : [../moteur/tempo.md](../moteur/tempo.md) · Déposer un projet dans un autre : [projet.md](projet.md)

## Tempo du projet

- **I-TMP-01** Sans courbe, le nombre du transport se règle comme aujourd'hui (I-AUD-04). Avec une courbe, il est grisé et montre le tempo sous le curseur, ou sous la tête en lecture (I-CRB-08).
- **I-TMP-02** Clic droit sur la règle ou sur le nombre : afficher ou masquer la bande « Tempo », sous la règle. Ses gestes sont ceux des automations (I-CRB-02 à 04, I-CRB-06, I-CRB-17), sauf ⌥, qui ne courbe rien. Les valeurs vont par nombres entiers, avec ⇧ par dixièmes. L'échelle de la bande s'ajuste aux points.
- **I-TMP-03** Pendant le geste, la règle, la grille et les objets qui suivent le tempo bougent en direct.
- **I-TMP-04** Clic droit sur une zone de temps dans la règle : « Tempo du passage… », et « Mesure du passage », un sous-menu. Le retour à ce qui valait avant est posé à la fin de la zone.
- **I-TMP-05** La mesure se règle par des marqueurs (« 4/4 ») dans la bande « Tempo », jamais dans la règle ni dans le transport. Le premier est au début du projet : il ne bouge pas et ne s'efface pas. Clic droit dans la bande en crée un, avec la mesure qui vaut là. Clic droit sur un marqueur : supprimer, puis 3/4, 4/4, 6/8, et « Autre… » qui demande une mesure quelconque. Créé ou glissé, il se cale sur la grille du zoom : une mesure de loin, un temps de près, n'importe où sans l'aimant. ⌫ l'efface.

## Tempo d'un groupe

- **I-TMP-06** « Tempo propre » se coche dans le synoptique d'un groupe, à côté d'« Infini ». Son tempo s'affiche alors à droite du bouton et se règle comme celui du transport (I-AUD-04). Sa courbe est une ligne « Tempo » dans la bande d'automation du groupe, avec les gestes de I-TMP-02.
- **I-TMP-07** Clic droit sur une zone de cette ligne : les mêmes choix que dans la règle. Les marqueurs de mesure s'y voient et s'y règlent aussi, le premier au début du groupe ; le synoptique ne montre pas la mesure.
- **I-TMP-08** Une pastille à côté du nom donne le tempo du groupe, ou ses deux extrêmes s'il varie (« 96–120 »).
- **I-TMP-09** La règle reste toujours celle du projet. En grille de mesures, un groupe qui a son tempo montre ses mesures, numérotées depuis son début : sur son bloc si la place suffit, et sur ses lignes ouvertes, enfants ou automations, où elles remplacent celles du projet. Elles suivent le geste en direct.
- **I-TMP-10** L'aimant suit la grille de l'endroit : celle du groupe pour ce qu'il contient, celle du dessus pour le groupe lui-même et ses bords. Une zone, un collage ou une coupe suit la grille de la ligne visée ; le piano-roll, celle du clip.
