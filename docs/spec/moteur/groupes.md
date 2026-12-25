# Groupes, consolidés, boucle, infini, vitesse : moteur

Modèle : [../modele/groupes.md](../modele/groupes.md) · Chemin du son : [mixage.md](mixage.md)

- **S-GRP-01** Grouper sans rien régler ne change pas le son, tant que la fenêtre du groupe couvre son contenu.
- **S-GRP-02** On n'entend un enfant que dans la fenêtre de tous ses groupes, sauf en solo direct (S-MIX-21).
- **S-GRP-03** Démarrer la lecture au milieu d'un objet en boucle donne le même tour que si on avait lu depuis le début, à toute vitesse et à toute profondeur.
- **S-GRP-04** Une boucle répète le motif à l'échantillon près, sans dérive ni trou entre deux tours.
- **S-GRP-05** Les plugins d'un objet en boucle ne redémarrent pas à chaque tour : leur queue déborde sur le suivant.
- **S-GRP-06** Un infini sonne tout le temps, queues comprises, jusqu'à l'arrêt.
- **S-GRP-07** Un consolidé sonne comme son contenu ouvert, à la même position. Exception : ouvert, un exemplaire accéléré, ralenti ou inversé joue à vitesse normale et à l'endroit ; il retrouve sa vitesse et son sens à la fermeture.
- **S-GRP-08** Un exemplaire hors du contenu est un silence, pas une erreur.
- **S-GRP-09** Un consolidé fermé ne calcule plus ses plugins internes.
