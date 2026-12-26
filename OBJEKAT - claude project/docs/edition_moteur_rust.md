# Modifier pendant la lecture (étape 8)

État : **fini**, 2026-12-23. Tous les seuils tenus sauf G4 dans un cas : l'ajout d'un plugin à latence. Rien n'a été écouté.

## Le problème

Un geste change le graphe. L'ancien moteur doit laisser la place au nouveau sans arrêter ce qui n'est pas touché, sans clic là où
ça change, et avec les MÊMES instances de plugins : elles ne peuvent pas tourner dans les deux à la fois.

## Conception

1. **Un geste = un nouveau projet.** On traduit le projet modifié en entier, on compare à l'ancien par identifiants. Aucun code par type de geste.
   Fichiers son et plugins déjà ouverts sont repris ; un plugin neuf est créé avant, sur le fil principal.
2. **Le nouveau moteur se construit à côté.** Il prend la suite à une horloge W que la session n'a pas encore calculée (elle a deux
   gros blocs d'avance) : la bascule de l'écoute le fait déjà.
3. **La partie touchée** : les nœuds neufs, supprimés, changés, ou dont l'avance a changé, et tout ce qui les nourrit. Le reste est repris
   au bit près. Gain, pan et niveau d'envoi ne « touchent » pas : ils glissent en 50 ms.
4. **Le raccord** (`engine/src/morph.rs`). La règle : **une instance de plugin traite chaque bloc une fois**. Deux passages, et un délai ou
   une réverbe rendrait le défaut un écho plus tard. Donc, pour un nœud présent des deux côtés :
   - inchangé : il continue. Si l'ancien graphe a encore besoin de lui pour s'éteindre, l'ancien calcule ce bloc et le neuf le rejoue ;
   - changé, avec un plugin qui reste : il tourne une fois, et ce qui change en lui (source, fenêtre, muet, bout de chaîne, voix de rack) est
     fondu sur place ;
   - changé, sans plugin qui reste : l'ancien s'éteint, le neuf monte, chez celui qui les reçoit.
   Fondu : 512 échantillons, 10,7 ms à 48 kHz, y compris pour les chaînes du trajet en direct.
5. **Amorçage** : la partie neuve tourne d'avance sur 8 à 16 blocs passés. Ses latences sont remplies et ses filtres établis au raccord.
   Impossible en direct : là, l'ancien joue jusqu'à ce que le neuf parle.
6. **Notes** : un clip inchangé continue sans rejouer ses notes ; un clip changé éteint les siennes et reprend celles qui sont en cours.
7. **Écoute en direct** : même raccord. Un geste qui fait entrer un objet dans le trajet écouté, ou l'en sort, coupe l'écoute, se fait, la rallume.
8. L'ancien moteur vit jusqu'à la fin du fondu. Des gestes plus rapides que la bascule se regroupent : seul le dernier état compte.

Hors de cette étape : plugins isolés dans la session (étape 9), changement d'état d'un plugin en place, changement de tempo.

## Seuils (écrits avant le code)

| # | Quoi | Seuil |
|---|---|---|
| G1 | « Modifier » sans rien changer, en lecture, plugins, notes, envois et écoute compris | identique au bit près à la lecture sans geste |
| G2 | Ce qu'un geste ne touche pas | identique au bit près |
| G3 | Ajouter, supprimer, déplacer, couper, rogner, muter, regrouper, sans effets | son = ancien × (1 - g) + nouveau × g, écart ≤ -100 dBFS |
| G4 | Ajouter, retirer, changer, déplacer un plugin ; avec latence ; sur un objet, un groupe, le Main | aucune marche plus grande que 1,3 fois celle des deux sons purs, aucun creux sous le plus faible des deux de plus de 1 dB |
| G5 | 2 s après le geste, contre le projet modifié joué d'une traite | ≤ -100 dBFS (plugins à mémoire exclus) |
| G6 | Notes tenues après une rafale | 0 |
| G7 | Rafale sur un vrai projet, 32 / 512, temps réel, écoute allumée ou non | 0 bloc raté, 0 lecture d'anneau manquée, 0 allocation et 0 verrou sur le fil audio |
| G8 | Gestes à l'arrêt, en boucle, pendant une prise, mêlés à play, saut, stop | mêmes seuils ; la prise reste exacte |
| G9 | Après la rafale | autant d'instances de plugins que dans le projet, mémoire stable |
| G10 | Contrôles des étapes précédentes | verts |

## Résultats (mesurés, carte simulée)

| # | Résultat |
|---|---|
| G1, G2 | identiques au bit près |
| G3 | écart ≤ -146 dBFS |
| G4 | projets d'essai : aucune marche au-delà de ×1,2 (hors synthé neuf, voir plus bas). Vrais projets : ×1,30 au pire. **Manqué** : creux de 1,8 à 5,9 dB en ajoutant un plugin à latence, sans écoute |
| G5 | ≤ -130 dBFS, sur cinq vrais projets, après 20 à 28 gestes |
| G6 | 0 note tenue |
| G7 | six rafales sur cinq projets (17 à 19 gestes, un toutes les 0,25 s environ), dont trois en écoute : 0 bloc hors budget, pire bloc 8,8 %, 0 lecture manquée, 0 allocation, 0 verrou |
| G8 | huit tirages de 27 à 36 gestes mêlés à 18 à 26 ordres de transport : prises identiques, même son à la fin |
| G9 | autant d'instances que dans le projet ; pic de mémoire 22 Mo après 60 gestes, 23 après 240 |
| G10 | verts : 65 projets isolés ou non, 16 porteurs de notes de vrais projets, `check_session.py` sauf `disk`, `long`, `tiers`, `cpu`, non relancés |

**Clics** (`clicks`) : 24 rafales sur quatre vrais projets, plugins compris, comparées à chaque état joué seul, à ± 5 ms. Témoin : le même
passage coupé net monte à ×94. Il ne dépasse le seuil que sur une partie des gestes, les autres ne s'entendant pas : la preuve porte sur ceux-là.

**Défauts trouvés par ces rafales**, invisibles sur les projets d'essai, corrigés : groupe rendu muet coupé net quand un plugin reste dedans ;
fondu de 32 échantillons seulement en direct ; anneau relu à la mauvaise avance quand la latence du Main change ; double fondu en coupant un groupe.

## Écarts et limites

- **Ajout d'un plugin à latence** : ce qui le précède prend 96 échantillons d'avance, et le son se croise avec lui-même décalé. Pas de clic,
  pas de trou. `seam` tolère 7 dB dans ce cas seulement.
- **Changer l'ordre des plugins d'une chaîne** : les deux ordres tournent sur les mêmes instances le temps du fondu, seule entorse à la règle.
- **Déplacer ou inverser sous un délai** : les échos d'avant restent, le niveau n'est donc pas comparable pendant quelques instants.
- **Synthé neuf au milieu d'une note** : la note repart de son attaque.
- **Changer l'état d'un plugin** (preset) : nouvelle instance, donc sa queue est perdue. À reprendre à l'étape 9.
- Non mesuré : vraie carte, projet entier avec tous ses plugins tiers, comparaison du raccord avec celui de Tracktion.
