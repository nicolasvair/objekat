# Banc de latence Rust + C++ — 23 décembre 2026

Étape 0 bis du projet de moteur maison. Question : un graphe audio en Rust qui appelle des plugins JUCE (C++)
tient-il une faible latence, avec et sans sandbox ? Code et mesures brutes : `tools/moteur-rust-bench/`.

## Ce qui a tourné

- Un graphe minimal : N clips (lecture interpolée, fades), une chaîne de 4 plugins AU par objet, gain, pan,
  8 stems, somme. Pool de fils temps réel. 48 kHz, M1 Pro (8 P + 2 E), macOS 15.8.1.
- Plugins : AUDelay (presque gratuit, montre le surcoût), AUMatrixReverb (lourd).
- L'horloge audio est SIMULÉE : ni carte son, ni Tracktion, ni Objekat.

| Variante | Contenu |
|---|---|
| `cpp` | graphe C++, plugins dans le processus (la référence) |
| `rust` | graphe Rust, plugins dans le processus |
| `chain` | Rust ; un aller-retour vers un hôte par chaîne d'objet |
| `batch` | Rust ; un aller-retour par hôte (4 hôtes), toutes ses chaînes d'un coup |
| `hybrid` | Rust ; 4 objets dans le processus, les autres sandboxés et calculés un bloc en avance |

Un hôte doit répondre avant 80 % du bloc, sinon ses objets sont muets et le bloc compte comme raté.

## Mesuré

**Vérifications**
- Sortie identique au bit près entre les variantes, dans tous les cas sans bloc raté.
- Latence ajoutée : 0 échantillon (impulsion), dans les cinq variantes.
- Allocations du moteur dans les fils audio : 0 (témoin : 5 allocations volontaires vues sur 5).
- Un hôte tué par `kill -9` : le banc continue, les autres hôtes ne perdent aucun bloc.
- Appel Rust -> C++ : 0,96 ns, comme C++ -> C++.

**Durée d'un bloc, en % du budget** (médiane / p99, médiane de 3 passages ; 200 objets = 800 plugins)

| | Bloc 32, réverb | Bloc 64, réverb | Bloc 128, réverb | Bloc 64, delay |
|---|---|---|---|---|
| `cpp` | 80 / 85 | 60 / 63 | 49 / 52 | 16 / 24 |
| `rust` | 81 / 85 | 60 / 65 | 49 / 52 | 15 / 25 |
| `chain` | 129 / 134 (tout raté) | 86 / 89 (tout raté) | 65 / 68 | 50 / 54 |
| `batch` | 82 / 85 (71 % ratés) | 63 / 68 | 51 / 56 | 17 / 24 |
| `hybrid` | 24 / 27 | 18 / 20 | 13 / 15 | 7 / 10 |

- Rust contre C++, 54 paires (toutes charges) : écart médian de 0,0 point sur la médiane et de 0,1 au plus sur
  le p99. Une paire isolée varie de -4,5 à +14,4 points : c'est le bruit de la machine.
- Le cas saturé (bloc 32, 200 réverbs), refait 10 fois en alternant : 32 blocs ratés en C++, 11 en Rust.
- `hybrid` : le pourcentage ne compte que le travail fait PENDANT le bloc. Le CPU total est celui de `batch`.
- `batch` à 32 : presque tous les ratés viennent de l'échéance de 80 %, à une charge qui atteint déjà 80 % sans
  sandbox. 6 blocs sur 11 250 dépassent vraiment le budget.
- CPU, 200 réverbs à 64 : 4,5 cœurs pour toutes les variantes, sauf `chain` (6,9).

**Groupe de travail audio** (`os_workgroup`), blocs de 64, p99 :

| | avec | sans |
|---|---|---|
| `rust`, 50 réverbs | 19 % | 222 % (17 % de blocs ratés) |
| `batch`, 50 réverbs | 20 % | 205 % (35 % de blocs ratés) |

Sans lui, tout décroche, même à faible charge. C'est l'explication probable des pointes p99 > 100 % restées sans
cause dans le spike d'octobre (`etude_sandbox_plugins.md` §7.1). Il se partage avec les hôtes par port Mach.
Objekat l'utilise déjà pour les fils de Tracktion.

**Réveil entre processus** (aller-retour nu, un par bloc de 64) :

| Mécanisme | médiane | p99 | disponibilité |
|---|---|---|---|
| `os_sync_wait_on_address` | 23 µs | 41 µs | public, macOS 14.4+ |
| `__ulock` | 26 µs | 39 µs | privé, plus ancien |
| sémaphore Mach | 16 µs | 27 µs | public, toutes versions |

`__ulock` donne les mêmes résultats que `os_sync` dans le banc complet. Le sémaphore Mach n'a été mesuré que nu.

## Seuils fixés avant la mesure

| Seuil | Résultat |
|---|---|
| Rust à moins de 5 points du C++ au p99, 0 allocation, pas plus de ratés à 64 | tenu |
| Sandbox à 64 : pas plus de ratés que sans sandbox | `batch` tenu ; `chain` non |
| Sinon, repli hybride | tenu, y compris à 32 |

## Conséquences pour l'architecture (déductions)

- L'unité d'envoi vers la sandbox est l'HÔTE, pas la chaîne d'un objet : cela corrige le plan de départ.
- Ce que le moteur peut calculer en avance doit l'être ; seul ce qui est joué en direct dépend du bloc courant.
- Le réveil compatible macOS 12 à essayer en premier est le sémaphore Mach.

## Pas mesuré

- Une vraie carte son, et la latence entrée -> sortie.
- Un vrai graphe : groupes imbriqués, envois, sidechain, compensation de latence. Des chaînes qui dépendent les
  unes des autres imposent plusieurs allers-retours par bloc : `batch` coûtera plus que dans ce banc.
- La comparaison avec Tracktion lui-même : c'est le rôle du prototype.
- Les plugins tiers, à licence ou à latence ; Intel ; macOS 12 à 14.
- Le démarrage et le saut de lecture en `hybrid` : le premier bloc se calcule sans avance.
- Les verrous dans le fil audio : absents du code du moteur par relecture, pas par instrumentation.

Une partie des cas a tourné pendant des compilations d'autres projets (`"disturbed": true`). Leur effet, sur 200
réverbs à 64 : +1 à +5 points au p99.
