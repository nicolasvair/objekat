# Contrôle externe et scripts : modèle

Interface : [../interface/controle.md](../interface/controle.md)

## Liens

- **M-CTL-01** Un lien va d'une source (MIDI, OSC, touche du clavier) à une cible précise. Il appartient au projet. Le créer, le changer ou le supprimer s'annule. **[écart E-CTL-01]**
- **M-CTL-02** Cibles : volume, pan, mute, solo d'un objet, niveau d'envoi, paramètre de plugin (objet ou stem), et des actions de transport et de navigation. Jamais d'action d'édition. **[écart E-CTL-02]**
- **M-CTL-03** Un contrôleur ne pilote que ce qui est actif : sous la tête en lecture, sous le curseur à l'arrêt. Un infini, un plugin de stem ou du Main sont toujours actifs. Un objet muet reste actif. Plusieurs objets actifs reliés au même bouton bougent ensemble.
- **M-CTL-04** Une copie n'hérite pas des liens de l'original.
- **M-CTL-05** Modes : continu, bascule, momentané. Une note ou une touche n'est jamais continue.
- **M-CTL-06** Reprise : la valeur rejoint le bouton peu à peu (défaut), ou saute à sa position. Le tout premier mouvement d'un bouton sert seulement à connaître sa position : rien ne bouge.
- **M-CTL-07** Sur un paramètre qui a une courbe, le contrôleur l'emporte jusqu'à la prochaine lecture après un arrêt ou une pause ; un tour de boucle ne rend pas la main à la courbe. La courbe n'est pas modifiée.
- **M-CTL-08** Un message MIDI lié n'est ni joué par les instruments ni enregistré, même quand sa cible n'est pas active.
- **M-CTL-09** Ce qu'un contrôleur change s'annule, un geste par pas.
- **M-CTL-10** Un appareil absent garde ses liens ; ils reprennent quand il revient.

## Scripts et extensions

- **M-CTL-11** Un script tourne en fond tant que le projet l'utilise ; une extension fait un travail et se termine.
- **M-CTL-12** Les deux passent par l'API et n'ont aucun autre accès. Un script qui plante n'arrête ni l'application ni le son.
- **M-CTL-13** Un script ou une extension dont une commande manque est grisé, avec la raison.
