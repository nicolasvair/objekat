# Contrôle externe et scripts : modèle

Interface : [../interface/controle.md](../interface/controle.md)

## Liens

- **M-CTL-01** Un lien va d'une source (MIDI, OSC, touche du clavier) à une cible précise. Il appartient au projet. Le créer, le changer ou le supprimer s'annule.
- **M-CTL-02** Cibles : volume, pan, mute, solo d'un objet, niveau d'envoi, paramètre de plugin (objet ou stem), et des actions de transport et de navigation. Jamais d'action d'édition.
- **M-CTL-03** Un contrôleur ne pilote que ce qui est actif : sous la tête en lecture, sous le curseur à l'arrêt. Un infini, un plugin de stem ou du Main sont toujours actifs. Un objet muet reste actif. Plusieurs objets actifs reliés au même bouton bougent ensemble.
- **M-CTL-04** Une copie n'hérite pas des liens de l'original.
- **M-CTL-05** Modes : continu, bascule, momentané. Une note ou une touche n'est jamais continue.
- **M-CTL-06** Reprise : la valeur rejoint le bouton peu à peu (défaut), ou saute à sa position. Le tout premier mouvement d'un bouton sert seulement à connaître sa position : rien ne bouge.
- **M-CTL-07** Sur un paramètre qui a une courbe, le contrôleur l'emporte jusqu'à la prochaine lecture après un arrêt ou une pause ; un tour de boucle ne rend pas la main à la courbe. La courbe n'est pas modifiée.
- **M-CTL-08** Un message MIDI lié n'est ni joué par les instruments ni enregistré, même quand sa cible n'est pas active.
- **M-CTL-09** Ce qu'un contrôleur change s'annule, un geste par pas.
- **M-CTL-10** Un appareil absent garde ses liens ; ils reprennent quand il revient.
- **M-CTL-17** L'OSC passe par le réseau. Il est éteint par défaut ; le réglage est dans le projet, et ouvrir un projet qui l'utilise l'allume. Un message OSC ne fait que ce que les liens et les scripts permettent.
- **M-CTL-14** Un contrôleur ne change jamais un export en cours. Un export en arrière-plan ne bloque les contrôleurs dans aucun onglet ; un export direct et une consolidation les bloquent.

## Scripts et extensions

- **M-CTL-11** Un script tourne en fond tant que le projet l'utilise et qu'au moins une de ses entrées est présente (appareil, OSC, port série).
- **M-CTL-15** Une extension fait un travail et se termine, ou ajoute des fonctions qui restent : un outil dans la barre de la timeline, avec sa touche, ou un panneau permanent.
- **M-CTL-16** Un projet qui utilise une extension absente s'ouvre quand même : ce qui vient d'elle est grisé, avec son nom, et n'est pas perdu à l'enregistrement.
- **M-CTL-17** Une extension peut apporter un langage d'effets image (M-HYD-25), avec ou sans programme. Son code tourne alors dans Objekat, sans accès aux fichiers, au réseau ni à l'API.
- **M-CTL-18** Une extension peut apporter des accords : le rapport de chacun des douze degrés à une note de référence. Le piano-roll les dessine (I-MID-31). L'accord et la note choisis valent pour le projet et sont enregistrés avec lui. Avec un programme, la même extension peut aussi accorder la référence (M-MID-45) ; la référence elle-même et les clips qui la suivent appartiennent à Objekat et marchent sans elle.
- **M-CTL-19** Une extension peut apporter des intervalles justes : un nom et un rapport chacun, dans l’ordre où ils sont proposés. Le piano-roll dessine celui qu’on choisit (I-MID-38). Le projet en retient le rapport, même quand l’extension n’est pas là ; il n’est alors pas dessiné.
- **M-CTL-12** Les deux agissent sur Objekat par l'API seulement, mais ont sur le Mac les mêmes droits que tout programme du compte. Un script qui plante n'arrête ni l'application ni le son.
- **M-CTL-13** Un script ou une extension est grisé, avec la raison, si une commande qu'il déclare manque, si son programme est absent, ou si son langage d'effets ou ses accords ne se lisent pas.
