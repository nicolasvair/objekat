# Mixage : modèle

Interface : [../interface/mixage.md](../interface/mixage.md) · Son : [../moteur/mixage.md](../moteur/mixage.md)

## Stems

- **M-MIX-01** Un stem porte : nom, couleur, format, plugins, sortie, mute. La sortie du Main est une paire de la carte ; celle d'un autre stem est le Main (au départ), une paire de la carte, ou rien (M-AUD-11). Un ancien projet garde ses stems détachés du Main, sans sortie.
- **M-MIX-02** Le Main est le premier stem. On ne peut ni le supprimer, ni le déplacer, ni le muter ; il s'affiche toujours « Main ».
- **M-MIX-03** Un nom par défaut « Stem N » suit le rang du stem. Un nom tapé ne change jamais tout seul, sauf s'il a lui-même la forme « Stem N ».
- **M-MIX-04** Le bac FX link d'un stem suit son nom par défaut, sauf s'il est nommé à la main.
- **M-MIX-05** Supprimer un stem envoie ses objets au Main ; ses plugins sont perdus.
- **M-MIX-06** Seul un objet de premier niveau choisit son stem. Un enfant suit son groupe, en entrant comme en sortant.
- **M-MIX-07** Une image n'a ni stem ni envoi.

## Volume, pan, étage de gain

- **M-MIX-08** Volume d'un objet : -96 à +40 dB, -96 étant le silence. Pan : -1 à +1.
- **M-MIX-09** Un étage de gain (gain ±24 dB, pan, mute) se place dans la chaîne comme un plugin : automatisable et liable, sans fenêtre.
- **M-MIX-10** Un étage de gain de la chaîne principale change la forme d'onde dessinée ; dans une branche parallèle ou un envoi, non. Son pan et son mute ne la changent pas. Volume ou gain sous courbe : la forme d'onde suit la courbe.
- **M-MIX-11** Un stem est un canal d'export : il n'a pas de volume, le Main non plus. Pour changer son niveau, on pose un étage de gain dans sa chaîne.

## Envois

- **M-MIX-12** L'envoi appartient à l'objet qui envoie. Un seul envoi par couple objet et aux.
- **M-MIX-13** Un envoi porte : niveau (-60, soit -∞, à +6 dB), marche/arrêt, point de prise, plugins.
- **M-MIX-14** Points de prise : entrée, un point de la chaîne, fin de la chaîne (défaut). Où qu'il soit pris, un envoi suit par défaut le volume et le pan ; un bouton de l'envoi permet de couper ce suivi. Un ancien projet garde son son : ses envois pris avant le volume s'ouvrent sans suivi.
- **M-MIX-15** Un nouvel envoi est à -∞ et en marche. Le monter l'allume, le descendre à -∞ l'éteint ; l'arrêter garde son niveau.
- **M-MIX-16** Une courbe sur le niveau remplace le réglage à la main. L'arrêt l'emporte sur la courbe.
- **M-MIX-17** Un objet atteint les aux de son stem et ceux du Main, à toute profondeur de groupe.
- **M-MIX-18** Un envoi est refusé vers : soi-même, un objet qui n'est pas un aux, un aux d'un autre stem, un aux contenu dans l'objet qui envoie, ou s'il ferme une boucle. Un stem et le Main n'envoient pas.
- **M-MIX-19** Un aux envoie comme un autre objet, sauf vers un aux contenu dans un groupe de son niveau : c'est refusé. On peut ranger les aux dans un groupe : les objets y envoient (M-MIX-17), et ses aux s'envoient entre eux.
- **M-MIX-20** Les boucles se jugent entre groupes entiers : quand un groupe envoie dans un autre, l'autre ne peut pas envoyer dans le premier, même si aucun son ne tourne en rond.
- **M-MIX-21** Un geste qui fermerait une boucle demande : couper l'envoi ou la clé en cause, ou annuler le geste. Envois et clés comptent ensemble. L'API refuse par défaut.
- **M-MIX-22** Un geste qui rend un envoi impossible demande avant, en nommant l'objet et l'aux : continuer ou annuler. L'envoi reste alors dans le projet, éteint, avec sa raison ; il ne se rallume jamais seul.
- **M-MIX-23** Supprimer un aux supprime les envois vers lui et leurs courbes, dans la même annulation.
- **M-MIX-24** Couper un aux duplique vers les deux moitiés les envois qu'il reçoit : niveau, point de prise, plugins, courbes.
- **M-MIX-25** Consolider un objet dont un envoi ne suit pas le volume pose la même question que M-MIX-26.
- **M-MIX-26** Consolider un objet qui envoie depuis l'entrée ou la chaîne demande : passer en fin de chaîne avec suivi, supprimer, ou annuler. Pour un groupe, la question liste aussi les envois d'enfants qui seraient perdus. L'API refuse par défaut.

## Sidechain

- **M-MIX-27** Un plugin a au plus une source de clé : un objet, un groupe ou un stem.
- **M-MIX-28** Une source est refusée si c'est le Main, un aux, l'objet lui-même, un de ses groupes, son stem, ou si elle ferme une boucle.
- **M-MIX-29** Source supprimée ou impossible : la clé est gardée, inactive, avec sa raison.

## Mute et solo

- **M-MIX-30** Priorité : solo direct, puis mute (objet ou stem), puis solo hérité d'un groupe ou d'un stem.
- **M-MIX-31** Un solo fait entendre l'objet, ce qu'il contient, ses groupes, et les aux qu'il alimente, de proche en proche.
- **M-MIX-32** Un aux en solo direct fait entendre ce qu'on lui envoie, pas le son direct des objets qui l'alimentent. Un objet muet reste muet.
- **M-MIX-33** Couper un objet en solo laisse ses morceaux en solo.
- **M-MIX-34** Supprimer le dernier objet en solo rend l'écoute normale ; annuler ramène l'objet et son solo.

## Enregistrement et annulation

- **M-MIX-35** Le mute (objet, stem) est enregistré et annulable. Le solo n'est ni enregistré, ni annulable, et ne modifie pas le projet.
- **M-MIX-36** Créer, supprimer, renommer, recolorer, déplacer ou muter un stem, changer sa sortie ou sa latence, s'annule en un pas.
