# Moteur Rust — plan général et reprise

**À lire en premier par tout agent qui reprend le chantier.** Ce fichier dit où on en est, quoi faire ensuite et comment
savoir que c'est fini. Le tenir à jour à chaque étape finie (§1 et §4). Dernière mise à jour : 24 décembre 2026.


## Où on en est (24 décembre 2026)

| | État |
|---|---|
| Étapes 0 à 9 (prototype séparé) | finies |
| 10.0 à 10.3 (ouvrir, lire, boucler, gestes, dans l'app) | finies |
| 10.4 (plugins) | finie, commit `b7085b62` ; seuil tenu à moitié : états relus identiques, 10 scénarios verts, 12 attendent l'export |
| **Export dans l'app** (avancé de l'étape 11) | **en cours, non commité** : voir ci-dessous |
| 10.5 (cartes, entrées, enregistrement, écoute, MIDI en direct, contrôleurs) | pas commencée |
| 10.6 (173 scénarios sous les deux moteurs) | pas commencée |
| 11 (reste : vu-mètres, sondes) et 12 (ARA) | pas commencées |

Export, ce qui est écrit : `tools/moteur-rust-proto/bounce.h` (un rendu = une session à part, avec son horloge et ses instances), `objekat/RustEngine/OBJRustRenders.h`
(copie figée, mix, avancement, annulation), `objekat/OBJRenderTap.h` (formats, crêtes, sonie, sortis d'`OBJEngineCore.mm`).
Reste, dans l'ordre : 1. compiler et comparer le mix à Tracktion ; 2. rendus d'un objet, d'un groupe, d'un consolidé (`renderGroup…`, `renderClip…`, `renderObjectAlone…`,
`renderConsolidateContent…`), en retouchant le DOCUMENT et non le graphe ; 3. rejouer les 12 scénarios avec `tools/run_both_engines.py` (app Debug) ; 4. moteur éteint contre références.

Rien de la branche n'est poussé. Jamais écouté, fenêtres de plugins jamais vues.

## 0. But

Remplacer à terme Tracktion Engine par un moteur audio maison en Rust. JUCE reste pour les plugins AU/VST3 et les
entrées/sorties. ARA en dernier, peut-être laissé en C++. Les deux moteurs cohabitent derrière un interrupteur jusqu'à
parité. La couture est `OBJEngineCore` ; l'interface ne change pas.

Raisons : un plugin qui plante emporte l'app ; parallélisme ; changer d'onglet pendant un rendu ; sûreté mémoire ; gels.

## 1. Où on en est

| Étape | État | Document |
|---|---|---|
| Banc de latence | fini | `banc_latence_rust_2026-12-23.md` |
| 0. Ce que Tracktion fait pour nous | fini, `3ea172a1` | `etape0_moteur_rust.md` |
| 1. Prototype | fini, tous seuils tenus, `09f40cda` puis `149aa973` | `prototype_moteur_rust.md` |
| 2. Enregistrement, écoute, MIDI minimal | fini, sauf le placement à travers une vraie carte (entrée à ouvrir : accord requis) | `enregistrement_moteur_rust.md` |
| 2 quater. Racks, bacs, gains de chaîne | fini, 26 projets sur 26 | `racks_moteur_rust.md` |
| 3. Automations | fini, 32 projets sur 32, trois vrais projets comparés | `automations_moteur_rust.md` |
| 4. Clips inversés, courbes de vitesse | fini, 36 projets sur 36, un vrai projet comparé | `inverses_vitesse_moteur_rust.md` |
| 5. Boucles de groupe, consolidés, aux infinis | fini, 44 projets sur 44, deux vrais projets comparés | `boucles_groupe_moteur_rust.md` |
| 6. Sidechain, envois avec leurs plugins | fini, 56 projets sur 56, quatre vrais projets comparés | `sidechain_envois_moteur_rust.md` |
| 7. MIDI complet | fini, 65 projets sur 65 isolés ou non, les notes de cinq vrais projets comparées | `midi_moteur_rust.md` |
| 8. Modifier pendant la lecture | fini, rafales sur cinq vrais projets ; un seuil manqué, à l'ajout d'un plugin à latence | `edition_moteur_rust.md` |
| 9. Plugins tiers et isolation | fini : 41 plugins identiques sur 55, 11 aléatoires, 3 différents ; isolation sans latence, 0 bloc manqué au calme ; reste à l'utilisateur : voir la fenêtre d'un plugin isolé | `plugins_moteur_rust.md` |
| 10. Branchement dans l'app | plan écrit, rien de codé ; attend l'écoute de `ecoute-moteur-rust/` (dossier local, hors git) | `branchement_moteur_rust.md` |
| 11 et 12 | à faire | §4 |

- Worktree `Objekat/objekat-moteur-rust`, branche `feat/moteur-rust-etape0`. Rien n'est poussé ni mergé.
- Étape 2 : les retards à 32 venaient très probablement du banc (échéance non annoncée à macOS) ; un plugin tiers, TDR Prism, bloque
  à lui seul le fil audio. Les racks sont joués depuis (2 quater).
- Le code vit dans `tools/moteur-rust-proto/`, hors de l'app. L'app n'appelle encore rien de tout cela.

## 2. Reprendre

1. Lire `CLAUDE.md`, ce fichier, puis le document de l'étape en cours.
2. `git status` et `git log -8`. Du travail non commité peut être celui d'une autre session : regarder s'il y en a une
   active avant d'écrire dans `tools/moteur-rust-proto/`. **Un seul auteur à la fois dans ce dossier.**
3. Vérifier que la base est saine avec les commandes du §5, puis continuer au premier point non fini du §4.

## 3. Règles

Validées par l'utilisateur le 23 décembre 2026 : « oui je valide tout, continue en autonomie ».

- Seuil manqué : chercher et corriger sans demander. S'arrêter seulement si on fait moins bien que Tracktion dans les
  mêmes conditions, sans piste sérieuse restante. Repli : Tracktion hors processus (`etape0_moteur_rust.md` §7).
- Retards rares à 32 : viser zéro ; arrêt si plus que Tracktion sur la même durée ; blocs de 64 si 32 ne tient pas.
- Écoute par le Main pour un groupe, après le Main pour l'onglet Entrées.
- Ne pas recopier les défauts de Tracktion ; lister chaque différence audible.
- Tests sur des copies de ses projets, jamais les originaux, avec ses vrais plugins tiers.
- Un commit local et un message court par étape finie. En français, très synthétique, mesuré et estimé séparés.
- Autorisé : essais **muets** sur la carte son, sans changer sa fréquence, sous `tools/audio_state_guard.py run --`.

**Toujours à l'utilisateur** : écouter, ouvrir le micro, faire sortir du son, pousser, merger, publier, changer l'interface,
supprimer des fichiers que l'agent n'a pas créés.

**Technique** : ni `main` ni le sous-module du dossier principal ne sont modifiés ; un seul build à la fois sur la machine
(`pgrep -x xcodebuild cargo`) ; app lancée en `--headless --no-recent`, arguments `--clé=valeur`, instance neuve par essai ;
performance en Release ; sur le fil audio, ni allocation, ni verrou, ni accès disque ; un AU ne s'instancie que sur le fil
principal ; dépendances compatibles AGPLv3.

## 4. Suite, dans l'ordre

Chaque étape : plan court dans son document, seuils écrits **avant** de coder, code, preuves, commit local.
Seuil commun : écart ≤ -100 dBFS et 0 échantillon de décalage contre Tracktion, le rendu identique au bit près quel que
soit le bloc (hors plugins), 0 allocation, et tous les contrôles des étapes précédentes encore verts.

| | Contenu | Fini quand |
|---|---|---|
| 2 | Finir enregistrement, écoute, MIDI minimal | seuils E1 à E11 conclus, commité |
| 2 bis | **Fini** : banc aligné sur `main` (0060, 0061), références refaites | 17 projets verts, une seule exclusion |
| 2 ter | **Fini** : binaire universel, même son sous Rosetta à un pas de 24 bits près. Vrai Mac Intel et macOS 12 non testés | |
| 2 quater | **Fini** : racks, bacs, étages de gain, trims, choix de canal, repli mono | 26 projets verts, isolés ou non |
| 3 | **Fini** : automations du gain, du pan, des plugins et des envois, objets et groupes | 32 projets verts, isolés ou non |
| 4 | **Fini** : clips inversés, courbes de vitesse | 36 projets verts, isolés ou non |
| 5 | **Fini** : boucles de groupe, consolidés, aux infinis | 44 projets verts ; isolés : 43, sans `boucle_midi` |
| 6 | **Fini** : sidechain, envois avec leurs plugins | 56 projets verts ; isolés : 55, sans `boucle_midi` |
| 7 | **Fini** : MIDI complet, notes vers un hôte isolé | 65 projets verts, isolés ou non |
| 8 | **Fini** : modifier pendant la lecture | 0 bloc raté, 0 clic, pendant des rafales de gestes sur de vrais projets |
| 9 | **Fini** : plugins tiers, isolation, pannes, changement d'état, éditeurs hors processus (jamais montrés à l'écran) | 41 plugins sur 55 à ≤ -100 dBFS, 11 aléatoires, 3 différents ; 0 bloc manqué au calme |
| 10 | (10.0 à 10.4 faites : `--engine=rust` ouvre, lit, boucle, suit les gestes et tient les plugins ; suite : **l'export dans l'app**, avancé de l'étape 11 car il prouve les scénarios de plugins, puis 10.5 ; voir `branchement_moteur_rust.md`) Branchement derrière `OBJEngineCore`, interrupteur **éteint** par défaut, sur la branche | interrupteur éteint : app identique ; allumé : les scénarios verts sous Tracktion le sont aussi |
| 11 | Export, rendus en tâche de fond, FX link, vu-mètres, sondes | scénarios de ces familles |
| 12 | ARA | à décider avec l'utilisateur : porter ou garder en C++ |

Familles, nombre de méthodes et difficulté : `etape0_moteur_rust.md` §4. Scénarios déjà rouges sous Tracktion, à ne pas
prendre pour des régressions : même document §6. Le découpage des étapes 8 à 11 est une proposition, à préciser en arrivant.

**À tenir en dehors du code** : la liste des différences audibles avec Tracktion (`prototype_moteur_rust.md` §3), à faire
écouter avant l'étape 10. Défauts restés dans `main` : la fin d'un groupe est coupée de la latence de sa
chaîne (corrigé sur `fix/fin-groupe-envoi-courbe`, patch 0063, non mergé) ; envois et clés, corrigés par 0062 ; **gains d'entrée et de
sortie d'un plugin en branche parallèle perdus à l'export** (`plugins_moteur_rust.md` §4), corrigé, mergé et poussé dans `main` (`39c9aa3a`).

## 5. Vérifier

`DIR` : dossier de travail au choix. Les références d'origine étaient dans un dossier temporaire, **elles peuvent avoir
disparu** : les deux premières commandes les refont.

```bash
python3 tools/moteur-rust-etape0/reference.py build --app APP_RELEASE --work DIR
python3 tools/moteur-rust-etape0/reference.py render --app APP_RELEASE --work DIR --tag A
tools/moteur-rust-proto/build.sh
python3 tools/moteur-rust-proto/verify.py --work DIR --compat
python3 tools/moteur-rust-proto/verify.py --work DIR --compat --hosts 2
```

- `verify.py` compare au jeu `A` par défaut ; `--ref TAG` pour un autre (celui de `reference.py render --tag TAG`).
- `APP_RELEASE` : `objekat.app` compilée en Release depuis la branche ou `main` (≥ `39c9aa3a`), avec un `-derivedDataPath` à part.
- Enregistrement et écoute : `check_session.py`. CPU et carte : `compare_live.py`. Détail : `tools/moteur-rust-proto/README.md`.
- `tools/moteur-rust-etape0/essais/` : scripts jetables gardés comme modèles, chemins à adapter. `iso.py` son selon le bloc,
  objet par objet ; `theo.py` moteurs contre la théorie ; `full.py` et `cmpA.py` projet entier ; `calme.py` carte réelle hors builds.
- Vrais projets : `essais/reel.py NOM CHEMIN SECONDES` copie, simplifie, rend avec les deux moteurs et compare.
- Projet A : une copie de BOULEAU simplifiée par `compare_live.py derive`.

## 6. Pièges déjà payés

- Une instance de plugin ne doit jamais traiter deux fois un bloc, même en silence : le défaut ressort un écho plus tard.
- Une mesure de clic demande un témoin coupé net : avec une fenêtre large, les attaques voisines cachaient presque tous les clics.
- Des gestes tirés au sort sur de vrais projets ont trouvé quatre défauts que les essais geste par geste laissaient passer.
- `build.sh` refuse de compiler si un autre build tourne : sans la ligne `ok:`, on teste l'ancien binaire.
- Le synthé d'Apple change de son selon le bloc et selon son rang de création : voir la fin de `midi_moteur_rust.md`.
- Des projets de synthèse tous verts ne prouvent pas un vrai projet : les notes de cinq vrais projets ont montré trois règles de plus.
- L'export de Tracktion tourne à la taille de bloc de la carte et son son en dépend (-34 dBFS entre 256 et 512). Noter le
  bloc de toute référence et le passer à `verify.py --block` : le bloc de la carte change d'une heure à l'autre.
- Des projets à vitesses simples (0,5 ; 1,5) cachent les erreurs de phase : garder `vitesses` et un vrai projet.
- Dans le projet : temps des enfants de groupe **absolus** ; bornes de boucle **locales** à l'objet, en secondes ; le moteur
  les veut en secondes du fichier.
- `toSamples` arrondit de façon symétrique autour de zéro : attention aux temps négatifs.
- Une réverbe modulée (AUMatrixReverb) ne se compare qu'avec le même nombre de blocs d'amorçage (`WARM`).
- Quelques secondes de lecture ne montrent pas un défaut rare : compter en dizaines de minutes pour le temps réel.
- Un faux `HOME` ne suffit pas à isoler l'app : il faut `CFFIXED_USER_HOME`, et `UserDefaults` reste le vrai.
- La plage d'un paramètre d'AU se lit APRÈS `prepareToPlay` : elle peut dépendre de la fréquence.
- Sur vraie carte, les fils doivent rejoindre le groupe temps réel (workgroup) de la carte.
