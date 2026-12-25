# Édition : moteur

Modèle : [../modele/edition.md](../modele/edition.md) · Fondus : [courbes.md](courbes.md) · Chemin du son : [mixage.md](mixage.md)

## Lecture d'un clip

- **S-EDI-01** Un clip lit la plage de fichier que montre sa fenêtre, à l'échantillon près, sans clic ajouté ni silence ajouté.
- **S-EDI-02** La partie avant zéro d'un objet ne s'entend pas ; le reste est à sa place exacte.
- **S-EDI-03** Un fichier d'une autre fréquence que la session est converti en haute qualité (sinc), jamais par interpolation simple.
- **S-EDI-04** Un clip sans fichier est muet ; le reste du projet joue.

## Vitesse et inversion

- **S-EDI-05** La vitesse change durée et hauteur ensemble, comme une bande.
- **S-EDI-06** Inversé, le clip lit la même plage de fichier de la fin vers le début.
- **S-EDI-07** Un rendu lancé juste après une inversion attend que le son inversé soit prêt.

## Éditer pendant la lecture

- **S-EDI-08** Couper puis ne rien changer d'autre s'entend comme l'original, sauf l'état interne des plugins, copiés sur chaque morceau. C'est vrai aussi pendant la lecture : la coupe n'y ajoute aucun silence. **[écart E-EDI-07]**
- **S-EDI-09** Une édition pendant la lecture ne l'arrête pas et ne touche pas les objets non concernés.
- **S-EDI-10** Le calcul grandit avec ce qui sonne en même temps, pas avec le nombre d'objets du projet.
