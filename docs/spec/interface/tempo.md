# Tempo et mesures : interface

Modèle : [../modele/tempo.md](../modele/tempo.md) · Son : [../moteur/tempo.md](../moteur/tempo.md) · Déposer un projet dans un autre : [projet.md](projet.md)

## Tempo du projet

- **I-TMP-01** Sans courbe, le nombre du transport se règle comme aujourd'hui (I-AUD-04). Avec une courbe, il est grisé et montre le tempo sous le curseur, ou sous la tête en lecture (I-CRB-08). **[écart E-TMP-02]**
- **I-TMP-02** Clic droit sur la règle ou sur le nombre : afficher ou masquer la bande « Tempo », sous la règle. Ses gestes sont ceux des automations (I-CRB-02 à 04, I-CRB-06, I-CRB-17), sauf ⌥, qui ne courbe rien. Les valeurs vont par nombres entiers, avec ⇧ par dixièmes. L'échelle de la bande s'ajuste aux points. **[écart E-TMP-02]**
- **I-TMP-03** Pendant le geste, la règle, la grille et les objets qui suivent le tempo bougent en direct. **[écart E-TMP-02]**
- **I-TMP-04** Clic droit sur une zone de temps dans la règle : « Tempo et mesure du passage… ». On donne un tempo, une mesure, ou les deux ; le retour à ce qui valait avant est posé à la fin de la zone. **[écart E-TMP-02]**
- **I-TMP-05** Un changement de mesure se voit dans la règle (« 3/4 »). On le crée au clic droit, on le glisse sur un début de mesure, double-clic le modifie, ⌫ l'efface. Le menu de mesure du transport règle la mesure qui vaut au curseur. **[écart E-TMP-02]**

## Tempo d'un groupe

- **I-TMP-06** « Tempo propre » se coche dans le synoptique d'un groupe, à côté d'« Infini », avec son tempo et sa mesure. Sa courbe est une ligne « Tempo » dans la bande d'automation du groupe, avec les gestes de I-TMP-02. **[écart E-TMP-03]**
- **I-TMP-07** Clic droit sur une zone de cette ligne : « Tempo et mesure du passage… », comme dans la règle. Les changements de mesure s'y voient et s'y règlent aussi. **[écart E-TMP-03]**
- **I-TMP-08** Une pastille à côté du nom donne le tempo du groupe, ou ses deux extrêmes s'il varie (« 96–120 »). **[écart E-TMP-03]**
- **I-TMP-09** La règle reste toujours celle du projet. En grille de mesures, un groupe qui a son tempo montre ses mesures, numérotées depuis son début : sur son bloc si la place suffit, et sur ses lignes ouvertes, où elles remplacent celles du projet. **[écart E-TMP-03]**
- **I-TMP-10** L'aimant suit la grille de l'endroit : celle du groupe pour ce qu'il contient, celle du dessus pour le groupe lui-même et ses bords. Une zone, un collage ou une coupe suit la grille de la ligne visée ; le piano-roll, celle du clip. **[écart E-TMP-03]**
