# FX link, canaux, Melodyne : interface

Modèle : [../modele/liens.md](../modele/liens.md) · Son : [../moteur/liens.md](../moteur/liens.md)

## FX link

- **I-LIE-01** Un bac FX link s'affiche dans la chaîne comme un bloc encadré à sa couleur, avec son nom. Double-clic sur l'en-tête le replie.
- **I-LIE-02** Un geste dans un bac attaché vaut pour tous les objets qui le partagent, y compris dans une fenêtre de plugin.
- **I-LIE-03** Quand la fenêtre d'un plugin lié est ouverte, les objets qui partagent le bac sont signalés sur la timeline.
- **I-LIE-04** L'icône de lien de l'en-tête détache un bac (il garde ses réglages, seul) puis le rattache (il reprend ceux du bac). Pleine : il suit le bac ; creuse : il est détaché. Si plus aucun objet ne suit le bac, rattacher garde les réglages de l'objet. Le clic droit ne propose ni l'un ni l'autre. **[écart E-LIE-01]**
- **I-LIE-05** ✕ propose : Retirer, Dissoudre, Retirer partout…, Dissoudre partout…. Les deux derniers demandent confirmation. Dissoudre : les plugins restent sur l'objet, sans lien.
- **I-LIE-06** ⌥ glisser un bac le copie en gardant le lien. Sortir un plugin d'un bac le retire partout.

## Canaux

- **I-LIE-07** Sur un câble, on choisit ce qui passe : stéréo, gauche, droite ou somme. Un câble orange signale un désaccord de largeur. *(à confirmer)*

## Melodyne

- **I-LIE-08** Melodyne s'ajoute comme source du clip, pas comme effet, et s'ouvre dans sa fenêtre. Son interrupteur fait rejouer le fichier d'origine sans perdre les retouches.
- **I-LIE-09** Un réglage refusé à cause de Melodyne dit pourquoi : bouton grisé avec info-bulle, y compris la boucle d'un groupe qui contient un clip Melodyne ; ligne orange quand une partie seulement de la sélection change. **[écart E-LIE-03]**
