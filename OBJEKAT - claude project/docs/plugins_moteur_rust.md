# Moteur Rust, étape 9 : plugins tiers et isolation

> État : plan et seuils écrits le 2026-12-23, AVANT le code. Les résultats seront ajoutés au §4.

## 1. Point de départ (mesuré)

- 60 plugins distincts dans les projets de l'utilisateur ; jusqu'à **174 instances de 22 sortes** dans un projet (CHENE).
  Les plus fréquents : Pro-Q 4, PHA-979, Pro-C 2, Ozone Imager 2, elysia karacter, Pro-G, les Valhalla, les UADx.
- Le prototype isole déjà des chaînes dans `render` et `live`, avec un bloc de latence par chaîne. La session (écoute, gestes,
  édition en lecture) n'isole rien.
- Changer l'état enregistré d'un plugin en ouvre un autre : sa queue est perdue.

## 2. Conception

**Un plugin isolé est une instance comme une autre.** Une classe `Remote`, dérivée de `juce::AudioPluginInstance`, dépose le bloc
en mémoire partagée, réveille l'hôte et attend sa réponse. Le moteur n'en sait rien : gestes, raccords, clés, racks et automations
marchent sans code de plus. **Aucune latence ajoutée.**

- L'étude d'octobre avait écarté l'appel par plugin (+6 cœurs pour 800 instances), mais au bloc de 128. La session calcule par blocs de 512,
  en avance : quatre fois moins d'appels. À mesurer, pas à supposer.
