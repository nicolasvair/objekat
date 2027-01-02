# MIDI et enregistrement : interface

Modèle : [../modele/midi.md](../modele/midi.md) · Son : [../moteur/midi.md](../moteur/midi.md) · Cartes son : [audio.md](audio.md)

## Piano-roll

- **I-MID-01** Double-clic sur un clip MIDI ouvre le piano-roll sous le bloc. Double-clic y crée une note, longue d'une case de grille, ou en supprime une.
- **I-MID-02** On déplace, allonge, copie des notes. Les expressions ont leur bande dessous, avec un crayon. La vélocité se règle en ⌘ + glisser vertical sur la note, et aussi dans cette bande.
- **I-MID-03** ↑ et ↓ transposent les notes sélectionnées d'un demi-ton, avec ⌘ d'une octave.
- **I-MID-04** Clic droit : désactiver ou réactiver des notes. Désactivée, une note est grisée.
- **I-MID-05** Coller se fait au point d'insertion ; le clip s'allonge si besoin, sauf s'il est en boucle.
- **I-MID-06** Un clip vide sans instrument au-dessus de lui est signalé dans le synoptique ; la timeline ne le marque pas.

## Synoptique d'un groupe et d'un clip MIDI

- **I-MID-44** En tête du synoptique d'un groupe, son nom sur toute la largeur ; dessous, le choix Audio / MIDI, puis infini, boucle et tempo propre. Un type impossible est grisé, avec sa raison (M-MID-47).
- **I-MID-45** Un groupe audio n'a pas de zone MIDI. L'entrée reste au-dessus du groupe ; son menu ne propose que les entrées de la carte pour un groupe audio, que les entrées MIDI pour un groupe MIDI.
- **I-MID-46** La zone MIDI, en bleu, ne contient que les instruments, côte à côte, et à leur droite un « + » qui en ajoute un. Dans un groupe, elle forme un seul bloc avec la tête (I-MID-44). Dessous, sans cadre, un fil descend de chacun dans son chemin : ses plugins, son gain, son mute, et la corbeille qui supprime la branche, comme toute branche parallèle. Les chemins se rejoignent avant les effets communs. Un seul instrument : un simple fil, sans gain ni corbeille.
- **I-MID-47** La croix d'un instrument laisse son emplacement vide, avec « + Instrument », en orange ; sa chaîne reste dessous.
- **I-MID-48** Dans un sous-groupe d'un groupe MIDI, la zone MIDI dit seulement « Joué par », avec le nom du groupe qui porte l'instrument.
- **I-MID-21** Le menu des expressions commence par « Masquer », puis la vélocité, les expressions que le clip contient, et les autres.
- **I-MID-22** Dès que deux notes d'un clip sont sélectionnées, un cadre les entoure toutes, même hors de la vue ; ses poignées restent au milieu de la partie visible. Tirer son bord gauche ou droit étire leur temps, débuts et longueurs, en proportion ; l'autre bord ne bouge pas. Rien d'autre ne s'y tire. ⇧ ralentit, ⌘ inverse l'aimant. C'est le cadre des automations (I-CRB-17).
- **I-MID-23** À droite de la barre du piano-roll, trois boutons : l'ouvrir en bas de la timeline, l'ouvrir dans sa fenêtre, le fermer (comme le double-clic). Recliquer sur l'emplacement en cours, en bleu, le ramène sous le bloc. Le double-clic rouvre au dernier emplacement choisi. Un seul éditeur hors de son bloc à la fois. La zone du bas est celle du MIDI mapping (I-CTL-03) : ouvrir l'un y ferme l'autre.
- **I-MID-24** Hors de son bloc, le piano-roll montre le clip entier, puis défile. Il défile, dans le temps et verticalement dans les hauteurs, et zoome avec les gestes et les touches de la timeline (I-TIM-38), mais sa vue lui est propre : bouger l'un ne bouge jamais l'autre. ⌘ molette et le pincement s'y centrent sur la souris, R et T sur le curseur s'il est dans le clip, sinon sur le milieu. La grille suit ce zoom.
- **I-MID-43** La molette et le pincement agissent là où est la souris, sans changer le focus. Les touches agissent là où est le focus : l'éditeur MIDI ou la timeline, jamais les deux. Un clic dans l'un le lui donne ; ouvrir l'éditeur aussi ; le fermer le rend à la timeline. En fenêtre, il suit la fenêtre active. Cela vaut pour R, T, ⌥R, ⌥T, les flèches, ⌘A, ⌘C, ⌘X, ⌘V, ⌫ et Échap ; le transport et ⌘Z répondent partout. Si rien n'est pris dans l'éditeur, ces touches n'y font rien : elles n'atteignent jamais le clip dans la timeline. Un champ en cours de saisie garde le clavier. Un trait bleu en haut de l'éditeur dit qu'il a le focus. Dans son bloc, le piano-roll n'a pas de vue propre : R et T y zooment la timeline.

