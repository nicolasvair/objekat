# Plugins et synoptique : interface

Modèle : [../modele/plugins.md](../modele/plugins.md) · Son : [../moteur/plugins.md](../moteur/plugins.md) · Envois, sidechain, VU : [mixage.md](mixage.md)

## Synoptique

- **I-PLG-01** Le synoptique montre le signal de l'objet sélectionné, de haut en bas : source, plugins, volume et pan, sortie. Les branches parallèles sont côte à côte.
- **I-PLG-02** Le même synoptique sert à un objet, un groupe, un aux, un stem, le Main, un envoi et une entrée.
- **I-PLG-03** « + » sur un câble ouvre huit directions, chacune avec une zone proche et une zone lointaine, soit seize zones réglables : plugin, étage de gain, branche, envoi, catégories. Une zone lointaine vide fait comme la proche. Les réglages valent pour tous les projets. Une zone liée à un plugin désinstallé est grisée. Un simple clic ouvre le navigateur.
- **I-PLG-04** Un fil seul = mono, deux = stéréo.
- **I-PLG-05** Chaque plugin a un VU et un interrupteur. Un étage de gain n'a pas d'interrupteur.
- **I-PLG-06** Tout groupe propose Image ou Son, comme tout objet qui a les deux, et s'ouvre sur Son ; un objet qui n'a que l'image s'ouvre sur Image. Le côté choisi est gardé par objet, avec le projet, comme l'onglet du panneau (I-TIM-43) : ni annulable, ni compté comme une modification.
- **I-PLG-22** S'il y a plus de place que nécessaire, le synoptique s'élargit pour occuper environ 75 % de la largeur visible, image comprise. La hauteur ne change pas. Plus large que cela au minimum, il garde sa taille et défile. Les zones Entrée et Stems gardent leur largeur ; une carte ne s'élargit que si son nom est coupé.

## Cartes

- **I-PLG-07** Clic sélectionne une carte, ⌘ clic en ajoute, double-clic ouvre ou ferme la fenêtre du plugin. Sur une carte d'une sélection multiple, il ouvre toutes leurs fenêtres, en mosaïque.
- **I-PLG-08** Glisser une carte la déplace, ⌥ la copie : dans la chaîne, sur un autre objet, sur un stem. Toute la carte se glisse et se double-clique, sauf l'interrupteur et la croix.
- **I-PLG-09** Avant de lâcher, on voit ce qui va se passer ; un dépôt impossible est annoncé par le curseur, et une ligne orange dit pourquoi.
- **I-PLG-10** Tant que des cartes sont sélectionnées, ⌫, ⌘C, ⌘V et ⌘D agissent sur elles. Un clic dans le vide du synoptique les prend aussi : on peut coller dans une chaîne vide, et ⌫ n'y efface jamais l'objet. Un clic dans la timeline rend ces touches aux objets.
- **I-PLG-11** L'interrupteur de plusieurs cartes : si une seule est allumée, il les éteint toutes.
- **I-PLG-20** Clic droit sur un plugin externe, seulement en mode « Plugins spécifiques » (I-AUD-16) : « Isoler « nom » », avec une coche. Le choix vaut pour toutes les copies de ce plugin. Catégorie « Autre » verrouillée au projet, ou enregistrement en cours : la ligne est grisée et dit pourquoi.
- **I-PLG-21** Au survol d'une carte de plugin : la latence du plugin, celle du buffer (« min » si c'est celle de la carte son) et le total, en échantillons et en ms. Sur une carte d'une sélection multiple : chaque plugin sélectionné, puis le buffer, puis le total. Le buffer est celui auquel la chaîne est calculée (S-AUD-07). Des branches parallèles comptent pour la plus lente ; un plugin éteint compte pour 0. Un étage de gain n'est pas listé.

## Navigateur

- **I-PLG-12** Il liste les plugins de la machine, par catégories nommées et colorées, avec recherche. Les catégories sont celles de l'utilisateur : un clic droit donne une ou plusieurs couleurs à un plugin, chaque couleur est un onglet qu'on peut nommer. Deux boutons masquent les Audio Unit ou les VST3.

## Fenêtre de plugin

- **I-PLG-13** Dans la barre de titre : cadenas, interrupteur, preset. Sous le plugin, dans la même fenêtre : sidechain, entrée, sortie, égaliser, compensation.
- **I-PLG-14** Entrée et sortie se règlent séparément. La flèche ↔ entre les deux les bouge ensemble : ce qu'elle ajoute en entrée, elle le retire en sortie.
- **I-PLG-15** « Égaliser » compare le niveau perçu à l'entrée et à la sortie du plugin, sur les 5 dernières secondes jouées fenêtre ouverte, puis règle la compensation seule. Il faut être en lecture, avec au moins 1 s de signal. Le réglage reste ensuite fixe.
- **I-PLG-16** Le cadenas garde la fenêtre visible quoi qu'on sélectionne, et la rouvre avec le projet.
- **I-PLG-17** Une fenêtre retrouve sa place tant que l'application reste ouverte ; une fenêtre cadenassée la garde dans le projet. F tenu + H masque ou montre toutes les fenêtres non cadenassées.
- **I-PLG-18** Une touche que le plugin n'utilise pas revient à Objekat : espace lance la lecture, sauf si le plugin garde la touche.

## Plugins manquants

- **I-PLG-19** À l'ouverture d'un projet, les plugins absents de la machine sont listés.
