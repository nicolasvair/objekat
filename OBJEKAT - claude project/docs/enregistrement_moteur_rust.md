# Moteur Rust : enregistrement et écoute, résultats (23 décembre 2026)

Plan et seuils : `plan_moteur_rust_enregistrement.md`. Code : `tools/moteur-rust-proto/`, hors de l'app.
**Mesuré** sauf mention contraire, sur M1 Pro, arm64, carte **simulée** sauf E11. Rien n'a été écouté.

## 1. Verdict par seuil

| | Résultat | Verdict |
|---|---|---|
| E1 placement | 126 prises sur 126 identiques au bit près à la timeline que leur journal annonce : blocs 32 à 512, session 256 à 1 024, 44,1 / 48 / 96 kHz, plugin latent sur le groupe et le Main, départ arrêté, en lecture, en boucle | tenu |
| E2 intégrité | 3 passages relus de 10 min, 8 entrées : 8 fichiers de 28 752 960 images identiques au bit près, aucun trou | tenu |
| E3 boucle | 23 tours, bornes changées deux fois en route, journal exact, audio identique au bit près | tenu |
| E4 disque | bloqué 5 s : 0 perte. Bloqué 15 s : 5,06 s de trou, comptées, le reste en place. `kill -9` : 8 fichiers relus, au pire 0,4 s perdue (1,09 s sous charge avant que l'en-tête soit rafraîchi toutes les 0,5 s). Moins de 50 Mo libres : refus d'armer, ou arrêt propre en route. Écriture refusée : prise arrêtée, fichiers lisibles | tenu |
| E5 écoute, temps réel | Après correction du banc : **0 bloc live hors budget sur 3,6 millions** à 32 (4 × 10 min, pire 6,8 %) et 0 sur 0,9 million à 64 (pire 3,6 %). Avant : 11 sur 6,3 millions, voir §3. Session bloquée 13 × 60 ms : 0 bloc live raté, 8 fichiers intacts | tenu |
| E6 retard | 0 échantillon ajouté, 96 et 192 avec un et deux limiteurs traversés, exactement ce qu'ils annoncent ; en lecture et à l'arrêt | tenu |
| E7 fil audio | 0 allocation, 0 verrou, 0 accès fichier, pendant l'enregistrement, 10 bascules, les sauts et le jeu MIDI ; l'espion voit bien ses trois témoins | tenu |
| E8 MIDI | 60 touches : 0,021 ms d'écart au pire. 0 note bloquée dans 7 cas (arrêt, saut, sortie du groupe, écoute coupée, boucle…) | tenu |
| E9 bascule | 12 bascules en lecture : son identique au bit près à la même lecture sans bascule. Témoin : sans transmettre l'état, -28 dB | tenu |
| E10 CPU | projet A : +0,002 cœur (0,035 → 0,037) | tenu |
| E11 vraie carte, sortie muette | haut-parleurs du Mac à 96 kHz, 8 entrées **synthétiques** enregistrées, 5 min par taille : 0 bloc hors budget sur 898 500 à 32 (0,33 ms, pire 7,8 %) et 0 sur 449 250 à 64 (pire 5,1 %) ; 0 image perdue ; aucun xrun avant l'arrêt du banc | tenu |
| E11 placement par la vraie carte | **pas fait** : il faut ouvrir une entrée (BlackHole), ce que macOS traite comme le micro | ouvert, à l'utilisateur |

Les 17 projets du banc rendent les mêmes octets qu'avant ces changements, dans les deux modes.

## 2. Comment ça marche

- **Une horloge qui ne recule jamais** (échantillons sortis de la carte), et une table horloge → timeline (`map.rs`). Session,
  trajet direct et enregistrement lisent la même table : elle est aussi le journal de la prise.
- **La prise** (`rec.rs`) : l'image f du fichier est à l'horloge `c0 + f`, toujours. Un trou est du silence compté.
- **La bascule de l'écoute** (`session.h`) : les plugins changent de moteur sans être rouverts.
  - Allumer : la session s'arrête là où elle en est, le trajet direct prend sa suite quand la carte y arrive.
  - Couper : l'entrée se tait en 50 ms, puis un moteur de transit tourne deux fois par rappel jusqu'à rattraper la session.
- **MIDI** (`midi.rs`) : les clips d'un instrument écouté passent avec lui dans le trajet direct ; une seule instance.

## 3. E5 : les 11 retards, et leur cause

Projet A, blocs de 32 à 48 kHz (0,667 ms), 8 entrées enregistrées, un groupe à deux plugins écouté.
**Premiers passages** (7 × 10 min) : 11 blocs hors budget, 4 passages sur 7, pire 240 %.

**Trouvé** : la carte simulée n'annonçait pas l'échéance de ses blocs au système (`os_workgroup_interval`), ce qu'une vraie
carte fait. Sans cela, macOS mettait le fil audio surtout sur les cœurs économes. Un pic y exécute les **mêmes** 31 000 instructions
qu'un bloc normal, en 100 000 à 260 000 cycles : les plugins ne travaillent pas plus, ils attendent la mémoire. Le défaut était dans le
**banc**, pas dans le moteur. `--interval=0` le remet, pour comparer.

| 10 min, tous de front | Blocs sur cœur E | 99,9 % | Pire | Hors budget |
|---|---|---|---|---|
| 32, avec l'annonce (4 passages) | 0 % | 2,1–2,9 % | 5,8–6,8 % | 0 |
| 32, sans (2 passages) | 62 % | 8,5–9,9 % | 14,5–15,6 % | 0 |
| 64, avec (2 passages) | 0 % | 1,4–1,6 % | 3,2–3,6 % | 0 |

**Réserve** : les 11 retards ne se sont pas reproduits, même sans l'annonce et même avec 6 calculs lourds à côté (40 s ; macOS passe
alors de lui-même sur les cœurs rapides). Le lien avec l'annonce est donc **très probable, pas démontré**.

