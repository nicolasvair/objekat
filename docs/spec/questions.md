# Écarts et questions

## Écarts : décidés, pas encore dans le code

| N° | Règle | Ce que fait le code |
|---|---|---|
| E-MIX-01 | M-MIX-34 | Supprimer le dernier objet ou stem en solo laisse un solo vide : tout devient muet. |
| E-MIX-02 | M-MIX-04 | Un stem renuméroté ne renomme pas son bac FX link. |
| E-MIX-03 | S-MIX-27 | Corrigé dans `main` (patch 0062 et étages de gain en branche parallèle), jamais écouté. |
| E-MIX-04 | S-MIX-30 | La fin d'un groupe est coupée de la latence de ses plugins. Corrigé sur `fix/fin-groupe-envoi-courbe`, pas mergé. |
| E-MIX-05 | M-MIX-11, S-MIX-04 | Un gain de stem et de Main existe encore : enregistré, sonore, réglable par l'API (`stem.set_gain`). À retirer ; un projet qui en a un devra garder son niveau, par un étage de gain. |
| E-MIX-06 | I-MIX-39 | La fenêtre d'un instrument n'a pas de barre sidechain. |
| E-MIX-07 | M-MIX-19, M-MIX-20 | Les boucles sont jugées entre groupes entiers : deux groupes qui s'envoient l'un à l'autre, ou un aux qui envoie vers un aux contenu dans un groupe de son niveau, sont refusés même sans vraie boucle. |
| E-MIX-08 | M-MIX-25 | Consolider avec un envoi pris avant le volume est refusé, sans question. |
| E-MIX-09 | S-MIX-26 | La clé prise sur l'enfant d'un groupe muet passe encore. |
| E-MIX-10 | I-MIX-05 | Dix couleurs, pas de « + ». Retirer l'émeraude, la plus proche des autres (cyan, vert) ; un stem qui la porte la garde comme couleur libre (`ObjekatPalette.stemsHex`). |
| E-MIX-11 | I-MIX-11 | Les VU des plugins et des entrées ont d'autres seuils : vert jusqu'à -18, jaune jusqu'à -6, orange jusqu'à 0, rouge au-delà (`VUScale`). |
| E-MIX-12 | I-MIX-15 | N+⏎ sur un enfant de groupe et 1+M sur le Main ne font rien et ne disent rien (`assignStem`, `TimelineKeyHandler`). |
| E-MIX-13 | I-MIX-15 | S+N reste après avoir relâché S, comme N+S. |
| E-MIX-14 | M-MIX-10 | La forme d'onde suit la valeur fixe du volume et du gain, pas leur courbe (`GainStageDisplay`). |
| E-MIX-15 | M-MIX-21 | Une boucle fermée par un déplacement fait taire un des liens, selon l'ordre du projet, sans rien dire (`BridgeScope.accepted`). |
| E-MIX-16 | M-MIX-22 | Un envoi devenu impossible se tait sans message, et revient seul (`sendRouteStatus`). |
| E-MIX-17 | M-MIX-26 | Consolider un groupe perd sans rien dire les envois de ses enfants vers l'extérieur (`SendBakePolicy.concerned`). |
| E-MIX-18 | I-MIX-31, M-MIX-14, S-MIX-12, S-MIX-13 | Un envoi pris avant le volume ne suit ni volume ni pan ; pas de bouton. « Avant volume » est un point de prise à part, à retirer. |
| E-MIX-19 | S-MIX-16 | Volume, pan, fenêtre et fondus d'un groupe n'agissent pas sur les envois de ses enfants. |
| E-MIX-20 | S-MIX-08 | Rouvrir après un mute ou un solo prend 50 ms (`OBJGainPlugin`), et les envois se coupent et rouvrent en 50 ms (`OBJBridgeSendPlugin`). |
| E-MIX-21 | S-MIX-25 | Une source exclue par un solo ne pilote plus la sidechain. |
| E-CRB-01 | I-CRB-01 | La ligne de vitesse s'appelle « vitesse » dans toutes les langues (`ParamRef.shortLabel`). |
| E-CRB-02 | I-CRB-16 | Un crossfade impossible ou à sa limite ne dit pas pourquoi : l'aperçu s'arrête ou n'apparaît pas. Raisons déjà connues du code (`SeamRefusal`) : plus de matière cachée, objet en boucle, son contre image, zone trop large. |
| E-PRJ-01 | M-PRJ-08 | Les formats jusqu'à 24 sont encore convertis à l'ouverture. |
| E-VID-01 | S-VID-05 | L'export compose bien toutes les images ; la fenêtre d'export dit encore « image de la première vidéo ». |
| E-VID-02 | I-VID-08 | Aucun choix : taille et cadence de la première image du projet, même hors de la plage (`videoExportFrame`). |
| E-VID-03 | M-VID-08, I-VID-09 | Le groupe devient un simple son, sans prévenir ; l'image ne revient qu'en rouvrant le consolidé (`consolidate(groupID:)`). Rien n'écrit encore de ProRes. |
| E-VID-04 | M-VID-03 | FLAC et ALAC passent toujours en 16 bits, un PCM 32 bits entier en 24. Un flux qui ne commence pas à zéro est converti au lieu d'être gardé et décalé (`VideoAudioRule`). |
| E-VID-05 | S-VID-03 | Deux images au plus, les plus hautes ; les autres sont ignorées (`VideoResolver.maxLayers`). |
| E-VID-06 | I-VID-10 | Le synoptique d'une image ne montre que ses effets (`VideoSynopticView`) ; vitesse, inversion et boucle existent dans le modèle et le rendu. |
| E-VID-07 | M-VID-09, I-VID-11 | L'effet Transformation et ses poignées n'existent pas ; une image est toujours ajustée au cadre et centrée (`VideoComposer.fitted`). |
| E-VID-08 | M-EXP-01, I-VID-12 | MP4 en H.264 seulement, à débit fixe selon la taille et la cadence (`VideoExportRenderer`). Ni H.265, ni ProRes, ni choix de qualité ; la taille estimée est vide pour une vidéo (`ExportPanelView`). |
| E-VID-09 | M-EXP-05 | La file refuse une vidéo (`export.queue.error.video`) ; son image est lue dans le projet ouvert (`videoExportFrame`). |
| E-PLG-01 | M-PLG-12 | Ouvrir le projet retire le plugin, après un message ; enregistrer ensuite le perd, avec ses courbes, ses liens et sa sidechain. |
| E-PLG-02 | I-PLG-08 | Seul le nom d'une carte se glisse et se double-clique : les marges et la ligne du VU n'y répondent pas (`SynopticCardViews`). |
| E-PLG-03 | I-PLG-09 | Un dépôt de plugin refusé se voit au curseur seulement ; la raison n'est donnée qu'à l'API (`EditViewModel+PluginDrop`). |
| E-PLG-04 | I-PLG-13 | Pas d'interrupteur dans la fenêtre du plugin. |
| E-LIE-01 | I-LIE-04 | Le clic droit sur l'en-tête propose Détacher / Rattacher : à retirer (`SynopticFXBlockViews.menuItems`). |
| E-LIE-02 | M-LIE-10 | Melodyne est accepté sur un clip qui a une courbe de vitesse (`ARAEligibility.refusal` ne lit que la vitesse fixe), et l'API accepte une courbe sur un clip Melodyne. |
| E-LIE-03 | I-LIE-09 | Boucler un groupe qui contient un clip Melodyne, ou changer la vitesse ou le sens d'une sélection qui en contient un, ne fait rien sans le dire (`SynopticBoundView`, `ObjectInspectorView`). |
| E-LIE-04 | M-LIE-04, I-LIE-10 | Les quatre gestes lient toujours, sans question ni réglage (`copiedPlugins(of:)`). |
| E-LIE-05 | M-LIE-08 | La largeur suit ce qui entre : sur un son mono, un plugin externe s'insère en mono (`decideWidthAtInsertion`). |
| E-PRJ-02 | M-PRJ-09 | Il s'ouvre sans rien dire, et l'enregistrer peut perdre ce que l'application ne connaît pas. |
| E-PRJ-04 | M-PRJ-13 | Un objet Melodyne ou un consolidé reste muet jusqu'à la réouverture du projet ; les vidéos ne sont pas gérées (`EditViewModel+VolumeEject`). |
| E-PRJ-06 | M-PRJ-17, M-PRJ-20 | Changer d'onglet est aussi refusé pendant un rendu de consolidé, l'édition d'un consolidé et un import vidéo (`tabSwitchBlocker`). |
| E-PRJ-07 | M-PRJ-18 | L'envoi est retiré sans rien dire. |
| E-PRJ-08 | I-PRJ-03 | Un projet qui s'ouvre dans un nouvel onglet ne peut pas être annulé. |
| E-EDI-01 | M-EDI-10 | Le seuil est de 50 ms (`EditViewModel+Overlaps`, `minDur`) ; le crossfade reprend le même. |
| E-EDI-02 | M-EDI-18 | La boucle suit à l'insertion, pas à la suppression. |
| E-EDI-03 | M-EDI-26 | À la main, un geste qui ne change rien vide « refaire » (`pushUndo`) ; l'API le remet déjà. |
| E-EDI-04 | M-EDI-30 | Un réglage dans un plugin externe ne crée pas de pas : ⌘Z l'annule avec le geste d'avant. Limite : certains changements ne sont pas annoncés à Objekat. |
| E-EDI-05 | I-EDI-09 | Sans zone, ⌥⌘D fait la même chose que ⌘D et recouvre la suite. |
| E-EDI-06 | I-EDI-12 | Dans un consolidé ouvert, ⌘Z abandonne toute l'édition et le referme (`performUndoShortcut`), comme Échap. Travail délicat. |
| E-EDI-07 | S-EDI-08 | Couper pendant la lecture laisse un bloc audio de silence sur l'objet coupé (commentaire de `cutAsked`, jamais mesuré ici). Travail délicat dans le moteur. |
| E-GRP-01 | M-GRP-26 | Elle est remplacée par du silence. |
| E-GRP-02 | M-GRP-25 | Il le fait sans prévenir. |
| E-GRP-03 | I-GRP-01 | Le groupe se pose par-dessus l'objet resté entre les autres (`createGroup`, `makeSubgroup`). |
| E-GRP-04 | I-GRP-01 | Un objet d'un groupe et un objet hors groupe : le premier est ignoré sans le dire. Deux objets de deux groupes : rien ne se passe (`createGroupFromSelection`). |
| E-GRP-05 | I-GRP-03 | La partie cachée des enfants redevient audible et peut se superposer à un voisin (`disbandGroup`). |
| E-GRP-06 | M-GRP-10 | La boucle exclut l'inversion et la courbe de vitesse (`canLoop`, `canAutomateSpeed`). Inverser un clip en boucle l'éteint sans le dire et garde la longueur, donc une partie peut être silencieuse. Pas prioritaire. |
| E-GRP-07 | M-GRP-08 | Couper un groupe en boucle, ou en retirer la tête, réordonne le contenu du morceau de droite depuis son bord (`loopedGroupRightHalf`, `LoopRetrim.rotation`). Remplace la décision du 15 décembre 2026. |
| E-GRP-08 | I-GRP-07 | « Infini » est aussi au clic droit (`menu.context.infinite`). |
| E-GRP-09 | I-GRP-08, M-GRP-14 | Posé sur la ligne d'un autre infini, il échange sa place avec lui ; un objet posé sur sa ligne y reste et c'est l'infini qui descend (`infiniteBlockLanding`, `giveInfiniteBusesOwnRow`). |
| E-GRP-10 | I-GRP-11 | Échap jette toutes les modifications sans demander (`cancelConsolidateEdit`). |
| E-GRP-11 | M-GRP-27 | Le fondu garde sa durée en secondes ; il n'est raccourci que s'il ne tient plus (`applySpeed`). |
| E-GRP-12 | M-GRP-28 | La longueur perdue contre l'objet suivant ne revient qu'avec ⌘Z ou en tirant le bord (`applySpeed`). |
| E-TIM-01 | I-TIM-05 | Quatre refus muets : poser un infini sur une ligne refusée ; C+⏎ quand le curseur ne traverse aucun objet visé (`splitAtCaret`) ; déposer un plugin là où il ne va pas, sauf sur un envoi ; étirer un fondu entre un son et une image. Vérifié pour la timeline et le dépôt de plugins, pas pour toute l'app. |
| E-TIM-02 | I-TIM-26 | Bords, marqueurs et point d'insertion attirent à 8 px et passent tous avant la grille (`ObjectMoveSnap`) ; les bords des enfants d'un groupe ouvert n'attirent pas (`snapTargets`). |
| E-TIM-03 | I-TIM-29 | Sur un groupe, un clip audio ou un aux, le double-clic n'agit que sur la moitié basse (`handleLaneClick`). |
| E-TIM-04 | I-TIM-38 | Si le curseur est hors de l'écran, le zoom en largeur se centre sur le milieu de l'écran (`openHorizontalZoomSession`). |
| E-TIM-05 | I-TIM-48 | ⇧ ou ⌘ avec une flèche peut aller aux notes sélectionnées ou à l'outil Volume ou Pan au lieu de la case (`KeyboardClaim.owns`). |
| E-MID-01 | I-MID-02 | La vélocité ne se règle que par ⌘ + glisser sur la note ; la bande du bas (`MidiExpressionBand`) ne montre que les expressions. |
| E-MID-02 | M-MID-02 | En grille de secondes, changer le tempo étire les notes et la durée des clips MIDI (`rescaleMidiClipDurations`). |
| E-MID-03 | I-MID-15 | Refus muets : ⌘⇧R sans zone armée ou projet non enregistré (`toggleRecording`), clic sur le [ o ] d'une entrée absente (`recordIconHit`), entrée posée où elle ne va pas (orange, sans raison). Aucun message trouvé si le disque se remplit. |
| E-MID-04 | M-MID-11 | La chaîne est aussi copiée sur un groupe existant entièrement vide (`RecordDropInheritance.copiesChain`). |
| E-MID-06 | S-MID-04 | La correction ne regarde pas par où l'on s'écoute. À étudier : écoute par l'entrée, écoute par le groupe (latence de ses plugins et du reste du projet), en audio et en MIDI. |
| E-MID-07 | I-MID-07, 08, 16, 17, M-MID-10, 22 à 24, S-MID-06 | Pas de groupe d'entrées ; les paires ont leur section en haut et laissent leurs deux entrées dans la liste ; 1-2 et 2-3 peuvent exister ensemble (`InputPairing.visibleInputs`). |
| E-AUD-01 | I-AUD-04 | Clavier seulement : ni glisser ni molette sur le tempo (`TransportView`). |
| E-AUD-02 | I-AUD-08, S-AUD-06 | Fréquence changée et entrée refusée se lisent dans le menu, mais rien ne le signale sur le bouton (`AudioSettingsMenu`). La surcharge n'est dite nulle part. |
| E-AUD-03 | M-AUD-02 | La taille de bloc posée par l'API est retrouvée au lancement suivant (`audio.set_buffer_size`, `Settings.xml`). |
| E-AUD-04 | M-AUD-05 | ⌘Z remet le tempo et les objets, pas la boucle (`tempo`, `isRestoringTransport`). |
| E-AUD-05 | M-AUD-07 | Changer la sortie, la fréquence ou la taille de bloc arrête la prise, qui est gardée ; seule l'entrée est refusée (`setOutputDevice`, `setSampleRate`, `setBufferSize`). |
| E-AUD-06 | M-AUD-08, M-AUD-09, I-AUD-09 | Rien n'est verrouillable : tous les choix sont ceux de la machine. |
| E-AUD-07 | I-AUD-10 à 13, M-AUD-10, 11, S-AUD-07, 08 | Aucun réglage. Le moteur Rust sépare déjà les deux, avec une session fixe à 512 ou plus (`player.h`, `sessionBlock`) ; Tracktion n'a qu'une taille. L'essai `feat/low-latency-monitoring` (Tracktion, sans effets ni MIDI) n'est pas sur GitHub. |
| E-EXP-01 | S-EXP-03 | En direct, la qualité est un cran en dessous. |
| E-EXP-02 | S-EXP-04 | Le solo en cours s'entend dans le fichier. |
| E-EXP-03 | I-EXP-10 | Un son déjà introuvable au lancement est remplacé par du silence, sans rien dire. Seule la file refuse un fichier disparu après l'ajout (`checkExportSources`). |
| E-EXP-04 | I-EXP-11 | « Fermer » marche pendant un export direct, et le projet redevient alors modifiable : aucun verrou général trouvé (`ExportPanelView`, `exportBlocksBridgeSync`). |
| E-EXP-05 | M-EXP-13 | Le second fichier est renommé « (2) », dans la file comme entre régions (`ExportQueue`, `RegionExportNaming`). |
| E-EXP-06 | M-EXP-14 | L'export s'arrête net à la fin du dernier objet, et la fenêtre enregistrée d'un bus infini compte (`projectContentEnd`). |
| E-EXP-07 | M-EXP-09 | L'API accepte une région sur un objet (`object.*_marker`, `duration`) ; une coupe la divise alors en deux (`splitInTime`). |
| E-SYS-01 | I-SYS-42 | À retirer du clic droit d'un objet : « Infini » (E-GRP-08), « Créer un FX link », « Chercher dans le dossier » et « Volume non connecté », ces deux derniers restant dans la liste des sons (`objectMenuEntries`, `addRelinkItems`). |
| E-SYS-02 | I-SYS-24 | « Consolider N objets séparément » et « en N exemplaires liés » disparaissent quand ils sont impossibles, par exemple dans un projet non enregistré (`consolidateEachEntry`, `consolidateLinkedEntry`). |
| E-SYS-03 | I-SYS-27 | La recherche de plugins ne montre ni nom ni nombre (`isScanning`). La préparation d'un export ne s'annule pas. |
| E-SYS-04 | I-SYS-30 | Les fenêtres des scripts reviennent toujours à leur place de départ (`ExtensionPanelWindows`, `ExtensionCanvasWindows`). |
| E-APP-01 | M-APP-06 | Un pan hors limites est ramené sans que la réponse le signale. Les autres valeurs restent à vérifier. |
| E-APP-02 | M-APP-10 | Fenêtre ouverte, la question peut s'afficher et bloquer le script. Sans fenêtre, la réponse est « oui, continuer » : un projet modifié n'est pas enregistré. |
| E-APP-03 | M-APP-05 | L'API est éteinte par défaut, avec une case dans les réglages. E-APP-04 est à corriger avant ; mesurer aussi le coût au repos. |
| E-APP-04 | M-APP-13 | Un second Objekat prend l'adresse du premier, et fermer l'un peut supprimer celle de l'autre. Aucune liste des Objekat ouverts. |
| E-CTL-01 | M-CTL-01 | ⌘Z ne touche pas aux liens, sauf à ce qu'une coupe leur a fait. |
| E-CTL-02 | M-CTL-02 | Le solo ne peut pas être relié à un contrôleur. |
| E-CTL-03 | M-CTL-14 | Tout export, même en arrière-plan, bloque les contrôleurs dans tous les onglets (`isRenderingForControllers`). |
| E-CTL-04 | M-CTL-15 | Une extension peut ajouter une entrée de menu ou ouvrir une fenêtre le temps d'un travail ; ni outil, ni panneau permanent. |
| E-CTL-05 | M-CTL-16 | Rien dans un projet ne dépend encore d'une extension : à prévoir avec E-CTL-04. |
| E-CTL-06 | I-CTL-04 | La reprise est affichée même sans le mode Expert (`MidiMappingView`). |
| E-CTL-07 | I-CTL-07 | Deux textes de la fenêtre des scripts tutoient (`customScripts.empty`, `customScripts.status.crashed`). |

