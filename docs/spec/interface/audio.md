# Cartes son et transport : interface

Modèle : [../modele/audio.md](../modele/audio.md) · Son : [../moteur/audio.md](../moteur/audio.md)

## Transport

- **I-AUD-01** Espace : lecture ; à l'arrêt, la tête revient au curseur. ⌥ espace : pause et reprise sur place.
- **I-AUD-02** ↩ ou Home arrête la lecture et remet la tête et le curseur à zéro.
- **I-AUD-03** L allume ou éteint la boucle ; en l'allumant, il la pose sur la sélection s'il y en a une. ⌘L la pose sur la sélection et l'allume. Dans la règle, on tire ses deux bords.
- **I-AUD-04** Le tempo se règle au clavier (↑ ↓ : 1, ⇧ 0,1, ⌘ 10, ou en tapant la valeur), en glissant sur le nombre ou à la molette dessus. Glisser et molette vont lentement et donnent des nombres entiers ; ⇧ donne les dixièmes.
- **I-AUD-05** La règle montre les secondes, ou les mesures en grille de mesures (secondes en gris). Le compteur à côté de Lecture reste en minutes et secondes.

## Cartes

- **I-AUD-06** Le menu audio choisit sortie, entrée, fréquence et taille de bloc. Le Main sort par la paire 1-2 de la carte ; un stem détaché peut avoir sa propre sortie (I-AUD-14).
- **I-AUD-07** L'entrée est par défaut « Même carte que la sortie ».
- **I-AUD-08** La barre de titre dit quand la carte est absente ou arrêtée. Une fréquence changée d'office, une entrée refusée ou un son coupé par surcharge met une pastille orange sur le bouton du menu audio ; un clic ouvre le menu, qui donne le détail.
- **I-AUD-09** À droite de chaque réglage du menu audio, un cadenas le verrouille au projet (M-AUD-08). Ouvert, il est presque transparent et apparaît quand le pointeur approche ; fermé, il reste visible. Une info-bulle l'explique.

## Latence séparée

- **I-AUD-10** Une option de la fenêtre Réglages (⌘,), éteinte par défaut, sépare la latence de la carte son de celle de la session (M-AUD-10). Son info-bulle dit pourquoi : s'entendre presque sans retard, même quand la session est lourde. Avec Tracktion, elle est grisée et le dit. **[écart E-AUD-07]**
- **I-AUD-11** Option allumée, la taille de bloc du menu audio s'appelle « Latence de la carte son ». Son cadenas (I-AUD-09) ne verrouille qu'elle : la latence de session est toujours celle du projet. **[écart E-AUD-07]**
- **I-AUD-12** La latence de session se lit et se règle dans la barre du haut du Main, en échantillons et en millisecondes. Un stem détaché qui a une sortie sur la carte a la sienne au même endroit ; un stem qui va vers le Main n'en montre pas. **[écart E-AUD-07]**
- **I-AUD-13** Le haut-parleur d'une entrée ou d'un groupe dit, au survol, le retard réel de l'écoute, plugins compris, et le plugin qui en ajoute le plus. **[écart E-AUD-07]**
- **I-AUD-14** La vue du signal d'un stem détaché choisit sa sortie : aucune, au départ, ou une paire de la carte. Si la carte n'a pas cette paire, le stem se tait et le dit ; le choix est gardé. Avec Tracktion, le stem se tait aussi et le dit. **[écart E-AUD-07]**
