# Vidéo : rendu

Modèle : [../modele/video.md](../modele/video.md)

- **S-VID-01** L'image suit le son : c'est l'horloge audio qui commande.
- **S-VID-02** Si la machine ne suit pas, on saute des images, jamais du son.
- **S-VID-03** Images superposées : celle du dessus recouvre l'autre, sans limite de nombre. Une image entièrement cachée n'est pas calculée. Un groupe qui porte un Hydra compte pour une seule, à la ligne du groupe.
- **S-VID-04** Un fondu d'image va vers le noir, ou vers l'image du dessous.
- **S-VID-05** L'export vidéo donne la même image que l'aperçu, effets et superposition compris (formats : M-EXP-01).
- **S-VID-06** Un groupe muet ou hors de sa fenêtre cache aussi ses images.

## Hydra

- **S-HYD-01** L'aperçu, l'image fixe et l'export donnent la même image. Le hasard d'un code est rejoué à l'identique.
- **S-HYD-02** `time` se compte en secondes depuis le début de l'objet, comme ses points de courbe (M-CRB-05) : déplacer, rogner ou couper ne change pas l'image. En boucle, `time` repart à chaque tour. Sur un groupe infini, il part du zéro de la timeline.
- **S-HYD-03** `bpm` est le tempo que suit l'objet (S-TMP-07) : une liste `[1, 2, 3]` change à chaque temps. Si ce tempo varie, `bpm` est sa moyenne depuis le début de l'objet : `time * bpm / 60` compte alors toujours les temps écoulés. Le code peut fixer un autre `bpm`.
- **S-HYD-04** Un code qui relit sa propre sortie (`src(o0)`) a une mémoire, qui avance de 60 pas par seconde, comme dans Hydra. Elle repart du début de l'objet, à l'export aussi ; à l'arrêt, elle est recalculée sur 4 s au plus (comme le datamosh).
- **S-HYD-05** Une source remplit toute l'image. Sa taille est celle de l'export ; s'il n'y a aucune vidéo dans le projet, 1920 × 1080 à 30 images par seconde.
- **S-HYD-06** Un code trop lourd fait sauter des images, jamais du son (S-VID-02). Un code qui ne finit pas est arrêté et signalé comme une erreur.
- **S-HYD-07** Un code n'a accès ni aux fichiers, ni au réseau, ni à l'API.