Détail, avec les endroits du code : [ecarts_design.md](ecarts_design.md).

## Questions : à trancher

- **Q-AUD-03** (M-AUD-11) Un stem détaché ne s'entend nulle part : le son sort toujours par la paire 1-2 (I-AUD-06, S-MIX-05). Sa latence à lui ne sert donc que s'il a sa propre sortie sur la carte. Lui en donner une ?
- **Q-MID-02** (M-MID-24) Couper, déplacer, rogner ou changer de prise sur un micro d'un groupe vaut-il pour tous les autres, avec un bouton pour suspendre le lien ?

## Mis de côté

Voulu, à étudier avant de décider :

- Effets audio ajoutés par une extension. Un programme à part est trop lent pour le son ; pistes : un petit langage audio exécuté par Objekat, ou un assemblage des plugins internes.
- Effets image ajoutés par une extension. Piste : un programme graphique (shader) fourni par l'extension.
- Images dans les stems : un stem pourrait recevoir des images en plus du son, pour exporter la vidéo par couches (change M-MIX-07). Pas prioritaire.
- Changer la durée d'un son sans changer sa hauteur (S-EDI-05). Le moteur actuel n'a aucune bibliothèque pour cela ; il en faudrait une compatible AGPLv3.
- Taille et cadence de l'image réglées par projet, comme pour l'audio, avec un choix « auto » selon les fichiers utilisés (I-VID-08).
- Une touche qui pose un marqueur au curseur, ou à la tête de lecture pendant l'écoute (I-EXP-08). Touche à choisir.

