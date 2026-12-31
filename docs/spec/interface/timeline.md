# Timeline : interface

Modèle : [../modele/edition.md](../modele/edition.md) · Courbes et fondus : [courbes.md](courbes.md) · Coupe, zone, temps : [edition.md](edition.md)

## Règles communes à tous les gestes

- **I-TIM-01** ⇧ = plus fin. ⌘ = l'autre côté : aimant inversé, zoom, grand pas. ⌥ = la variante du geste (I-SYS-09).
- **I-TIM-02** ⌘ tenu ou lâché pendant un glisser prend effet dès que la souris bouge.
- **I-TIM-03** Ce qu'on voit et ce qu'on attrape est la même géométrie : une poignée affichée est toujours saisissable.
- **I-TIM-04** Une valeur posée à la main est arrondie à son cran ; l'aimant du temps ne joue pas sur les valeurs.
- **I-TIM-05** Un geste refusé ne fait rien à moitié, et dit pourquoi (I-SYS-25).

## Cliquer et sélectionner

- **I-TIM-06** Clic dans le vide : pose le point d'insertion, une ligne et un instant, et désélectionne.
- **I-TIM-07** Clic sur la moitié basse d'un bloc : sélectionne l'objet. Sur la moitié haute : pose le point d'insertion et montre l'objet dans l'inspecteur, sans le sélectionner. Sélectionner un objet amène le curseur à son début ; s'il y en a plusieurs, au début du premier.
- **I-TIM-08** ⌘ clic ajoute ou retire un objet. ⇧ clic étend la sélection. Dans le vide ou sur la moitié haute d'un bloc, ⇧ et ⌘ agissent sur la zone de temps.
- **I-TIM-09** ⌘A prend tout ce qui est au niveau courant : le groupe où l'on se trouve, sinon la timeline.
- **I-TIM-10** Glisser dans le vide ou sur la moitié haute d'un bloc trace une zone : une plage de temps sur une ou plusieurs lignes.
- **I-TIM-11** Une zone sélectionne les objets qu'elle contient en entier.
- **I-TIM-12** ↑ et ↓ déplacent la zone, ou à défaut le point d'insertion, d'une ligne. Rien d'autre ne bouge. Avec des objets sélectionnés et sans zone, une zone de leur taille apparaît sur la ligne voisine et les objets ne sont plus sélectionnés.
- **I-TIM-13** Échap, dans l'ordre : quitte un choix en cours ; abandonne l'édition d'un consolidé, après une question s'il a été modifié ; ferme les fenêtres de plugins en gardant la sélection ; sinon, ou s'il y a un solo, quitte le solo et désélectionne. Dans les deux premiers cas, il ne fait que ça ; dans les autres, il rend aussi l'outil de sélection et désarme les zones d'enregistrement.
- **I-TIM-14** ⌘R renomme ce qui est sélectionné : objet (ou plusieurs d'un coup), marqueur, commentaire, stem, bac FX link ou entrée.

## Zones d'un bloc

- **I-TIM-15** Moitié haute : fondus aux bords, zone au centre. Moitié basse : rognage aux bords, déplacement au centre.
- **I-TIM-16** Une poignée de bord fait 40 px, au plus un quart du bloc. Sous 30 px de large, un bloc n'a plus de poignée.
- **I-TIM-17** Un fondu posé s'attrape dans tout son triangle, moitié haute seulement. Un clip MIDI vide n'a pas de fondu.
- **I-TIM-18** Les repères de boucle passent avant le reste, sur toute la hauteur ; posés sur un bord, ils ne gardent que la moitié haute.
- **I-TIM-19** Le curseur dit ce que fera le geste : sens du rognage, fondu, déplacement, copie, interdit.

## Déplacer

- **I-TIM-20** Glisser déplace toute la sélection en gardant les écarts, y compris vers une autre ligne ou dans un groupe ouvert.
- **I-TIM-21** ⌥ glisser copie. La copie d'un groupe arrive repliée.
- **I-TIM-22** Glisser un bloc pris dans une zone déplace la zone et son contenu, découpé à ses bornes ; ⌥ en laisse une copie.
- **I-TIM-23** ⌥ glisser la moitié haute d'un bloc fait glisser son contenu audio, les bornes restant en place.
- **I-TIM-24** Déposer entre deux lignes insère une ligne.
- **I-TIM-25** Verrou du temps : les objets ne se déplacent plus que verticalement. Rognage, fondus, coupe, insertion et collage restent libres.

## Aimant

- **I-TIM-26** Le début de l'objet accroche en priorité, puis sa fin. Un bord voisin attire à moins de 5 px et passe avant la grille. Un marqueur ou le point d'insertion attire aussi à moins de 5 px, sauf si une ligne de la grille est aussi proche. Sinon, c'est la grille. Les bords des enfants visibles d'un groupe ouvert attirent comme les autres.
- **I-TIM-27** Les objets déplacés et leurs enfants ne servent jamais de cible. Un bord avant zéro non plus.
- **I-TIM-28** À plusieurs, l'aimant décide d'un seul déplacement, celui de l'objet tenu.

## Ouvrir

- **I-TIM-29** Double-clic : ouvre ou ferme un groupe, un consolidé, un clip MIDI (piano-roll). Sur un clip audio ou un aux : ses automations. Il agit pareil sur les deux moitiés du bloc.
- **I-TIM-30** ⌥ double-clic : ouvre ou ferme les automations de n'importe quel objet.
- **I-TIM-31** Contenu et automations se remplacent : un seul des deux est ouvert à la fois.
- **I-TIM-32** Un seul groupe est ouvert par ligne d'un même conteneur : en ouvrir un ferme son voisin de ligne.

## Voir

- **I-TIM-33** La forme d'onde montre ce qui sort : volume, fondus, vitesse, inversion, étages de gain de la chaîne principale. Le bord du bloc vaut 0 dBFS.
- **I-TIM-34** Un objet muet est grisé. Un enfant muet disparaît du dessin de son groupe replié.
- **I-TIM-35** Pastilles à droite du nom : FX link, envoi, plugins, sidechain (une pour la source, une pour celui qui reçoit), automation.
- **I-TIM-36** Le nom reste lisible quand le début du bloc sort de l'écran.
- **I-TIM-37** Un fichier introuvable se voit en rouge, y compris sur le groupe replié qui le contient.

## Zoom et navigation

- **I-TIM-38** R et T dézooment et zooment dans le temps ; ⌥R et ⌥T en hauteur. ⌘ molette fait les deux, l'axe étant fixé au début du geste. En largeur, le zoom se centre sur le curseur, même hors de l'écran, à défaut au milieu de l'écran. En hauteur, sur la sélection, à défaut le point d'insertion, à défaut le milieu.
- **I-TIM-39** Une grille par projet : secondes, ou mesures et temps. Le choix vaut partout ; les mesures d'un groupe qui a son tempo sont les siennes (I-TMP-09) **[écart E-TMP-03]**.
- **I-TIM-40** ⌥ clic dans la règle : la lecture saute à cet endroit.

## Commentaires

- **I-TIM-41** Un commentaire se déplace, se rogne, se copie, se coupe avec ⌘X et se supprime comme un objet, seul ou avec des objets. Il n'existe pas dans le moteur audio. L'outil Coupe le traverse et coupe l'objet qui est dessous.
- **I-TIM-42** Deux commentaires ne se chevauchent pas : celui qu'on pose rogne celui qui était là.

## Panneau gauche

- **I-TIM-43** Quatre onglets : objets, synoptique, Finder, entrées. Largeur et onglet sont gardés par projet.
- **I-TIM-44** Déposer plusieurs fichiers : même départ, une ligne chacun. ⌥ les met bout à bout sur une ligne.
- **I-TIM-45** Déposer un dossier crée des groupes imbriqués. Au-delà de 200 fichiers on demande ; au plus 2 000 fichiers et 8 niveaux.
- **I-TIM-50** Le Finder a une recherche et une pré-écoute.
- **I-TIM-51** Le Finder a des pastilles de dossiers, dessinées comme les catégories de plugins. Au départ il n'y en a aucune ; « + » demande un dossier et crée la pastille à la couleur suivante. Une pastille a toujours un dossier et porte son nom, ou celui qu'on lui donne.
- **I-TIM-52** Un clic montre le dossier où on l'avait laissé ; un double-clic sur la pastille affichée replie tout. On la fait glisser pour la déplacer. Rangée trop longue : elle défile comme celle des stems, « + » compris, avec un fondu et un chevron du côté caché.
- **I-TIM-53** Clic droit : renommer, couleur, changer de dossier, supprimer (avec confirmation). Rien n'est renommé ni effacé sur le disque.
- **I-TIM-54** Une pastille dont le dossier est introuvable reste, grisée ; un clic demande où il est.

## Clavier

- **I-TIM-47** Tenir une touche affiche, après un court délai, les raccourcis de cette touche.
- **I-TIM-48** La dernière case de valeur touchée garde les flèches, les chiffres et ⌫ jusqu'à Échap ou un clic dans la timeline. ⌫ y remet la valeur neutre et n'efface jamais l'objet. Les flèches avec ⇧ ou ⌘ lui restent aussi.
- **I-TIM-49** Outils : E sélection, C coupe, V volume, P pan, A aux, F effets, 1 à 9 stem.
