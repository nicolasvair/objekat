# Hydra dans Objekat : proposition

Statut : **validée le 24 décembre 2026, en cours de codage.** Une fois codées, les règles partent dans `interface/`, `modele/` et `moteur/`, et ce fichier disparaît.

[Hydra](https://hydra.ojack.xyz) : un langage court pour fabriquer et déformer des images, par exemple `osc(10).kaleid(5).out()`.

## L'idée

- **Une seule chose nouvelle dans la chaîne : l'effet image « Hydra ».** Pas de générateur à part.
- Son code décide de ce qu'il est : s'il lit l'image qui entre (`s0`), c'est un effet ; sinon, c'est une source.
- Pour une image sans vidéo : Hydra se pose sur un **groupe**, vide ou non. Pas de nouvel objet.

| Dans Objekat, pour le son | Ici, pour l'image |
|---|---|
| Instrument posé sur un groupe | Hydra (source) posé sur un groupe |
| Plugin d'effet | Hydra qui lit `s0` |
| Paramètre de plugin automatisable | Curseur déclaré dans le code |

## Modèle

### Effet Hydra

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

- **M-HYD-10** Un modèle est un code tout prêt avec ses curseurs. Objekat en fournit une vingtaine ; ceux de l'utilisateur sont communs à tous les projets (comme M-PLG-10).
- **M-HYD-11** Poser un modèle copie son code dans la carte : le modifier ensuite ne change pas le modèle.

### Hydra sur un groupe

- **M-HYD-12** Tout groupe peut porter un Hydra, même vide (M-GRP-04) ou ne contenant que du son. Sa fenêtre donne la durée ; ses fondus, son mute et sa boucle agissent sur l'image.
- **M-HYD-13** Un groupe dont la chaîne contient un Hydra devient une seule image : ses images sont superposées, puis toute la chaîne s'applique une fois. Sans Hydra, rien ne change : chaque image reçoit la chaîne à part.
- **M-HYD-14** Sur un groupe, `s0` est donc l'image de son contenu, transparente s'il n'en a pas.

### Mélanges

- **M-HYD-15** Pas de mode de mélange dans l'interface pour l'instant. Dans le code, tous les mélanges d'Hydra sont disponibles, avec `s0` : `osc(10).blend(src(s0), 0.3).out()`.

## Interface

### Poser

- **I-HYD-01** Pour une source : ⌘G sur une zone vide crée le groupe (I-GRP-02), puis mode Image, « + », Hydra. Aucun geste nouveau.
- **I-HYD-02** « + » en mode Image : le sélecteur d'effets montre « Hydra » (code vide, qui laisse passer l'image), puis les modèles, rangés en Sources et Effets, avec la recherche.
- **I-HYD-03** La carte porte le nom du modèle, ou celui qu'on lui donne, et dit « source » ou « effet ».
- **I-HYD-04** Le bloc d'un groupe qui porte une source montre le nom de sa carte.

### Écrire

- **I-HYD-05** Double-clic sur la carte ouvre sa fenêtre : le code en haut, les curseurs dessous.
- **I-HYD-06** L'image suit la frappe : le code s'applique dès qu'il est valable.
- **I-HYD-07** Code faux : la dernière image valable reste, la ligne fautive est marquée en rouge avec le message, et la carte porte le signe d'erreur.
- **I-HYD-08** Un code copié depuis l'éditeur Hydra se colle tel quel. Une fonction absente d'Objekat est nommée dans le message.
- **I-HYD-09** Dans le code, les touches écrivent, espace compris. Échap rend le clavier à Objekat ; un second Échap ferme la fenêtre (I-SYS-12).
- **I-HYD-10** ⌘Z dans le code annule la frappe. Hors du code, toute la séance d'écriture est un seul pas.
- **I-HYD-11** « Enregistrer comme modèle… » est dans la fenêtre.

## Rendu

