# FX link, canaux, Melodyne : modèle

Interface : [../interface/liens.md](../interface/liens.md) · Son : [../moteur/liens.md](../moteur/liens.md)

## FX link

- **M-LIE-01** Un FX link est un bac de plugins partagé : une définition, et un bloc dans la chaîne de chaque objet.
- **M-LIE-02** Un bac peut contenir des branches. Il ne peut pas contenir un autre bac.
- **M-LIE-03** Sont communs : la liste, l'ordre, les réglages, les interrupteurs. Le bloc entier s'allume ou s'éteint par objet.
- **M-LIE-04** Couper un objet met ses plugins dans un bac commun aux morceaux.
- **M-LIE-05** Le bac porte le nom de l'objet d'origine et le suit, sauf s'il a été nommé à la main.
- **M-LIE-06** Un plugin seul ne se lie pas : le bac est le seul lien.
- **M-LIE-07** Deux exemplaires qui ne disent plus la même chose sont signalés, et réparables d'un clic.

## Canaux

- **M-LIE-08** La largeur d'un plugin (mono ou stéréo) est décidée à l'insertion, d'après ce qui entre. Elle ne change jamais seule ; un désaccord est signalé.
- **M-LIE-09** Un seul choix de canal par câble. Si deux se retrouvent sur le même, celui d'amont gagne.

## Melodyne

- **M-LIE-10** Il demande un clip audio à vitesse 1, sans boucle, sans inversion, hors consolidé. Ces réglages sont refusés tant qu'il est là.
- **M-LIE-11** ⌘Z ne touche jamais à une retouche faite dans Melodyne.
- **M-LIE-12** Les retouches sont enregistrées dans le projet.
