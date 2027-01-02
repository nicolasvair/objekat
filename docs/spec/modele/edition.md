# Édition : modèle

Interface : [../interface/edition.md](../interface/edition.md), [../interface/timeline.md](../interface/timeline.md) · Son : [../moteur/edition.md](../moteur/edition.md)

## Objet

- **M-EDI-01** Tout ce qui est sur la timeline est un objet : clip audio, clip MIDI, image, groupe, aux. Il n'y a pas de piste ; une ligne n'est qu'une position. Les commentaires sont à part : ce ne sont pas des objets.
- **M-EDI-02** Un objet porte : début, durée, ligne, nom, couleur, volume, pan, mute, fondus, vitesse, inversion, boucle, plugins, envois, courbes, marqueurs, stem. Chaque type n'utilise que ce qui a un sens pour lui.
- **M-EDI-03** Un clip est une fenêtre sur un fichier. Rogner cache, n'efface jamais : rouvrir le bord rend la matière.
- **M-EDI-04** Un clip ne s'étend pas au-delà de son fichier, sauf en boucle. Groupe et clip MIDI n'ont pas cette limite.

## Zéro

- **M-EDI-05** Un objet déplacé s'arrête à zéro. Un groupe ne regarde que son propre début : ses enfants peuvent passer avant zéro.
- **M-EDI-06** Un objet déjà avant zéro y reste libre ; dès qu'il atteint zéro, il n'y retourne plus pendant ce geste.
- **M-EDI-07** Une sélection garde ses écarts : l'objet le plus contraint limite tout le monde.
- **M-EDI-08** Rogner à gauche n'emmène jamais un bord avant zéro.

## Chevauchement

- **M-EDI-09** Deux objets d'une même ligne ne se recouvrent pas, sauf dans un crossfade. Celui qu'on pose gagne : l'autre est rogné, coupé en deux ou supprimé. Un bus infini n'écrase rien et n'est jamais écrasé. Quand un geste déplace ou allonge les deux à la fois (temps inséré, supprimé ou dupliqué là où le tempo varie, crossfade rompu), celui de droite gagne.
- **M-EDI-10** Un morceau de moins d'une microseconde n'existe pas : il est ignoré, jamais gardé. Quand un objet en recouvre un autre, un reste de moins de 10 ms est supprimé.

## Coupe

- **M-EDI-11** Couper donne deux objets complets : même son, mêmes réglages, plugins copiés, courbes et marqueurs à leur place.
- **M-EDI-12** Les faces ouvertes par une coupe n'ont pas de fondu.
- **M-EDI-13** Retirer de la matière raccourcit le fondu du bord touché ; bouger un bord garde la longueur de son fondu.
- **M-EDI-14** La sélection suit la matière : un objet non sélectionné ne le devient pas ; coupé en deux, le plus court morceau reste sélectionné, le gauche à égalité.
- **M-EDI-15** Une coupe ou un effacement de zone ne touche jamais un bus infini.

## Temps

- **M-EDI-16** Refermer, insérer ou dupliquer du temps agit dans un seul conteneur : le plus haut que la sélection touche. Rien ne bouge en dehors.
- **M-EDI-17** Seules les lignes sélectionnées bougent. Le conteneur ne change de durée que si toutes ses lignes sont prises.
- **M-EDI-18** Depuis la règle, c'est le temps lui-même : marqueurs, régions et commentaires suivent. La boucle de lecture suit aussi ; si tout ce qu'elle entoure est supprimé, elle s'éteint.
- **M-EDI-19** Un commentaire suit son début : avant le trou il reste, dedans il disparaît, après il glisse.
- **M-EDI-20** Un groupe en boucle ou un consolidé ouvert refuse qu'on insère ou retire du temps dedans.

## Réunir

- **M-EDI-21** Réunir demande des objets du même type, qui se suivent sur la même ligne, dans le même conteneur, sans rien entre eux. Pour des sons : le même fichier lu en continu, sans écart.
- **M-EDI-22** Pour les autres types, un écart devient du silence. Les réglages de l'objet de gauche gagnent ; une courbe qui n'existe qu'à droite est gardée. Fondus : entrée du premier, sortie du dernier, aucun aux jointures.
- **M-EDI-23** Refusé pour : boucle, infini, consolidé, ARA.

## Copie

- **M-EDI-24** Une copie reprend tout : mix, envois, plugins avec leurs réglages du moment, courbes ; pour les plugins, selon le choix fait (I-LIE-10). Elle ne partage rien avec l'original, sauf un FX link ou un contenu consolidé. Les liens avec un contrôleur ne sont pas copiés (M-CTL-04).
- **M-EDI-25** Envois et clés internes à ce qu'on copie visent les copies. Ceux qui visaient l'extérieur continuent d'y viser. Entre deux projets : M-PRJ-18.

## Annulation

- **M-EDI-26** Un geste = un pas. Un geste qui ne change rien n'en crée pas et ne vide pas « refaire ».
- **M-EDI-27** Tout ce qui change le son s'annule, bypass compris. Exceptions : solo, boucle de lecture, écoute.
- **M-EDI-28** 50 pas sont gardés par onglet. Ils ne sont pas enregistrés avec le projet.
- **M-EDI-29** Annuler est refusé pendant un enregistrement.
- **M-EDI-30** Un réglage fait dans la fenêtre d'un plugin est un pas à part.
