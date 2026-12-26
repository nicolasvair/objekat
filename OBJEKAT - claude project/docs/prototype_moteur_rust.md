# Prototype du moteur Rust — résultats (23 décembre 2026)

Code : `tools/moteur-rust-proto/` (≈ 1 200 lignes de Rust, 600 de C++). Hors de l'app. Seuils fixés au §8 de
`etape0_moteur_rust.md`. Machine : M1 Pro (8P + 2E), Release, arm64. **Mesuré** sauf mention « estimé ».

## 1. Verdict par seuil

| Seuil | Résultat | Verdict |
|---|---|---|
| Son ≤ -100 dBFS | 17 projets sur 17 à ≤ -128,9 dBFS, **en mode `--compat`** et hors passages abîmés par Tracktion (§3) | tenu |
| Alignement | 0 échantillon de décalage sur `latence` et `groupe_latence` | tenu |
| CPU à 64 | projet A : 0,15–0,19 cœur contre 0,79–0,84 ; `dense` : 0,13–0,15 contre 0,52–0,71 | tenu |
| Mémoire | 0 allocation dans les fils audio, moteur et plugins Apple | tenu |
| Sandbox | hôte tué en lecture : seuls ses objets se taisent, y compris avec chaînes dépendantes | tenu |
| Temps réel, vraie carte, 64 échantillons | 0 bloc raté, 0 xrun sur 12 lectures (pire bloc 28 % du budget) ; Tracktion : 0 à 2 xruns par lecture (§1 bis) | tenu |
| Entrée live à 32, session à 512 (ajouté en route) | 0 bloc raté, 0 échantillon de retard ajouté | tenu, carte simulée seulement |

