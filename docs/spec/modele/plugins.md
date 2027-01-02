# Plugins : modèle

Interface : [../interface/plugins.md](../interface/plugins.md) · Son : [../moteur/plugins.md](../moteur/plugins.md) · Liens et canaux : [liens.md](liens.md)

## Chaîne

- **M-PLG-01** Une chaîne est une suite de plugins, d'étages de gain et de blocs parallèles. Une branche est une chaîne, avec son gain et son mute.
- **M-PLG-02** Formats : Audio Unit (sur Mac seulement) et VST3, plus les effets internes. Ailleurs que sur Mac, un Audio Unit est un plugin absent (M-PLG-12) : jamais remplacé par le VST3 du même nom.
- **M-PLG-03** Un bloc réduit à une seule branche redevient une suite simple.
- **M-PLG-13** Le son de cette branche ne change pas : si son gain n'est pas à 0 dB ou si elle est muette, un étage de gain (M-MIX-09) prend son gain et son mute, à la fin de ce qu'elle contenait.
- **M-PLG-04** Un instrument n'est pas dans la chaîne : il est la source d'un clip MIDI ou d'un groupe. Plusieurs instruments se superposent : chaque note les joue tous et leurs sorties s'additionnent.

## Identité et réglages

- **M-PLG-05** Chaque plugin a un identifiant unique dans le projet. Toute copie en reçoit un nouveau.
- **M-PLG-06** Un projet qui a des doublons s'ouvre ; ils sont signalés, et réparés seulement sur demande.
- **M-PLG-07** Le projet enregistre l'état complet du plugin, y compris ce qui a été réglé dans sa fenêtre.
- **M-PLG-08** L'interrupteur s'annule et s'enregistre.
- **M-PLG-09** Entrée, sortie et compensation appartiennent au plugin et le suivent dans une copie.

## Presets

- **M-PLG-10** Les presets d'Objekat sont rangés par plugin, communs à tous les projets. Un preset ne contient pas l'entrée, la sortie ni la compensation. Les presets d'usine du plugin sont proposés à côté, en lecture seule.
- **M-PLG-11** Un preset par défaut n'est posé que sur un plugin qu'on vient d'insérer, jamais sur une copie ni à l'ouverture.

## Plugin manquant

- **M-PLG-12** Un plugin absent de la machine reste à sa place, éteint, avec ses réglages, ses courbes, ses liens et sa sidechain. Enregistrer le garde ; il revient quand le plugin est réinstallé.
