# Évaluation audit pont — boucles (constats 0, 4, 5) — 2026-12-21

Audit : `docs/audit_fable_pont_modele_moteur_2026-11-16.md`. Base : `main` 0d8bdf03 (app installée, build 2217). Aucun build, aucune modif de code.
Méthode : `--headless --api --no-audio`, fichier-rampe 10 s (valeur = seconde source), export WAV 24 bits relu, comparé à la formule du modèle (`IN + (u mod L)`, u = temps local depuis le bord gauche).
Scripts : dossier de notes partagé `boucles_scripts/` (hors dépôt).
Depuis le 16/11 : pont boucle inchangé (`OBJEngineCore.mm:4987-5001` clip, `:3848-3866` groupe). Rotation 419833f2/93f8ca75 = coupe et suppression de tête d'un groupe seulement ; le rognage de tête garde le décalage par périodes, donc les cas sous zéro restent atteignables. La boucle « à la Ableton » est celle du transport, sans rapport.

| # | Constat | Toujours là | Reproduit | Gravité | Correctif proposé | Risque |
|---|---|---|---|---|---|---|
| 0 | Clip bouclé : joue sa tête au lieu d'IN selon le point de départ | **Oui**, identique | **Oui** (export). Clip à 2 s, IN 3 / OUT 5,5 : depuis 0 à 48k, lit 0,2 1,2 2,2… (tête linéaire) ; depuis 2,01 ou 3 s : 3,2 4,2 5,2 3,7 ✔. 44,1k : clip à 2 s juste, clip à 0 faux. **En plus** : un enfant bouclé de groupe est faux aussi si le rendu part **avant le groupe** (juste dès qu'il part dans le groupe) | **Haute** : un export complet ne sort pas ce que montre la timeline ; dépend du point de départ et de la fréquence. Lecture temps réel : lue, non mesurée (pas de carte) | **Patch moteur 0057** : une seule sémantique de repli (`IN + ((pos − IN) mod L)`, plus de tête linéaire sous boucle), puis pont : offset = IN + phase au lieu de `max(0, offset − IN)`. Variante sans patch, à mesurer d'abord : ne jamais poser d'offset nul sous boucle (`p + L`) pour forcer le repositionnement | Moyen. Touche tous les clips bouclés (les exports « depuis 0 » changent, et c'est le but). La variante sans patch repose sur un comportement non documenté du lecteur. Coût : ~1 j avec scénario rampe |
| 4 | Clip bouclé sous zéro : coupe de tête avalée par `jmax(0, offset − IN)` | **Oui**, et **plus large que l'audit** | **Oui** (export depuis 0,5 s, enfant à −1 s, tête coupée h = 1 s). IN 1,5 / L 0,7 : en retard de h mod L. **IN 0,5 < h** (pas de clamp) : faux aussi. IN 1,2 / L 2 : faux. Le pont lit `IN + ((h − IN) mod L)` au lieu de `IN + (h mod L)` : juste seulement si IN ≡ 0 mod L. Rendu depuis 0 : en plus, tête linéaire (constat 0) | Moyenne : son faux pour tout enfant bouclé tiré sous zéro dont IN ≠ 0 (rognage de groupe, puis groupe ramené à 0) | **Pont seul** : `offsetForRead = fmod(offsetSourceSecs − sourceOffset, L)` (phase de la tête coupée, en secondes fichier ; vaut 0 sans coupe, donc rien ne change hors sous-zéro). À faire **avec 0** : seul, il garde le défaut de tête linéaire | Faible. Une ligne, vitesse et courbe de vitesse déjà dans `offsetSourceSecs`. À vérifier : clip inversé (exclu de la boucle) |
| 5 | Groupe bouclé sous zéro : plage de boucle absolue négative | **Oui** | **Oui** (l'audit ne l'avait que soupçonné). Sous-groupe à −1 s (h = 1) : faux pour P < h (a 0,5 / P 0,6), pour IN ≥ h (a 1,5 / P 0,7 ; a 0 / P 0,8 = décalé de h). Juste seulement si h ≡ 0 mod P. **Le cas « vérifié correct » de l'audit (P > h) est faux aussi** sur la part du motif sous zéro : a 0,5 / P 2 lit 2,55…2,90 au lieu de 0,55…0,90 (matière **hors motif**, pas un silence) | Moyenne : son faux, cas étroit (sous-groupe bouclé tiré sous zéro) | **Pont** (`refreshContainerSpanForKey:`) : offset du container = `fmod(−s, P)` au lieu du clamp, et plage de boucle ramenée dans le repère ≥ 0 du container. La part du motif sous zéro n'a plus de matière (enfants coupés en tête un par un) : il faut soit garder les enfants entiers dans le container (start négatif local), soit un **patch moteur** (ContainerClip qui accepte un temps local négatif) | Moyen-haut : touche la phase de tous les groupes bouclés ; `scenario_group_loop_cut.py` et `scenario_trim_loop.py` à repasser. Coût : 1–2 j, plus si patch |

## Récap

- Les 3 constats sont toujours là et **reproduits** par export WAV ; 4 et 5 sont plus larges que dans l'audit.
- 0 est le plus grave (un export complet est faux) : patch moteur 0057 + pont.
- 4 : correctif pont d'une ligne, à faire avec 0.
- 5 : la phase se corrige dans le pont ; la matière sous zéro demande une décision (enfants entiers ou patch).
- Ordre proposé : 0 → 4 → 5, avec un seul scénario rampe pour les trois.

## Suite (2026-12-21) — 0 et 4 corrigés

- 0 : patch moteur `0057` (`7c63850c4ad`, branche moteur `objekat-loop-0057`, non publié) : le lecteur replie aussi une position jamais posée. Repli `IN + (pos mod L)` gardé (pas de changement de sémantique : moins risqué que la piste d'origine).
- 4 : pont `updatePosition:` : offset sous boucle = `max(0, so − IN)` + tête coupée (secondes fichier). Inchangé hors tête coupée sous zéro.
- Vérifié (build Release, headless) : `scenario_loop_phase.py` 23/23 (10 échecs sur l'ancienne app), `scenario_group_loop_cut` ALL PASS, `scenario_trim_loop` ALL PASS, `scenario_object_loop_tempo` ALL PASS, `scenario_speed_loop` OK hors boucle de transport (commande Debug), `scenario_families` 313 OK, `smoke.jsonl` 15/15.
- Non vérifié : lecture temps réel sur carte, à l'oreille. 5 non traité.

## Suite (2026-12-21) — 5 corrigé (option « patch moteur »)

- Moteur : patch `0058` (`ccb20147613`, même branche moteur, non publié) — temps local négatif dans un container : `Clip::setPositionAllowingNegativeTime`, `setOffset`/`setEnd` gardent un début négatif, plage de boucle d'un container sans plancher à 0.
- Pont : un descendant d'un groupe bouclé (borné) garde sa vraie position sous zéro, fenêtre et fondus entiers (`hasLoopingAncestorForKey:`) ; hors groupe bouclé, coupe de tête inchangée. Groupe bouclé ramené à 0 : offset = tête coupée + `max(0, début − IN)` (phase). Changement de régime (boucle armée/coupée, entrée/sortie de groupe, rechargement) : la géométrie sous zéro est rejouée depuis la dernière posée par le modèle.
- Vérifié (Release, headless) : `scenario_loop_phase.py` 35/35 (12 nouvelles : 5 couples IN/P × 2 départs, boucle off→on, save+reopen), `scenario_group_loop_cut` 39, `scenario_trim_loop` 89, `scenario_object_loop_tempo` 28 ALL PASS, `scenario_speed_loop` OK hors boucle de transport (commande Debug), `scenario_families` 313 OK, `smoke.jsonl` 15/15.
- Non vérifié : écoute temps réel ; MIDI, reverse et courbe de vitesse sous zéro DANS un groupe bouclé (chemin vrai temps sans test dédié) ; dissolution d'un groupe bouclé contenant de la matière sous zéro.