## Vérifications à faire

- M-APP-07 : un test qui passe en revue les commandes gérant elles-mêmes l'annulation (environ 150) et cherche les crans vides.
- M-APP-09 : quels réglages de la machine une commande de l'API peut changer, un par un.
- I-APP-02 : comparer un par un les raccourcis réels avec ceux affichés dans le menu Aide et l'aide des touches.
- M-CTL-10 : deux appareils MIDI du même nom, débranchés puis rebranchés.
- I-CTL-05 : une touche du clavier reliée à deux cibles (testé avec un bouton MIDI, pas avec une touche).
- S-EDI-04 et S-EDI-06 : relire tout le chemin d'un clip sans fichier et d'un clip inversé.
- S-EDI-09 : une édition pendant la lecture n'ajoute rien aux objets non concernés.
- S-EDI-10 : mesurer le processeur en Release avec 100 puis 1 000 objets, et autant de sons à la fois.
- I-TIM-05 : relire les refus du reste de l'app (piano-roll, courbes, vidéo, entrées).
- I-TIM-19, 33 à 37 : à regarder à l'écran (curseurs, formes d'onde, pastilles, nom, fichier introuvable).
- I-EDI-12 : consolider une zone au milieu d'un clip se défait en 2 ⌘Z ; `scenario_zone_menu.py` en attend 3 et échoue. Dire si c'est le test ou l'app qui a raison.
- M-MID-07 et M-MID-11 : les tests Swift `group_instrument_rule` et `record_drop_inheritance` ne compilent plus (fichiers manquants dans leur ligne `swiftc`).
- S-MID-04 : mesurer le calage d'une prise sur une vraie carte, dans les deux cas d'écoute (E-MID-06).
- M-MID-21 : débrancher une vraie carte pendant une prise ; et si l'app plante, dire si le fichier de la prise est lisible.
- M-MIX-10, 14, 26 : les tests Swift `send_chain`, `send_position`, `send_bake_policy`, `channel_picks`, `chain_audibility` et `gain_stage_display` ne compilent plus (fichiers manquants dans leur ligne `swiftc`).
- S-CRB-02 : démarrer la lecture au milieu d'une courbe donne tout de suite la bonne valeur. Aucun test trouvé.
- M-PLG-04 : superposer plusieurs instruments sur un clip MIDI, à essayer et à écouter.
- S-PLG-08 : écouter ce qui se passe quand un réglage change la latence d'un plugin pendant la lecture.
- I-PLG-18 : la barre d'espace avec de vrais plugins ouverts.
- Plugins isolés : provoquer des plantages non identifiés avant de décider (voir la fin de `moteur/plugins.md`).
- `scenario_fx_tool.py` et `scenario_plugin_expert.py` échouent sur des commandes ou des champs qui n'existent plus ; le second cherche aussi le plugin d'un objet dupliqué hors du FX link où il est désormais ; `test_gain_reduction_reading.swift` teste un fichier supprimé.
- Les tests Swift `fx_strip_layout`, `plugin_id_uniqueness`, `legacy_gain_migration` et `input_chains_codable` ne compilent plus.
- I-LIE-07, M-LIE-09, S-LIE-03, S-LIE-04 : essayer les choix de canal sur un câble et écouter la somme.
- I-LIE-03 : regarder à l'écran le repère des objets qui partagent un bac.
- S-LIE-05 : écouter un clip Melodyne, en lecture puis exporté.
- `scenario_mono_remove.py` (partie F) et `scenario_insertion_width.py` suivent l'ancienne règle de largeur : à revoir en codant E-LIE-05.
- Les tests Swift `fxlink_divergence` et `manual_link_migration` ne compilent plus.
- M-AUD-04 : débrancher une vraie carte de sortie pendant la lecture ; le son doit continuer sur une autre carte.
- S-AUD-06 : mesurer les verrous courts du moteur (`contextLock`, échange du graphe) pendant une lecture chargée.
- S-EXP-01, 02, 05, 06 : relancer `scenario_render_latency_start.py` et `scenario_loudness.py` ; vérifier l'écrêtage à 0 dBFS sur un fichier relu.
- E-EXP-04 : essayer de modifier un objet après avoir fermé la fenêtre pendant un export direct.
- S-VID-01, S-VID-02 : essayer sur une vraie machine, image et son ensemble, puis avec une machine trop chargée.
- S-VID-05 : relancer `scenario_video_export.py` et comparer l'aperçu et le fichier à l'œil.
