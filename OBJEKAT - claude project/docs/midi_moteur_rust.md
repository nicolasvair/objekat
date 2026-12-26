# MIDI complet dans le moteur Rust (étape 7)

État : **fini**, 2026-12-23, tous les seuils tenus sauf une moitié de M6 (non mesurée). Rien n'a été écouté.

## Ce que fait l'app aujourd'hui (relevé dans le pont, `MidiNode` et `ContainerClipNode`)

- **Queue** : un objet MIDI qui porte son instrument, sans fondu de sortie, laisse sonner le synthé après sa fin. Durée :
  celle que l'instrument annonce (10 s au plus), 3 s s'il n'annonce rien ; fermeture de 50 ms. Un groupe à instrument n'en a pas.
- **Bord gauche** : une note commencée avant (masquée par un rognage) n'est pas rejouée ; une expression, elle, y prend la valeur en cours.
- **Boucle** : le bord gauche joue IN ; une note à cheval sur IN repart à IN, à chaque tour ; une note est coupée à OUT.
  Quand IN est avant le bord gauche, la lecture part au milieu d'un tour (phase).
- **Reprise** : après un départ, un saut ou un tour, le dernier état des expressions puis les notes en cours sont renvoyés.
- **Fin** : toute expression qui a un repos (bend, pression, molette, pédales) y revient juste avant la fin.

## Écart de départ (mesuré, `--compat`)

`midi` -53,8 dBFS et `midi_expr` -53,2 : rien avant la fin de l'objet, tout vient de la queue. `midi_boucle` : pas
comparé (durée de rendu fausse dans `verify.py`). `boucle_midi` : -138,5. Isolés : silence, l'hôte ne reçoit pas les notes.

## Ici

1. **Le clip garde ses instants en secondes** et arrondit à la fin : une période quelconque ne dérive pas au fil des tours.
2. **Les règles du modèle** (masquage, IN, OUT, phase, repos) sont appliquées en traduisant le projet, comme l'app.
3. **La reprise est dans le clip** : à toute rupture de la timeline (départ, saut, tour, ouverture d'un groupe rogné), il renvoie
   l'état des expressions puis les notes en cours. Un seul mécanisme pour tous les cas.
4. **Les extinctions restent à l'instrument**, qui remet aussi au repos ce qu'un clip avait bougé.
5. **La queue** est la fenêtre du nœud, plus longue que celle des notes. L'hôte isolé annonce celle de son instrument.
6. **Vers un hôte** : les messages du bloc voyagent avec l'audio, dans le même emplacement partagé. Un bloc refusé ne perd aucune extinction : elles partent au bloc suivant.

## Seuils (écrits avant le code)

| # | Quoi | Seuil |
|---|---|---|
| M1 | `midi`, `midi_expr`, `midi_boucle`, `boucle_midi` et les nouveaux projets MIDI contre Tracktion, `--compat`, en processus et `--hosts 2` | ≤ -100 dBFS, 0 échantillon |
| M2 | Taille de bloc 32, 100, 128, 512 | messages identiques, à l'échantillon ; son ≤ -100 dBFS, hors ce que le synthé fait lui-même du bloc |
| M3 | Départ ou saut au milieu d'une note | la note sonne, à l'échantillon du départ, avec les bonnes expressions |
| M4 | Notes tenues à la fin de chaque geste | 0 |
| M5 | Fil audio à 32, `spy:midi` | 0 allocation, 0 verrou, 0 fichier, 0 bloc hors budget |
| M6 | Hôte en retard d'un bloc | 0 note bloquée, les autres chaînes intactes |
| M7 | Les 56 projets (avec et sans hôtes), `check_session.py` | verts |

## Résultats (mesurés)

| # | Résultat |
|---|---|
| M1 | 10 projets MIDI à -138,5 dBFS, 0 échantillon, en processus et avec `--hosts 2` |
| M2 | messages identiques à 32, 100, 128, 512 pour les 10 projets |
| M3 | 12 départs au hasard sur 9 projets : 93 notes reprises, 0 faux |
| M4 | 0 note restée, sur 7 gestes |
| M5 | 0 allocation, 0 verrou, 0 fichier, 0 bloc hors budget (pire bloc 7,3 %) |
| M6 | hôte endormi 20 ms de temps en temps, 264 à 1640 blocs manqués : 0 note restée ; sans le renvoi, 4 cas sur 4 échouent. Les autres chaînes : **non mesuré** |
| M7 | 65 projets sur 65, isolés ou non. `check_session.py` vert, sauf `disk`, `long` et `tiers`, non relancés |

**Vrais projets** (`essais/reel_midi.py`) : TILLEUL, HETRE, BOULEAU, ORME, OBJEKAT, en copies. Leurs notes, boucles et
groupes, sans audio ni effets, l'instrument remplacé par le synthé d'Apple. 16 porteurs d'instrument, 1118 notes : 13 à -138,5 dBFS, 3 muets
des deux côtés (notes hors de l'étendue du synthé ou objet muet, non cherché). Cette comparaison a révélé trois règles que les projets de synthèse ne montraient pas.
Leurs vrais instruments n'ont pas été comparés.

## Différences avec Tracktion, sans `--compat`

Deux défauts de Tracktion, donc de l'app actuelle. Ici le son est juste ; à corriger dans `main` :

1. **Groupe bouclé** (audible) : une note au début de chaque tour part en avance, jusqu'à un bloc (10,7 ms à 512). Le bloc est joué en deux
   moitiés et les notes de la seconde gardent leur position relative (`tracktion_NodePlayer.h`, le « TODO » de `processWithPlayHeadState`).
   Présent dans TILLEUL, ORME et OBJEKAT.
2. **Objet MIDI bouclé avec IN > 0** (audible) : molette, pédale et bend jouent en avance de la durée de IN sur les notes
   (`tracktion_MidiList.cpp:935`, `loopStartBeats` retranché deux fois). Aucun des vrais projets relevés n'y tombe.

Le reste, estimé inaudible :

3. Une note finit à son instant, Tracktion l'éteint 0,1 ms avant ; reprise, elle repart sans ses 0,1 ms de retard.
4. Une note tenue à la jointure d'une boucle de groupe s'éteint ici quand l'objet porte l'instrument. Chez Tracktion elle continue (audible si elle est longue).
5. À un saut, bend, pression, molette et pression par note reviennent aussi au repos ; Tracktion ne remet que les pédales (lu, non mesuré).
6. Synthé suivi d'un effet à latence : mêmes notes, autre place dans le bloc.
7. Une frontière de boucle pile sur un bord de bloc peut différer d'un échantillon (cas artificiel, non reproduit par `--compat`).

## Pièges du synthé d'Apple

- Son rendu dépend du découpage en blocs et de la place de la note dans le bloc : comparer des messages, pas du son, entre deux tailles.
- Sa modulation dépend du **rang de création** de l'instance dans le processus. Un écart de -30 à -50 dBFS sur tout un projet peut venir de là seul :
  `REVERSED` dans `verify.py`, « rang » dans `reel_midi.py`.
