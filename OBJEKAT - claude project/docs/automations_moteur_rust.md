# Moteur Rust — automations (étape 3)

23 décembre 2026. Suite de `plan_moteur_rust.md` §4. **État : lecture faite, conception arrêtée, AUCUN code écrit.**

## Ce que fait Tracktion (lu dans le code, pas mesuré)

- Un plugin automatisé tourne par tranches de 128 échantillons depuis le début du bloc (`128 * round(sr / 44100)`), et lit la courbe au
  début de chaque tranche, au temps de sa SORTIE (sa propre latence comprise). `tracktion_PluginNode.cpp`.
- Le niveau d'un envoi est lu UNE fois par bloc entier. `tracktion_ObjBridgeNodes.cpp`.
- Gain et pan sont ensuite lissés : rampe de 50 ms relancée à chaque tranche, 5 ms quand le gain visé est zéro (pas pour un envoi).
  Au premier bloc, la rampe part de la valeur de la courbe.
- Entre deux points : segment gauche si `t` tombe pile sur un point ; droite, ou marche pour c = ±1. Plateaux avant et après.
- L'app découpe les segments courbes en droites (`AutomationCurveShape.engineSegments`), à 0,1 % de la plage près : 0,14 dB sur le volume.
  Puis temps du projet (`automationOrigin` + t ; origine 0 pour un bus infini), puis coupe au zéro de la timeline.
- Plages : volume -96…40, pan -1…1, envoi -60…6 (≤ -60 = silence), plugin 0…1 à ramener à la plage du paramètre. Étage de gain :
  gain -24…24, pan -1…1, mute 0…1. Compresseur : threshold 0,01…1, ratio 0…0,95, attack 0,3…200, release 10…300,
  « output gain » -10…24, « input gain » -24…24.
- AudioUnit : `paramID` = l'indice du paramètre ; plus « dry level » et « wet level », mélangés autour du plugin.

## Conception

- Les courbes sont évaluées en Rust, formule exacte de l'app (`progress(u, c)`), sans découpage ni coupe à zéro.
- Grille de 128 posée sur la TIMELINE, pas sur le bloc : même son à tout bloc. Le lissage de 50 ms est gardé (même son qu'aujourd'hui).
- `--compat` seulement : segments découpés comme l'app, envoi lu une fois par bloc, et phase de grille due à la latence si la mesure l'exige.
- Reprise (nœud qui s'éveille, départ en cours de courbe) : refaire le lissage sur 1 s avant le premier instant utile, soit le plus tard de
  `t` et du début de l'objet. Forme fermée par pas de grille, pas échantillon par échantillon. Saut en lecture continue : on glisse.
- Interface C : `OPPoint{t, v, c}`, `OPCurve{param, num, points}` sur `OPNode`, `OPFx`, `OPSend` ; `OPTick{t, off, len}` passé à `process`,
  qui découpe le bloc, pose les paramètres et appelle le plugin. `op_curve_value` exporté, seul évaluateur.
- `run_series` doit porter l'horloge du signal et la reculer de la latence de chaque effet.
- Hôte isolé : une liste de tranches par plugin automatisé dans `PSlot`, décalée des latences cumulées dans la chaîne (l'hôte les annonce).
- Côté session : les sends sont recopiés champ par champ à deux endroits de `session.h`, y ajouter la courbe. Le double d'un nœud live n'en
  porte pas. `op_adopt` reprend l'état des lissages.

## Seuils

≤ -100 dBFS et décalage 0 contre `main` avec `--compat`, avec et sans hôtes isolés ; même son à 32, 100 et 512 (hors plugins) ;
0 allocation, 0 verrou ; les 26 projets et `check_session.py` restent verts ; un projet réel (`BOULEAU` : 13 volumes, 1 envoi, 1 étage de gain).

## Projets de référence à ajouter

Envoi automatisé ; groupe rogné ; plugin à latence avant le fader ; étage de gain et compresseur automatisés ; points à temps négatif ;
courbures fortes ; marches ±1 ; pan et volume ensemble. Existants : `automation`, `automation_groupe`.

## Différence audible à signaler

La courbe exacte au lieu des droites : au plus 0,14 dB d'écart sur le volume (calculé, pas mesuré).

## Trouvé en route, à corriger

Le compresseur du prototype ignore son gain de sortie (`outputDb`), et l'hôte ignore `dry` / `wet` enregistrés avec un plugin externe.
