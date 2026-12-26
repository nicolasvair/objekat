# Moteur Rust — clips inversés et courbes de vitesse (étape 4)

23 décembre 2026. Suite de `plan_moteur_rust.md` §4. **État : FINI, tous seuils tenus.** Jamais écouté.

## Ce que fait Tracktion (lu dans le code)

- **Inversé** : il fabrique une copie inversée du fichier, puis la lit à l'endroit. Le pont compte l'entrée depuis la fin :
  `longueur - sourceOffset - durée × vitesse`, jamais sous 0. Une boucle est ignorée sur un clip inversé.
- **Courbe de vitesse** (patch 0055) : demi-tons, droite par morceaux ; la source lue à `t` est l'intégrale `W(t)` de la vitesse.
  L'app découpe un segment courbe en 32 morceaux, une marche en 3 : ces nœuds SONT la définition, la durée de l'objet en dépend.
- Il n'applique que la vitesse moyenne de chaque bloc, et libsamplerate y glisse depuis la vitesse d'avant. La lecture prend donc un
  retard sur `W`, jusqu'à environ 128 échantillons pour une octave (calculé), jamais rattrapé, et qui dépend du bloc.

## Conception

- Inversé : la même mémoire lue à rebours (`rev` sur le nœud). Plus de copie sur disque, donc plus d'attente ni de rendu à l'endroit.
- Courbe : les nœuds passent au moteur (`OPKnot{t, st}`), qui calcule `W` en forme close. La position de chaque échantillon est
  calculée depuis la timeline, pas cumulée : même son à tout bloc et depuis tout point de départ. Filtre réglé sur la vitesse du moment.
- `--compat` seulement : la suite des positions de libsamplerate est refaite bloc par bloc, remplissages de tampon compris.

## Seuils

≤ -100 dBFS et décalage 0 contre `main` avec `--compat` ; même son à 32, 100, 128, 512 ; 0 allocation, 0 verrou ; sauts, écoute et
projets des étapes précédentes verts ; sans `--compat`, une sinusoïde à vitesse variable à ≤ -80 dBFS de la théorie ;
un vrai projet (`TILLEUL`, deux courbes de vitesse).

## Projets de référence

Existants : `inverse`, `courbe_vitesse`. Ajoutés : `inverse_varie` (rogné, sous un groupe rogné, départ négatif, fichier à 44,1 kHz) et
`courbe_varie` (courbures, marches ±1, inversé, rogné à gauche, deux octaves, sous un groupe).

## Résultats (mesurés, bloc 512, références de `main` d7742142)

| Contrôle | Résultat |
|---|---|
| `inverse`, `inverse_varie`, `courbe_vitesse`, `courbe_varie`, `--compat` | -132,5 dBFS, décalage 0 |
| Les 36 projets, avec et sans `--hosts 2` | 36 sur 36, pire écart -115,6 dBFS |
| Son à 32, 100, 128, 512 sans `--compat` | identique au bit près |
| Sinusoïde sous une courbe, contre la théorie | Rust -121 dBFS ; Tracktion prend jusqu'à 124 échantillons de retard (2,6 ms) |
| Sauts, boucle de lecture, écoute, bascules | identiques au rendu |
| Allocations, verrous, fichiers sur le fil audio | 0 ; pire bloc de 32 : 11 % du budget (5 clips dont 4 à courbe) |
| TILLEUL, 60 s, deux courbes de vitesse, sans plugins | -126,4 dBFS |

Aucun des huit vrais projets regardés n'a de clip inversé : l'inversion n'est prouvée que sur les projets fabriqués.

## Différence audible

Sous une courbe de vitesse, Tracktion glisse en retard sur la courbe (0 à 124 échantillons pour une octave en une seconde), et ce
retard reste si la courbe finit plus haut ou plus bas qu'elle n'a commencé. Rust suit la courbe, donc aussi la forme d'onde affichée.

## Corrigé en route

À vitesse quelconque, les positions étaient cumulées dans un bloc : le son variait de -150 dBFS selon la taille du bloc. Elles sont
maintenant recalculées à chaque échantillon.
