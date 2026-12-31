# Courbes et fondus : interface

Modèle : [../modele/courbes.md](../modele/courbes.md) · Son : [../moteur/courbes.md](../moteur/courbes.md)

## Automations

- **I-CRB-01** Les automations s'ouvrent en bande sous l'objet, une ligne par paramètre.
- **I-CRB-02** Une ligne sans point montre le réglage de l'objet ; la glisser le change. Pour un paramètre de plugin, il faut d'abord poser un point.
- **I-CRB-03** Double-clic : crée un point, ou supprime celui qui est sous le pointeur.
- **I-CRB-04** Glisser un segment le monte ou le descend en entier. ⌥ glisser ou ⌥ molette le courbe ; ⌥ double-clic le redresse. Un segment plat ne se courbe pas. La molette seule sur une ligne la monte ou la descend. ⌘ inverse l'aimant à la grille.
- **I-CRB-05** Le crayon écrit pendant la lecture ce que fait la main. À l'arrêt, il est grisé.
- **I-CRB-06** Une zone tracée dans la bande sélectionne les points : les déplacer, copier, coller, effacer. Coller remplace ce qui était dans la zone. Vers un autre paramètre, les valeurs sont gardées en proportion : un volume au maximum devient un pan à fond.
- **I-CRB-17** Dès que deux points, ou une zone, sont sélectionnés, un cadre à huit poignées les entoure ; elles paraissent au survol. Haut et bas changent les valeurs en proportion, gauche et droite étirent le temps, les coins changent les valeurs progressivement.
- **I-CRB-07** Dans une ligne d'automation, ⌫ n'efface que des points, jamais l'objet.
- **I-CRB-08** Un paramètre qui a une courbe est grisé dans l'inspecteur et montre la valeur jouée.
- **I-CRB-09** Une seule ligne vide est proposée, celle du dernier paramètre touché. Les autres s'ouvrent au clic droit.

## Fondus

- **I-CRB-10** Tirer la poignée haute d'un bord pose un fondu ; ⌥ pendant le geste le met en S. Monter ou descendre change sa forme.
- **I-CRB-11** Double-clic sur un fondu l'efface, forme comprise.
- **I-CRB-12** Tirer vers l'extérieur efface le fondu ; en continuant de 20 px, le son se prolonge, et la matière ainsi ajoutée est en fondu sur toute sa longueur.
- **I-CRB-13** On entend le fondu pendant qu'on le tire.

## Crossfades

- **I-CRB-14** Tirer un fondu par-dessus l'objet voisin ouvre un crossfade ; ses bords et son corps se saisissent.
- **I-CRB-15** Un clic sur son corps le sélectionne. ⌫ ou un double-clic le ferme : les deux bords reviennent au milieu de la zone, sans fondu. La matière rognée reste cachée.
- **I-CRB-16** Si le crossfade ne peut pas s'ouvrir ou s'élargir, la raison se voit pendant le geste, sur une ligne orange près du pointeur.
