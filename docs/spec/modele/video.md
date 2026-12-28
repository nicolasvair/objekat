# Vidéo : modèle

Interface : [../interface/video.md](../interface/video.md) · Rendu : [../moteur/video.md](../moteur/video.md)

- **M-VID-01** Une image est un objet de la timeline, sans son, sans stem et sans envoi.
- **M-VID-02** Import de MP4 et MOV seulement, dans un projet enregistré. L'import est un seul pas d'annulation.
- **M-VID-03** La vidéo reste à sa place ; ses pistes audio sont extraites dans le projet, sans conversion chaque fois que c'est possible. Sinon, un WAV à la profondeur de la source : rien de perdu, rien d'inventé (un MP3 ou un AAC passe en 16 bits, pas en 24).
- **M-VID-04** Une image se ralentit, s'inverse et boucle comme un son, mais n'a pas de courbe de vitesse. Ces réglages ne touchent que l'image : les sons du même groupe ne suivent pas.
- **M-VID-05** Une image, ou n'importe quel groupe, même sans image, porte une chaîne d'effets image, avec branches, automatisable.
- **M-VID-06** Une LUT importée (`.cube`) est copiée dans le projet.
- **M-VID-07** Le datamosh revient à l'image propre : jamais, à la coupe, après un temps, une mesure ou quatre mesures.
- **M-VID-08** Consolider un groupe qui contient une image donne un seul fichier, image et son, qu'on peut rouvrir. ProRes 422 par défaut (LT, 422 ou HQ au choix) ; ProRes 4444 d'office s'il y a des trous ou des fondus à l'intérieur, pour garder la transparence.
- **M-VID-09** Zoom (largeur et hauteur, liées ou non), position et angle sont un effet image, Transformation : il se pose sur une image ou sur un groupe, et s'automatise comme les autres.

## Hydra

[Hydra](https://hydra.ojack.xyz) est un langage court pour fabriquer et déformer des images, par exemple `osc(10).kaleid(5).out()`. C'est un effet image ; son code décide s'il est une source ou un effet.

- **M-HYD-25** Hydra est une extension (M-CTL-17). Objekat dessine les images ; l'extension apporte le langage, ses modèles et leurs textes. Une autre extension peut apporter un autre langage.
- **M-HYD-26** Sans l'extension, une carte Hydra garde sa place, son code, ses curseurs et leurs courbes, et laisse passer l'image. L'extension remise, l'effet est le même qu'avant. Les modèles de l'utilisateur ne sont jamais effacés.
- **M-HYD-01** Hydra est un effet image comme les autres : dans la chaîne ou une branche, déplaçable, copiable, avec interrupteur.
- **M-HYD-02** `s0` est l'image qui entre dans la carte. Dans une branche, c'est l'image qui entre dans la branche.
- **M-HYD-03** Un code qui ne lit pas `s0` est une source : il remplace l'image entrante, sauf là où il est transparent.
- **M-HYD-04** On peut poser plusieurs Hydra à la suite : le suivant reçoit l'image du précédent dans `s0`.
- **M-HYD-05** Chaque carte a son propre Hydra : ses sorties `o0` à `o3` et ses variables ne se voient pas d'une carte à l'autre.
- **M-HYD-06** Le code est enregistré dans le projet, avec la carte. Une copie est indépendante.

### Curseurs

- **M-HYD-07** `slider("vitesse", 10, 0, 60)` dans le code crée un curseur : nom, valeur de départ, minimum, maximum. Il s'emploie à la place de n'importe quel nombre : `osc(slider("vitesse", 10, 0, 60)).out()`.
- **M-HYD-08** Un curseur s'automatise comme tout paramètre d'effet image (M-CRB-01).
- **M-HYD-09** Le nom identifie le curseur : le retirer du code le cache, avec sa valeur et sa courbe ; réécrire le même nom les rend.

### Modèles

- **M-HYD-10** Un modèle est un code tout prêt avec ses curseurs. L'extension en fournit de deux sortes : les fonctions de base d'Hydra (M-HYD-19) et 25 modèles tout prêts. Ceux de l'utilisateur sont communs à tous les projets (comme M-PLG-10).
- **M-HYD-11** Poser un modèle copie son code dans la carte : le modifier ensuite ne change pas le modèle.

### Construire sans code

- **M-HYD-19** Chaque fonction courante d'Hydra est une carte à curseurs, sous son nom Hydra : générateurs (`osc`, `noise`, `voronoi`, `shape`, `gradient`, `solid`), géométrie, couleur, déformer et mélanger (`modulate`, `blend`, `add`, `mult`, `diff`, avec un générateur inclus).
- **M-HYD-20** Des cartes à la suite donnent l'image du code écrit d'un trait : `osc`, puis `rotate`, puis `kaleid` = `osc(…).rotate(…).kaleid(…).out()`. Une carte coupée sort de la suite.
- **M-HYD-21** La suite s'interrompt à un effet qui n'est pas Hydra, à un rack, ou à un code qui n'est pas une simple suite de fonctions (variables, `o0` à `o3`) : la carte d'après reçoit alors une image finie.
- **M-HYD-22** Un cinquième nombre dans `slider` donne le pas : `slider("côtés", 4, 3, 24, 1)`. Un curseur ne peut pas être piloté par un générateur.

- **M-HYD-23** Un générateur se mélange avec ce qui le précède : Normal, Ajouter, Multiplier, Différence ou Déformer, avec une quantité automatisable. À 100 % en Normal, il le recouvre. Posé après une autre carte, il commence à 50 %.
- **M-HYD-24** Pour traiter un générateur à part avant de le mélanger, on le met dans une branche parallèle.

### Sur un groupe

- **M-HYD-12** Tout groupe peut porter un Hydra, même vide (M-GRP-04) ou ne contenant que du son. Sa fenêtre donne la durée ; ses fondus, son mute et sa boucle agissent sur l'image.
- **M-HYD-13** Un groupe dont la chaîne contient un Hydra devient une seule image : ses images sont superposées, puis toute la chaîne s'applique une fois. Sans Hydra, rien ne change : chaque image reçoit la chaîne à part.
- **M-HYD-14** Sur un groupe, `s0` est donc l'image de son contenu, transparente s'il n'en a pas.

### Limites

- **M-HYD-15** Dans le code, tous les mélanges d'Hydra sont disponibles, avec `s0` : `osc(10).blend(src(s0), 0.3).out()`.
- **M-HYD-16** Tout passe par les commandes existantes : `video.effect.add` et `video.effect.set` reçoivent `code`, et répondent avec les curseurs trouvés ou l'erreur et sa ligne. `video.hydra.models` donne les modèles, que `video.effect.add` pose avec `model`.
- **M-HYD-17** Le son dans le code (`a.fft`) vaut 0. À faire ensuite : un Hydra posé sur un groupe écouterait le son de ce groupe.
- **M-HYD-18** Sans effet ou refusés dans un code : la souris, la webcam, la capture d'écran, les images et scripts du web, `s1` à `s3`. `render(o1)` choisit la sortie montrée ; les quatre en mosaïque ne s'affichent pas.