## Entrées

- **I-MID-07** L'onglet Entrées montre les groupes d'entrées en haut, puis un rectangle par entrée de la carte et par clavier MIDI : nom, VU, écoute, effets. Un clic ouvre son synoptique. Une entrée MIDI s'écoute d'office dès qu'elle a un instrument ; une entrée de la carte, seulement si on le demande.
- **I-MID-08** Clic droit : réunir deux entrées voisines de la carte en paire stéréo, 1-2 comme 2-3, ou séparer une paire, dans un groupe ou en dehors. Les deux ne se touchent pas : 1-2 peut être une paire dans la liste, et 2-3 dans un groupe (M-MID-22). La paire prend la place de ses deux entrées, sans changer d'endroit, et montre leurs deux noms. Une entrée MIDI n'a ni mono ni stéréo.
- **I-MID-09** Glisser une entrée sur la timeline crée une zone d'enregistrement ; sur un groupe, elle la lui donne. Un fantôme montre le résultat, orange s'il est refusé (I-SYS-18).
- **I-MID-10** Le clavier de l'ordinateur peut servir de clavier MIDI.
- **I-MID-16** Plusieurs entrées sélectionnées se groupent avec ⌘G ou au clic droit, et se dégroupent au clic droit. Le groupe a un nom, un VU, une écoute et des effets ; il s'ouvre et se ferme pour montrer ses entrées. Celles-ci restent aussi dans la liste, en dessous.
- **I-MID-17** Glisser un groupe d'entrées sur la timeline crée un groupe du même nom, avec une zone d'enregistrement par entrée, une par ligne, dans l'ordre de la liste. Son rond [ o ] arme toutes les zones, son haut-parleur les fait toutes entendre ; chaque zone garde les siens.

## MPE

- **I-MID-25** La case « MPE », en bas de l'éditeur, donne à chaque note ses propres courbes (M-MID-31). La cocher affiche la hauteur ; le sélecteur propose alors aussi « Hauteur de la note », « Pression de la note » et « Timbre de la note ».
- **I-MID-26** La hauteur se dessine sur les notes, un demi-ton par ligne ; la pression et le timbre dans la bande du bas. Avec la hauteur choisie, la main règle la courbe quand elle est dessus, la note partout ailleurs (I-MID-34) ; avec un autre choix, les hauteurs restent visibles et la main n'a que les notes.
- **I-MID-27** Sur une courbe, les gestes sont ceux des automations (I-CRB-03, I-CRB-04, I-CRB-06, I-CRB-17) : double-clic, glisser un point ou une ligne, ⌥ pour courber, cadre à huit poignées. La molette, elle, fait défiler. Haut et bas du cadre amplifient ou réduisent la hauteur autour de celle où la note commence. Un rectangle tiré dans le vide prend des notes ; avec ⌥, les points de la hauteur.
- **I-MID-28** À la main, la hauteur va au trait le plus proche de la grille de hauteur (I-MID-36), comme le temps sur la sienne ; sans aimant, par dixièmes de demi-ton. ⌘ inverse l'aimant (I-TIM-01) ; ⇧ est dix fois plus fin, sans aimant. Pression et timbre vont par 1 %.
- **I-MID-29** Là où plusieurs courbes se croisent, les notes sélectionnées répondent d'abord.
- **I-MID-30** ⌘C et ⌫ valent pour ce qu'on a pris en dernier : des points, ou des notes, jamais les deux. Cliquer une note hors de sa courbe lâche les points, et ⌫ efface alors la note ; cliquer un point le prend, et ⌫ n'efface que lui. Après avoir réglé une courbe sans prendre de point, ⌫ ne fait rien. ⌘V pose ce qui a été copié : des points, sur les notes sélectionnées, depuis le début de chacune ; des notes, comme en I-MID-05.
- **I-MID-31** Avec une extension d'accords (M-CTL-18), le mode « Intervalles » de la grille de hauteur (I-MID-36) propose ses accords et la note de référence, prise dans la liste ou sur la note sélectionnée. Sans extension, il est grisé, ou n'a que « Selon la référence » si le projet a une référence (I-MID-40).
- **I-MID-32** Un trait fin par ligne montre la hauteur juste du degré, avec son rapport et son écart en centièmes de demi-ton si la ligne est assez haute ; celui de la note de référence est plein. Le son ne change pas.
- **I-MID-33** En mode « Intervalles », l'aimant de la hauteur est sur les traits, au lieu des demi-tons entiers.

