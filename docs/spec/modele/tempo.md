# Tempo et mesures : modèle

Interface : [../interface/tempo.md](../interface/tempo.md) · Son : [../moteur/tempo.md](../moteur/tempo.md) · Déposer un projet dans un autre : [projet.md](projet.md)

## Carte de tempo

- **M-TMP-01** Une carte de tempo dit où tombent les temps : des points de tempo et des changements de mesure. Le projet en a toujours une. Un groupe peut avoir la sienne ; sinon il suit celle du groupe le plus proche au-dessus de lui, à défaut celle du projet. Aucun autre objet n'en a. **[écart E-TMP-02, E-TMP-03]**
- **M-TMP-02** Le tempo est en noires par minute, de 20 à 300. Entre deux points, il va en ligne droite dans le temps ; deux points au même endroit font un saut. Avant le premier et après le dernier, il ne varie pas (M-CRB-04). **[écart E-TMP-02]**
- **M-TMP-03** Points et changements se comptent en temps musical depuis le début de la carte : déplacer ou régler un point décale dans le temps tout ce qui le suit. **[écart E-TMP-02]**
- **M-TMP-04** Une mesure dure ce que dit sa fraction : 6/8 vaut trois noires, et ses temps sont des croches. **[écart E-TMP-01]**
- **M-TMP-05** Un changement de mesure ouvre toujours une nouvelle mesure ; si la précédente n'est pas finie, elle est écourtée. Il redessine la grille et ne déplace aucun objet. **[écart E-TMP-02]**

## Ce qui suit le tempo

- **M-TMP-06** Grille en mesures : quand la carte change, chaque chose garde sa place musicale. Les débuts suivent ; les longueurs, courbes, marqueurs et boucles aussi, pour un clip MIDI, un aux et un groupe. Un son garde sa durée et n'est jamais étiré. Une image ne bouge pas. **[écart E-TMP-02]**
- **M-TMP-21** Quand le tempo monte, un son qui déborderait sur l'objet suivant de sa ligne est rogné au début de celui-ci : sa matière est cachée, pas perdue (M-EDI-03). Si le tempo redescend dans le même geste, il retrouve sa longueur ; ensuite, c'est ⌘Z. **[écart E-TMP-02]**
- **M-TMP-07** Les marqueurs et régions de la bande, les commentaires, la boucle de lecture et la zone de temps suivent de la même façon. **[écart E-TMP-02]**
- **M-TMP-08** Grille en secondes : rien ne bouge ; les notes sont recomptées pour sonner au même instant (M-MID-02).
- **M-TMP-09** Changer le tempo du projet déplace le début d'un groupe qui a son tempo, sans toucher à son contenu ni à sa durée. **[écart E-TMP-03]**
- **M-TMP-10** Grille en mesures : un objet posé là où le tempo est différent, plus loin ou dans un autre groupe, garde sa longueur musicale (clip MIDI, aux, groupe et son contenu). Un son, et un groupe qui a son tempo, gardent leur durée. Grille en secondes : tout garde sa durée. **[écart E-TMP-02]**
- **M-TMP-11** Un clip MIDI en boucle compte ses tours en temps musical : chacun suit le tempo de son endroit. Un groupe en boucle répète son motif tel qu'il sonne là où est son contenu. **[écart E-TMP-02]**
- **M-TMP-12** Temps inséré, supprimé ou dupliqué depuis la règle : la carte du projet suit. Inséré, il prend le tempo et la mesure de l'endroit ; supprimé, la suite garde les siens ; dupliqué, il copie ceux de la zone. Dans un groupe qui a son tempo, de même quand toutes ses lignes sont prises (M-EDI-17). Sinon, la carte ne change pas. **[écart E-TMP-02, E-TMP-03]**

## Tempo d'un groupe

- **M-TMP-13** Donner son tempo à un groupe copie la carte qu'il suivait, changements compris : rien ne bouge et rien ne change à l'oreille. Sa mesure 1 est à son début. **[écart E-TMP-03]**
- **M-TMP-14** Le lui retirer le remet sur la carte du dessus : en grille de mesures, son contenu s'y recale ; en secondes, rien ne bouge. **[écart E-TMP-03]**
- **M-TMP-15** La carte suit la matière du groupe : déplacer, copier et coller l'emportent, dans un autre projet aussi ; rogner la tête laisse la mesure 1 où elle était ; couper la donne aux deux morceaux. **[écart E-TMP-03]**
- **M-TMP-16** Dissoudre un groupe perd son tempo (M-GRP-06), mais rien ne bouge : les notes sont recomptées. Réunir garde la carte de gauche, sans rien déplacer non plus. **[écart E-TMP-03]**
- **M-TMP-17** Un infini ne peut pas avoir son tempo, et un groupe qui a le sien ne peut pas devenir infini : refusé, avec la raison. **[écart E-TMP-03]**
- **M-TMP-18** Un consolidé garde la carte avec laquelle il a été rendu : rouvert ailleurs, il donne le même son. Dé-consolidé, le groupe la garde comme tempo propre si elle diffère de celle de l'endroit ; pour un clip seul, les notes sont recomptées. **[écart E-TMP-03]**

## Enregistrement et annulation

- **M-TMP-19** Une carte est enregistrée dans le projet, et un geste dessus est un pas d'annulation. Ni écriture en direct, ni contrôle externe, comme la courbe de vitesse (M-CRB-12). **[écart E-TMP-02]**
- **M-TMP-20** Un projet ancien s'ouvre avec une carte d'un seul tempo et sonne pareil. S'il est en x/8, sa grille change (M-TMP-04) mais aucun objet ne bouge. **[écart E-TMP-01, E-TMP-02]**
