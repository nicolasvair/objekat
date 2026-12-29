# Consigne : stress test de la latence complexe

Essayer de faire tomber la « Latence complexe » (E-AUD-07), sur carte SIMULÉE seulement, corriger les vrais défauts, rendre un bilan.
Copie de travail : `objekat-stress-latence`, branche `test/stress-latence`, créée depuis `feat/groupes-entrees` (latence complexe + groupes d'entrées, format 59, rien de fusionné ni de poussé). L'utilisateur essaiera ensuite sur sa vraie carte : trouver avant lui ce qui casse.

## À lire d'abord

`CLAUDE.md` ; la latence et les sorties dans `docs/spec/interface/audio.md`, `docs/spec/modele/audio.md`, `docs/spec/moteur/` ; `docs/essais_delicats.md` §14 et §15 ; la latence complexe dans `OBJEKAT - claude project/docs/architecture_decisions.md` ; `tools/moteur-rust-proto/README.md` et `stress/README.md`.

## Outils à réutiliser et étendre

`tools/moteur-rust-proto/` : `check_latences.py`, `check_session.py` (`OP_EXTRA="--complex=1"` : mêmes preuves, option allumée), `sanitize.sh`, `stress/` (`fuzz.py`, `sizes.py`, `monkey.py`, `abuse.py`, `tsan.py` dont `--rt`), `invariants/invariants.py`.
`tools/` : `scenario_complex_latency.py`, `scenario_take_alignment.py`, `scenario_input_groups.py`.
Vérifier que le hasard de `fuzz.py`, `monkey.py`, `tsan.py` et `invariants.py` allume vraiment l'option ; sinon, l'ajouter.

## À éprouver, option allumée

- Tailles de bloc extrêmes et mélangées (carte 32/64, Main à 1024 ou plus, autres latences aux entrées et aux stems), fréquences différentes.
- En lecture et en rafale : latence du Main, des entrées, d'un stem, l'option elle-même, sorties par paire, taille de la carte.
- Écoute d'une entrée, d'un groupe d'entrées, d'une zone, allumée et coupée sans arrêt, pendant lecture, boucles courtes, sauts.
- Plugins à latence ajoutés, retirés, bypassés sur l'entrée, le groupe, le stem, le Main ; envois, sidechains et aux entre trajets de latences différentes ; plugins isolés qui meurent.
- Enregistrement avec tout cela : prises à l'échantillon près, rien de perdu, refus attendus.
- Sorties absentes ou qui disparaissent (repli sur 1-2), onglets et projets changés en lecture, annulation en rafale.
- Durée et charge : dépassements de budget, mémoire, allocations, verrous et disque sur le fil audio, courses entre fils.

À chaque fois : ni NaN ni clic, stems calés entre eux, retard annoncé égal au retard mesuré, même son exporté et mêmes places de prises, option allumée ou éteinte.

## Pour chaque défaut

Une reproduction courte, la cause, la correction, un essai qui le garde. Un choix que la spec ne tranche pas : le noter pour l'utilisateur, ne pas décider. Spec à jour si une règle change.

## Contraintes

- Commits locaux en français. Aucun push, aucune fusion, jamais `git push --mirror` ni `git stash` nu. Ne pas toucher à `main` ni aux autres copies.
- `--headless --no-recent --virtual-audio`, et `OBJ_SKIP_REAL_CARD=1` pour les scénarios. Aucune fenêtre, aucune réponse aux demandes de macOS, l'app installée reste intacte.
- Copier `~/Library/objekat/Settings.xml` AVANT (vérifier que la copie existe), comparer à la fin : seuls des `infoUpdateTime` de plugins peuvent bouger.
- Initialiser d'abord les sous-modules `JUCE` et `ARA_SDK`. Un seul build à la fois sur la machine, `-derivedDataPath` dans le dossier temporaire.
- N'arrêter que ses propres programmes. Pas de sous-agents. En parallèle ce qui est indépendant, mais les mesures de temps réel seules.
- Dossier `--work` : celui que crée `reference.py build`, ou une COPIE d'un dossier déjà construit (`find /private/tmp/claude-501 -maxdepth 7 -type d -path '*projects/latence'`).
- Aucun vrai nom de projet ni donnée personnelle : le dépôt est public.
- Rouges connus : 4 « cold stall » de `scenario_record.py` ; `scenario_video_hydra.py` veut l'extension Hydra. `listen` et `latency` de `check_session.py` veulent un projet avec un groupe (`listen:groupes+groupe+main`).

## Terminé quand

Chaque famille essayée, avec son nombre de tours ; chaque défaut corrigé a son essai ; repassent `check_latences.py`, `check_session.py` (option allumée et éteinte), `scenario_complex_latency.py`, `scenario_take_alignment.py`, `scenario_input_groups.py`, `scenario_input_monitor.py` ; tout est commité. Bilan très court : corrigé, ce qui résiste, pas essayé, à trancher.
