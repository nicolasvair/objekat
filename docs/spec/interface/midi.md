# MIDI et enregistrement : interface

Modèle : [../modele/midi.md](../modele/midi.md) · Son : [../moteur/midi.md](../moteur/midi.md) · Cartes son : [audio.md](audio.md)

## Piano-roll

- **I-MID-01** Double-clic sur un clip MIDI ouvre le piano-roll sous le bloc. Double-clic y crée une note, longue d'une case de grille, ou en supprime une.
- **I-MID-02** On déplace, allonge, copie des notes. Les expressions ont leur bande dessous, avec un crayon. La vélocité se règle en ⌘ + glisser vertical sur la note, et aussi dans cette bande.
- **I-MID-03** ↑ et ↓ transposent les notes sélectionnées d'un demi-ton, avec ⌘ d'une octave.
- **I-MID-04** Clic droit : désactiver ou réactiver des notes. Désactivée, une note est grisée.
- **I-MID-05** Coller se fait au point d'insertion ; le clip s'allonge si besoin, sauf s'il est en boucle.
- **I-MID-06** Un clip vide sans instrument au-dessus de lui est signalé dans le synoptique ; la timeline ne le marque pas.
- **I-MID-21** Le menu des expressions commence par « Masquer », puis la vélocité, les expressions que le clip contient, et les autres.
- **I-MID-22** Dès que deux notes d'un clip sont sélectionnées, un cadre les entoure toutes, même hors de la vue ; ses poignées restent au milieu de la partie visible. Tirer son bord gauche ou droit étire leur temps, débuts et longueurs, en proportion ; l'autre bord ne bouge pas. Rien d'autre ne s'y tire. ⇧ ralentit, ⌘ inverse l'aimant. C'est le cadre des automations (I-CRB-17).
- **I-MID-23** À droite de la barre du piano-roll, trois boutons : l'ouvrir en bas de la timeline, l'ouvrir dans sa fenêtre, le fermer (comme le double-clic). Recliquer sur l'emplacement en cours, en bleu, le ramène sous le bloc. Le double-clic rouvre au dernier emplacement choisi. Un seul éditeur hors de son bloc à la fois. La zone du bas est celle du MIDI mapping (I-CTL-03) : ouvrir l'un y ferme l'autre.
- **I-MID-24** Hors de son bloc, le piano-roll montre le clip entier, puis défile. ⌘ molette et le pincement y zooment comme dans la timeline (I-TIM-38), centrés sur la souris ; la grille suit ce zoom.

## Entrées

- **I-MID-07** L'onglet Entrées montre les groupes d'entrées en haut, puis un rectangle par entrée de la carte et par clavier MIDI : nom, VU, écoute, effets. Un clic ouvre son synoptique. Une entrée MIDI s'écoute d'office dès qu'elle a un instrument ; une entrée de la carte, seulement si on le demande.
- **I-MID-08** Clic droit : réunir deux entrées voisines de la carte en paire stéréo, 1-2 comme 2-3, ou séparer une paire, dans un groupe ou en dehors. Les deux ne se touchent pas : 1-2 peut être une paire dans la liste, et 2-3 dans un groupe (M-MID-22). La paire prend la place de ses deux entrées, sans changer d'endroit, et montre leurs deux noms. Une entrée MIDI n'a ni mono ni stéréo.
- **I-MID-09** Glisser une entrée sur la timeline crée une zone d'enregistrement ; sur un groupe, elle la lui donne. Un fantôme montre le résultat, orange s'il est refusé (I-SYS-18).
- **I-MID-10** Le clavier de l'ordinateur peut servir de clavier MIDI.
- **I-MID-16** Plusieurs entrées sélectionnées se groupent avec ⌘G ou au clic droit, et se dégroupent au clic droit. Le groupe a un nom, un VU, une écoute et des effets ; il s'ouvre et se ferme pour montrer ses entrées. Celles-ci restent aussi dans la liste, en dessous.
- **I-MID-17** Glisser un groupe d'entrées sur la timeline crée un groupe du même nom, avec une zone d'enregistrement par entrée, une par ligne, dans l'ordre de la liste. Son rond [ o ] arme toutes les zones, son haut-parleur les fait toutes entendre ; chaque zone garde les siens.

