# Cartes son et transport : modèle

Interface : [../interface/audio.md](../interface/audio.md) · Son : [../moteur/audio.md](../moteur/audio.md)

- **M-AUD-01** Les choix de carte sont ceux de la machine, pas du projet, sauf réglage verrouillé (M-AUD-08).
- **M-AUD-02** Seul un choix fait dans le menu est mémorisé, jamais celui d'un script. La fréquence n'est jamais mémorisée : celle de la carte est prise au lancement, sauf si elle est verrouillée (M-AUD-08).
- **M-AUD-03** La sortie décide de la fréquence. L'entrée s'y aligne ou est refusée : un micro Bluetooth à 16 ou 24 kHz est refusé avec une sortie à 48 kHz, jamais converti. La fréquence est un réglage de la carte : la changer vaut pour les autres applications qui l'utilisent.
- **M-AUD-04** Une carte qui disparaît n'arrête pas l'application ; une autre carte de la machine prend la suite, la lecture continue dessus, et l'entrée revient à « Même carte que la sortie ». Quand la carte revient, on la rechoisit dans le menu. Exception : une carte verrouillée (M-AUD-08).
- **M-AUD-05** Un tempo par projet, de 20 à 300, annulable. Grille en mesures : les objets et la boucle suivent le tempo. ⌘Z sur le tempo recale aussi la boucle. Grille en secondes : rien ne bouge (M-MID-02). Le tempo peut varier dans le projet et différer dans un groupe : [tempo.md](tempo.md) **[écart E-TMP-02, E-TMP-03 : pas encore d'interface]**.
- **M-AUD-06** Chaque onglet a sa boucle de lecture, gardée tant qu'il est ouvert. Elle n'est pas enregistrée dans le fichier, et ⌘Z n'y touche pas, sauf si elle a bougé avec le tempo (M-AUD-05) ou avec le temps inséré ou supprimé (M-EDI-18).
- **M-AUD-07** Pendant un enregistrement, on ne change ni carte, ni fréquence, ni taille de bloc : les lignes sont grisées avec la raison.
- **M-AUD-08** Chaque réglage du menu audio (sortie, entrée, fréquence, taille de bloc, catégorie « Autre ») peut être verrouillé au projet : il est enregistré dans le fichier et repris à l'ouverture. Si la carte verrouillée est absente, le projet l'attend, sans en prendre une autre : il s'ouvre et se modifie, mais ne joue pas. Elle est reprise dès qu'elle revient ; retirer le verrou permet d'en choisir une autre.
- **M-AUD-09** L'onglet affiché décide des réglages audio : changer d'onglet applique ses verrous, et rend les réglages de la machine là où il n'y en a pas. Si la carte, la fréquence ou la taille de bloc change, la lecture s'arrête.

## Sorties et latence complexe

- **M-AUD-10** Latence complexe : la carte, l'écoute des entrées, le Main et les stems sortis directement sur la carte ont chacun leur latence. Aucune n'est plus petite que celle de la carte. Option éteinte, rien ne se règle : l'écoute des entrées est à la latence de la carte, tout le reste à 512, ou à celle de la carte si elle est plus grande.
- **M-AUD-11** La sortie et la latence du Main et des stems sont enregistrées dans le projet, avec le stem. Un stem qui va vers le Main suit la latence du Main. Au départ, le Main sort par la paire 1-2 à 512, et un stem sorti sur la carte est à 512.
- **M-AUD-12** L'option, la latence des entrées et l'isolation des plugins (M-AUD-14) sont des réglages de la machine, sauf si la catégorie « Autre » est verrouillée au projet : le cadenas les prend ensemble.
- **M-AUD-13** Une latence devenue plus petite que celle de la carte est jouée à celle de la carte ; le choix est gardé et revient dès que possible. Éteindre l'option garde aussi tous les choix.
- **M-AUD-14** Isolation des plugins : non (au départ), toute la session, tout sauf le monitoring, ou plugins spécifiques. Les plugins spécifiques se choisissent par sorte : toutes les copies d'un même plugin suivent. Leur liste est gardée quand on change de mode. Effet : S-PLG-10 à 17.
