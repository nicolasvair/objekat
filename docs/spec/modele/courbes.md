# Courbes et fondus : modèle

Interface : [../interface/courbes.md](../interface/courbes.md) · Son : [../moteur/courbes.md](../moteur/courbes.md)

## Automations

- **M-CRB-01** Une courbe appartient à un objet. S'automatisent : volume, pan, niveau d'un envoi, paramètre de plugin, paramètre d'effet image, vitesse d'un clip audio. Un stem et le Main n'ont pas de courbes.
- **M-CRB-02** Une courbe a au moins un point : retirer le dernier retire la courbe.
- **M-CRB-03** La courbe l'emporte sur le réglage. Mute, solo et envoi arrêté l'emportent sur la courbe.
- **M-CRB-04** Avant le premier point et après le dernier, la courbe garde leur valeur.
- **M-CRB-05** Les points se comptent depuis le début de l'objet et suivent la matière : rogner les cache, rouvrir les rend.
- **M-CRB-06** Sur un infini, les points se comptent depuis le zéro de la timeline.
- **M-CRB-07** Un paramètre de plugin s'écrit de 0 à 1 et s'affiche dans l'unité du plugin.
- **M-CRB-08** Le projet est seul juge des courbes : celles qu'un plugin garderait dans son état sont ignorées.
- **M-CRB-09** Supprimer un plugin ou un envoi supprime ses courbes.

## Courbe de vitesse

- **M-CRB-10** La durée de l'objet découle de la courbe : c'est le temps qu'il faut pour jouer sa matière. S'il s'allonge jusqu'à un voisin, il est rogné là ; le voisin ne bouge pas.
- **M-CRB-11** Modifier la courbe déplace les autres points de l'objet avec leur matière ; celui que la main tient reste où elle le met, sans dépasser la fin du son.
- **M-CRB-12** Clip audio seulement, en boucle ou non (M-GRP-10), et non édité dans Melodyne. Ni écriture en direct, ni contrôle externe.

## Fondus

- **M-CRB-13** Un objet a un fondu d'entrée et un de sortie : une longueur et une forme (droite, bombée, creuse, S, S inversé).
- **M-CRB-14** Les deux fondus tiennent dans l'objet et ne se croisent pas : allonger l'un au-delà de l'autre raccourcit l'autre. Couper un objet crée deux bords sans fondu.
- **M-CRB-15** Un clip MIDI vide, joué par l'instrument de son groupe, n'a pas de fondu.

## Crossfades

- **M-CRB-16** Un crossfade est la zone commune de deux objets voisins : sa largeur est exactement celle des deux fondus.
- **M-CRB-17** Il s'ouvre avec la matière cachée des deux côtés. Si un seul objet en a, il s'ouvre de ce côté seul. Si aucun n'en a, il est refusé.
- **M-CRB-18** Un son et une image ne se croisent pas. Un groupe peut se croiser avec l'un comme avec l'autre.
- **M-CRB-19** Déplacer ou rogner un des deux objets recalcule la zone. S'ils se séparent, les deux bords perdent leur fondu.
- **M-CRB-20** Chaque objet garde au moins 50 ms à lui, hors de la zone.
