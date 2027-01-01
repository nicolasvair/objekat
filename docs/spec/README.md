# Spec d'Objekat

Ce que l'application **doit** faire. La spec fait autorité sur le code : quand ils divergent, c'est un écart à noter, puis à corriger d'un côté ou de l'autre.

## Trois parties

| Partie | Répond à | Ne parle pas de |
|---|---|---|
| [interface](interface/) | ce qu'on voit, ce que fait un geste ou une touche | calcul du son, structure du code |
| [modele](modele/) | ce qu'est un objet, ce qui est permis, enregistré, annulable | pixels, touches |
| [moteur](moteur/) | ce qu'on entend, à partir du modèle | le moteur utilisé : la règle vaut pour tous, l'actuel comme celui en Rust |

Une règle n'est écrite qu'à un endroit ; les autres parties y renvoient par son numéro.

## Écrire une règle

- Une ligne, au présent, vérifiable. Vocabulaire : le [glossaire](../../OBJEKAT%20-%20claude%20project/docs/glossary.md).
- Numéro stable, jamais réutilisé : `I-MIX-01` (interface), `M-MIX-01` (modèle), `S-MIX-01` (son, partie moteur).
- Sans marque, la règle décrit le code actuel et rien ne la conteste.
- **[écart E-XXX-00]** : le voulu est décidé, le code ne le fait pas encore.
- *(à confirmer)* : écrit tel que le code fait aujourd'hui ; l'utilisateur veut l'essayer avant de trancher.
- **[question Q-MIX-01]** : le voulu n'est pas décidé ; la ligne décrit le code actuel.
- Écarts et questions sont réunis dans [questions.md](questions.md). Une question tranchée devient une règle ou un écart, et quitte la liste.

## Changer un comportement

1. Modifier la règle dans la spec.
2. Modifier le code et son test, dans le même commit que la spec.

## Domaines

| Domaine | Interface | Modèle | Moteur |
|---|---|---|---|
| Système de design (commun à tous) | [interface](interface/systeme.md), [écarts](ecarts_design.md) | – | – |
| Timeline | [interface](interface/timeline.md) | [édition](modele/edition.md) | – |
| Édition | [interface](interface/edition.md) | [modele](modele/edition.md) | [moteur](moteur/edition.md) |
| Groupes, consolidés, boucle, infini, vitesse | [interface](interface/groupes.md) | [modele](modele/groupes.md) | [moteur](moteur/groupes.md) |
| Courbes et fondus | [interface](interface/courbes.md) | [modele](modele/courbes.md) | [moteur](moteur/courbes.md) |
| Mixage | [interface](interface/mixage.md) | [modele](modele/mixage.md) | [moteur](moteur/mixage.md) |
| Plugins et synoptique | [interface](interface/plugins.md) | [modele](modele/plugins.md) | [moteur](moteur/plugins.md) |
| FX link, canaux, Melodyne | [interface](interface/liens.md) | [modele](modele/liens.md) | [moteur](moteur/liens.md) |
| MIDI et enregistrement | [interface](interface/midi.md) | [modele](modele/midi.md) | [moteur](moteur/midi.md) |
| Cartes son et transport | [interface](interface/audio.md) | [modele](modele/audio.md) | [moteur](moteur/audio.md) |
| Tempo et mesures | [interface](interface/tempo.md) | [modele](modele/tempo.md) | [moteur](moteur/tempo.md) |
| Projet et fichiers | [interface](interface/projet.md) | [modele](modele/projet.md) | – |
| Export et marqueurs | [interface](interface/export.md) | [modele](modele/export.md) | [moteur](moteur/export.md) |
| Vidéo | [interface](interface/video.md) | [modele](modele/video.md) | [moteur](moteur/video.md) |
| Contrôle externe et scripts | [interface](interface/controle.md) | [modele](modele/controle.md) | – |
| Application et API | [interface](interface/application.md) | [modele](modele/application.md) | – |

« – » : rien à dire, ou dit dans la partie d'à côté.

## Ce qui a été vérifié (24 décembre 2026)

- Interface et modèle : bornes, gestes et refus principaux relus dans le code. Rien n'a été essayé à l'écran.
- Moteur : les règles viennent du modèle, de ce que l'application envoie au moteur et des décisions écrites. Rien n'a été mesuré ni écouté pour cette spec : ce sont les buts des tests à écrire.
