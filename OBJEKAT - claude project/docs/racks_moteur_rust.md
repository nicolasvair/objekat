# Moteur Rust — racks, bacs, gains de chaîne (étape 2 quater)

23 décembre 2026. Suite de `plan_moteur_rust.md` §4.

## Ce qui est joué

- **Racks**, imbriqués, avec gain et mute par voix. Les voix sans latence attendent la plus lente. Une voix vide laisse passer ;
  une voix muette ne s'entend pas mais compte encore dans la latence, comme aujourd'hui.
- **Bacs FX link** : dépliés à leur place, éteints par leur interrupteur commun, ou par le leur s'ils sont détachés.
- **Étages de gain**, **trims** (avec le plugin, y compris dans son hôte isolé), **choix de canal**, canal d'un clip.
- **Plugins à une entrée** : largeur enregistrée relue, repli gauche / droite / somme.
- Les effets d'un sous-groupe placé sous un instrument dorment, comme dans l'app.

## Choix

Un rack reste **à l'intérieur d'un nœud**. L'identité des nœuds ne change pas, donc la bascule de l'écoute reprend son état sans
cas particulier. Les voix d'un même rack sont calculées l'une après l'autre : à paralléliser seulement si une mesure le demande.

## Mesuré

| Seuil | Résultat |
|---|---|
| ≤ -100 dBFS, décalage 0, contre `main` (0060, 0061), bloc 512 | 26 projets sur 26, au pire -128,9 dBFS |
| Pareil, plugins dans 2 hôtes isolés | 26 sur 26 |
| Même son à 32, 100 et 512 | 5 projets sur 9 au bit près, rack imbriqué à latence compris ; les 4 autres ≤ -374 dBFS |
| 0 allocation, 0 verrou, à 32 | tenu ; pire bloc 5,8 % du budget sur `rack_imbrique` |
| Bascule de l'écoute à travers un rack | aucun écart, aucune marche |

Les 4 projets à ≤ -374 dBFS contiennent le passe-bas d'Apple nourri de silence. Cause probable, non isolée : il coupe sa queue à zéro au bloc près.

Projets ajoutés à `reference.py` : `rack_imbrique`, `rack_muet`, `rack_envois`, `bacs`, `trims`, `mono`.

## Défaut trouvé en route, corrigé

Couper l'écoute remplaçait le moteur avant que les plugins aient rendu ce qu'ils retenaient de l'entrée. Le reste ressortait au
prochain allumage. Audible dès que la chaîne a plus d'un ou deux blocs de latence. La coupure attend maintenant cette latence.

## Pas fait

- Un étage de gain, un choix de canal ou un rack entre deux plugins isolés coupe la chaîne : un bloc de latence de plus à chaque fois.
- Dans un rack, les notes vont aux instruments, pas encore aux effets qui en reçoivent (étape 7).
- Les plugins posés sur un envoi (étape 6). VST3 (étape 9). Aucun vrai projet entier rejoué (il faut d'abord les automations).
