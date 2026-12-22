# Prompt : audit de simplification d'Objekat

Mode d'emploi : une **session neuve par étape** (et par domaine à l'étape 1), ouverte sur `Objekat/objekat`. Coller à chaque fois le **socle commun**, puis le bloc de l'étape.

Ordre conseillé : étape 0, puis étape 1 sur un seul domaine pilote. Relire les notes obtenues, ajuster le prompt si besoin, puis lancer le reste.

---

## Socle commun (à coller à chaque étape)

Objekat est un DAW macOS orienté « objet sonore » : Swift/SwiftUI, moteur Tracktion patché, pont Objective-C++ `OBJEngineCore`. Environ 183 000 lignes maison dans `objekat/`. Je veux un code plus simple, plus cohérent et plus léger, **sans changer ce que fait l'app**.

### Principes, par ordre de priorité

En cas de conflit, le plus haut gagne.

1. **Fonctionnalités inchangées.** Son, gestes, raccourcis, formats de fichier, API de commande. Tout changement visible ou audible, même souhaitable, est une question à me poser, pas une décision à prendre.
2. **Simplicité.** À comportement égal, préférer nettement moins de code. Le but est moins de concepts et de chemins à comprendre, pas des lignes plus denses.
3. **Cohérence.** Mêmes gestes, mêmes méthodes, mêmes conventions partout. Réutiliser un bloc déjà testé, sauf si cela ajoute une couche de complexité alors qu'une méthode plus directe et sûre existe.
4. **Performance** (CPU, mémoire, chargement). Elle passe devant 2 et 3 seulement si une mesure montre un vrai point chaud. Sur le thread audio, ni allocation, ni verrou, ni travail non borné, dans tous les cas.

**Orientation :** la logique doit être centrée sur l'objet sonore et proche de l'UI, car le moteur sera probablement remplacé. Donc :
- signaler la logique « objet sonore » enfermée dans le pont ou le moteur, qui gagnerait à remonter dans le modèle Swift ;
- signaler les notions propres à Tracktion qui fuient dans le modèle ou l'UI ;
- ne pas proposer d'embellir l'intérieur du pont ou des patchs, sauf gain mesurable ou suppression franche.

### Règles

- **Lecture seule** : aucune modification du code, des patchs, du sous-module ou de git. Seuls fichiers créés : les notes dans `docs/audit_simplification/`. Le temporaire va dans le scratchpad.
- **Comprendre avant de proposer de supprimer.** Un code étrange corrige souvent un bug précis. Chercher sa raison dans les commentaires, `git log -S` / `git blame`, `CLAUDE.md`, la mémoire et les scénarios de `tools/`. Raison introuvable : l'écrire dans le constat.
- **Le code fait foi** sur la documentation et la mémoire, dont certaines notes sont périmées.
- **Ne pas ressortir le déjà traité** : lire `docs/audit_fable_*.md` et `docs/evaluation_audit_*.md`. Un constat déjà corrigé ou écarté ne revient qu'avec un élément nouveau.
- **Hors périmètre** : `tracktion_engine/`, `ARA_SDK/`, `lame-3.100/`, les autres worktrees, le style et le nommage.
- **Tests** : app sans fenêtre (`--headless --api --socket=…`). Un seul build à la fois. Une mesure qui exige une fenêtre au premier plan : me demander avant.
- Un résultat « rien à simplifier ici » est valable. Ne pas remplir pour remplir.

### Format d'un constat

- **Id et titre** (ex. `TIMELINE-03`)
- **Où** : `fichier:ligne`, tous les endroits concernés
- **Aujourd'hui** : ce que fait le code, et pourquoi il est ainsi
- **Proposition** : une à trois phrases, sans code
- **Gain** : lignes en moins (estimation), concepts ou chemins supprimés, perf (mesurée ou supposée)
- **Risque** : faible / moyen / fort, et ce qui pourrait casser
- **Filet** : test ou scénario existant de `tools/` qui le couvre, ou « aucun » et ce qu'il faudrait
- **Confiance** : vérifié (chemin complet lu ou reproduit) ou soupçonné, avec ce qui manque pour trancher
- **Question pour moi** : seulement si le comportement changerait

Classer par rapport gain/risque. **10 constats au plus par fichier de notes**, les plus solides. Finir par ce qui n'a pas été couvert.

---

## Étape 0 : référence et découpage

Prépare l'audit. Ne cherche pas encore de simplifications.

1. **Version** : noter le commit de départ. Tout l'audit porte sur lui. Signaler les branches non mergées qui touchent beaucoup de fichiers.
2. **Tests** : lancer les tests et scénarios de `tools/` qui tournent sans fenêtre. Lister verts, rouges déjà connus, intermittents, et non lancés avec la raison.
3. **Mesures**, en Release, médiane de plusieurs passes, avec les commandes exactes pour pouvoir les refaire :
   - temps de chargement d'un projet ;
   - durée des gestes courants (`tools/bench_audit_perf.py`) ;
   - CPU en lecture (`tools/cpu_threads.py`) ;
   - mémoire : après lancement, projet ouvert, après une série d'éditions et d'annulations, après fermeture du projet. Vérifier d'abord si un outil existant le fait ; sinon, mesurer avec `footprint`.
   - fluidité de l'affichage (`bench_navigation.py`, `bench_groups.py`…) : ces bancs demandent une fenêtre, donc me demander un créneau.
   
   Utiliser un projet synthétique reproductible. Pour un vrai projet, me demander lequel et travailler sur une copie.
