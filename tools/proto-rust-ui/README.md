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
cargo test                                        # tout se teste sans fenêtre
```

Gestes : molette = défiler · ⌘ molette ou pincer = zoom sous le pointeur · ⌘⌥ molette = hauteur · R / T et ⌥R / ⌥T ·
clic, ⌘ ou ⇧ clic, cadre depuis le vide · glisser le bloc ou ses bords (⌘ inverse l'aimant, Échap abandonne) ·
double-clic = ouvrir un groupe · ⌘R renommer · ⌘Z / ⇧⌘Z · ⌘A · ⌫ · clic droit. Ctrl remplace ⌘ ailleurs que sur Mac.

## À juger sur ton Mac

**Personne n'a encore vu ni touché ce prototype sur un vrai écran**, et il n'a **jamais lu un vrai projet**
(le dépôt n'en contient pas). À regarder en premier :

1. `--rapport` sur un vrai projet : rien d'inattendu dans « inconnu » ou « ignoré » ?
2. Le trackpad : défilement, inertie, pincement, zoom ancré.
3. Le rendu du texte à petite taille, à côté de SwiftUI.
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
  fondu à la souris) ; stéréo dessinée en une seule forme ; la courbe de vitesse est ignorée ; à très fort zoom on voit
  l'enveloppe (32 échantillons par case), pas les échantillons.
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
| Linux, conteneur | **logiciel** (llvmpipe) | 849 | 0,8 / 2,8 / 3,2 | 4,4 / 10,7 / 14,8 | 16,5 / 52,5 / 62,0 |
| Linux, même, échelle 2 | **logiciel** | 849 | 1,2 / 3,7 / 5,0 | 14,7 / 22,3 / 30,9 | 49,3 / 85,3 / 101,6 |
| macOS, CI | Metal **virtualisé** | 776 | 0,5 / 1,4 / 6,7 | 1,3 / 3,6 / 19,2 | 2,5 / 6,6 / 40,1 |
| Windows, CI (parcours court) | **logiciel** (Direct3D 12, WARP) | 833 | 1,0 / 2,7 / 13,7 | 1,9 / 7,2 / 18,2 | 324 / 1010 / 1061 |

La fenêtre est plus petite en CI (1024 points de large) que dans le conteneur (1400).

- « Interface » : notre code (gestes, géométrie, dessin des formes). « Image » y ajoute la tessellation et l'envoi au GPU.
- **Aucun de ces chiffres ne vient d'un vrai GPU.** « Entre deux images » mesure surtout le rendu logiciel ; c'est la colonne à
  refaire sur un vrai Mac. Seule « interface » dit quelque chose du code : p95 sous 4 ms partout, avec environ 800 blocs à l'écran au plus chargé.
- Lire les sons en même temps (premier tour) ne change pas les temps de façon visible.

## Avis : egui pour Objekat

**Pour la timeline, oui.** Le dessin à la main est direct, rapide, et se teste sans fenêtre, du clic au modèle. C'est
le meilleur résultat du prototype. Mais ce n'est pas là que SwiftUI est difficile à remplacer.

| | Constat |
|---|---|
| **Texte** | Accents, touches mortes et ligatures : bien. Pas d'écriture de droite à gauche trouvée dans le moteur de texte. Ni correcteur, ni services macOS, ni la police du système par défaut. Des symboles manquent (⏵) : les icônes sont à dessiner. |
| **Menus** | Corrects dans la fenêtre. La vraie barre macOS demande une autre bibliothèque (`muda`), et de tenir à jour deux menus. Non essayé. |
| **Fenêtres multiples** | De vraies fenêtres du système, simples à ouvrir. Une fenêtre « immédiate » redessine aussi sa fenêtre mère. Les éditeurs de plugins (vues natives JUCE) sont **le vrai risque**, non essayé : egui 0.38 a de quoi réserver la place d'une vue native (`EmbeddedView`), l'intégration reste à écrire. |
| **Accessibilité** | AccessKit couvre les boutons, menus et champs. La timeline dessinée n'est qu'**un seul élément** pour VoiceOver ; exposer chaque objet est à faire à la main. |
| **Couleurs** | Objekat dessine sa palette en Display P3. Rien de tel dans egui : les teintes seraient ramenées en sRGB. |
| **Énergie** | Rien n'est redessiné au repos, mais la moindre image refait toute la fenêtre. Des VU-mètres animés coûteraient une image complète à chaque fois. |
| **Stabilité** | egui change vite : plusieurs fonctions courantes ont été renommées récemment. Compter une mise à niveau régulière. |

**Recommandation.** Ne pas décider le portage sur ce prototype seul. S'il convainc à l'écran, la suite utile est courte : ouvrir
l'éditeur d'un plugin JUCE depuis une fenêtre egui, sur Mac et Windows. Si cela échoue, le reste ne compte pas. Si cela
marche, il reste un gros travail d'interface (inspecteur, mixage, piano-roll, menus), à faire en gardant la même
séparation logique / dessin qu'ici. egui n'a rien eu de bloquant : pas de raison d'en changer avant cet essai.

## Le code

`model` `load` `layout` `snap` `edit` `grid` `stats` : la logique, sans egui, avec ses tests. `wave` : lecture des sons.
`ui` `ui/paint` `ui/bench` : gestes, dessin, banc. `generate` : projet synthétique.

Workflow : `.github/workflows/proto-rust-ui.yml`, seulement sur la branche du prototype.

## Licences

Prototype : AGPL-3.0-or-later. Dépendances directes : `eframe`/`egui` (MIT ou Apache-2.0), `symphonia` (MPL-2.0), `serde_json`
(MIT ou Apache-2.0). Indirectes : MIT, Apache-2.0, BSD, ISC, Zlib, BSL-1.0, Unicode-3.0, MPL-2.0 ; polices
d'egui sous OFL-1.1 et Ubuntu-font-1.0. Toutes compatibles avec l'AGPLv3.