### Avec de vrais plugins tiers

**Neuf plugins, un par un**, avec leurs réglages tirés de CHENE, sur un groupe écouté : Pro-Q 4, Pro-C 2, Pro-L 2,
ValhallaDelay, ValhallaFutureVerb, elysia karacter, UADx 1176, UADx API 2500, TDR Prism. 12 bascules chacun : pas plus d'écart
qu'entre deux lectures identiques, aucune marche ; latence entendue = latence annoncée (32, 86, 2 880) ; 0 bloc hors budget en 10 s.

**Le projet entier**, copié : 31 plugins joués, 8 entrées enregistrées, un groupe écouté à travers le Main.
- Quelques blocs hors budget par minute, jusqu'à 850 %, à 32 comme à 64, **tous les gros dans TDR Prism**, posé sur le Main. Prises intactes.
- Cause **prouvée** : son code attend son propre verrou (3,3 ms relevées à l'espion) pendant que le fil audio l'appelle. Il alloue aussi
  à chaque bloc. Sans lui : 0 hors budget en 2 × 50 s. Aucun moteur ne peut l'éviter tant qu'il est sur le chemin écouté.
- Vraie carte, 96 kHz, blocs de 64, 20 s, lecture seule, racks retirés des deux côtés : Tracktion perd 15 280 blocs, le prototype 0.
  Pas une mesure d'écart entre moteurs : l'app a pu ouvrir plus de plugins (71 activés dans le fichier, 31 joués ici). Le critère
  « pas plus que Tracktion » est tenu.
- Pro-L 2 sur le Main ajoute 60 ms à l'écoute d'un groupe : c'est le prix du choix A, l'app devra l'afficher.

Corrigé en route : un plugin à entrée sidechain faisait planter le prototype (2 canaux donnés, 4 lus), rendu compris ; les
identifiants AU sans préfixe des vieux projets sont acceptés.

## 4. Ce que ça apprend

- **L'option B (après le Main) n'a pas de sens pour un groupe** : l'entrée et ce qui y est déjà enregistré passent par la même
  chaîne, donc le contenu aussi éviterait le Main. Donc A pour un groupe, B pour l'onglet Entrées. Les deux marchent.
- **Armer et démarrer doivent être séparés.** Quand l'ouverture des huit fichiers suivait l'appui, une prise n'était
  pas identique à l'entrée ; depuis la séparation, plus aucune (cause **déduite** : l'ouverture dure plus que la marge). Dans l'app, armer une entrée doit donc préparer fichier et anneau.
- Un geste de transport s'entend au bout de 6 à 17 ms (**calculé** à 48 kHz, session 512, sans latence de plugin) ; avec un
  plugin latent sur le chemin écouté, sa latence s'ajoute.
- Un geste de transport fait pendant une bascule attend sa fin : quelques dizaines de ms, plus de 50 à la coupure.

## 5. Pas prouvé

- Placement d'une prise à travers une vraie carte (ses latences annoncées), agrégat, Bluetooth, interface externe.
- **Racks** : pas joués du tout (36 dans CHENE). À faire avant tout essai complet sur ses projets.
- Plugins tiers contre Tracktion : leur son n'a pas été comparé, seulement leur comportement dans l'écoute.
- Deux écoutes à la fois : une seule combinaison (un clavier de bascule, un groupe écouté en continu), sur un projet simple.
- Le son du MIDI contre Tracktion s'écarte de -30 à -54 dB au pire sur les trois projets du banc. Cause non cherchée, hors seuils.
- Expressions MIDI : jouées, mais leur capture depuis le clavier n'a pas de test. Une note déjà commencée n'est pas rattrapée après un saut.
- L'arrêt et le saut coupent le son net, sans fondu.
- Isolation des plugins et écoute en direct ne sont pas combinées.

## 6. Refaire les preuves

```bash
cd tools/moteur-rust-proto && ./build.sh
./check_session.py --work DIR r0:groupes:sec place:latence bounds:latence kill:clip_44k disk:clip_44k:5000
./check_session.py --work DIR listen:groupes+groupe+main toggle:groupes+groupe+main:0:paced keys:paced stuck spy:midi
./check_session.py --work DIR long:PROJET:600:--listen=72@0
./check_session.py --work DIR tiers:0      # DIR/tiers.json : une liste de plugins recopiée du champ `plugins` d'un vrai projet
./check_session.py --work DIR space:clip_44k full:clip_44k
../audio_state_guard.py run -- build/op-proto session PROJET --device=real --sr=96000 --block=32 --session-block=1024 --seconds=20 --script="0 play 0"   # vraie carte, muette, à SA fréquence
```

## 7. Reste à faire

1. À l'utilisateur : écouter ; accorder l'ouverture d'une entrée (BlackHole) pour prouver le placement à travers une vraie carte.
2. Racks, automations, inversions, courbes de vitesse, boucles de groupe, sidechain : étapes suivantes du plan général.
3. Au branchement dans l'app : afficher la latence du chemin écouté, et signaler un plugin qui bloque le fil audio.
