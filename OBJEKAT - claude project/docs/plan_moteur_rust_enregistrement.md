# Moteur Rust : enregistrement et monitoring — plan (23 décembre 2026)

**Validé le 23 décembre 2026, MIDI compris. R0 à R5 faits, sauf le placement à travers une vraie carte (entrée à ouvrir) ; résultats : `enregistrement_moteur_rust.md`.**

**État : proposé, à valider. Rien n'est codé.** Base : `prototype_moteur_rust.md`, `etape0_moteur_rust.md` §8.
Marques : **[mesuré]** (déjà, ici ou dans un document cité), **[lu]** dans le code, **[estimé]**, **[à vérifier]**.

But de l'étape : prouver, hors de l'app, que le moteur Rust enregistre au bon endroit sans rien perdre et fait entendre
une entrée à petit bloc sans dépendre de la session. Aucun branchement dans l'app, aucun changement d'interface.

## 1. Ce que l'app fait aujourd'hui

| Sujet | Comportement |
|---|---|
| Entrées audio | Fermées au lancement, ouvertes à la demande. Mono ou paire voisine (1-2 et 2-3 ensemble permises). |
| Carte d'entrée ≠ sortie | Un agrégat CoreAudio privé fait par l'app : la sortie donne l'horloge et la fréquence. Un seul rappel audio. Signal et latence réels jamais vérifiés. |
| Enregistrement audio | Une piste Tracktion cachée par entrée, un WAV 32 bits flottant par entrée, son brut pris avant tout effet. |
| Prises | Faites par Swift à l'arrêt : un enfant de groupe par zone armée. Le moteur ne rend que des faits : fichier, origine, durée, fréquence. |
| Boucle | Un seul fichier. Horloge monotone + journal (horloge, timeline) des sauts de la tête (patch 0050) ; une prise par passe. |
| Armer / désarmer en cours | Le moteur capte sans interruption, Swift découpe à l'arrêt. |
| Calage audio | Latences annoncées par la carte + latence du graphe. 0 échantillon d'erreur sur carte virtuelle et BlackHole **[mesuré]**. |
| MIDI | Notes et expressions, sans quantification. Calées sur le son entendu : -8,6 ms, de -10,0 à -5,9 **[mesuré]**. |
| Écoute, onglet Entrées | Piste cachée → effets de l'entrée → niveau → Main. Indépendante de l'enregistrement et du solo. |
| Écoute d'un groupe (patch 0059) | L'entrée traverse la vraie chaîne du groupe, son stem et le Main, quand la tête est dans le groupe (lecture ou arrêt). Audio et MIDI. À la latence de la session. |

### Faiblesses relevées

- **[lu]** Le fil audio de Tracktion prend des verrous et peut allouer à chaque bloc enregistré
  (`tracktion_WaveInputDevice.cpp:717`, `:1862`, `:2017`). La file vers le disque n'a pas de limite.
- **[lu]** Après un changement de latence, une prise lancée dans les ~250 ms est calée sur l'ancienne.
- **[lu, à vérifier]** À l'arrêt synchrone, celui de l'app, la fin de la prise manque de la durée du retard entrée + sortie.
- Jamais testés : disque plein, carte externe, câble.

### Fait nouveau : le monitoring faible latence est déjà codé

La branche `feat/low-latency-monitoring` (worktree `../objekat-lowlat`, 6 commits, non mergée, 548 commits de retard sur main)
contient l'étape 1 de la conception, sous Tracktion et sans patch moteur :

- Session à 512, carte à 32 : écoute à 224 échantillons au lieu de 1 184, calage à 0 **[mesuré sur carte virtuelle]**.
- Entrées audio seulement, sans effet, ajoutées après le Main. Ni MIDI, ni écoute à travers un groupe. Jamais entendue.

