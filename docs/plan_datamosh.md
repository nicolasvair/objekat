# Plan — effet image « Datamosh »

Branche `feat/video-datamosh`, worktree `objekat-datamosh`, depuis main `0d8bdf03`.

## Réglages (validés le 2026-12-21)

| Clé | Nom | Défaut | Rôle |
|---|---|---|---|
| `amount` | Mosh | 0.70 | 0 = image entrante, mémoire remise à neuf ; 1 = aucun bloc renouvelé |
| `motion` | Mouvement | 0.50 | 0 = figé, 0.5 = ×1, 1 = ×4 |
| `trail` | Traînée | 0.20 | part du mouvement précédent gardée à chaque pas |
| `blocks` | Blocs | 0.30 | 4 → 64 px |
| `noise` | Bruit | 0.15 | déplacement aléatoire + rayures |

Menu « Retour à l'image propre » (`VideoEffect.moshReset`) : jamais, coupe, temps, mesure, 4 mesures.
Coupe = changement d'objet image dans le groupe ; les plans à l'intérieur d'un même fichier ne sont pas détectés.

## Comportement

- Mémoire tenue par effet, pas par image : sur un groupe, elle passe d'une vidéo à la suivante.
- Fondu enchaîné : l'image entrante fournit le mouvement, les deux couches montrent la même image abîmée.
- Pas de temps fixe de 30/s, calé sur le temps du projet : même résultat à 60 Hz, à 30 i/s, en aperçu et à l'export.
- Export : repart du dernier retour à l'image propre, ou du début de l'objet porteur, même avant la plage exportée.
- À l'arrêt : même recalcul en arrière-plan, plafonné à 4 s ; image propre en attendant.
- Saut ou retour de boucle pendant la lecture : repart de l'image propre.
- Bruit déterministe : même instant = même image.

## Code

1. Modèle — `Shared/VideoTimeMap.swift` : kind `datamosh`, 5 paramètres, `moshReset` ; tempo et mesure dans
   `VideoObjectIndex` ; le résolveur donne à chaque couche l'instant du dernier retour. `SessionSchema.swift` : format 55.
2. Moteur — nouveau `Video/VideoDatamosh.swift` : textures de mémoire (image, vecteurs) + 3 passes Metal :
   recherche de mouvement par blocs sur image réduite, vecteurs (traînée, bruit), déplacement + renouvellement.
   Shader en texte compilé au premier usage : pas de fichier `.metal` ni d'outil Metal requis pour le build.
   Formules inspirées de KinoDatamosh (notice MIT conservée dans `NOTICE`).
3. Branchement — `VideoEffectsRender.processor` reçoit le magasin de mémoires de l'appelant : un pour l'aperçu
   (`VideoPlayerEngine`), un par export, un par image fixe.
4. Recalcul — lecture vers l'avant avec `VideoExportRenderer.SourceReader`, partagée par l'export,
   `video.render_frame` et l'aperçu arrêté.
5. Interface — sélecteur d'effets, 5 curseurs, menu dans la fenêtre d'éditeur ; fr / en / es ; `moshReset` dans
   `video.effect.add|set|list`.

Un commit par étape.

## Tests (tous en `--headless`)

- Mosh 0 : pixels identiques à l'image sans effet.
- Vidéo de synthèse, carré qui glisse : vecteurs mesurés = déplacement réel à ±1 px.
- Mouvement 0 et Mosh 1 : image figée. Traînée haute : le déplacement continue après l'arrêt du carré.
- Groupe A puis B, « jamais » : couleurs de A après la coupe ; « coupe » : B propre.
- Temps / mesure : image propre exactement à l'instant du retour, à 120 et 97 bpm.
- Automation de Mosh 0 → 1 → 0. Effet dans un bloc parallèle. Deux datamosh à la suite.
- Même image à 1 niveau près entre deux rendus, et entre export complet et export partiel (avant compression).
- Enregistrer / rouvrir / annuler ; un projet en format 54 s'ouvre.
- Temps GPU par image en 720p et 1080p.
- Suites existantes : effects, grading, vignette, fade_mute, group_sync, edit, import, export.
- Non testable sans fenêtre : aperçu en lecture, fluidité, curseurs. Intel : pas mesuré sur cette machine.

## État (2026-12-21)

Codé. `scenario_video_datamosh.py` 33/33, `test_video_datamosh_live.swift` (aperçu sans fenêtre) tout vert.
Coût mesuré sur cette machine, image composée et relue : 1080p 7 → 12 ms, 720p 3 → 7 à 11 ms.
Pas vu : fenêtre de réglages, lecture à l'écran, Intel.
