# FX link, canaux, Melodyne : modèle

Interface : [../interface/liens.md](../interface/liens.md) · Son : [../moteur/liens.md](../moteur/liens.md)

## FX link

- **M-LIE-01** Un FX link est un bac de plugins partagé : une définition, et un bloc dans la chaîne de chaque objet. Un groupe, un aux, un stem et le Main peuvent aussi en porter un.
- **M-LIE-02** Un bac peut contenir des branches. Il ne peut pas contenir un autre bac.
- **M-LIE-03** Sont communs : la liste, l'ordre, les réglages, les interrupteurs, y compris celui du bac entier : l'éteindre l'éteint partout. Un bac détaché a le sien.
- **M-LIE-04** Quand on coupe, duplique, ⌥ glisse ou colle un objet qui a des plugins, le choix (I-LIE-10) décide. Lier : un bac commun à l'original et à la copie. Copier : des plugins séparés, avec les mêmes réglages ; un FX link déjà en place reste partagé. Rien : la copie n'a aucun plugin, ni FX link. **[écart E-LIE-04]**
- **M-LIE-05** Le bac porte le nom de l'objet d'origine et le suit, sauf s'il a été nommé à la main.
- **M-LIE-06** Un plugin seul ne se lie pas : le bac est le seul lien.
- **M-LIE-07** Deux exemplaires qui ne disent plus la même chose sont signalés à l'ouverture du projet : réparer, copier un rapport ou laisser. Rien n'est réparé sans accord, et ⌘Z annule.

## Canaux

- **M-LIE-08** Un plugin s'insère en stéréo, même sur un son mono. On peut le passer en mono à la main ; un plugin qui n'existe qu'en mono reste mono. Sa largeur ne change jamais seule. **[écart E-LIE-05]**
- **M-LIE-09** Un seul choix de canal par câble ; il vaut pour tout ce qui suit. Si on retire le plugin qui séparait deux câbles ayant chacun un choix, le premier des deux reste. Exception : le choix placé juste avant un plugin mono part avec ce plugin.

## Melodyne

- **M-LIE-10** Il demande un clip audio à vitesse 1, sans courbe de vitesse, sans boucle, sans inversion, hors consolidé et hors groupe bouclé. Ces réglages sont refusés tant qu'il est là. **[écart E-LIE-02]**
- **M-LIE-11** ⌘Z ne touche jamais à une retouche faite dans Melodyne. Annuler le retrait de Melodyne, ou la suppression de l'objet, rend les retouches.
- **M-LIE-12** Les retouches sont enregistrées dans le projet. Si Melodyne manque, le clip joue son fichier d'origine et les retouches restent dans le projet.
- **M-LIE-13** Couper, dupliquer ou coller donne à chaque morceau ses propres retouches, sans lien. Consolider les grave dans le son.