Conséquence : pour une entrée audio sans effet, le moteur Rust n'apporte pas la faible latence, elle existe déjà. Son apport
est l'écoute **à travers la chaîne d'un groupe**, et le MIDI. Cette branche est aussi le repli du §7.

## 2. Périmètre

**Entre :**
1. Transport du prototype : lecture, arrêt, saut, boucle, bornes de boucle changées en route.
2. Capture audio de plusieurs entrées, mono et paires, et écriture sur disque.
3. Placement de la prise : départ arrêté, départ en lecture, boucle.
4. Écoute à petit bloc à travers un groupe, son stem, et le Main selon le choix du §5. À l'arrêt aussi.
5. MIDI minimal : un instrument sur un groupe, joué en direct et par des clips ; capture des notes et des expressions.

**N'entre pas :**
- Le branchement dans l'app et l'interrupteur entre moteurs.
- L'agrégat, la machine à états Bluetooth, l'autorisation micro : c'est du CoreAudio/JUCE, conservé tel quel. Le moteur ne voit
  qu'un bloc d'entrées et de sorties.
- Les règles de prises (`RecordTakePlanner`, `RecordLoopPlanner`, `RecordArming`, `MidiTakePlanner`) : Swift, inchangées.
- L'isolation des plugins du trajet live : ils ne peuvent pas avoir un bloc d'avance. Un aller-retour par bloc coûte 16 à 41 µs
  **[mesuré, nu]** sur 667 : possible pour quelques chaînes, à décider plus tard.
- Automation, sidechain, clips inversés, édition générale du graphe en lecture, ARA.

**Contrat à respecter** : le moteur rend les mêmes faits qu'aujourd'hui (fichier, origine, durée, fréquence ; journal
horloge/timeline ; notes et expressions), pour que Swift n'ait rien à changer au branchement.

## 3. Conception

### Une horloge monotone, commune à tout
- L'anneau du prototype est indexé par la position dans la timeline : **il ne survit ni à une boucle ni à un saut**, puisque la
  position revient en arrière. Il faut l'indexer par une horloge qui ne recule jamais.
- La session, en avance, inscrit dans une table « à l'horloge X, la timeline est à Y ». Le trajet live et la capture lisent
  cette même table. Elle est aussi le journal de l'enregistrement.
- Un saut ou une boucle modifiée ouvre une nouvelle génération d'anneaux ; l'ancienne est ignorée.

### Capture et disque
```
carte (32) ── copie brute ──> anneau par entrée, alloué d'avance (10 s) ──> fil d'écriture ordinaire ──> WAV
     └────── trajet live (32) <── anneaux <── session (512, ses propres fils)
```
- La copie se fait en tête du rappel, avant tout calcul : une session ou un plugin en retard ne touche pas la prise.
- Fil audio : aucun verrou, aucune allocation, aucun appel disque.
- Disque trop lent au-delà de 10 s : le trou est compté, signalé et écrit en silence **à sa place**. Jamais de décalage.
- L'en-tête du fichier est remis à jour chaque seconde : après un crash, le fichier se relit. Format RF64 au-delà de 4 Go.
- Espace disque contrôlé avant et pendant ; en dessous de 50 Mo (seuil actuel), arrêt propre, prise gardée.
- Mémoire **[calculé]** : 3,8 Mo par canal à 96 kHz.

### Placement
- `position de la prise = position jouée au moment du rappel − latence d'entrée − latence de sortie`, à l'échantillon.
- La latence des plugins **n'y entre plus** : le moteur Rust ne retarde pas sa sortie. Le piège des 250 ms disparaît.
- La capture continue après l'arrêt, le temps du retard entrée + sortie, pour que la fin jouée soit dans le fichier.
- Une carte qui annonce une latence fausse donne un écart constant : mesuré et affiché, pas corrigé en douce.

### Trajet live
- Comme dans le prototype : tout ce qui est en aval de l'entrée tourne à petit bloc sur le fil de la carte, sans attendre ;
  tout le reste arrive par les anneaux. Un trou de session = silence compté, l'entrée continue.
