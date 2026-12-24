# Moteur Rust, étape 5 : boucles de groupe, consolidés, aux infinis

**État : FINI, tous seuils tenus.** Jamais écouté. Consolidés et aux infinis passaient déjà (`consolide`, `bus_infini`, -132,5 dBFS) :
un consolidé est un clip, un aux infini une fenêtre immense. Reste la boucle de groupe.

## Conception

- Un groupe bouclé est une fenêtre sur un motif. Lui (fader, effets, fondus) reste sur la timeline ; **son contenu lit un temps
  replié** : le bord gauche joue IN, puis [IN, OUT[ se répète jusqu'au bord droit.
- Le repli s'applique là où le moteur lit déjà la timeline (`map.rs`) : un bloc est une suite de morceaux où le temps avance d'un
  trait, un tour de boucle coupe un morceau en deux. Clips, notes, fondus, courbes et tranches d'automation n'ont rien à savoir.
- Chaque nœud porte la liste de ses replis, du plus grand groupe au plus petit : une boucle dans une boucle est deux replis.
- Chaque nœud lit à son horloge à lui : un effet à latence dans le motif est compensé à la jointure comme ailleurs.
- Avant le bord gauche, le temps continue en ligne droite (amorçage des latences) ; après le bord droit, le contenu est fermé.
- Une note tenue à la jointure ou au bord droit est éteinte, même si l'instrument est plus haut que le groupe.
- **La période reste exacte.** Tracktion l'arrondit à l'échantillon et répète l'erreur à chaque tour (TILLEUL : 99 904,6 échantillons
  arrondis à 99 905, soit 51 échantillons au bout de 128 tours, 1 ms, calculé). Ici le début du tour k est arrondi depuis `k × période`. Un tour plus long
  d'un échantillon répète le dernier au lieu de laisser entendre ce qui suit OUT. `--compat` garde la période entière.

## Seuils

1. `boucle_groupe` et cinq projets nouveaux (période quelconque, effets à latence et automations, boucles imbriquées, MIDI, groupe
   rogné avec envois) : -100 dBFS, décalage 0, `--compat`. Les 36 autres inchangés, avec et sans `--hosts 2`.
2. Même son à 32, 100, 128 et 512 sans `--compat`.
3. Sauts, boucle de lecture, écoute, bascules : identiques au rendu. 0 allocation, 0 verrou.
4. Période exacte prouvée : le tour 100 commence à moins d'un demi-échantillon de sa place.
5. BOULEAU (30 groupes bouclés) et TILLEUL (4), boucles gardées, sans plugins externes : comparés à Tracktion, chaque écart expliqué.

## Résultats (mesurés, bloc 512, références de `main` d7742142)

| Contrôle | Résultat |
|---|---|
| 44 projets, `--compat` | 44 sur 44, pire écart -110,5 dBFS (défauts connus de Tracktion exclus et comptés, voir `KNOWN`) |
| Avec `--hosts 2` | 43 sur 43 ; `boucle_midi` écarté : un hôte isolé ne reçoit pas encore les notes (étape 7) |
| Son à 32, 100, 128, 512 | identique (résidus sous -350 dB) ; MIDI : -50 dB au pire, le synthé DLS dépend du bloc |
| Sauts, boucle de lecture, écoute, bascules, départ décalé | identiques au rendu |
| Période | tour 1000 à moins d'un demi-échantillon de sa place (`cargo test`) |
| Allocations, verrous, fichiers sur le fil audio | 0 ; BOULEAU (255 nœuds) à 32 : pire bloc 15,7 % du budget |
| TILLEUL, 60 s, boucles et courbes de vitesse, sans plugins ni MIDI | -126,4 dBFS |
| BOULEAU, 145 s, idem | identique sauf 33 échantillons à 43,73 s (déjà connus) et six premiers tours, -23,7 dBFS au pire |

Les six premiers tours de BOULEAU : même objet, même glissement de fader que le point 1 ci-dessous (extinction en 0,3 à 0,4 s). Le
niveau dont Tracktion part au tout premier tour n'est pas exactement retrouvé : cause probable, non prouvée.

## Différences audibles avec l'app actuelle

1. **Volume automatisé d'un objet dans un groupe bouclé.** Tracktion commence chaque tour au niveau où le fader était resté à la fin
   du tour d'avant, puis glisse (50 ms). Rust part au niveau de la courbe. BOULEAU, cloche à 1,99 s du motif : attaque à -1,8 dBFS
   aujourd'hui, -19,1 avec Rust. **Un mixage réglé à l'oreille sur l'ancien son change** : à faire écouter.
2. **Note tenue à la jointure**, objet MIDI portant son instrument : Tracktion ne l'éteint pas (son conteneur interne ne voit pas la
   boucle), Rust si. Prouvé en privant Rust de l'extinction : il retrouve alors Tracktion pendant tout le deuxième tour.
3. **Enfant à latence** : Tracktion perd sa latence en silence à la fin de chaque tour (2 ms pour AUPeakLimiter). Rust non.
4. **Période** exacte au lieu d'arrondie : la boucle ne glisse plus contre le reste du projet.
5. **Envois d'un enfant** : coupés pile aux bords du groupe, au lieu du bloc entier.

**BOULEAU, chaque cause isolée** (24 décembre 2026, 60 premières s, plugins gardés, contre l'export de l'app corrigée). Le mode `--compat` est découpé en
morceaux ; on en retire un à la fois.

| Retiré de `--compat` | Écart, crête / rms | Niveau par 50 ms : pire écart |
|---|---|---|
| rien | -84 / -118 | 0,00 dB |
| le départ de volume (point 1) | -8 / -34 | **20,8 dB**, 44 fenêtres sur 1 200 au-delà de 0,5 dB |
| la période arrondie (point 4) | -8 / -34 | 0,15 dB |
| la position arrondie des fichiers rééchantillonnés | -12 / -39 | 0,07 dB |
| la forme des courbes | -66 / -90 | 0,03 dB |
| envois, notes, latence, fenêtres, bords | -84 / -118 | 0,00 dB |

Seul le point 1 s'entend. Les autres gros chiffres sont des décalages de moins d'un échantillon : même niveau. Deux objets portent tout : la cloche
`Cowb_Drumtrax_13` et la boucle `LOOP_0121`. Leurs courbes de volume retirées des deux côtés, Rust avec et sans `--compat` ne diffèrent plus que de 0,14 dB.
Rust avec l'ancien départ de volume pour seule particularité : au plus 0,14 dB d'écart de niveau avec l'app (mesuré).

## Corrigé en route

L'envoi d'un enfant continuait hors de la fenêtre de son groupe, même sans boucle. Tout enfant d'un groupe borné porte maintenant ses
bords, et `groupe_rogne` le garde.

## Limites

Une note commencée avant IN n'est pas reprise à la jointure (Tracktion la rejoue) : étape 7, avec les sauts.
