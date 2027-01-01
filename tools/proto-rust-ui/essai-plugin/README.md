# Essai : un éditeur de plugin et egui (jetable)

La question : une fenêtre egui peut-elle vivre avec l'éditeur d'un plugin hébergé par JUCE ? Deux façons :

- **à part** : l'éditeur a sa propre fenêtre native. C'est ce que fait Objekat aujourd'hui.
- **incrusté** : l'éditeur est une vue posée à l'intérieur de la fenêtre egui.

## Lancer

Depuis ce dossier, avec Rust et CMake (`brew install cmake` sur Mac) :

```sh
git submodule update --init ../../../JUCE
cargo run --release                                          # le plugin témoin, fourni
cargo run --release -- "/Library/Audio/Plug-Ins/VST3/Un plugin.vst3"
cargo run --release -- "AudioUnit:Effects/aufx,dely,appl"    # un Audio Unit, par son identifiant
cargo run --release -- --essai [PLUGIN]                      # joue tout seul, dit TOUT VA ou ÉCHEC
```

Puis « Charger », et « Fenêtre à part » ou « Dans cette fenêtre ». La première compilation prend quelques minutes (JUCE).
Sous Windows, les chemins de JUCE sont longs : `set CARGO_TARGET_DIR=C:\t`.

**À essayer sur Mac, avec de vrais plugins** : tourner un bouton, taper une valeur, ouvrir un menu du plugin,
redimensionner, fermer par la croix, puis taper dans le champ d'egui. Un plugin qui dessine en OpenGL ou Metal est
le cas le plus instructif.

## Résultats

Le script ouvre et ferme l'éditeur cinq fois de chaque façon, le redimensionne, envoie un réglage et le relit, et compte les
images d'egui pendant ce temps.

| Système | Plugin | À part | Incrusté |
|---|---|---|---|
| Linux (X11) | témoin VST3 | oui | oui |
| Windows | témoin VST3 | oui | oui |
| macOS | témoin VST3, AUDelay d'Apple (Audio Unit) | oui | oui |

Vu à l'écran et essayé à la souris et au clavier (événements simulés) : Linux seulement.
Sur macOS et Windows, le script dit que l'éditeur existe, qu'il est à l'écran et que ses réglages répondent ; personne
ne l'a regardé, et aucun plugin du commerce n'a été essayé. Sur la machine macOS, quelques images d'egui ont pris du retard à
l'ouverture (jusqu'à 826 ms une fois, en général moins de 100 ms).

Comment c'est fait : JUCE est une bibliothèque à part (`hote/`), chargée derrière une interface C. Sur Mac et Windows, la
boucle d'événements de winit fait vivre JUCE sans rien ajouter. Sous Linux il faut servir JUCE à la main, à chaque image.

## Connu

- Sous Linux, après avoir tiré le réglage du témoin, son champ de texte ne prend plus le clavier, dans les deux modes.
  Cause non cherchée ; l'incrustation n'y est pour rien.
- Sous Wayland, l'incrustation est refusée : ce système ne permet pas de poser la fenêtre d'un autre dans la sienne.
- Incrusté, l'éditeur couvre ce qu'egui dessine au même endroit, menus compris.
- Pas de son : seul l'éditeur est essayé.
