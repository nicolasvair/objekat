# MIDI et enregistrement : modèle

Interface : [../interface/midi.md](../interface/midi.md) · Son : [../moteur/midi.md](../moteur/midi.md)

## Clip MIDI

- **M-MID-01** Un clip MIDI garde toutes ses notes et expressions. Rogner ou couper masque ce qui sort de la fenêtre ; rouvrir le rend.
- **M-MID-02** Notes et expressions se comptent en temps musical. Grille en mesures : changer le tempo les déplace, comme tous les objets. Grille en secondes : rien ne bouge, ni le clip, ni sa durée, ni ses notes.
- **M-MID-03** Une note désactivée reste dans le clip, muette.
- **M-MID-04** Un clip a un ou plusieurs instruments, joués ensemble, ou est vide.

## Groupe instrument

- **M-MID-46** Un groupe est audio ou MIDI ; son type est choisi, enregistré et annulable. Un groupe neuf est MIDI s'il ne contient que des clips MIDI vides, ou s'il naît d'une entrée MIDI posée sur la timeline ; sinon il est audio. Un sous-groupe d'un groupe MIDI est toujours MIDI. **[écart E-MID-14]**
- **M-MID-47** Passer en MIDI est refusé si le contenu l'interdit (M-MID-07) ; passer en audio, s'il reste un instrument ou plusieurs branches. L'entrée de l'ancien type est alors retirée, les effets restent. Poser un instrument sur un groupe audio le passe en MIDI, si c'est permis. **[écart E-MID-14]**
- **M-MID-05** Un groupe MIDI peut porter un ou plusieurs instruments. Ils jouent les clips vides qu'il contient.
- **M-MID-06** Un clip vide sans groupe instrument est muet, et le reste jusqu'à ce qu'il en trouve un.
- **M-MID-07** Un groupe MIDI, avec ou sans instrument, ne contient, à toute profondeur, ni audio, ni consolidé, ni aux, ni autre instrument, et n'a pas d'entrée audio. Aujourd'hui, la règle ne vaut que s'il a un instrument. **[écart E-MID-14]**
- **M-MID-08** Un geste qui casserait cette règle est refusé en entier.
- **M-MID-09** Les effets d'un clip vide sont gardés mais éteints.
- **M-MID-48** Chaque instrument d'un groupe ou d'un clip MIDI a sa branche, une chaîne avec son gain et son mute (M-PLG-01), puis viennent les effets communs. En ajouter un crée une branche, à 0 dB. **[écart E-MID-15]**
- **M-MID-49** Retirer ou remplacer un instrument garde sa branche et sa chaîne. Supprimer la branche retire l'instrument et sa chaîne. Quand il n'en reste qu'une, M-PLG-03 s'applique : ses plugins passent devant les effets communs, dans la même chaîne. **[écart E-MID-15]**
- **M-MID-50** Ancien projet : un groupe qui a un instrument ou une entrée MIDI devient MIDI, ses sous-groupes aussi, les autres audio. Exception : s'il a une entrée MIDI mais que son contenu l'interdit (M-MID-07), il devient audio et perd cette entrée. Ses effets deviennent les effets communs. Le son ne change pas. **[écarts E-MID-14, E-MID-15]**

## Entrées

- **M-MID-10** Noms, paires, groupes et effets d'entrée appartiennent au projet. L'écoute et son niveau, non.
- **M-MID-11** Poser une entrée qui crée une zone y copie sa chaîne, une fois ; ensuite les deux sont indépendantes. Sur un groupe existant, même vide, rien n'est copié : il change seulement d'entrée.
- **M-MID-22** La liste et chaque groupe d'entrées sont indépendants : chacun a ses paires, ses noms et ses effets. Une même entrée peut donc être dans la liste et dans plusieurs groupes, mais dans une seule paire à chaque endroit. Grouper copie les noms, paires et effets du moment. Un groupe d'entrées n'en contient pas un autre.
- **M-MID-23** Les effets se posent sur une entrée ou sur le groupe d'entrées. À la pose, ceux de l'entrée vont sur sa zone, ceux du groupe sur le groupe de la timeline (M-MID-11).
- **M-MID-24** Chaque entrée d'un groupe enregistre son propre fichier ; une prise de tout le groupe est un seul pas d'annulation. Ensuite, c'est un groupe comme un autre : une coupe sur le groupe vaut pour tous les micros, une coupe dedans pour un seul.

