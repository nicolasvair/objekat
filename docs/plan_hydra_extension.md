# Hydra en extension : plan à choisir

Rien n'est codé. Demande : Hydra ne fait plus partie d'Objekat de base, c'est une extension qui l'y ajoute.

## Ce qu'il y a aujourd'hui

- Dans l'app : le compilateur Hydra (`hydra.js`), ses modèles, l'éditeur de code, le dessin (Metal),
  les réglages automatisables, la mémoire d'image, l'export.
- Une extension est un dossier avec un `manifest.json` et un programme séparé, qui parle à l'app par un canal
  de commandes. Rien ne lui permet encore d'ajouter un effet image.

## Commun aux trois choix

- Un projet déjà fait garde tout : place de l'effet, code, réglages, courbes. Le format du projet ne change pas.
- Extension absente : la carte reste, grisée, avec « extension Hydra absente » ; elle laisse passer l'image telle
  quelle, à l'aperçu comme à l'export. L'export prévient avant de partir.
- Extension remise : l'effet repart comme avant.
- Les modèles enregistrés par l'utilisateur ne sont jamais effacés, même à la désinstallation.

## 1. L'extension apporte Hydra, Objekat garde l'accueil (recommandé)

Le dossier de l'extension contient le compilateur, les modèles livrés et la licence de Hydra. Objekat garde un
« effet image codé » général : fenêtre de code, réglages, dessin, automation, export.

- Pour : même vitesse, aperçu = export, pleine cadence ; Hydra et sa licence sortent vraiment de l'app ; un autre
  langage d'image pourrait venir par la même porte.
- On perd : l'extension n'est pas un programme séparé. Son code tourne dans l'app, enfermé dans un moteur
  JavaScript sans accès aux fichiers ni au réseau. L'éditeur de code reste dans l'app, invisible sans extension.
- À faire : le manifeste accepte une extension sans programme (`image_effect`), à écrire dans la spec.

## 2. Un programme séparé dessine les images

- Pour : la séparation est totale, une panne de Hydra ne touche pas l'app.
- On perd : un aller-retour entre deux programmes à chaque image et par effet, avec un risque de saccades ; la
  mémoire d'image, les branches parallèles et l'export image par image sont à refaire. De loin le plus long, et
  « aperçu = export » devient fragile.

## 3. Hydra reste dans l'app, avec un interrupteur

- Pour : très peu de travail, aucun risque.
- On perd : ce n'est pas une extension ; Hydra et sa licence restent livrés avec Objekat.

## Installation (choix 1 ou 2)

Proposé : l’extension est dans le dépôt (`tools/scripts/hydra/`), à côté des autres, et s'installe comme elles. Un projet qui contient du
Hydra ouvert sans elle le dit et indique quoi installer. Conséquence : après la mise à jour, il faut l'installer
une fois pour retrouver ses effets.

## Licence

Hydra est en AGPLv3, comme Objekat. Avec 1 ou 2, sa mention passe de `NOTICE` et `Credits.rtf` au dossier de
l'extension ; avec 3, rien ne change.

## Essais prévus

Copie d'un projet ancien avec Hydra (effet, source, courbe, branche) : ouvert avec l'extension, sans, puis de
nouveau avec ; enregistré sans elle puis relu ; images de l'aperçu et de l'export comparées à celles d'avant.
