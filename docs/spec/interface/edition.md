# Édition : interface

Modèle : [../modele/edition.md](../modele/edition.md) · Son : [../moteur/edition.md](../moteur/edition.md)

## Coupe

- **I-EDI-01** Avec l'outil Coupe, un clic divise l'objet sous le pointeur ; si cet objet est sélectionné, toute la sélection est coupée au même instant. La coupe suit l'aimant ; à moins de 10 px d'un bord, rien ne se passe.
- **I-EDI-02** Glisser à droite garde la gauche, glisser à gauche garde la droite. Le geste compte à partir de 8 px.
- **I-EDI-03** ⌥ pendant ce glisser referme aussi le trou.
- **I-EDI-04** C puis ↩ coupe au point d'insertion, ou aux deux bornes de la zone. Sans zone, on coupe les objets sélectionnés, sinon ceux de la ligne du point d'insertion.

## Effacer, copier

- **I-EDI-05** ⌫ efface la sélection, ou ce que contient la zone. ⌥⌫ efface et referme. Exception : sans zone, avec l'outil Volume, Pan ou Envoi, ⌫ remet ce réglage à sa valeur neutre et garde les objets.
- **I-EDI-06** ⌘C, ⌘X et ⌘V portent sur la zone s'il y en a une, sinon sur les objets.
- **I-EDI-07** Coller se fait au point d'insertion, ou au début et sur les lignes de la zone. Sans ligne visée, on colle sur les lignes d'origine.
- **I-EDI-08** ⌘D répète la sélection juste après elle-même, en recouvrant ce qui suit.

## Temps

- **I-EDI-09** ⌥⌘D duplique la zone, ou sans zone les objets sélectionnés, en repoussant la suite. **[écart E-EDI-05]** La règle offre aussi insérer et supprimer du temps.
- **I-EDI-10** Insérer, supprimer ou dupliquer du temps à travers un groupe ou un aux pose une question : Réunir (il reste entier et change de durée), Garder coupés ou Annuler. Le choix n'est pas mémorisé. Pas de question pour l'outil Coupe, ni pour une boucle, un consolidé ou un infini.
- **I-EDI-11** Le menu contextuel offre « Réunir » quand les objets le permettent (M-EDI-21) ; sinon la commande est grisée, avec la raison.

## Annulation

- **I-EDI-12** ⌘Z annule, ⌘⇧Z refait, un pas à la fois, y compris dans un consolidé ouvert. **[écart E-EDI-06]** Une série de crans de molette rapprochés compte pour un seul pas.