4. **Découpage** : répartir tous les fichiers de `objekat/` en domaines fonctionnels d'environ 10 000 à 15 000 lignes, chaque fichier dans un seul domaine. Découper par fonction plutôt que par dossier : `EditViewModel/` (47 000 lignes) et `OBJEngineCore.mm` (14 700 lignes, par plages de lignes) sont à répartir. Pour chaque domaine : liste des fichiers, nombre de lignes, tests qui le couvrent.

**Rendu :** `docs/audit_simplification/0_reference.md` et `0_domaines.md`. Propose-moi le domaine pilote, puis arrête-toi.

---

## Étape 1 : un domaine à la fois

**Domaine : [À REMPLIR, voir `0_domaines.md`]**

Lis en entier chaque fichier du domaine. Tu peux suivre un appel hors du domaine pour comprendre, mais les constats portent sur le domaine. Pour chaque fichier, demande-toi :

- Que peut-on supprimer : code mort, option jamais utilisée, repli devenu inutile, état dupliqué ou dérivable ?
- Y a-t-il plusieurs chemins pour la même chose ? Lequel devrait rester ?
- Une abstraction coûte-t-elle plus qu'elle ne rapporte ? Un fichier ou une fonction fait-il plusieurs métiers ?
- Y a-t-il du travail redondant : recalcul, copie, invalidation trop large, mauvaise complexité ?

Ajoute en fin de notes une section **« Pour l'étape 2 »** (hors limite des 10) : une ligne par motif qui semble exister ailleurs, par convention suivie, et par fonction utilitaire locale.

**Rendu :** `docs/audit_simplification/1_<domaine>.md`.

---

## Étape 2 : synthèse entre domaines, à partir des notes

À lancer quand toutes les notes de l'étape 1 sont prêtes. Lis `0_domaines.md` et tous les `1_*.md`, en particulier les sections « Pour l'étape 2 ». N'ouvre pas `3_*.md`. Retourne au code pour vérifier chaque rapprochement.

Cherche :
- la même logique écrite plusieurs fois, et la version à garder ;
- la même interaction traitée différemment selon l'endroit (sélection, glisser, annulation, modificateurs, menus) ;
- les conventions divergentes (temps absolu ou relatif, offsets, objets infinis) ;
- les responsabilités mal placées entre UI, modèle et pont ;
- les constats de l'étape 1 qui se contredisent, ou qu'un seul changement réglerait ensemble.

Deux codes qui se ressemblent mais évolueront séparément doivent rester séparés : dis-le quand c'est le cas.

**Rendu :** `docs/audit_simplification/2_synthese.md`.

---

## Étape 3 : regard transversal, à l'aveugle

**N'ouvre pas** `1_*.md` ni `2_*.md` : ce regard doit rester indépendant. Seuls `0_reference.md` et `0_domaines.md` sont autorisés.

Pars des parcours complets, de l'action de l'utilisateur jusqu'au son ou à l'écran, et suis-les à travers toutes les couches :

1. ouvrir un projet jusqu'au premier son, puis le fermer ;
2. déplacer, rogner et couper un objet, puis annuler et rétablir ;
3. copier-coller, y compris un groupe et entre onglets ;
4. grouper, consolider, modifier le contenu consolidé ;
5. ajouter un plugin, régler un paramètre, l'automatiser ;
6. enregistrer, puis exporter.

Pour chacun : combien de couches et de copies d'état traverse-t-on ? Lesquelles sont inutiles ? Quel travail est fait deux fois, ou pour tout le projet alors qu'un seul objet a changé ? Mesure quand c'est possible. À quoi ressemblerait le chemin le plus direct ?

**Rendu :** `docs/audit_simplification/3_transversal.md`.

---

## Étape 4 : évaluation et plan

Lis toutes les notes. Pars du principe que chaque constat peut être faux.

1. **Vérifier.** Relire le code de chaque constat candidat et chercher activement ce qui l'invalide : appelant oublié, cas limite, bug passé que ce code corrige. Vérifier aussi que le code n'a pas changé depuis le commit de référence. Classer : retenu, écarté (avec la raison), à trancher par moi.
2. **Croiser.** Fusionner les doublons. Un constat trouvé à la fois par l'étape 3 et par les étapes 1 ou 2 gagne en crédit, mais se vérifie quand même.
3. **Planifier** en petits lots indépendants, chacun annulable par un simple `git revert`. Commencer par les suppressions sûres, puis les unifications, puis les changements de structure. Ne pas mélanger simplification et optimisation dans un même lot.

Pour chaque lot :
- constats traités, fichiers touchés, dépendances avec d'autres lots ;
- gain attendu et risque ;
- **avant** : les tests qui figent le comportement actuel, à écrire et à faire passer sur l'ancien code si le filet manque ;
- **après** : les tests et scénarios à relancer, et les mesures à comparer à `0_reference.md` ;
- ce que je dois vérifier moi-même à l'œil ou à l'oreille ;
- **critère d'abandon** : un test vert devenu rouge, une mesure dégradée au-delà du bruit constaté à l'étape 0, ou une simplification qui n'enlève finalement rien.

Prévoir un passage complet des tests et des mesures à intervalles réguliers, pas seulement à la fin.

**Rendu :** `docs/audit_simplification/4_plan.md`, avec en tête un tableau des lots (gain, risque, ordre), puis la liste des questions à trancher. **N'implémente rien : attends ma validation, lot par lot.**
