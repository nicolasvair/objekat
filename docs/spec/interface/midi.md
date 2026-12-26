# MIDI et enregistrement : interface

Modèle : [../modele/midi.md](../modele/midi.md) · Son : [../moteur/midi.md](../moteur/midi.md) · Cartes son : [audio.md](audio.md)

## Piano-roll

- **I-MID-01** Double-clic sur un clip MIDI ouvre le piano-roll sous le bloc. Double-clic y crée une note, longue d'une case de grille, ou en supprime une.
- **I-MID-02** On déplace, allonge, copie des notes. Les expressions ont leur bande dessous, avec un crayon. La vélocité se règle en ⌘ + glisser vertical sur la note, et aussi dans cette bande. **[écart E-MID-01]**
- **I-MID-03** ↑ et ↓ transposent les notes sélectionnées d'un demi-ton, avec ⌘ d'une octave.
- **I-MID-04** Clic droit : désactiver ou réactiver des notes. Désactivée, une note est grisée.
- **I-MID-05** Coller se fait au point d'insertion ; le clip s'allonge si besoin, sauf s'il est en boucle.
- **I-MID-06** Un clip vide sans instrument au-dessus de lui est signalé dans le synoptique ; la timeline ne le marque pas.

## Entrées

- **I-MID-07** L'onglet Entrées montre un rectangle par entrée de la carte et par clavier MIDI : nom, VU, écoute, effets. Une entrée MIDI s'écoute d'office dès qu'elle a un instrument ; une entrée de la carte, seulement si on le demande.
- **I-MID-08** Deux entrées voisines de la carte se réunissent en paire stéréo, 1-2 comme 2-3. Une entrée MIDI n'a ni mono ni stéréo.
- **I-MID-09** Glisser une entrée sur la timeline crée une zone d'enregistrement ; sur un groupe, elle la lui donne. Un fantôme montre le résultat, orange s'il est refusé (I-SYS-18).
- **I-MID-10** Le clavier de l'ordinateur peut servir de clavier MIDI.

## Enregistrer

- **I-MID-11** Le rond [ o ] d'un groupe l'arme. S'il fait partie de la sélection, les autres zones sélectionnées suivent.
- **I-MID-12** Le haut-parleur à côté fait entendre l'entrée à travers les plugins du groupe, quand la tête de lecture est dans le groupe (S-MID-07).
- **I-MID-13** Le bouton Enregistrer est grisé si rien n'est armé, ou si le projet n'a jamais été enregistré et qu'une zone audio est armée. ⌘⇧R lance et arrête.
- **I-MID-14** La prise se dessine pendant qu'elle s'enregistre.
- **I-MID-15** Tout refus dit pourquoi : rien d'armé, projet non enregistré, entrée absente, entrée posée où elle ne va pas. Si le disque se remplit pendant la prise, l'app le dit et garde ce qui est enregistré. **[écart E-MID-03]**
