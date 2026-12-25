# Groupes, consolidés, boucle, infini, vitesse : interface

Modèle : [../modele/groupes.md](../modele/groupes.md) · Son : [../moteur/groupes.md](../moteur/groupes.md)

## Groupes

- **I-GRP-01** ⌘G groupe la sélection. Sur une zone, il découpe ce qui dépasse et groupe l'intérieur. Si le groupe devait recouvrir un objet non sélectionné, il se pose sur une ligne libre juste à côté. **[écart E-GRP-03]** Refusé, avec la raison, si les objets ne sont pas dans le même groupe. **[écart E-GRP-04]**
- **I-GRP-02** ⌘G sur une zone vide crée un groupe vide de cette taille ; refusé, avec la raison, s'il recouvrirait quelque chose.
- **I-GRP-03** Dissoudre rend les enfants à leur place exacte sur la timeline, rognés aux bords du groupe : on garde ce qu'on entendait. **[écart E-GRP-05]**
- **I-GRP-04** Un groupe ouvert montre ses enfants sur leurs lignes, sous son bloc ; ce qui dépasse de sa fenêtre reste visible, grisé.

## Boucle d'un objet

- **I-GRP-05** Activer la boucle affiche deux repères bleus (I-SYS-18), début et fin du motif, sur le premier tour visible.
- **I-GRP-06** Tirer un bord d'un objet en boucle ajoute ou retire des répétitions.

## Infini

- **I-GRP-07** « Infini » se coche au clic droit sur un aux ou un groupe. Il prend une ligne à lui, d'un bout à l'autre.
- **I-GRP-08** Il ne se déplace que verticalement. Sa copie prend une nouvelle ligne juste dessous.
- **I-GRP-09** Sur une sélection mixte, la commande rend tout infini.

## Consolidé

- **I-GRP-10** Consolider remplace l'objet par son rendu, avec un cercle de progression.
- **I-GRP-11** Double-clic ouvre le contenu pour le modifier ; refermer refait le rendu. Échap ou Annuler abandonne les modifications.
- **I-GRP-12** À la fermeture : Demander (défaut), Partout ou Variante, réglable par objet. Grisé s'il n'y a qu'un exemplaire.
- **I-GRP-13** Fermé, ses plugins internes se voient mais ne se modifient pas.
- **I-GRP-14** Dé-consolider rend un groupe ordinaire.
- **I-GRP-15** Pendant l'édition, les autres exemplaires suivent en direct et restent repliés.
- **I-GRP-16** Un exemplaire qui regarde hors du contenu est silencieux et porte une pastille.

## Vitesse

- **I-GRP-17** La vitesse se règle en rapport ou en demi-tons, sur un clip audio. Le bloc change de longueur, son début ne bouge pas.