- Le CPU de Tracktion comprend le processus de l'app (0,55–0,68 cœur au repos) : l'écart ne vient pas du moteur seul.
- Avec 2 processus de plugins : +0,03 à 0,05 cœur, et un bloc d'avance de plus. Les 17 projets passent aussi.
- L'hôte tué coûte un pic de 63 % du budget sur un bloc, sans raté.
- Le projet A est **dérivé** de BOULEAU : 1 530 objets, 27 plugins remplacés par des plugins Apple, boucles de groupe
  déroulées, MIDI et automations retirés. Sur 118 s d'export, 0,006 % des échantillons s'écartent de plus de -100 dBFS :
  les 320 premiers (début abîmé par Tracktion) et 34 à -69 dBFS (enfant qui s'ouvre avant son groupe).

### 1 bis. Vraie carte

Haut-parleurs du Mac, sortie muette, blocs de 64 **à 96 kHz** (0,67 ms, deux fois plus dur qu'à 48) : l'app de
l'utilisateur tenait la carte à cette fréquence, qu'on n'a pas changée. 3 passages de 8 s par projet, sans build en cours.

| | Tracktion | Rust | Rust, 2 hôtes |
|---|---|---|---|
| `dense` : cœurs | 0,67–0,68 | 0,13–0,16 | 0,18–0,23 |
| `dense` : pire bloc | 13–17 % | 11–14 % | 10–15 % |
| projet A : cœurs | 0,73–0,82 | 0,21–0,27 | 0,32–0,42 |
| projet A : pire bloc | 22–25 % | 15–17 % | 14–28 % |
| xruns par passage | 0 (`dense`), 2 (projet A) | 0 | 0 |

- Les xruns de Tracktion sont comptés depuis l'appui sur lecture, ceux du Rust après 0,5 s : ces 2 xruns peuvent venir
  du démarrage. Aucun des deux n'a de rappel en retard. Le seuil est tenu, la supériorité du Rust n'est pas prouvée.
- Une seule carte, interne ; pas d'interface externe, pas de passage long.

## 2. Deux tailles de bloc

Une entrée simulée à 32 échantillons traverse un groupe avec un plugin AU ; la session est calculée en avance à 512
par ses propres fils et déposée dans des anneaux. Le trajet live n'attend jamais : ce qui manque est du silence compté.

- Retard ajouté à l'entrée : 0 échantillon ; avec un limiteur, 96, soit la latence qu'il annonce.
- Un seul bloc ou deux : même son au bit près (9 projets).
- Session bloquée exprès 9 fois 60 ms : 0 bloc live raté, pire bloc 7,9 % du budget.
- Projet A : 0,04 cœur au lieu de 0,205 si tout tourne à 32.
- À prévoir : un geste sur un potard de la session s'entend avec son avance ; les plugins du trajet live ne peuvent pas
  être isolés « un bloc en avance ». Passage de l'écoute par Main : **non tranché**.

## 3. Ce que la comparaison a trouvé dans Tracktion

> **Mise à jour du 23 décembre, après les patchs 0060 et 0061 dans `main`** (références refaites avec `d7742142`, bloc 512) :
> les points 1 et 4 sont corrigés dans Tracktion, et le prototype ne les imite ni ne les exclut plus. Restent 2, 3 et 5.
> Point 3 précisé : l'envoi n'est pas coupé à la fin de l'objet mais à la fin du bloc où elle tombe.
> `verify.py --compat` : 17 projets sur 17 ≤ -128,9 dBFS, décalage 0, avec et sans hôtes isolés ; seule exclusion : 183 échantillons
> de `dense` (point 5). Binaire universel : arm64 et x86_64 sous Rosetta, 17 projets, écart au pire d'un pas de 24 bits
> (15 projets à -138,5 ou -132,5 dBFS, 2 identiques). Vrai Mac Intel et macOS 12 : non testés.

1. **Boucle au mauvais endroit, bug de l'app actuelle, non corrigé.** Clip bouclé, vitesse ≠ 1, point IN ≠ début du
   fichier : la boucle joue depuis IN ÷ vitesse. Reproduit sur projet neuf et rouvert (IN 0,300 s, joué 0,200 s).
   Cause : `tracktion_WaveNode.cpp:1941`, `loop.rescaled (loop.getStart(), speed)` ne met à l'échelle que la longueur.
   BOULEAU n'a aucun clip touché.
2. **L'export dépend de la taille de bloc de la carte** (`blockSizeForAudio = dm.getBlockSize()`). La lecture d'un fichier
   rééchantillonné est arrondie sur la grille des blocs : `varispeed` exporté à 256 ou à 512 diffère de -34 dBFS.
   Décalage mesuré contre la théorie : jusqu'à 0,2 échantillon ; Rust : 0,008 au pire, quel que soit le bloc.
3. Envoi pré-fader : un bloc entier passe après la fin de l'objet.
4. Début d'export abîmé par la latence : corrigé sur `fix/export-latency-start` (patch 0060), non mergé.
5. Fin d'un groupe coupée de la latence de sa chaîne : corrigé sur `fix/fin-groupe-envoi-courbe` (patch 0063), non mergé.

`--compat` reproduit 1, 2 et 3 ; 4 et 5 sont exclus et comptés (64 à 335 échantillons selon le projet).
**Sans `--compat`, 10 projets sur 17 dépassent -100 dBFS.** Le son changera donc un peu au passage au nouveau moteur :
phase de moins d'un échantillon sur les clips rééchantillonnés, fins d'envois pré-fader, réverbes modulées.

## 4. Défauts trouvés dans le prototype, corrigés

- Bornes de boucle lues en secondes du fichier alors que le projet les garde locales à l'objet.
- Clip ouvert à moins d'un échantillon de son début : jamais positionné, donc son dépendant du bloc.
- Départ arrondi à l'échantillon entier, jusqu'à ½ échantillon d'erreur.
- Enfant à latence d'un groupe : pas amorcé avant l'ouverture du groupe.

Les trois premiers n'apparaissaient pas avec des projets à rapports simples : le projet `vitesses` est ajouté au banc.

## 5. Pas fait

- Interface audio externe ; entrée live à 32 sur vraie carte ; x86_64 (le script le prévoit, la cible Rust manque) ; macOS 12.
- Aucune écoute. Aucun plugin tiers, donc rien sur leur stabilité hors processus.
- Clips inversés, automations, courbes de vitesse, MIDI, sidechain, boucles de groupe, enregistrement : hors périmètre.

## 6. Suite

Aucun seuil manqué. Étape suivante : enregistrement et monitoring, avant de porter le reste (§8 de l'étape 0).
