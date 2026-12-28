# Hydra en extension

Choisi le 28 décembre 2026 : **le moteur de shaders reste dans Objekat, le langage Hydra est une extension.**
Une autre extension pourra apporter un autre langage par la même porte ; aucune n'est écrite.

## Qui fait quoi

| Objekat | L'extension `tools/scripts/hydra/` |
|---|---|
| la carte dans la chaîne, sa fenêtre, ses curseurs, leurs courbes | le compilateur du langage (`hydra.js`) |
| le dessin (Metal), la mémoire d'image, l'aperçu, l'export | la lecture d'un code : a-t-il une mémoire, peut-on le joindre au suivant |
| les modèles de l'utilisateur (jamais effacés) | les modèles livrés, le nom des curseurs, les messages propres à Hydra (fr, en, es) |
| l'enfermement du code : ni fichier, ni réseau, 1 s au plus | la licence de Hydra |

Le contrat entre les deux est dans `tools/scripts/hydra/README.md`.

## Sans l'extension

- La carte garde sa place, son code, ses réglages, ses courbes. Elle est grisée, avec son nom, et laisse passer l'image.
- Ouvrir un projet qui en contient, exporter sa vidéo ou consolider un objet qui en porte une : Objekat le dit.
- Remise : l'effet repart comme avant. Le format du projet ne change pas.

## Limite

Le code de l'extension tourne dans Objekat, dans un moteur JavaScript fermé. Ce n'est pas un programme séparé
comme les autres extensions : un aller-retour entre deux programmes à chaque image coûterait la cadence.

## Essais

Un projet fait AVANT le changement (67 cartes ou suites de cartes, courbe, branche, mélanges, mémoire, code fautif),
134 images comparées au bit près avec l'extension : identiques. Sans elle : l'image passe, le fichier garde tout.
`tools/scenario_shader_absent.py` : retirer l'extension, enregistrer, rouvrir, la remettre, et les avertissements.
Pas vu à l'écran : la carte grisée, sa fenêtre, les alertes, le sélecteur.
