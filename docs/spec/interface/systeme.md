# Système de design

Ce que tous les écrans ont en commun. Un autre fichier d'interface ne redit pas ces règles : il note seulement ses exceptions, avec leur raison.

Déjà écrites ailleurs et valables partout : gestes communs (I-TIM-01 à 05), aide des touches et cases de valeur (I-TIM-47, I-TIM-48), langues et raccourcis (I-APP-01 à 03).

## Principes

- **I-SYS-01** Même geste, même effet partout : timeline, synoptique, listes, piano-roll, bandes d'automation.
- **I-SYS-02** Une fonction nouvelle reprend un geste, un composant et une couleur qui existent déjà. Sinon, on ajoute d'abord la règle ici.
- **I-SYS-03** Le son et l'image se manipulent de la même façon.
- **I-SYS-04** On voit le résultat avant de lâcher la souris.
- **I-SYS-05** On fait puis on annule : une confirmation n'est demandée que si ⌘Z ne suffit pas, ou si l'effet touche des objets qu'on ne voit pas.

## Gestes

- **I-SYS-06** Clic : sélectionne. ⌘ clic : ajoute ou retire. ⇧ clic : étend.
- **I-SYS-07** Double-clic sur une chose qui se contient ou s'édite : l'ouvre ou la ferme. Sur une valeur : la remet au neutre. Dans le vide d'un éditeur : crée. Sur un point, une note, un fondu : l'efface.
- **I-SYS-08** Glisser vers le haut augmente une valeur, vers le bas la diminue. ↑ et ↓ aussi.
- **I-SYS-09** ⌥ donne la variante du geste : copier quand on déplace, refermer le trou quand on coupe ou efface, courber quand on règle une courbe.
- **I-SYS-10** Clic droit : les actions possibles sur ce qui est sous le pointeur, ou sur la sélection s'il en fait partie. Rien ne se modifie avant un choix.
- **I-SYS-42** Clic droit sur un objet : dissoudre le groupe, grouper, réunir ; consolider (un, plusieurs séparément, ou en exemplaires liés), dé-consolider ; couleur ; extensions. Sur la moitié haute du bloc : créer un marqueur d'objet. Sur une zone de temps, s'ajoutent : encapsuler dans un groupe, créer un clip aux, un clip MIDI, un commentaire. Rien d'autre.
- **I-SYS-11** ⌫ efface ce qui est sélectionné ; sur une valeur, la remet au neutre.
- **I-SYS-12** Échap annule le geste, le choix ou la fenêtre en cours, un niveau à la fois. Exception : sur la timeline, s'il n'y a rien à annuler, il ramène d'un coup à l'état de repos (I-TIM-13).
- **I-SYS-13** Un geste sur un élément sélectionné vaut pour toute la sélection. Sur un élément hors sélection, il ne vaut que pour lui.

## Couleurs

L'application est toujours sombre. Une couleur a un seul sens ; elle est toujours doublée d'une icône, d'un mot ou d'une forme.

- **I-SYS-14** Bleu d'accent : sélection, cible d'un dépôt, option active.
- **I-SYS-15** Un bloc de la timeline garde sa couleur ; sélectionné, elle devient plus dense, objet infini compris. Tout le reste se sélectionne en bleu, notes et points compris.
- **I-SYS-16** Jaune : solo, rien d'autre. Coupe, aimant et repères sont blancs.
- **I-SYS-17** Rouge : enregistrement, muet, erreur, fichier introuvable, saturation. Un envoi prend la couleur de l'aux visé.
- **I-SYS-18** Orange : avertissement, inactif avec une raison, geste refusé. La boucle est en bleu d'accent, le mode mapping en rose.
- **I-SYS-19** Vert : réussi, en marche, présent, et intervalle juste (I-MID-38) **[écart E-MID-10]**.
- **I-SYS-20** Violet : consolidé, contour, liens et contenu. Rien d'autre.
- **I-SYS-41** Cyan : une plage de temps.
- **I-SYS-21** Couleurs d'identité (stem, objet, plugin, bac FX link) : trois palettes distinctes, choisies par l'utilisateur, sans autre sens que « c'est le même ».

Exceptions : l'échelle des VU (I-MIX-11), les courbes de sonie avec leur légende, les traits dessinés par une extension, les canaux rouge, vert, bleu des réglages d'image, la pastille « + » verte d'une copie (convention du Mac).

## États

- **I-SYS-22** Survolé : léger éclaircissement, curseur adapté, et ce que fera le clic. Rien ne se déplace.
- **I-SYS-23** Éteint, muet ou indisponible : l'élément reste à sa place, à 50 % d'opacité. Exceptions sur la timeline : un objet muet est gris, sans transparence ; un objet exclu par un solo ou par le filtre de texte est à 25 %.
- **I-SYS-24** Une action impossible reste visible, grisée, avec sa raison. Elle n'est absente que si elle n'a aucun sens pour ce type d'objet.
- **I-SYS-25** Un geste refusé montre sa raison près du pointeur, avec un bip.
- **I-SYS-26** Un mode qui change le sens des clics se voit en permanence, et Échap en sort.
- **I-SYS-27** Au-delà d'une seconde, une attente montre sa progression, ou un rond qui tourne si sa durée est inconnue ; si elle peut être abandonnée, une croix.

## Composants

- **I-SYS-28** Une valeur se règle dans la même case partout : glisser, flèches, chiffres, double-clic, ⌫. Un curseur coulissant suit les mêmes règles.
- **I-SYS-29** Une fenêtre surgissante reste liée à l'élément qui l'a ouverte. Un clic dehors ou Échap la ferme, sans rien perdre.
- **I-SYS-30** Une fenêtre séparée sert à ce qu'on garde ouvert en travaillant. Elle retrouve sa place, celle d'un script comprise.
- **I-SYS-31** Une alerte bloquante sert seulement à une question ou à un échec qu'on ne peut pas ignorer. Un geste refusé donne un petit message près du pointeur, qui s'efface seul.
- **I-SYS-32** Une icône a un seul sens. Un bouton sans texte a une aide au survol, avec son raccourci.
- **I-SYS-43** Un choix parmi plusieurs, en menu déroulant, a un seul sélecteur dans toute l'app : la valeur à gauche, le double chevron à droite, sur fond neutre. Un clic ouvre le menu, le choix en cours coché. Réglage verrouillé : grisé, l'aide au survol dit pourquoi.

## Mesures

- **I-SYS-33** Quatre tailles de texte : 9 détail, 10 courant, 11 titre, 12 nom d'objet. Quatre arrondis : 4 petit élément, 6 bouton et bande, 10 panneau, 20 groupe. Une icône est libre, de 9 à 15. Exceptions : une note MIDI ou une marque de moins de 9 points garde un arrondi de 1 à 2.
- **I-SYS-34** Les nombres qui bougent gardent une largeur fixe et montrent leur unité.
- **I-SYS-35** La forme dit la nature : coins peu arrondis pour un son, un clip MIDI ou une image ; très arrondis pour un groupe ou un aux.

## Mots

- **I-SYS-36** On vouvoie. Phrases courtes, sans jargon du moteur.
- **I-SYS-37** Un message dit ce qui s'est passé, pourquoi, et quoi faire.
- **I-SYS-38** Un bouton d'alerte dit l'action (« Supprimer »), jamais « OK » ni « Oui ».
- **I-SYS-39** « … » à la fin d'une commande : elle demandera quelque chose avant d'agir.
- **I-SYS-40** Une chose a un seul nom, celui du glossaire, dans les trois langues. « FX link » ; « enregistrer » ; supprimer = la chose n'existe plus, retirer = elle sort d'ici.
