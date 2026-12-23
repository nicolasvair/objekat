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
| Temps réel, vraie carte | **pas mesuré** : seulement une carte simulée (0 bloc raté, pire bloc 7 à 13 % du budget) | **ouvert** |
| Entrée live à 32, session à 512 (ajouté en route) | 0 bloc raté, 0 échantillon de retard ajouté | tenu, carte simulée |

- Le CPU de Tracktion comprend le processus de l'app (0,55–0,68 cœur au repos) : l'écart ne vient pas du moteur seul.
- Avec 2 processus de plugins : +0,03 à 0,05 cœur, et un bloc d'avance de plus. Les 17 projets passent aussi.
- L'hôte tué coûte un pic de 63 % du budget sur un bloc, sans raté.
- Le projet A est **dérivé** de BOULEAU : 1 530 objets, 27 plugins remplacés par des plugins Apple, boucles de groupe
  déroulées, MIDI et automations retirés. Sur 118 s d'export, 0,006 % des échantillons s'écartent de plus de -100 dBFS :
  les 320 premiers (début abîmé par Tracktion) et 34 à -69 dBFS (enfant qui s'ouvre avant son groupe).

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

1. **Boucle au mauvais endroit, bug de l'app actuelle, non corrigé.** Clip bouclé, vitesse ≠ 1, point IN ≠ début du
   fichier : la boucle joue depuis IN ÷ vitesse. Reproduit sur projet neuf et rouvert (IN 0,300 s, joué 0,200 s).
   Cause : `tracktion_WaveNode.cpp:1941`, `loop.rescaled (loop.getStart(), speed)` ne met à l'échelle que la longueur.
   BOULEAU n'a aucun clip touché.
2. **L'export dépend de la taille de bloc de la carte** (`blockSizeForAudio = dm.getBlockSize()`). La lecture d'un fichier
   rééchantillonné est arrondie sur la grille des blocs : `varispeed` exporté à 256 ou à 512 diffère de -34 dBFS.
   Décalage mesuré contre la théorie : jusqu'à 0,2 échantillon ; Rust : 0,008 au pire, quel que soit le bloc.
3. Envoi pré-fader : un bloc entier passe après la fin de l'objet.
4. Début d'export abîmé par la latence : corrigé sur `fix/export-latency-start` (patch 0060), non mergé.
5. Fin d'un groupe coupée de la latence de sa chaîne.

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

- Vraie carte son ; x86_64 (le script le prévoit, la cible Rust manque) ; macOS 12.
- Aucune écoute. Aucun plugin tiers, donc rien sur leur stabilité hors processus.
- Clips inversés, automations, courbes de vitesse, MIDI, sidechain, boucles de groupe, enregistrement : hors périmètre.

## 6. Suite

Aucun seuil mesuré n'est manqué. Il reste la vraie carte avant de conclure. Ensuite : enregistrement et monitoring,
avant de porter le reste (§8 de l'étape 0).
