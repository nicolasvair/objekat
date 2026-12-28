# Application et API : modèle

Interface : [../interface/application.md](../interface/application.md) · Contrat détaillé : [command_api.md](../../../OBJEKAT%20-%20claude%20project/docs/command_api.md)

## Plateforme

- **M-APP-01** macOS 12 et suivants, Apple Silicon et Intel, dans la même application.
- **M-APP-02** Licence AGPLv3 : toute dépendance doit être compatible.

## API

- **M-APP-03** Tout ce que fait l'interface peut être demandé par l'API, par le même chemin et avec les mêmes refus.
- **M-APP-04** `help` fait foi : il décrit chaque commande et ce qu'elle fait à l'annulation.
- **M-APP-05** L'API est toujours allumée, sans réglage pour l'éteindre. Elle n'écoute que sur la machine ; les programmes du compte y ont accès sans mot de passe.
- **M-APP-06** Une valeur donnée par l'API est exacte, sauf le volume, au dixième de dB ; la main, elle, est arrondie. Une valeur hors limites est ramenée à la limite, et la réponse le dit.
- **M-APP-07** Une commande qui ne change rien n'ajoute pas de pas d'annulation.
- **M-APP-08** Réponses et codes d'erreur sont en anglais et ne changent pas de sens. Une chose renommée dans l'application l'est aussi dans l'API ; l'ancien nom de la commande répond encore, autant que possible.
- **M-APP-09** L'API ne change jamais les réglages de la machine sans qu'on le demande.
- **M-APP-10** Une question qu'on poserait à l'écran devient un paramètre ; sans lui, la commande refuse, ne change rien et dit quoi préciser. Exception : copier un objet qui a des plugins, où elle lie (I-LIE-10).
- **M-APP-13** Chaque Objekat ouvert a sa propre adresse d'API et ne touche jamais à celle d'un autre. Le premier ouvert a l'adresse habituelle ; un script lancé depuis un Objekat parle à celui-là ; un script extérieur peut lister les Objekat ouverts, avec leur projet, et choisir.

## Sans interface

- **M-APP-11** `--headless` n'ouvre aucune fenêtre, quoi qu'on demande.
- **M-APP-12** À réglages égaux, un export lancé sans interface donne le même fichier que depuis la fenêtre, sauf plugin qui ajoute du hasard.

## Moteur audio

- **M-APP-14** Le moteur Rust joue par défaut ; Tracktion reste disponible. Le choix est celui de la machine, pas du projet, et vaut à partir du lancement suivant. Un projet s'ouvre et s'enregistre pareil avec les deux.
- **M-APP-15** Un lancement peut imposer son moteur (`--engine=rust` ou `--engine=tracktion`), sans changer le réglage.
