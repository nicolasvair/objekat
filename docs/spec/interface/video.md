# Vidéo : interface

Modèle : [../modele/video.md](../modele/video.md) · Rendu : [../moteur/video.md](../moteur/video.md)

- **I-VID-01** Déposer une vidéo crée un groupe : l'image et une ligne par piste audio. Sans piste audio, l'image est posée seule.
- **I-VID-02** L'import montre un cercle de progression sur le futur bloc, avec une croix. Elle arrête tous les imports en cours ; les vidéos déjà posées restent.
- **I-VID-03** L'image s'affiche dans une fenêtre à part, sans cadre : glisser l'image la déplace, ses bords la redimensionnent, un double-clic met en plein écran. Elle s'ouvre seule dès que le projet a une image, et se cache quand on passe dans une autre application.
- **I-VID-13** En plein écran, Échap en sort et ne fait rien d'autre si l'image couvre l'écran de la fenêtre du projet, ou si le dernier clic est sur l'image. Sinon Échap garde son rôle habituel (I-TIM-13).
- **I-VID-04** Le bloc image montre des vignettes, sans ses effets.
- **I-VID-05** Fondus, mute et coupe marchent comme sur un son.
- **I-VID-06** Les effets image sont dans le synoptique, mode Image (I-PLG-06) : glitch, flou, couleur, pixelisation, seuil, miroir, grain, courbes, LUT, vignette, datamosh, transformation (M-VID-09), et ceux des extensions, comme Hydra (M-HYD-25).
- **I-VID-07** L'aperçu suit le geste : fondu, réglage, courbe.
- **I-VID-08** La taille et la cadence d'une vidéo exportée se choisissent dans la fenêtre d'export. Par défaut : celles de la première image de la plage. Une image d'une autre forme est ajustée sans déformation, avec du noir autour.
- **I-VID-09** Le format des vidéos consolidées se choisit dans les préférences (M-VID-08).
- **I-VID-10** Le synoptique d'une image montre vitesse, inversion et boucle, avec les mêmes commandes que pour un son.
- **I-VID-11** Quand l'effet Transformation est ouvert, l'aperçu montre des poignées pour déplacer, agrandir et tourner l'image. Un cadenas garde ou libère les proportions.
- **I-VID-12** La fenêtre d'export propose la qualité d'une vidéo : légère, normale ou haute en MP4 ; LT, 422 ou HQ en ProRes. Elle affiche la taille estimée du fichier, mise à jour à chaque réglage.

## Hydra

- **I-HYD-15** Sans l'extension, la carte est grisée, avec son nom et la raison ; sa fenêtre montre le code et les curseurs, sans les laisser changer. Le sélecteur ne propose plus Hydra.
- **I-HYD-16** Objekat dit que l'extension manque à l'ouverture d'un projet qui a une carte Hydra, et avant un export vidéo ou une consolidation que cela change ; on peut continuer.
- **I-HYD-01** Pour une source : ⌘G sur une zone vide crée le groupe (I-GRP-02), puis mode Image, « + », Hydra. Aucun geste nouveau.
- **I-HYD-02** « + » en mode Image : le sélecteur d'effets montre « Hydra » (code vide, qui laisse passer l'image), puis les fonctions d'Hydra (Générateurs, Géométrie, Couleur, Déformer et mélanger), puis les images et effets tout prêts, avec la recherche.
- **I-HYD-03** La carte porte le nom du modèle, ou celui qu'on lui donne, et dit « source » ou « effet ».
- **I-HYD-13** La fenêtre d'un générateur montre son mode de mélange et la quantité, au-dessus de ses curseurs.
- **I-HYD-14** Les cartes image suivent I-PLG-10 : sélectionnées, elles prennent ⌫, jamais l'objet. Passer d'Image à Son, ou l'inverse, les désélectionne : une carte qu'on ne voit pas n'est jamais effacée.
- **I-HYD-04** Un groupe sans nom qui porte une source montre le nom de sa carte, après celui de son contenu s'il en a un.
- **I-HYD-05** Double-clic sur la carte ouvre sa fenêtre : le code en haut, les curseurs dessous. Une carte posée depuis un modèle n'ouvre que ses curseurs ; « Voir le code » montre le reste.
- **I-HYD-06** L'image suit la frappe : le code s'applique dès qu'il est valable.
- **I-HYD-07** Code faux : la dernière image valable reste, la ligne fautive est marquée en rouge avec le message, et la carte porte le signe d'erreur.
- **I-HYD-08** Un code copié depuis l'éditeur Hydra se colle tel quel. Une fonction absente d'Objekat est nommée dans le message.
- **I-HYD-09** Dans le code, les touches écrivent, espace compris. Échap rend le clavier à Objekat ; un second Échap ferme la fenêtre (I-SYS-12).
- **I-HYD-10** ⌘Z dans le code annule la frappe. Hors du code, toute la séance d'écriture est un seul pas.
- **I-HYD-11** « Enregistrer comme modèle… » est dans la fenêtre.
- **I-HYD-12** Un clic droit sur un de ses modèles, dans le sélecteur, le supprime, après confirmation.