- **S-HYD-01** L'aperçu, l'image fixe et l'export donnent la même image. Le hasard d'un code est rejoué à l'identique.
- **S-HYD-02** `time` se compte en secondes depuis le début de l'objet, comme ses points de courbe (M-CRB-05) : déplacer, rogner ou couper ne change pas l'image. En boucle, `time` repart à chaque tour. Sur un groupe infini, il part du zéro de la timeline.
- **S-HYD-03** `bpm` est le tempo du projet : une liste `[1, 2, 3]` change à chaque temps. Le code peut fixer un autre `bpm`.
- **S-HYD-04** Un code qui relit sa propre sortie (`src(o0)`) a une mémoire, qui avance de 60 pas par seconde, comme dans Hydra. Elle repart du début de l'objet, à l'export aussi ; à l'arrêt, elle est recalculée sur 4 s au plus (comme le datamosh).
- **S-HYD-05** Une source remplit toute l'image. Sa taille est celle de l'export ; s'il n'y a aucune vidéo dans le projet, 1920 × 1080.
- **S-HYD-06** Un code trop lourd fait sauter des images, jamais du son (S-VID-02). Un code qui ne finit pas est arrêté et signalé comme une erreur.
- **S-HYD-07** Un code n'a accès ni aux fichiers, ni au réseau, ni à l'API.

## API

- **M-HYD-16** Tout passe par les commandes existantes : `video.effect.add` et `video.effect.set` reçoivent `code`, et répondent avec les curseurs trouvés ou l'erreur et sa ligne.

## Pas dans la première version

- Les modes de mélange dans l'interface, sur les branches et entre objets superposés.
- Le son dans le code (`a.fft`) : vaut 0. À faire ensuite : un Hydra posé sur un groupe écouterait le son de ce groupe.
- La souris, la webcam, la capture d'écran, les images et scripts chargés depuis le web, `s1` à `s3`.
- L'affichage des quatre sorties en mosaïque : `render(o1)` choisit la sortie montrée.
- Lier un curseur à un contrôleur : c'est refusé pour tous les effets image aujourd'hui.

## Règles existantes à modifier

| Règle | Changement |
|---|---|
| M-VID-05 | Tout groupe peut porter une chaîne d'effets image, même sans image. |
| S-VID-03 | Un groupe qui porte un Hydra compte pour une seule image, à la ligne du groupe. |
| I-VID-06 | Ajouter Hydra. |
| I-PLG-06 | Tout groupe propose Image ou Son ; sans image, il s'ouvre sur Son. |

## Comment c'est fait

- Le compilateur d'Hydra (JavaScript) tourne dans JavaScriptCore, fourni par macOS. Il produit un shader, traduit en Metal et dessiné dans la chaîne actuelle. Pas de page web, donc pas d'image à recopier ni d'horloge à part.
- **Essayé le 24 décembre 2026**, hors de l'application, sur cette machine : les 52 fonctions d'Hydra compilent en Metal, plus trois codes complets (simple, valeurs animées, relecture de `o0` avec deux sorties). Environ 0,13 s par compilation, moins de 0,01 ms par image pour calculer les valeurs animées.
- **Pas vérifié** : l'image obtenue comparée à celle d'Hydra, le coût du dessin, macOS 12, Intel.
- Licence : Hydra est en AGPL version 3, compatible avec Objekat. À citer dans `NOTICE` et `Credits.rtf`.
- Le format de projet change. Une version plus ancienne d'Objekat ne saura pas lire ces effets.

## Étapes

1. Effet Hydra par l'API : compilateur, dessin, mémoire, export. Comparaison des images avec Hydra.
2. Fenêtre de code, curseurs, automation.
3. Hydra sur un groupe, vide ou non.
4. Modèles.

## Décidé le 24 décembre 2026

- Un seul effet, pas de générateur à part.
- Modes de mélange dans l'interface : plus tard.
- `bpm` au tempo du projet.
- Le son dans le code : dans un second temps.
- Pour générer sans vidéo : Hydra sur un groupe, vide ou non. Pas d'objet « image vide ».
