# Application et API : modèle

Interface : [../interface/application.md](../interface/application.md) · Contrat détaillé : [command_api.md](../../../OBJEKAT%20-%20claude%20project/docs/command_api.md)

## Plateforme

- **M-APP-01** macOS 12 et suivants, Apple Silicon et Intel, dans la même application.
- **M-APP-02** Licence AGPLv3 : toute dépendance doit être compatible.

## API

- **M-APP-03** Tout ce que fait l'interface peut être demandé par l'API, par le même chemin et avec les mêmes refus.
- **M-APP-04** `help` fait foi : il décrit chaque commande et ce qu'elle fait à l'annulation.
- **M-APP-05** L'API est éteinte par défaut et n'écoute que sur la machine.
- **M-APP-06** Une valeur donnée par l'API est exacte ; seule la main est arrondie.
- **M-APP-07** Une commande qui ne change rien n'ajoute pas de pas d'annulation.
- **M-APP-08** Réponses et codes d'erreur sont en anglais et ne changent pas de sens. Une commande renommée garde son ancien nom.
- **M-APP-09** L'API ne change jamais les réglages de la machine sans qu'on le demande.
- **M-APP-10** Une question qu'on poserait à l'écran devient un paramètre ; sans lui, l'API choisit la réponse qui ne perd rien.

## Sans interface

- **M-APP-11** `--headless` n'ouvre aucune fenêtre, quoi qu'on demande.
- **M-APP-12** Un export lancé sans interface donne le même fichier que depuis la fenêtre.