### Notes et courbes ensemble

- **I-MID-34** Hors de sa courbe, une note MPE se manipule comme une note ordinaire (I-MID-01, I-MID-02) : glisser la déplace, ses bords l'allongent, double-clic la supprime, et dans le vide en crée une. Glisser vers le haut ou le bas va par demi-tons entiers et garde l'écart de la note. Dans la note, la courbe se saisit le long de son tracé, à moins d'un sixième de ligne au-dessus ou au-dessous ; hors de toute note, un peu plus loin. Aux deux bords de la note, c'est le bord, sauf sur un point, qui se prend au milieu de la hauteur. Sur une ligne trop basse pour les deux, la note l'emporte. Plusieurs notes sélectionnées ont leur cadre (I-MID-22), et tirer le bord de l'une rogne ou allonge toutes les autres ; si ce sont des points qui sont pris, le cadre est le leur. Le curseur dit ce qui sera pris.
- **I-MID-35** Une note MPE se dessine à la hauteur où elle commence à sonner, même entre deux lignes : son bloc est au début de sa courbe (M-MID-38). Tirer ce début emmène le bloc. Tirer le bord gauche fait commencer la note ailleurs sur sa courbe : le bloc se recale au lâcher.

### Grille de hauteur

- **I-MID-36** Un sélecteur « Grille » en bas de l'éditeur d'un clip MPE a trois modes : « Demi-tons », « Intervalles » (I-MID-31 à I-MID-33, I-MID-40) et « Fréquences ». Il vaut pour le projet. Choisir un accord passe en « Intervalles » ; en changeant de mode, l'accord reste retenu. L'aimant de la hauteur a son bouton à côté, indépendant de celui du temps. Un projet neuf est en demi-tons, aimant mis.
- **I-MID-37** En mode « Fréquences », chaque ligne et chaque note montrent leur fréquence en hertz, à deux décimales : celle de la note à son début, et celle sous la main pendant un geste. L'aimant reste sur les demi-tons. Sur des lignes trop basses, seuls les do disent la leur ; si deux notes se gênent, la sélectionnée garde la sienne, sinon la première.

### Intervalles justes d'une note

- **I-MID-38** Avec une extension qui apporte des intervalles (M-CTL-19), un sélecteur « intervalle », à côté de la grille, choisit celui à montrer : « Aucun », ou un seul à la fois, dans l’ordre de l’extension. Chacun dit son nom, son rapport et sa taille en demi-tons (quinte, 3/2 : 7,02). Il vaut pour le projet, hors de l’historique ; un projet neuf n’en montre aucun. Quand une seule note MPE est sélectionnée et que la hauteur est choisie, deux traits verts le marquent, un au-dessus et un au-dessous, sans les octaves suivantes, chacun avec son rapport. Ils suivent la courbe de la note ; avant et après elle, ils gardent sa première et sa dernière hauteur. Tous les modes de la grille les montrent. Sans extension, il n’y a ni sélecteur ni traits.
- **I-MID-39** Tirer la courbe d'une autre note s'aimante aux deux traits verts comme à la grille ; à distance égale, le vert l'emporte. La sélection ne change pas pendant ce geste : la note verte reste le repère.

### Accordage de référence

- **I-MID-40** Un bouton « Accordage » dans la ligne d'options d'un clip MPE dit son rôle : « Libre », « Référence » ou « Suit la référence » (M-MID-39 à M-MID-44). Dès que le projet a une référence, le mode « Intervalles » propose « Selon la référence » : les traits changent alors avec ses accords, au fil du temps ; un clip de la référence, lui, garde alors les demi-tons. Une note posée dans un clip qui suit est juste d'emblée.
- **I-MID-41** Le même menu a « Figer l'accordage » (M-MID-44) et, clip en « Référence » avec l'extension « Intervalles justes », « Accorder… » (M-MID-45). Clic droit sur une note qui suit : la détacher ou la rattacher. Une note détachée a un contour pointillé.
- **I-MID-42** « Accorder… » ouvre un panneau : pureté (du piano aux accords purs), notes tenues (de libres à fixes), septième naturelle ou classique. Le résultat se voit et s'entend pendant le réglage. Un interrupteur « Écouter l’accordage » rend les notes d'origine le temps de comparer, panneau ouvert et réglages gardés ; il est toujours mis à l'ouverture. Valider garde l'accordage, même interrupteur coupé ; Annuler rend tout. S'il y a des notes sélectionnées, elles seules bougent, les autres servent d'appui.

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
