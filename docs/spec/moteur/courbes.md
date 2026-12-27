# Courbes et fondus : moteur

Modèle : [../modele/courbes.md](../modele/courbes.md) · Lissages : [mixage.md](mixage.md)

- **S-CRB-01** Une courbe s'entend telle qu'elle est dessinée, courbure comprise.
- **S-CRB-02** Démarrer au milieu d'une courbe donne tout de suite la bonne valeur, sans rampe.
- **S-CRB-03** Le fondu agit tout au bout de la chaîne : il éteint aussi les queues des plugins de l'objet. Un objet MIDI qui a son instrument, sans fondu de sortie, laisse sonner le relâchement des notes après sa fin : la durée annoncée par l'instrument, 10 s au plus, ou 3 s s'il n'annonce rien. Les 50 dernières ms sont fondues. Dans un groupe, le bord du groupe coupe quand même.
- **S-CRB-04** Un fondu part de zéro exactement et arrive au niveau plein exactement.
- **S-CRB-05** Un crossfade est la somme des deux objets, chacun avec son fondu et ses propres plugins. Aucun niveau n'est corrigé. Les deux fondus sont droits au départ.
- **S-CRB-06** Une courbe de vitesse se lit comme une bande : hauteur et durée ensemble, sans marche audible entre deux points.
- **S-CRB-07** La courbe d'un objet en boucle suit sa fenêtre, pas le motif : elle ne recommence pas à chaque tour.