## MPE

- **I-MID-25** La case « MPE », en bas de l'éditeur, donne à chaque note ses propres courbes (M-MID-31). La cocher affiche la hauteur ; le sélecteur propose alors aussi « Hauteur de la note », « Pression de la note » et « Timbre de la note ».
- **I-MID-26** La hauteur se dessine sur les notes, un demi-ton par ligne ; la pression et le timbre dans la bande du bas. Tant que la hauteur est choisie, la main règle les courbes, pas les notes ; avec un autre choix, les hauteurs restent visibles sur les notes.
- **I-MID-27** Les gestes sont ceux des automations (I-CRB-03, I-CRB-04, I-CRB-06, I-CRB-17) : double-clic, glisser un point ou une ligne, ⌥ pour courber, sélection au rectangle, cadre à huit poignées. La molette, elle, fait défiler. Haut et bas du cadre amplifient ou réduisent la hauteur autour de celle de la note.
- **I-MID-28** À la main, la hauteur va par dixièmes de demi-ton, avec un cran sur les demi-tons entiers ; pression et timbre vont par 1 %. ⇧ est dix fois plus fin.
- **I-MID-29** Là où plusieurs courbes se croisent, les notes sélectionnées répondent d'abord.
- **I-MID-30** ⌘C copie les points sélectionnés ; ⌘V les pose sur les notes sélectionnées, depuis le début de chacune. ⌫ n'efface que des points, jamais une note.
- **I-MID-31** Avec une extension d'accords (M-CTL-18), un clip MPE a un sélecteur de plus en bas de l'éditeur : l'accord, et la note de référence, prise dans la liste ou sur la note sélectionnée. Sans extension, rien n'apparaît.
- **I-MID-32** Un trait fin par ligne montre la hauteur juste du degré, avec son rapport et son écart en centièmes de demi-ton si la ligne est assez haute ; celui de la note de référence est plein. Le son ne change pas.
- **I-MID-33** À la main, le cran de la hauteur (I-MID-28) est alors sur les traits, au lieu des demi-tons entiers.

## Enregistrer

- **I-MID-11** Le rond [ o ] d'un groupe l'arme. S'il fait partie de la sélection, les autres zones sélectionnées suivent.
- **I-MID-12** Le haut-parleur à côté fait entendre l'entrée à travers les plugins du groupe, quand la tête de lecture est dans le groupe (S-MID-07).
- **I-MID-13** Le bouton Enregistrer est grisé si rien n'est armé, ou si le projet n'a jamais été enregistré et qu'une zone audio est armée. ⌘⇧R lance et arrête.
- **I-MID-14** La prise se dessine pendant qu'elle s'enregistre.
- **I-MID-15** Tout refus dit pourquoi : rien d'armé, projet non enregistré, entrée absente, entrée posée où elle ne va pas. Si le disque se remplit pendant la prise, l'app le dit et garde ce qui est enregistré.
- **I-MID-20** Le choix entre muter la prise précédente et ajouter sans muter n'est pas à l'écran pour le moment. Il existe toujours : un objet réglé sur « ajouter » le reste (M-MID-16), et la commande `rec.set_take_mode` le change.

## Fichiers MIDI

- **I-MID-18** Déposer un fichier MIDI sur la timeline crée un clip, ou un groupe replié s'il a plusieurs pistes (M-MID-25). Il se dépose comme un son : même aperçu, même aimant, seul ou à plusieurs, mêlé à des sons (I-TIM-24, I-TIM-44).
- **I-MID-19** Si le tempo du fichier diffère de celui du projet, une question demande au dépôt lequel garder, ou d'annuler. Elle n'est posée qu'une fois par dépôt, pour le premier fichier qui diffère. Un fichier sans tempo, ou en timecode, ne pose pas de question.