- **Voies** : chaque fil qui appelle prend une voie, servie par un fil de l'hôte. Un seul réveil par appel, sans balayage.
- **Plusieurs hôtes groupés, plus la quarantaine** (validé par l'utilisateur le 2026-10-19). Le plugin en cours de calcul au moment du plantage
  est désigné, et rouvert seul dans son propre hôte. Au troisième plantage, il reste muet.
- **Relance** : dernier état connu, rouvert hors du fil audio, retour en fondu. Un hôte qui ne répond plus est tué puis relancé.
- **État** : même plugin, état différent → `setStateInformation` sur l'instance qui joue, hors du fil audio.
- **Éditeur** : la fenêtre appartient à l'hôte. Essai sans rien afficher ; la montrer reste à l'utilisateur.

## 3. Seuils

| | Preuve | Seuil |
|---|---|---|
| Fidélité, plugin par plugin | chaque plugin des projets, avec un état réel, dans les deux moteurs, deux fois chacun | déterministe (≤ -120 dBFS d'un rendu à l'autre) → ≤ -100 dBFS contre Tracktion ; sinon, écart entre moteurs ≤ écart de Tracktion avec lui-même + 3 dB |
| Fidélité, projets entiers | copies d'au moins 4 vrais projets, dont un de plus de 100 instances | aucun plugin manquant ; ≤ -100 dBFS avec les seuls plugins déterministes |
| Isolé = non isolé | références du prototype et projets réels, hors ligne | ≤ -140 dBFS, latence ajoutée : 0 |
| Coût | projet le plus chargé, bloc 512 | ≤ +0,5 cœur ; aucun bloc manqué |
| Écoute en direct | plugin isolé sous une entrée, bloc 32 | ≤ 60 µs ajoutés par plugin au 99ᵉ centile |
| Fil audio | allocations et verrous du moteur | 0 |
| Hôte tué en lecture | `kill -9`, plantage, blocage | le reste du projet identique à l'échantillon ; coupable nommé ; blocage vu en ≤ 2 s ; retour ≤ 1 s + ouverture du plugin |
| Après relance | même état qu'avant, réglages compris | ≤ -100 dBFS (plugins sans mémoire) |
| Changer un état | réverb en lecture | même instance, queue gardée, son final = état ouvert à neuf |
| Éditeur hors processus | créé dans l'hôte, jamais affiché | taille connue, dessin non vide, réglage remonté à l'app en ≤ 50 ms |

## 4. Résultats

En cours, 2026-12-23. Tout est mesuré, sauf mention contraire. Bancs : `essais/plugins.py` (contre Tracktion), `essais/plugins_isoles.py`
(isolé contre non isolé). 56 plugins relevés avec un état réel (UADx Oxide sans état, Melodyne en VST3/ARA : à part).

**Non-régression** : 65 projets sur 65 contre Tracktion (`verify.py --ref M --compat`), et 65 sur 65 avec `--hosts 2`.

**Plugin par plugin contre Tracktion**

- Même son (≤ -100 dBFS) : 35 plugins, dont Pro-Q 4 (AU et VST3), PHA-979, Pro-C 2, Ozone Imager 2, elysia karacter, Pro-G, ValhallaRoom et Delay, la plupart des UADx.
- Aléatoires, dans l'écart de Tracktion avec lui-même : 12, dont ValhallaFutureVerb, VintageVerb, Magic7, Pro-R, Opal, Anthem.
- **Différents, à expliquer : 6.** Devil-Loc (-12 dBFS), Ghz Lossy 3 (-9), Prophet-5 V (-7), Studio D Chorus (-19), Modular V3 (+1), CMI V (-68).
  LA-2A Gray à -90, pour un seuil à -100 : septième, le plus proche.
- **Rien de prouvé** pour Ravel Grand Piano et Vocoder V : muets dans ce banc, chez les deux moteurs.

**Isolé (`render --isole=N`) contre non isolé, hors ligne**

- 124 projets de référence sur 124 à ≤ -140 dBFS, latence ajoutée 0.
- Vrais plugins : 46 identiques à ≤ -140 dBFS ; 8 aléatoires, où l'écart isolé reste dans celui de rendus locaux répétés ; 2 muets (ci-dessus).
- Corrigé en route : le numéro de programme du plugin n'était pas transmis à l'hôte.

**Isolé dans la session (lecture, sauts, gestes), `session --isole=N`**, parties `isole panne panne3 etat touche` de `check_session.py`

- Projets de synthèse : écart nul, sauts et gestes compris. Quatre vrais projets entiers (92, 70, 26 et 25 plugins actifs, aléatoires éteints), hors ligne :
  trois à écart nul ; BOULEAU à -133,6 dBFS, dû à Saturn 2, qui varie d'autant sans isolation (sans lui : écart nul).
- Hôte tué, planté ou bloqué (hors ligne) : le reste du projet est identique à l'échantillon ; coupable nommé si le plugin plante ou bloque ; relance en
  45 à 60 ms avec AULowpass ; après le retour, écart nul. Trois plantages : abandonné, muet, le reste joue. Un `kill -9` ne désigne pas de coupable.
  Les autres plugins du **même** hôte se taisent aussi, le temps de la relance.
- Changer un état en lecture : même instance, échos gardés (-54 dB du nouvel état dans les 0,2 s, contre -15 avec une instance neuve), écart nul 2 s après.
- Réglage bougé côté hôte : remonté à l'app en moins de 1 ms, gardé après la mort de l'hôte (écart nul).
- Coût, projet de 96 plugins, bloc 512, carte simulée : 0,85 cœur sans isolation, 0,98 avec (0,18 + 0,81). Seuil : +0,5.

**Seuil NON tenu, ou pas conclu : aucun bloc manqué.** Isolé en 4 hôtes, sur le même projet : de 0 à 340 manques selon l'essai (0 à chaque essai sans isolation).
Le plugin calcule en moins de 1 ms, mais l'aller-retour prend parfois 5 à 28 ms : c'est le réveil d'un fil qui traîne. Mesures faites pendant que
`coreaudiod` occupait environ deux cœurs même sans essai en cours (cause inconnue) ; sans isolation, des blocs montaient déjà à 17 ms. À refaire au calme.

- Échéance des fils ramenée de 10,7 à 1 ms (`--wake`, 1 par défaut) : les longs retards à l'aller ne sont plus apparus, mais effet **pas prouvé** sur les manques.
- Donner le groupe temps réel de la carte aux hôtes (`--host-wg=1`) : pire à l'unique essai. Éteint.
- Budget d'un appel : la moitié de l'avance pour la session, 60 % du bloc pour l'écoute ; au-delà, le plugin se tait et revient en fondu.

**Écoute en direct isolée (bloc 32), cadencée**, partie `direct` de `check_session.py`, machine chargée par deux exports

- Quatre projets de synthèse (2 à 13 plugins) : 0 allocation, 0 verrou, 0 accès fichier côté moteur ; 0 bloc hors budget, hôte tué au milieu compris.
- Un seul des quatre a un plugin isolé sur le trajet écouté lui-même (`envois_fx_groupe`) : bloc à 6 % du budget au 99ᵉ, soit 40 µs en tout ; pire 11,7 %.
- Hôte tué : le plugin se tait 71 à 88 ms, puis revient.

**Fenêtre d'un plugin hors de l'app**, `op-proto editeurs PROJET` et `essais/editeurs.py` : créée et tenue par l'hôte, jamais montrée

- 55 plugins sur 56 créent leur fenêtre dans l'hôte, en 51 ms à 2 s (Weiss Deess : 9,4 s). Aucune affichée. Aucun hôte mort.
- 44 sont dessinées en mémoire (> 8 couleurs). 10 ont leur taille mais une image vide : dessin par la carte graphique, supposé et non vérifié
  (Pro-Q 4, Ozone Imager 2, pecheMeasure, Weiss Deess, Lossy 3, MiniBrute V, CMI V, Tape). ShaperBox reste à 1 × 1 : taille donnée plus tard, supposé.
- Un réglage bougé remonte à l'app en 0,3 à 31 ms pour 51 plugins sur 55. Seuil de 50 ms dépassé juste après l'ouverture pour ShaperBox (248 ms),
  Pure LoFi (234), Modular V3 (131) et Vocoder V (84) : le fil principal du plugin est encore occupé.
- UAD Teletronix LA-3A (carte UAD absente) ouvre une alerte bloquante. Isolé, il ne fige que son hôte. **Écarté du banc : l'alerte peut apparaître à l'écran.**
- **Reste à voir par l'utilisateur** : la fenêtre affichée par-dessus l'app, le clavier, le passage d'une app à l'autre, les écrans multiples. Rien de cela n'a été essayé.

**Pièges du banc, pas de l'app**

- Un plugin aléatoire peut l'être selon l'heure : ValhallaDelay, FutureVerb et Saturn 2 donnent le même son deux fois de suite, puis un autre. Espacer les rendus.
- Une panne demandée par messagerie arrive trop tard hors ligne : elle passe par la mémoire partagée.
- Avec un dossier personnel vide, Valhalla et elysia ne trouvent pas leur licence ou leurs dossiers. `OREF_VENDORS=1` les copie le temps du test.
- Un AUv3 (pecheMeasure) ne s'ouvre qu'en rendant la main au fil principal.
- Réverbs modulées : `--amorce` refait ce que l'export de Tracktion joue dans chaque plugin avant le premier son.
- Deux rendus identiques ne prouvent pas qu'un plugin est déterministe : FutureVerb donne deux fois le même son, puis un autre. En faire au moins quatre.

**Pas fait** : manques en temps réel au calme ; pannes en cadencé sur un vrai projet ; projets entiers avec plugins contre Tracktion ; les 7 plugins différents.