## Zone d'enregistrement

- **M-MID-12** Une zone est un groupe qui a une entrée. Interdit à un infini, à un groupe en boucle, à un consolidé.
- **M-MID-13** On peut armer plusieurs zones, sur la même entrée ou sur des entrées différentes. L'armement et l'écoute ne sont pas enregistrés.

## Prises

- **M-MID-14** Enregistrer du son demande un projet enregistré ; une prise MIDI n'écrit pas de fichier et n'en a pas besoin. Le son va dans `samples/rec/`, en WAV 32 bits flottant.
- **M-MID-15** Le fichier garde tout, du départ à l'arrêt ; la zone n'en montre que sa fenêtre et ne s'agrandit jamais. Une prise faite entièrement hors de la zone est gardée, muette, dans sa partie grise.
- **M-MID-16** La dernière prise est en haut ; les précédentes descendent d'une ligne et sont mutées, ou restent audibles si la zone est en mode « ajouter ».
- **M-MID-17** En boucle : un seul fichier, une prise par tour, la dernière en haut. Le dernier tour compte même si l'arrêt le coupe : c'est lui qu'on entend. Une boucle de moins de 250 ms ne compte pas comme une boucle.
- **M-MID-18** Une prise = un pas d'annulation. En boucle, un pas par tour, 16 au plus : les premiers tours sont alors réunis.
- **M-MID-19** Annuler retire la prise du projet, pas le fichier du disque.
- **M-MID-20** Une prise MIDI devient un clip, même sans note.
- **M-MID-21** Carte débranchée ou erreur : ce qui a été enregistré est gardé.

## MPE

- **M-MID-31** Un clip MIDI peut être MPE : chaque note a alors ses propres courbes de bend (±48 demi-tons), de pression et de timbre, avec les points et la courbure des automations. MPE éteint, les courbes restent dans les notes, muettes.
- **M-MID-32** Les courbes suivent leur note quand on la déplace ou la copie. Tirer un bord de la note les masque ou les découvre ; le cadre de plusieurs notes (I-MID-22) les étire.
- **M-MID-33** Quinze notes MPE à la fois par instrument, tous clips réunis ; au-delà, la plus ancienne s'arrête. Deux clips MPE sur un même instrument ne se mélangent pas.
- **M-MID-34** L'instrument doit être en mode MPE. Objekat lui annonce l'étendue de ±48 demi-tons ; un instrument qui l'ignore se règle à la main. Les expressions du clip entier restent communes à toutes ses notes.

- **M-MID-35** Une prise ou un fichier MPE devient un clip MPE : le bend, la pression et le timbre (contrôleur 74) de chaque canal vont à la note qui s'y joue ; ce qui vient du canal principal reste au clip entier. Sans annonce de l'étendue du bend, ±48 demi-tons.
- **M-MID-36** Le MPE se reconnaît à son annonce (message de configuration), sinon à son jeu : au moins deux notes, une seule à la fois par canal, aucune sur le canal 1, au moins deux canaux ayant leur propre expression, et pas de réglage d'instrument par canal (programme, volume, panoramique). Une entrée reconnue l'est jusqu'à la fermeture de l'app. En cas d'erreur, la case MPE (I-MID-25) se décoche.
- **M-MID-37** Les courbes reçues sont simplifiées à l'arrivée, sans écart audible, pour rester éditables point par point.
- **M-MID-38** Dans un clip MPE, le numéro d'une note est le demi-ton le plus proche de la hauteur où elle commence : sa courbe part donc à un quart de ton au plus. Quand un geste, une prise ou un import l'en éloigne, le numéro change à la fin du geste et la courbe est décalée d'autant : la hauteur entendue reste la même. Un instrument à échantillons peut alors jouer un autre échantillon. Seule exception : si ce décalage sortait la courbe de ses ±48 demi-tons, le numéro reste. Les commandes de l'API, elles, posent exactement ce qu'on leur donne.

## Accordage de référence

