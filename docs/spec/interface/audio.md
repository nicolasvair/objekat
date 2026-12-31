# Cartes son et transport : interface

Modèle : [../modele/audio.md](../modele/audio.md) · Son : [../moteur/audio.md](../moteur/audio.md)

## Transport

- **I-AUD-01** Espace : lecture ; à l'arrêt, la tête revient au curseur. ⌥ espace : pause et reprise sur place.
- **I-AUD-02** ↩ ou Home arrête la lecture et remet la tête et le curseur à zéro.
- **I-AUD-03** L allume ou éteint la boucle ; en l'allumant, il la pose sur la sélection s'il y en a une. ⌘L la pose sur la sélection et l'allume. Dans la règle, on tire ses deux bords.
- **I-AUD-04** Le tempo se règle au clavier (↑ ↓ : 1, ⇧ 0,1, ⌘ 10, ou en tapant la valeur), en glissant sur le nombre ou à la molette dessus. Glisser et molette vont lentement et donnent des nombres entiers ; ⇧ donne les dixièmes. Avec une courbe : I-TMP-01 **[écart E-TMP-02]**.
- **I-AUD-05** La règle montre les secondes, ou les mesures en grille de mesures (secondes en gris). Le compteur à côté de Lecture reste en minutes et secondes.

## Cartes

- **I-AUD-06** Le menu audio choisit sortie, entrée, fréquence et taille de bloc, puis une catégorie « Autre », tout en bas (I-AUD-10). La paire de sorties de chaque stem se choisit sur le stem (I-AUD-14).
- **I-AUD-07** L'entrée est par défaut « Même carte que la sortie ».
- **I-AUD-08** La barre de titre dit quand la carte est absente ou arrêtée. Une fréquence changée d'office, une entrée refusée ou un son coupé par surcharge met une pastille orange sur le bouton du menu audio ; un clic ouvre le menu, qui donne le détail.
- **I-AUD-09** À droite de chaque réglage du menu audio, un cadenas le verrouille au projet (M-AUD-08). Ouvert, il est presque transparent et apparaît quand le pointeur approche ; fermé, il reste visible. Une info-bulle l'explique.

## Sorties et latence complexe

- **I-AUD-10** La catégorie « Autre » du menu audio contient l'option « Latence complexe », éteinte par défaut (M-AUD-10). Son info-bulle dit pourquoi l'allumer : s'entendre presque sans retard, même quand la session est lourde. Un cadenas verrouille la catégorie au projet, comme les autres (I-AUD-09).
- **I-AUD-11** Option allumée, la taille de bloc du menu audio s'appelle « Latence de la carte son ».
- **I-AUD-12** Option allumée, le Main et chaque stem sorti directement sur la carte ont un sélecteur de latence, dans la barre du haut de leur vue du signal. Choix : « min », la latence de la carte son, puis les tailles au-dessus, jusqu'à 2048, en échantillons et en millisecondes. Un stem qui va vers le Main, ou nulle part, n'en a pas. Option éteinte, aucun sélecteur.
- **I-AUD-13** Au survol d'une entrée (toute sa carte) ou d'un stem dans la barre du haut : la latence des plugins traversés jusqu'à la carte son, celle du buffer (« min » si c'est celle de la carte), et le total, en échantillons et en ms, comme pour un plugin (I-PLG-21). Les convertisseurs de la carte ne sont pas comptés. Le nom, le haut-parleur et le niveau gardent leur aide ; celle du haut-parleur ne parle pas de latence.
- **I-AUD-14** La vue du signal d'un stem choisit sa sortie. Le Main : une paire de la carte. Un autre stem : « vers le Main », au départ, une paire de la carte, ou « pas de sortie ». Une paire que la carte n'a pas reste choisie et marquée absente (S-AUD-09).
- **I-AUD-15** Option allumée, l'onglet Entrées a en haut un seul sélecteur de latence, valable pour toute l'écoute : entrées, claviers MIDI et groupes. Mêmes choix que I-AUD-12, « min » par défaut.

## Isolation des plugins

- **I-AUD-16** La catégorie « Autre » contient « Isoler les plugins » : Non, Toute la session, Tout sauf le monitoring, Plugins spécifiques. Une info-bulle explique chaque choix. Sous le dernier, la liste des plugins externes du projet et de ceux déjà choisis, chacun avec une coche ; en cocher un passe dans ce mode. Dans ce mode, on peut aussi le faire au clic droit sur le plugin (I-PLG-20).
- **I-AUD-17** La fenêtre d'un plugin isolé est la même que celle des autres : une seule fenêtre, tous les réglages d'I-PLG-13, cadenas compris. Seul le rangement en mosaïque lui manque.
