# Mixage : moteur

Ce qu'on entend, quel que soit le moteur. Modèle : [../modele/mixage.md](../modele/mixage.md)

## Chemin du son

- **S-MIX-01** Objet : source, plugins, volume et pan, fenêtre et fondus, puis sa sortie.
- **S-MIX-02** Groupe : somme de ses enfants, puis la même chaîne. Aux : somme de ses envois, puis la même chaîne.
- **S-MIX-03** Un objet sort à un seul endroit : son groupe, sinon son stem.
- **S-MIX-04** Stem : somme, plugins, VU, puis le Main. Main : somme, plugins, VU, puis la sortie. **[écart E-MIX-05]**
- **S-MIX-05** Un stem détaché calcule toujours et son VU vit, mais rien n'arrive au Main. Il ne s'entend que s'il a sa propre sortie sur la carte (I-AUD-14). Ses objets alimentent quand même les aux du Main.
- **S-MIX-06** La fenêtre coupe tout, queues d'effets comprises. Un bus qui doit résonner au-delà est déclaré infini.

## Volume et pan

- **S-MIX-07** -96 dB est un zéro exact.
- **S-MIX-08** Un changement de volume est lissé sur 50 ms ; un mute ou un solo coupe et rouvre en 5 ms. **[écart E-MIX-20]** La lecture démarre directement à la bonne valeur, sans rampe.
- **S-MIX-09** Pan linéaire : au centre, 0 dB des deux côtés ; à fond, +6 dB d'un côté et zéro de l'autre.
- **S-MIX-10** Un signal mono est copié à droite avant le pan. Au-delà de deux canaux, le pan n'agit pas.

## Envois

- **S-MIX-11** Un envoi est une copie : le son direct n'est jamais changé.
- **S-MIX-12** Ordre : point de prise, plugins de l'envoi, fenêtre et fondus de l'objet, volume et pan de l'objet si l'envoi les suit, niveau lissé, aux. **[écart E-MIX-18]**
- **S-MIX-13** Volume et pan sont appliqués sur la copie, sauf si le suivi de l'envoi est coupé (M-MIX-14). **[écart E-MIX-18]**
- **S-MIX-14** À -60 dB et en dessous, l'envoi est un zéro exact.
- **S-MIX-15** La queue d'un effet d'envoi suit le fondu de l'objet et s'arrête avec lui.
- **S-MIX-16** L'envoi d'un enfant vers un aux hors du groupe suit aussi le volume et le pan du groupe, et de tous les groupes au-dessus ; le même bouton coupe ce suivi. Fenêtre et fondus du groupe s'appliquent toujours. Les plugins du groupe n'agissent pas sur lui. Un ancien projet dont le son change ainsi le dit à l'ouverture, avec la liste des objets concernés. **[écart E-MIX-19]**
- **S-MIX-17** Un envoi arrive calé avec le son direct, latences des plugins compensées.

## Mute et solo

- **S-MIX-18** Un objet muet, exclu par un solo, ou dans un stem muet n'envoie rien, quel que soit le point de prise.
- **S-MIX-19** Un groupe muet coupe les envois de ses enfants vers l'extérieur, pas vers un aux qu'il contient.
- **S-MIX-20** Le mute d'un stem coupe ses objets à la source : les queues des plugins du stem s'éteignent d'elles-mêmes.
- **S-MIX-21** Un enfant en solo direct s'entend même si son groupe est muet ou hors de sa fenêtre ; les fondus du groupe ne s'appliquent pas pendant ce temps. Exception : un groupe en boucle garde sa fenêtre.

## Sidechain

- **S-MIX-22** La clé est ce qu'on entend de la source : après volume, fenêtre et fondus.
- **S-MIX-23** Elle est calée à l'échantillon avec le son du plugin.
- **S-MIX-24** Entrée de clé mono : gauche plus droite. Stéréo : les deux canaux.
- **S-MIX-25** Une source muette ou dans un stem muet ne pilote plus rien. Une source exclue par un solo pilote encore, sans s'entendre. **[écart E-MIX-21]**
- **S-MIX-26** La clé prise sur l'enfant d'un groupe muet est coupée, comme dans un stem muet. **[écart E-MIX-09]**

## Garanties

Ce sont des buts : S-MIX-28 et S-MIX-29 n'ont pas été contrôlés sur le moteur actuel pour cette spec.

- **S-MIX-27** L'export donne le même son que la lecture, envois, clés et étages de gain compris. Seule exception : le solo (S-EXP-04). **[écart E-MIX-03]**
- **S-MIX-28** Le résultat ne dépend pas de la taille de bloc audio.
- **S-MIX-29** Un changement de réglage pendant la lecture ne fait ni clic ni trou.
- **S-MIX-30** Un groupe rend son son jusqu'à sa fin, même quand ses plugins ont de la latence. **[écart E-MIX-04]**