- Le contenu déjà enregistré du groupe reste aligné. L'entrée n'a que la latence des plugins qu'elle traverse.
- **Allumer ou couper l'écoute en lecture** est le point délicat. Les plugins du groupe passent d'un trajet à l'autre alors que la
  session a de l'avance. Piste : rendez-vous à une position fixée à l'allumage ; à la coupure, le trajet live reprend
  progressivement de l'avance avant de rendre la main. Les plugins sont préparés une seule fois, au plus gros bloc.

### MIDI
- Horodatage à l'arrivée, converti sur l'horloge de la carte, moins la latence de sortie.
- **Une seule instance de l'instrument**, dans le trajet live : les notes des clips du groupe y arrivent par un anneau
  d'événements. La conception d'octobre prévoyait deux instances ; le monitoring des groupes l'exclut, car prises et jeu
  en direct sortent du même instrument.
- Notes tenues éteintes à la sortie du groupe, à l'arrêt, au saut et à la coupure de l'écoute (règle du patch 0059).

## 4. Seuils, fixés avant de coder

Banc : la boucle virtuelle (sortie renvoyée sur l'entrée), puis BlackHole avec accord. Blocs live 32 à 512, session 256 à 1 024, 44,1 / 48 / 96 kHz.

| | Seuil | Continuer si | Éliminatoire |
|---|---|---|---|
| E1 | Placement | 0 échantillon d'erreur sur toutes les prises, départ arrêté et en lecture, avec un plugin à latence sur le groupe et sur le Main | oui |
| E2 | Intégrité | fichier identique au bit près à l'entrée ; rien de perdu ni doublé, 8 entrées, 10 min | oui |
| E3 | Boucle | 20 passes, bornes changées en route : journal exact à l'échantillon | oui |
| E4 | Disque | écriture bloquée 5 s : 0 perte. Bloquée 15 s : trou compté, la suite à sa place. `kill -9` : fichier relisible, ≤ 1 s perdue | oui |
| E5 | Écoute, temps réel | projet A, 32 à 48 kHz, 10 min, en enregistrant 8 entrées : 0 bloc live raté, même session bloquée 9 × 60 ms | oui |
| E6 | Écoute, retard | 0 échantillon ajouté au-delà des latences de la carte et des plugins traversés | oui |
| E7 | Fil audio | 0 allocation, 0 verrou, comptés par interception avec témoin positif | oui |
| E8 | MIDI | note posée à ≤ 1 ms du son entendu ; 0 note bloquée | non |
| E9 | Bascule de l'écoute | en lecture : 0 bloc raté, 0 trou, 0 discontinuité sur un signal continu | non |
| E10 | CPU | session + écoute d'un groupe à un plugin + 8 entrées : ≤ +0,05 cœur par rapport à la session seule | non |
| E11 | Vraie carte | BlackHole : E1 tenu sur 60 prises. Haut-parleurs du Mac, muets : 0 xrun en 10 min | oui, si accord donné |

**Critère d'arrêt.** Un seuil éliminatoire manqué a droit à une seule passe de correction. S'il manque encore, on s'arrête et on compare
au repli (§7). Un seuil non éliminatoire manqué est rapporté, et tu décides.

## 5. Choix ouvert : l'écoute passe-t-elle par le Main ?

| | A. Par le Main | B. Après le Main |
|---|---|---|
| Son | celui qu'on aura à la relecture | sans les effets ni le volume du Main |
| Retard | + la latence des plugins du Main : un limiteur Apple = 96 échantillons, un effet à phase linéaire souvent des milliers | aucun ajout |
| CPU | toute la chaîne du Main tourne à petit bloc | le Main reste à gros bloc |
| Risque | un plugin lent du Main fait craquer tout le son | limité à la chaîne du groupe |
| Déjà en place | l'app actuelle, onglet Entrées et groupes | la branche faible latence, accepté le 29 octobre |

Même question, en plus petit, pour le stem du groupe : le plan le garde dans le trajet live.

**Décidé le 23 décembre 2026** : A pour un groupe (son contenu déjà enregistré passe par la même chaîne, B n'y a pas de sens),
B pour l'onglet Entrées. Les deux sont construits et mesurés.

## 6. Étapes

Une à la fois, chacune avec ses preuves. Code dans `tools/moteur-rust-proto/`.

| | Contenu | Prouve |
|---|---|---|
| R0 | Horloge monotone, table, transport et boucle. Les 17 projets du banc doivent rester identiques | base |
| R1 | Capture, anneaux, écriture disque, boucle virtuelle | E2, E4, E7 |
| R2 | Placement, départ en lecture, boucle et journal | E1, E3 |
| R3 | Écoute à travers un groupe, à l'arrêt et en lecture, bascule, A et B du §5 | E5, E6, E9, E10 |
| R4 | MIDI minimal | E8 |
| R5 | Vraie carte et rapport | E11 |

R0 à R2 passent avant l'écoute : si le placement ou l'intégrité échoue, on s'arrête tôt. R4 peut être retiré sans toucher au reste.

## 7. Risques

- **La bascule de l'écoute en lecture (E9)** : le plus incertain, rien dans le prototype ne la prépare. Repli : court fondu.
- **Latences annoncées fausses** par une vraie carte : la boucle virtuelle et BlackHole ne le montrent pas. Il faut un câble.
- **Agrégat** : placement non mesurable sans câble entre les deux cartes. Restera non prouvé à la fin de l'étape.
- **Autorisation micro** : un programme lancé depuis cette session reçoit du silence. BlackHole demandera un lancement à part.
- **Plugin du trajet live qui plante** : il emporte le moteur, donc l'app. Limite de l'étape, pas résolue ici.
- **Plugins tiers** : seuls des plugins Apple sont testés ; certains supportent mal les blocs de 32.
- **MIDI** : le prototype n'en a aucun, R4 est donc plus gros qu'il n'en a l'air.
- **Repli** : garder Tracktion pour l'enregistrement, remettre à jour la branche faible latence, et Tracktion hors processus pour
  la protection contre les crashs.

## 8. Règles d'autonomie, validées le 23 décembre 2026

L'utilisateur, à la liste qui suit : « oui je valide tout, continue en autonomie » (transmis par la session du prototype).
Elles valent pour tout le chantier du moteur Rust et remplacent le critère d'arrêt du §4 (« une seule correction »).

**Par défaut**
- Seuil manqué : chercher et corriger sans demander. S'arrêter seulement si on fait moins bien que Tracktion dans les mêmes
  conditions, sans piste sérieuse restante.
- Retards rares à 32 : objectif zéro ; critère d'arrêt : pas plus que Tracktion sur la même durée. Blocs de 64 si 32 ne tient pas.
- Écoute : par le Main pour un groupe, après le Main pour l'onglet Entrées.
- Défauts de Tracktion : ne pas les recopier ; lister chaque différence audible.
- Ordre : enregistrement, écoute et MIDI ; puis automations, clips inversés, courbes de vitesse, boucles de groupe, sidechain ;
  puis branchement dans l'app derrière un interrupteur éteint par défaut, sur la branche, interface inchangée. ARA en dernier.
- Projets de test : des copies de ses projets, avec ses vrais plugins tiers.
- Un message court à chaque étape finie ; un commit local par étape.

**Autorisé** : essais **muets** sur la carte son, sans changer sa fréquence, sous `tools/audio_state_guard.py run --` ;
téléchargement de la cible Rust `x86_64-apple-darwin` par rustup.

**Toujours à lui** : écouter, ouvrir le micro, faire sortir du son, pousser, merger, publier, changer l'interface, supprimer des
fichiers que nous n'avons pas créés.
