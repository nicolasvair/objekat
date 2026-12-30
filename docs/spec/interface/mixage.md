# Mixage : interface

Modèle : [../modele/mixage.md](../modele/mixage.md) · Son : [../moteur/mixage.md](../moteur/mixage.md)

## Barre des stems

- **I-MIX-01** Une bande par stem, Main en premier : numéro (1 à 9), nom, VU, fond à la couleur du stem.
- **I-MIX-02** Clic sur une bande : ouvre la vue du signal du stem, avec le choix de sa sortie (I-AUD-14).
- **I-MIX-03** « + » crée un stem, sans ouvrir sa vue.
- **I-MIX-04** Glisser une bande la réordonne. Le Main ne bouge pas et rien ne passe devant lui.
- **I-MIX-05** Clic droit : renommer, supprimer, couleur (9, et « + » pour une couleur libre, comme sur les objets). Le Main n'a que la couleur. Supprimer demande confirmation et dit ce qui est perdu.
- **I-MIX-06** ⌘R renomme quand la vue du stem est ouverte. Échap annule, quitter le champ valide.
- **I-MIX-07** Déposer un plugin sur une bande l'ajoute au stem : il est déplacé, ou copié avec ⌥.
- **I-MIX-08** Fenêtre étroite : le numéro et le VU restent toujours. Le nom se raccourcit à quatre lettres, puis trois, et ne disparaît que si ça ne suffit pas ; la barre défile alors.
- **I-MIX-09** Stem muet : bande à moitié effacée, nom barré, haut-parleur barré à la place du VU.
- **I-MIX-10** Ni un stem ni le Main n'ont de réglage de volume (M-MIX-11).

## VU

- **I-MIX-11** Couleur selon le niveau : gris sous -40 dB, bleu vers -30, vert de -18 à -12, orange à -6, rouge à 0 dBFS. Les VU des plugins et des entrées changent de couleur aux mêmes niveaux : vert jusqu'à -12, orange vers -6, rouge à 0.
- **I-MIX-12** Montée immédiate, retour en une seconde environ.
- **I-MIX-13** Voyant de saturation mémorisé dès 0 dBFS, seulement sur le Main et les stems qui ne vont pas vers lui. Un clic l'éteint.

## Touches

- **I-MIX-14** Chiffre N tenu (1 = Main) : outil Stem, le temps de la touche.
- **I-MIX-15** N+⏎ met la sélection dans le stem N. N+M mute le stem N (sauf le Main). Mettre un enfant de groupe dans un stem, ou muter le Main, est refusé et dit pourquoi. N+S bascule le solo du stem N et le garde ; S+N ne le tient que le temps de S.
- **I-MIX-16** Outil Volume : M, ou un clic sur la zone mute d'un objet, mute la sélection. Avec un autre outil, M ne mute pas.
- **I-MIX-17** Sélection en partie muette : M mute tout. Un second M rouvre tout.

## Solo

- **I-MIX-18** S tenu : solo temporaire, ajouté au solo confirmé. Relâcher le lève.
- **I-MIX-19** S vise, dans l'ordre : les lignes de la zone de temps, sinon la sélection, sinon la ligne du point d'insertion. Les lignes sont prises entières, sans bornes de temps.
- **I-MIX-20** S tenu + clic sur un objet : l'ajoute à l'écoute ou l'en retire. Tout retirer donne le silence tant que S est tenu. Un objet entendu grâce au solo de son stem ou de son groupe ne se retire pas d'un clic.
- **I-MIX-21** S+⏎ confirme le solo ; si tout est déjà confirmé, il le retire.
- **I-MIX-22** Échap, ou S+⌫, lève tous les solos.
- **I-MIX-23** Bouton Solo jaune dès qu'un solo filtre l'écoute. Allumé, un clic lève tout ; éteint, un clic verrouille le mode S.
- **I-MIX-24** Le solo ne lance ni n'arrête jamais la lecture.
- **I-MIX-25** Objet muet : grisé, que le mute vienne de lui, de son stem ou de sa chaîne. Objet exclu par un solo : presque transparent.

## Envois

- **I-MIX-26** Outil Aux (A) : sur chaque objet, une colonne par aux joignable qui le chevauche dans le temps (nom, niveau, marche/arrêt), dans l'ordre des lignes.
- **I-MIX-27** Glisser règle le niveau en dB entiers, ⇧ au dixième. Double-clic : -∞. Un réglage s'applique à toute la sélection, en relatif.
- **I-MIX-28** ⌫ met à -∞ tous les envois de la sélection, sauf ceux tenus par une courbe.
- **I-MIX-29** Un envoi tenu par une courbe ne se règle pas à la main.
- **I-MIX-30** Un aux n'a de colonnes que s'il envoie déjà ailleurs.
- **I-MIX-31** Vue du signal : un envoi est une carte à droite de la chaîne, reliée à son point de prise. Glisser la carte change ce point ; une branche parallèle ou un bac FX link la refuse. La carte porte le bouton « Suivre le volume et le pan » (M-MIX-14).
- **I-MIX-32** « Envoyer vers… » (clic droit sur un « + ») range les aux par proximité : même groupe, stem, Main. Un aux refusé reste visible, grisé, avec sa raison. On peut aussi désigner l'aux sur la timeline.
- **I-MIX-33** « Changer de cible » garde niveau, marche/arrêt, point de prise, courbe et plugins.
- **I-MIX-34** Une carte dont l'aux ne chevauche plus l'objet, ou dont l'envoi est refusé, est grisée avec sa raison.
- **I-MIX-35** Un geste refusé ne change rien et dit pourquoi (I-SYS-25).

## Sidechain

- **I-MIX-36** Barre en bas de la fenêtre du plugin : un viseur pour désigner un objet sur la timeline, et un menu (aucune, stems, objets simultanés).
- **I-MIX-37** Viseur : Échap ou un clic dans le vide annule. Une source refusée dit pourquoi et le viseur reste armé.
- **I-MIX-38** Clé inactive : en orange, avec sa raison.
- **I-MIX-39** Un instrument qui a une entrée sidechain a la même barre qu'un effet.

## Volume et pan

- **I-MIX-40** Volume : glisser en dB entiers, ⇧ au dixième. Pan : pas de 10 %, ⇧ 1 %. Flèches ↑↓ : volume 1 dB, ⇧ 0,5 dB, ⌘ 3 dB ; pan 10 %, ⇧ 1 %, ⌘ 50 %. L'API pose la valeur exacte.
- **I-MIX-41** Grouper des objets de stems différents demande dans quel stem va le groupe ; de même stem, le groupe le rejoint.

## Sélecteurs

- **I-MIX-42** Le stem d'un objet, la sortie d'un stem et sa latence se choisissent avec le même sélecteur (I-SYS-43). Dans le synoptique, toute la zone Stems prend la couleur du stem, le sélecteur reste neutre. Sélection de stems différents : « valeurs multiples », sans couleur.
