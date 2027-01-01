# Prototype d'interface en Rust (jetable)

La timeline d'Objekat refaite avec egui 0.38 / eframe (rendu wgpu), pour décider si l'interface peut quitter
SwiftUI et tourner sur macOS, Windows et Linux. Aucun lien avec l'app : crate autonome, lecture seule,
**n'écrit jamais dans le projet ouvert**.

## Lancer

Sur Mac, avec [Rust](https://rustup.rs) 1.95 ou plus récent, depuis ce dossier :

```sh
cargo run --release -- "/chemin/vers/Mon projet.objekat.json"     # aussi .objekat et .json
```

La première compilation prend quelques minutes. `--release` compte : sans lui, le dessin est bien plus lent.

```sh
cargo run --release -- --rapport PROJET           # ce qui est lu, ignoré, non montré ; sans fenêtre
cargo run --release -- --generer gros projets/gros     # 2 500 objets et 60 WAV (84 Mo) ; ou petit
cargo run --release -- --banc projets/gros/projet.objekat.json     # joue défilement et zoom, affiche les temps, quitte
cargo run --release -- --capture PROJET image.png # écrit une image de la fenêtre
cargo test                                        # tout se teste sans fenêtre
```

Gestes : molette = défiler · ⌘ molette ou pincer = zoom sous le pointeur · ⌘⌥ molette = hauteur · R / T et ⌥R / ⌥T ·
clic, ⌘ ou ⇧ clic, cadre depuis le vide · glisser le bloc ou ses bords (⌘ inverse l'aimant, Échap abandonne) ·
double-clic = ouvrir un groupe · ⌘R renommer · ⌘Z / ⇧⌘Z · ⌘A · ⌫ · clic droit. Ctrl remplace ⌘ ailleurs que sur Mac.

## Le rendu : celui de l'app

Le dessin de la timeline reprend, valeur par valeur et couche par couche, le code Swift (`TimelineView.plainBlocksCanvas`,
`GroupBlocksCanvas`, `WaveformDrawing`, `MidiNotesDrawing`, `TimeRulerView`). Sur Mac, la police, les SF Symbols et les
couleurs grises et d'accent sont demandés au système, et la surface passe en Display P3. Ailleurs, police d'egui et symboles
redessinés : leur licence réserve SF aux systèmes d'Apple.

La CI vérifie que macOS rend bien ses symboles, et garde une image de la fenêtre (`fenetre-macos-latest`, 7 jours).

**Jamais comparé à l'app côte à côte.** Écarts connus :

- seule la timeline est concernée : barre d'outils, transport, panneaux et menus de l'app ne sont pas refaits ;
- non dessinés : marqueurs, commentaires, automations, pastilles d'état à droite des noms, vignettes des images,
  voile de survol, tête de lecture, étages de gain et courbes de volume ou de vitesse dans la forme d'onde ;
- à partir de 3 000 points par seconde, l'app lit les échantillons ; ici l'enveloppe reste à 32 échantillons par case ;
- lissage des bords : par le GPU (MSAA ×4) et non par CoreGraphics ; petites différences possibles au pixel près, dans le
  texte aussi ;
- dans un grand arrondi, une note MIDI trop près du coin est omise au lieu d'être découpée.

## À juger sur ton Mac

**Personne n'a encore vu ni touché ce prototype sur un vrai écran**, et il n'a **jamais lu un vrai projet**
(le dépôt n'en contient pas). À regarder en premier :

1. `--rapport` sur un vrai projet : rien d'inattendu dans « inconnu » ou « ignoré » ?
2. Le trackpad : défilement, inertie, pincement, zoom ancré.
3. La même session dans l'app et ici, côte à côte : couleurs, texte à petite taille, symboles.
4. La fluidité sur un gros projet (temps affichés en bas à droite).
5. Renommer avec des touches mortes, puis avec le menu des accents (touche tenue).

## Ce qui marche

| | Vérifié comment |
|---|---|
| Lecture tolérante du format 60, rapport ; 300 projets abîmés au hasard sans plantage | tests |
| Lignes, groupes ouverts et imbriqués, hit-test, aimant, zoom ancré, annuler / rétablir | tests |
| Rogner laisse la matière en place (vitesse, inversion, boucle, MIDI) | tests |
| Souris, clavier, cadre, menu contextuel, barre de menus, renommer, dépôt d'un fichier | tests : événements egui simulés, sans fenêtre |
| Glisser avec aimant, touches mortes (`^ ´ ¨`), menus, seconde fenêtre, zoom | vraie fenêtre sous Linux/X11, événements du système simulés |
| Formes d'onde dans des fils à part, pyramide de niveaux ; WAV, AIFF, FLAC, MP3, M4A/AAC, ALAC | tests en WAV seulement |
| Ouverture de la fenêtre et rendu d'images | Linux, macOS et Windows, par le banc de la CI |

Aspect, confort des gestes, dépôt réel depuis le Finder : **non vus**.

## Ce qui manque

- Hors du prototype, comme demandé : son, plugins, vidéo, enregistrement, inspecteur.
- Lu mais non montré (compté dans le rapport) : marqueurs, commentaires, automations, envois, plugins, consolidés ouverts,
  piano-roll. Une bande d'automation ouverte dans le fichier ne réserve pas ses lignes.
- Poser un objet sur un autre ne le rogne pas (M-EDI-09) : ils se superposent.
- Différences avec l'app : tout le bloc se déplace et les bords se rognent sur toute la hauteur (pas de zone de temps ni de
  fondu à la souris) ; le cadre garde les objets contenus en entier.
- Pas de défilement automatique quand on glisse au bord, ni de boîte « Ouvrir » : argument ou dépôt.

## Différences entre les trois systèmes

- **Dépôt de fichiers** : winit 0.30 ne donne pas la position. Elle est demandée au système (`ui/pointer.rs`, une fonction par
  système) : les fichiers arrivent sous la souris, aimantés, avec un fantôme pendant le survol, y compris dans un groupe
  ouvert. Vérifié par un vrai dépôt sous Linux/X11 ; sur Mac et Windows, seule la compilation l'est. Sous **Wayland**,
  winit 0.30 ne transmet aucun dépôt (XWayland requis). winit 0.31, encore en bêta, règle les deux.
- **⌃ clic sur Mac** n'est pas un clic droit pour winit ni egui : corrigé ici (`control_click`), à vérifier.
- **Barre de menus** : dans la fenêtre partout. Sur Mac ce n'est donc pas celle du haut de l'écran.
- **Touches mortes** : essayées sous X11. Sur Mac et Windows elles passent par la composition du système, simulée en test.
- Rendu : Metal, Direct3D 12 ou Vulkan, choisi par wgpu, sans code à part. Linux demande un pilote Vulkan.
- Le reste du code est commun : seuls `ui/pointer.rs` et le ⌃ clic dépendent du système.

## Mesures

Gros projet (2 501 objets, 87 lignes affichées), second tour, tous parcours réunis. En ms : **médiane / p95 / max**.

| Machine | Rendu | Blocs au plus | Interface | Image (processeur) | Entre deux images |
|---|---|---|---|---|---|
| Linux, conteneur | **logiciel** (llvmpipe) | 685 | 0,9 / 6,5 / 9,4 | 5,0 / 16,5 / 20,7 | 44 / 116 / 132 |
| macOS, CI | Metal **virtualisé** | 595 | 0,8 / 4,0 / 7,2 | 2,2 / 9,5 / 15,3 | 3,6 / 11,3 / 58,4 |
| Windows, CI (parcours court) | **logiciel** (Direct3D 12, WARP) | 638 | 1,9 / 21,0 / 33,1 | 4,0 / 26,0 / 38,2 | 45 / 134 / 161 |

La fenêtre est plus petite en CI (1024 points de large) que dans le conteneur (1400).

- « Interface » : notre code (gestes, géométrie, dessin des formes). « Image » y ajoute la tessellation et l'envoi au GPU.
- **Aucun de ces chiffres ne vient d'un vrai GPU.** « Entre deux images » mesure surtout le rendu logiciel ; c'est la colonne à
  refaire sur un vrai Mac. Le dessin fidèle à l'app coûte
  plus cher que le premier essai : p95 « interface » de 2,8 à 6,5 ms sous Linux, tout le projet à l'écran. Sur la machine
  Windows de la CI il atteint 21 ms, au-delà des 16,7 ms d'un écran à 60 Hz ; rien n'a encore été optimisé.
- Lire les sons en même temps (premier tour) ne change pas les temps de façon visible.

## Avis : egui pour Objekat

**Pour la timeline, oui.** Le dessin à la main est direct, rapide, et se teste sans fenêtre, du clic au modèle. C'est
le meilleur résultat du prototype. Mais ce n'est pas là que SwiftUI est difficile à remplacer.

| | Constat |
|---|---|
| **Texte** | Accents, touches mortes et ligatures : bien. Pas d'écriture de droite à gauche trouvée dans le moteur de texte. Ni correcteur, ni services macOS, ni la police du système par défaut. Des symboles manquent (⏵) : les icônes sont à dessiner. |
| **Menus** | Corrects dans la fenêtre. La vraie barre macOS demande une autre bibliothèque (`muda`), et de tenir à jour deux menus. Non essayé. |
| **Fenêtres multiples** | De vraies fenêtres du système, simples à ouvrir. Une fenêtre « immédiate » redessine aussi sa fenêtre mère. Les éditeurs de plugins, hébergés par JUCE, s'ouvrent à côté d'egui ou incrustés dedans, sur les trois systèmes : voir [`essai-plugin`](essai-plugin/README.md). Pas encore essayé avec des plugins du commerce. |
| **Accessibilité** | AccessKit couvre les boutons, menus et champs. La timeline dessinée n'est qu'**un seul élément** pour VoiceOver ; exposer chaque objet est à faire à la main. |
| **Couleurs** | egui ne connaît que le sRGB. Le Display P3 d'Objekat est obtenu en réglant la surface Metal à la main (`ui/mac.rs`), à refaire à chaque image : wgpu l'annule au redimensionnement. |
| **Énergie** | Rien n'est redessiné au repos, mais la moindre image refait toute la fenêtre. Des VU-mètres animés coûteraient une image complète à chaque fois. |
| **Stabilité** | egui change vite : plusieurs fonctions courantes ont été renommées récemment. Compter une mise à niveau régulière. |

**Recommandation.** L'obstacle qui pouvait arrêter le portage, l'éditeur d'un plugin à côté d'egui, est levé en principe.
Avant de décider, deux essais sur un vrai Mac : ce prototype sur un vrai projet, et `essai-plugin` avec les plugins
réellement utilisés. S'ils convainquent, il reste surtout un gros travail d'interface (inspecteur, mixage, piano-roll, menus), à
faire en gardant la même séparation logique / dessin qu'ici. Garder les éditeurs dans leur propre fenêtre, comme
aujourd'hui : incrustés, ils couvrent les menus d'egui.

## Le code

`model` `load` `layout` `snap` `edit` `grid` `stats` : la logique, sans egui, avec ses tests. `wave` : lecture des sons.
`ui` `ui/paint` `ui/look` `ui/symbols` `ui/mac` `ui/pointer` `ui/bench` : gestes, dessin, couleurs et police, symboles, ce que
seul macOS donne, souris pendant un dépôt, banc. `generate` : projet synthétique.

Workflow : `.github/workflows/proto-rust-ui.yml`, seulement sur la branche du prototype.

## Licences

Prototype : AGPL-3.0-or-later. Dépendances directes : `eframe`/`egui` (MIT ou Apache-2.0), `symphonia` (MPL-2.0), `serde_json`
(MIT ou Apache-2.0). Indirectes : MIT, Apache-2.0, BSD, ISC, Zlib, BSL-1.0, Unicode-3.0, MPL-2.0 ; polices
d'egui sous OFL-1.1 et Ubuntu-font-1.0. Toutes compatibles avec l'AGPLv3.
