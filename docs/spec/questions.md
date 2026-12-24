# Écarts et questions

## Écarts : décidés, pas encore dans le code

| N° | Règle | Ce que fait le code |
|---|---|---|
| E-MIX-01 | M-MIX-34 | Supprimer le dernier objet ou stem en solo laisse un solo vide : tout devient muet. |
| E-MIX-02 | M-MIX-04 | Un stem renuméroté ne renomme pas son bac FX link. |
| E-MIX-03 | S-MIX-27 | Corrigé dans `main` (patch 0062 et étages de gain en branche parallèle), jamais écouté. |
| E-MIX-04 | S-MIX-30 | La fin d'un groupe est coupée de la latence de ses plugins. Corrigé sur `fix/fin-groupe-envoi-courbe`, pas mergé. |
| E-MIX-05 | M-MIX-11, S-MIX-04 | Un gain de stem et de Main existe encore : enregistré, sonore, réglable par l'API (`stem.set_gain`). À retirer ; un projet qui en a un devra garder son niveau, par un étage de gain. |
| E-MIX-06 | I-MIX-39 | La fenêtre d'un instrument n'a pas de barre sidechain. |
| E-MIX-07 | M-MIX-19, M-MIX-20 | Les boucles sont jugées entre groupes entiers : deux groupes qui s'envoient l'un à l'autre, ou un aux qui envoie vers un aux contenu dans un groupe de son niveau, sont refusés même sans vraie boucle. |
| E-MIX-08 | M-MIX-25 | Consolider avec un envoi avant volume est refusé, sans question. |
| E-MIX-09 | S-MIX-26 | La clé prise sur l'enfant d'un groupe muet passe encore. |
| E-PRJ-01 | M-PRJ-08 | Les formats jusqu'à 24 sont encore convertis à l'ouverture. |
| E-VID-01 | S-VID-05 | L'export compose bien toutes les images ; la fenêtre d'export dit encore « image de la première vidéo ». |
| E-PLG-01 | M-PLG-12 | Ouvrir le projet retire le plugin, après un message ; enregistrer ensuite le perd. |
| E-PRJ-02 | M-PRJ-09 | Il s'ouvre sans rien dire, et l'enregistrer peut perdre ce que l'application ne connaît pas. |
| E-GRP-01 | M-GRP-26 | Elle est remplacée par du silence. |
| E-GRP-02 | M-GRP-25 | Il le fait sans prévenir. |
| E-EXP-01 | S-EXP-03 | En direct, la qualité est un cran en dessous. |
| E-EXP-02 | S-EXP-04 | Le solo en cours s'entend dans le fichier. |
| E-SYS-02 | I-SYS-15 | Contour bleu sur un objet infini. Notes, points et expressions sélectionnés en jaune. |
| E-SYS-03 | I-SYS-16 | Jaune aussi pour la coupe, l'aimant et les repères du Finder. |
| E-SYS-04 | I-SYS-17 | Envois en rouge dans l'outil Aux. |
| E-SYS-05 | I-SYS-18 | Boucle et mode mapping en orange. Refus en rouge pour une zone d'enregistrement. |
| E-SYS-06 | I-SYS-20 | Contour du consolidé en indigo. Cartes d'effets image en violet. |
| E-SYS-07 | I-SYS-23 | De 40 à 60 % selon l'endroit. |
| E-SYS-08 | I-SYS-25 | 28 refus sur 32 font seulement un bip. |
| E-SYS-09 | I-SYS-33 | 50 textes ou icônes et 107 arrondis hors des tailles prévues. |
| E-SYS-10 | I-SYS-40 | 15 textes « fx link » ou « lien FX », 8 « sauvegarder », 1 « enlever », des « supprimer » qui devraient être « retirer ». |
| E-SYS-11 | I-SYS-28 | Quatre curseurs coulissants sans retour au neutre ni réglage fin. |
| E-SYS-12 | I-SYS-32 | Sept boutons à icône sans aide au survol. |
| E-SYS-13 | I-SYS-36, I-SYS-37, I-SYS-38 | Un texte tutoie, un bouton dit « OK », cinq messages parlent de « sidecar » ou de « console ». |
| E-SYS-14 | I-SYS-17 | Bouton Annuler teinté de rouge dans les fenêtres d'extension. |
| E-SYS-15 | I-SYS-31 | Un geste refusé ouvre une alerte à fermer : infini, canaux, groupe à instrument, enregistrement, Melodyne, onglets. |

Détail, avec les endroits du code : [ecarts_design.md](ecarts_design.md).

## Questions : à trancher

Aucune pour le moment.
