# Sidechain et envois à plugins dans le moteur Rust (étape 6)

État : fini, 2026-12-23. Rien n'a été écouté.

## Ce que fait l'app aujourd'hui (relevé dans le pont, patchs 0037 et 0039)

- **Clé** : ce qu'on ENTEND de la source, après son fader et sa fenêtre. Prélevée dans un anneau, relue avec un
  retard ; le graphe est reconstruit jusqu'à ce que les latences déclarées concordent.
- **Câblage** : 3 entrées → la clé est sommée (G + D) sur la troisième ; 4 et plus → G et D sur la 3e et la 4e.
- **Envoi à plugins** : une copie du signal pris au point de l'envoi, ses plugins, PUIS la fenêtre et les fondus de
  l'émetteur, puis le niveau.
- **Position** : entrée, entre deux plugins (marqueur), avant fader, après fader.

## Ici

Le graphe est statique et chaque nœud est calculé en avance de la latence qui le suit. La clé n'est donc qu'une arête
de plus, sans anneau ni reconstruction :

1. **Une clé est un envoi** après fader, à 0 dB, dont l'arrivée est l'entrée latérale d'un effet au lieu du contenu
   d'un nœud. La source est avancée jusqu'à l'instant où CET effet lit (latence des effets d'avant déduite), avec la
   même ligne à retard que les envois. Un effet à clé ouvre toujours une nouvelle chaîne isolée : une clé par chaîne.
2. **Les plugins d'un envoi sont un nœud** (`OP_SEND`), enfant de l'aux, qui porte la fenêtre, les fondus et les boucles
   de l'émetteur, et le niveau comme fader. L'émetteur lui tend un signal nu (ni fenêtre, ni niveau). Latence,
   isolation, automation et parallélisme viennent sans code de plus.
3. **Un marqueur** coupe la chaîne en deux ; les quatre positions deviennent un même point de prélèvement, repéré par
   son rang dans la chaîne.
4. **Une boucle de dépendances** est refusée une à une, dans l'ordre du projet, clé ou envoi. Le moteur n'en refuse que
   les vraies ; l'app en refuse davantage (son ordonnanceur ne voit que des groupes entiers).

## Seuils

- Comme avant : ≤ -110 dBFS contre Tracktion (`--compat`), en processus et isolé ; même son à 32, 100, 128 et 512 ;
  départ au milieu, tour de boucle, écoute en direct, bascule : ok ; 0 allocation, 0 verrou, 0 fichier au fil audio.
- Vrais projets à envois à plugins (CHENE, CEDRE, PEUPLIER, SAPIN) : écart de même ordre que les autres.
- Coût : pas plus de 5 % de temps en plus sur les projets sans clé ni plugin d'envoi.

## Résultats (mesurés)

- **56 projets sur 56** en processus, **55 sur 55** isolés (`boucle_midi` écarté, étape 7), en `--compat`. Douze nouveaux.
  Deux sont au-dessus du seuil de -110 : `cle_croisee` -100,3 et `envois_fx_groupe` -101,0, hors passages masqués, sous
  le seuil commun de -100. Leur masque (`KNOWN`) couvre la fin de groupe coupée de sa latence, l'attaque adoucie au bord
  d'un groupe rogné, et ce que cette attaque change ensuite par la clé.
- **Les références de ces projets viennent d'une app CORRIGÉE** (plus bas). Contre l'app telle quelle, cinq
  projets s'écartent : `cle_main`, `cle_stem_membre`, `envois_fx`, `envois_fx_groupe`, `muets_herites`.
- **Pro-C 2 avec une clé, Pro-Q 4 sur un envoi** : -124,5 dBFS, en processus et isolé (`essais/pro_c.py`). Pro-C 2
  n'écoute la clé que si `Side Chain Input` ET `Side Chain Expert Mode` sont allumés : c'est sa règle.
- **Vrais projets, plugins d'envoi compris** (`OP_WET=1 essais/reel.py`) : CEDRE 40 s, SAPIN 70 s, PEUPLIER 60 s : -126,4 dBFS.
  CHENE 120 s : -118,5 dBFS sans ses quatre objets Melodyne, que ce moteur lit sans leurs retouches (étape 12).
- **Taille de bloc** : identique au bit près à 32, 100, 128 et 512. `envois_fx` diffère à -380 dBFS.
- **Transport** : départ décalé et écoute ok. Boucle, saut et arrêt (`r0`) : au bit près avec `:sec`. Avec un compresseur,
  l'écart ne dure que dans les 0,75 s qui suivent un saut, le temps qu'il se pose. Bascule ok, une limite plus bas.
- **Fil audio** à 32 : 0 allocation sur 7 projets. **Coût** sans clé ni plugin d'envoi : +0,5 % (`essais/cout.py`).

## Décidé en route

- **Un compresseur n'écoute que dans la fenêtre de son objet**, la clé aussi. Sinon son état dépendait de la taille de
  bloc (-47 dBFS). Tracktion, lui, commence sur une frontière de bloc.
- Un groupe muet coupe les envois de ce qu'il contient, sauf vers un aux qu'il contient. La clé d'un enfant de
  groupe muet passe : règle actuelle de l'app. Un stem muet coupe les deux.

## Défauts trouvés dans l'app actuelle

Corrigés dans une copie jetable seulement, pour avoir une référence juste : `tools/moteur-rust-etape0/essais/app_envois_et_cles.patch`.
Avec ces corrections, l'app rend comme ce moteur. **`main` ne les a pas.**

1. **Export en arrière-plan et consolidation : un envoi avant fader, à l'entrée, dans la chaîne ou à plugins perd la
   fenêtre et les fondus de son objet.** Le lien vers l'enveloppe est vivant, la copie rendue naît sans lui. Mesuré à l'export ;
   la consolidation passe par le même code (lu, non mesuré). L'export direct respecte les fondus (mesuré), la lecture aussi d'après
   le code. De même, l'envoi d'un enfant de groupe muet s'entend à l'export.
2. **Un stem ou le Main compressé par la clé d'un de ses propres objets ne l'est pas du tout**, en export direct ou non : la clé
   est lue avant d'être écrite, rien n'ordonne les deux. En lecture : non mesuré, probablement selon l'ordre des fils.
3. ~~Un envoi sous courbe, dans un groupe rogné, démarre au niveau fixe de l'envoi.~~ **FAUX, retiré** (mesuré par la session qui
   corrige l'app) : changer le niveau fixe ne change rien (écart 0,0). L'écart de 250 ms environ est le retard du lissage de 50 ms :
   Rust en `--compat` l'a dès le départ, l'app non, car elle se cale sur la courbe au premier bloc. Ce n'est pas un défaut de l'app.
4. **Fin de groupe coupée de la latence de son contenu, et envoi d'un enfant** qui débordait jusqu'à un bloc de chaque côté de la
   fenêtre du groupe : corrigés dans l'app sur la branche locale `fix/fin-groupe-envoi-courbe` (`24080d89`, patch moteur 0063),
   ni publiée ni mergée. Reste dans l'app : à chaque tour d'un groupe bouclé, la latence d'un enfant est encore perdue.
   **`KNOWN` et `--compat` restent tels quels jusqu'au merge** ; ensuite, refaire les références et retirer ces masques.

## Limite connue

Un plugin à mémoire (filtre, réverbe) dont l'objet se referme puis se rouvre après un saut garde sa queue de la fois
d'avant. Ce qu'il en reste dépend du bloc, donc une bascule d'écoute peut changer ce début (-21 à -30 dBFS dans un essai).
Existait avant cette étape, sur un groupe comme sur un envoi. À trancher à l'étape 9.
