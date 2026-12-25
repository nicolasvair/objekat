# Groupes, consolidés, boucle, infini, vitesse : modèle

Interface : [../interface/groupes.md](../interface/groupes.md) · Son : [../moteur/groupes.md](../moteur/groupes.md)

## Groupes

- **M-GRP-01** Un groupe est un objet comme un autre : mêmes réglages, imbrication sans limite.
- **M-GRP-02** Sa fenêtre est un cadre : la rogner ne coupe ni ne supprime aucun enfant.
- **M-GRP-03** Déplacer un groupe emporte tout son contenu, commentaires compris.
- **M-GRP-04** Un groupe peut être vide et le rester.
- **M-GRP-05** Un groupe ne peut pas être déposé dans lui-même.
- **M-GRP-06** Dissoudre perd ce que le groupe portait lui-même : plugins, volume, fondus, courbes.

## Boucle

- **M-GRP-07** Un clip, un clip MIDI ou un groupe peut boucler. Sa fenêtre est un hublot sur un motif répété, sans bord propre.
- **M-GRP-08** Couper donne deux hublots sur le même motif. Retirer la tête fait tourner le motif : son début vient au nouveau bord.
- **M-GRP-09** Rogner la tête laisse les tours à leur place.
- **M-GRP-10** Boucle et inversion s'excluent. Boucle et courbe de vitesse aussi.
- **M-GRP-11** Changer la vitesse d'un objet en boucle garde le nombre de répétitions.

## Infini

- **M-GRP-12** Seuls un aux et un groupe de premier niveau peuvent être infinis. Un infini n'a ni début ni fin, donc pas de boucle.
- **M-GRP-13** La fenêtre qu'il avait est gardée, cachée, et ne sert à rien tant qu'il est infini : ni passage, ni chevauchement.
- **M-GRP-14** Sa ligne n'accueille rien d'autre.
- **M-GRP-15** Copier une zone ne copie jamais un infini.

## Consolidé

- **M-GRP-16** Un consolidé est un contenu figé en un seul son, partagé par des exemplaires.
- **M-GRP-17** Le contenu est toujours un groupe ; un clip seul y est mis.
- **M-GRP-18** Tout ce qui est dans le contenu est figé : plugins, mix, courbes, envois internes.
- **M-GRP-19** Chaque exemplaire garde à lui : position, fenêtre, volume, pan, mute, fondus, plugins, envois, stem. Nom et couleur sont communs.
- **M-GRP-20** On peut ouvrir un consolidé contenu dans celui qu'on édite ; on referme en partant du plus profond.
- **M-GRP-21** « Partout » change tous les exemplaires ; « Variante » détache celui-ci avec son nouveau contenu.
- **M-GRP-22** Abandonner rend exactement l'état d'avant l'ouverture.
- **M-GRP-23** Consolider demande un projet enregistré : le son va dans `samples/consolidate/`.
- **M-GRP-24** Modifier ou supprimer le contenu pendant le rendu arrête ce rendu.
- **M-GRP-25** Dé-consolider un exemplaire dont la vitesse a changé rend le contenu à vitesse normale, donc à une autre hauteur : l'application prévient et demande avant. **[écart E-GRP-02]**
- **M-GRP-26** Consolider garde la matière située avant zéro. **[écart E-GRP-01]**

## Vitesse

- **M-GRP-27** Seul un clip audio, ou un exemplaire consolidé, a une vitesse : de 1/16 à 16 fois, soit ±48 demi-tons. Fondus, courbes et marqueurs suivent la matière.
- **M-GRP-28** Ralentir n'écrase pas l'objet suivant : la durée bute dessus. Revenir à la vitesse d'avant ne rend pas la longueur perdue.
