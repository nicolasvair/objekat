# Consigne : coder tous les écarts de la spec

> **Terminée** : résultat dans [journal_nuit_ecarts.md](journal_nuit_ecarts.md). Les écarts ajoutés depuis (E-AUD-07, E-MID-07) n'en font pas partie : voir [spec/questions.md](spec/questions.md).

À donner telle quelle à une session **sur le Mac** (il faut `xcodebuild`, `cargo` et les plugins).

> Lis `CLAUDE.md`, `docs/spec/README.md`, `docs/spec/questions.md`, puis ce fichier. Code tous les écarts, dans l'ordre des lots, en autonomie. Les délicats en dernier.

La spec fait autorité. Un écart = une règle à faire respecter, dans les deux moteurs si elle change le son.

## Avant de commencer

1. Partir de `feat/systeme-design` (elle contient `main`). Créer `feat/ecarts`.
2. Compiler, puis lancer tous les scénarios et les tests Swift, avant tout changement. Noter ceux qui sont déjà rouges dans `docs/journal_nuit_ecarts.md` : c'est la référence.
3. `fix/fin-groupe-envoi-courbe` (E-MIX-04) n'est pas sur GitHub : la chercher dans le dépôt local. Si elle manque, refaire la correction.

## Pour chaque écart

1. Relire la règle, puis le code : la note de l'écart peut dater.
2. Chercher la fonction dans l'historique (`continuity_memo_history.md`) : il garde les pièges.
3. Écrire d'abord un test qui échoue, puis le code. Un son se prouve sur un fichier exporté et relu, sous les deux moteurs (`tools/run_both_engines.py`).
4. Un commit par écart. Il contient le code, le test, la marque `[écart …]` retirée de la règle et la ligne retirée de `questions.md`. Un numéro ne resert jamais.
5. Une ligne au journal : fait, testé comment, ce qui n'a été ni vu ni entendu.

Après chaque lot : compiler en Debug et en Release, `tools/check_macos12_compat.sh`, `tools/i18n/xcstrings.py check` et `orphans`, tous les scénarios. Rien de nouveau en rouge avant de passer au lot suivant. Pousser la branche.

## Limites

- Ne rien merger dans `main`. Pas de pull request.
- Bloqué plus d'une heure sur un écart : remettre le code comme avant, écrire pourquoi au journal, passer au suivant. Ne jamais affaiblir un test pour qu'il passe. Un test qui vérifie l'ancienne règle se change, en le disant dans le commit.
- Essayer sur des copies de projets, jamais sur les originaux.
- Une vraie carte seulement sous `tools/audio_state_guard.py run -- …`.
- Un patch du moteur Tracktion : commit et patch en local, branche gardée **en local**, et le dire au journal. Rien sur le fork sans accord, donc aucune branche poussée qui pointe sur un commit absent du fork.
- Nouveau format de session : un seul numéro de plus pour tout `feat/ecarts`. Chaque changement a sa conversion et un test avec un ancien projet.
- Un doute que la spec ne tranche pas : prendre le choix le plus réversible, l'écrire au journal sous « À confirmer ».

## Ne pas coder

- Q-AUD-02 (deux tailles de bloc) et Q-MID-01 (multimicro) : pas décidés.
- La partie « Mis de côté » de `questions.md`.

## Lots

| Lot | Écarts |
|---|---|
| 1. Perte de travail | E-PLG-01, E-PRJ-01, E-PRJ-02, E-PRJ-07, E-PRJ-08, E-GRP-01, E-GRP-02, E-GRP-10, E-AUD-05, E-MID-03, E-APP-02, E-APP-04 |
| 2. Exports | E-EXP-01 à E-EXP-07, E-MIX-03 (déjà corrigé : le prouver), E-MIX-04 |
| 3. Mixage | E-MIX-01, 02, 05 à 17, 20, 21 |
| 4. Édition | E-EDI-01, 02, 03, 05, E-GRP-03, 04, 05, 08, 09, 11, 12, E-TIM-01 à 05, E-CRB-01, 02 |
| 5. MIDI, audio, plugins | E-MID-01, 02, 04, E-AUD-01 à 04, E-PLG-02 à 04, E-LIE-01 à 05 |
| 6. Interface, API, contrôle | E-SYS-01 à 04, E-APP-01, 03 (après E-APP-04), E-CTL-01, 02, 03, 06, 07, restes de `ecarts_design.md` |
| 7. Vidéo | E-VID-01, 02, 04 à 08 |
| 8. Tests cassés | ceux que `questions.md` cite dans « Vérifications à faire » : les réparer, et faire les vérifications possibles sans écran ni oreille |
| 9. Délicats | liste et ordre dans [essais_delicats.md](essais_delicats.md) |

## Les délicats

- Chacun sur sa branche, `delicat/<numéro>`, partie de `feat/ecarts` terminée. Si l'un dépend d'un autre, partir de l'autre et le dire.
- Avant de coder : un plan d'une page au journal, avec ce qui peut casser et comment on le verrait.
- Tests : le cas simple, puis les cas de la fiche, puis une suite de gestes au hasard comparée à l'état attendu. Annuler et refaire jusqu'au bout doit rendre le même fichier de projet.
- Relire son propre code à froid, une fois le reste fini.
- Remplir la partie « Fait par la nuit » de la fiche : ce qui est prouvé, ce qui ne l'est pas, ce qui a changé par rapport au plan.
- À la fin, les réunir dans `feat/ecarts-tout`, sans ceux qui ont un test rouge, pour un essai en une fois.

## Choix faits d'avance

Pris pour ne pas bloquer. L'utilisateur peut les contester.

- **E-LIE-04** : une seule question par geste, même pour plusieurs objets. Poser un objet qui en coupe un autre en deux lie sans demander : ce n'est pas une coupe voulue. Si la question « Réunir » (I-EDI-10) ou « Qui garde le lien ? » (I-CTL-06) vient au même moment, tout est dans une seule fenêtre. « Rien », à la coupe, vide le morceau de droite.
- **E-EXP-06** : silence = sous -90 dBFS pendant une demi-seconde.
- **E-MIX-05** : `stem.set_gain` répond par une erreur qui dit d'utiliser un étage de gain.
- **E-GRP-12** : la longueur d'origine est enregistrée dans le projet.
- **E-VID-03** : taille et cadence du fichier = celles de la première image du groupe ; 1920 × 1080 à 30 images par seconde s'il n'y a que du Hydra.
- **E-VID-08** : qualité normale = le débit d'aujourd'hui, légère = la moitié, haute = le double ; H.265 = 60 % du H.264.
- **E-CTL-04** : un outil et un panneau, avec une extension d'exemple pour chacun, rien de plus.

## Au matin

`docs/journal_nuit_ecarts.md` commence par un résumé d'un écran : faits, pas faits et pourquoi, à confirmer, branches à essayer, ce que l'utilisateur doit regarder et écouter en premier.