- **M-MID-39** Un projet a au plus une référence : un ou plusieurs clips MPE qui dictent les hauteurs, réglées à la main ou calculées (M-MID-45). Muets, ils dictent encore ; leurs notes désactivées, non. Un clip de la référence ne suit rien.
- **M-MID-40** Un clip MPE peut suivre la référence. Chacune de ses notes prend sa hauteur dans l'accord que la référence joue à cet instant de la timeline, et la garde jusqu'à sa fin même si l'accord change. L'accord est fait des notes tenues, à leur hauteur de départ ; un changement dans les 50 ms qui suivent le début de la note compte déjà. Dans un silence, le dernier accord vaut encore ; avant le premier, c'est le premier.
- **M-MID-41** Une note qui est dans l'accord prend la même hauteur, à l'octave près ; si l'accord l'a à deux hauteurs, celle de la plus grave. Une note étrangère prend, à un quart de ton au plus de la sienne, la hauteur qui forme les rapports les plus simples avec l'ensemble de l'accord ; à égalité, la plus proche du piano.
- **M-MID-42** Un clip qui suit ne change jamais la référence ni les autres : en ajouter un ne recalcule rien d'autre. Deux clips qui suivent sont justes avec la référence, pas forcément entre eux. Changer la référence ne réaccorde que les notes placées à cet endroit.
- **M-MID-43** La correction s'ajoute à la courbe de la note sans l'écrire : un vibrato reste, et déplacer le clip le réaccorde. Régler à la main la hauteur de départ d'une note la détache : elle garde sa hauteur jusqu'à ce qu'on la rattache.
- **M-MID-44** Figer écrit la correction dans les courbes et rend le clip libre. Consolider fige aussi, et coller dans un autre projet fige la copie : un clip dans un consolidé n'est ni référence ni suiveur. Repasser à « Libre » sans figer, ou retirer la référence, rend les hauteurs d'origine. En boucle, chaque tour suit l'accord de son endroit ; figer un clip en boucle l'écrit alors tour après tour. Dans un groupe en boucle dont l'accord change d'un tour à l'autre, figer un clip est refusé ; consolider le groupe garde le son juste, mais son contenu rouvert a les hauteurs du premier tour.
- **M-MID-45** Accorder la référence cherche l'équilibre entre trois forces : chaque intervalle vers son rapport juste, chaque note vers le piano, chaque note commune à deux accords vers sa hauteur précédente. Il règle la hauteur de départ de chaque note, à un quart de ton au plus du piano, et garde la forme de sa courbe : relancer ne cumule rien. C'est un seul pas d'annulation, et rien n'est recalculé ensuite sans qu'on le demande.

## Fichiers MIDI

- **M-MID-24** Fichiers lus : `.mid`, `.midi`, `.smf`, `.kar` et `.rmi`, de type 0, 1 et 2, calés en temps musical ou en timecode. Un fichier abîmé donne ce qui a pu en être lu ; un fichier illisible ou sans aucune note est refusé, avec la raison.
- **M-MID-25** Une piste qui a des notes devient un clip vide (M-MID-06), à son nom. Plusieurs pistes : un groupe au nom du fichier, une ligne par piste, dans l'ordre du fichier. Une seule : un clip au nom du fichier. Si une seule piste porte des notes sur plusieurs canaux, comme dans un type 0, chaque canal compte pour une piste, sauf en MPE (M-MID-35) : tout reste dans un seul clip.
- **M-MID-26** Un clip commence au début du fichier, silence compris, et finit à la fin de sa piste : les pistes restent calées entre elles.
- **M-MID-27** Sont gardés : notes, vélocités, contrôleurs, pitch bend, pressions. Sont ignorés : choix de son (programme, banque), réglages RPN et NRPN (hors annonce MPE, M-MID-36), messages système, paroles, mesure, changements de tempo en cours de fichier.
- **M-MID-28** Les notes gardent leurs mesures, au tempo du projet. Prendre le tempo du fichier (I-MID-19) le règle comme à la main (M-AUD-05), dans le même pas d'annulation que le dépôt. Un fichier en timecode garde ses durées en secondes.
- **M-MID-29** Tout est copié dans le projet : le fichier MIDI n'est plus nécessaire ensuite.
- **M-MID-30** Un dossier déposé ignore les fichiers MIDI qu'il contient.
