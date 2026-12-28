# Plugins : moteur

Modèle : [../modele/plugins.md](../modele/plugins.md) · Chemin du son : [mixage.md](mixage.md)

- **S-PLG-01** Plugin éteint : le son le traverse inchangé, à sa place dans le temps.
- **S-PLG-02** Ordre : entrée, plugin, sortie, compensation. Éteindre le plugin éteint aussi ces trois gains.
- **S-PLG-03** Les branches d'un bloc reçoivent le même signal et s'additionnent, latences compensées.
- **S-PLG-04** Les latences sont compensées partout : objets, groupes, envois, clés, stems.
- **S-PLG-05** Entrée, sortie et compensation : ±24 dB chacune, sans clic quand on les bouge.
- **S-PLG-06** Un plugin absent laisse passer le son.
- **S-PLG-07** Ouvrir, fermer ou déplacer une fenêtre ne change jamais le son.
- **S-PLG-08** Régler un plugin ne le recrée pas : aucune coupure. Exception : si le réglage change la latence du plugin, le projet est recalé, et un court trou est possible.

## À reprendre : plugins isolés

Notés le 26 décembre 2026, pas encore des règles. Lus dans le code de l'isolation du moteur Rust (`tools/moteur-rust-proto/remote.h`), jamais reproduits. Cette isolation n'est pas encore branchée dans l'application ; elle est à étudier de près avant de l'être.

Décidé le 26 décembre 2026 : éteinte par défaut, allumée projet par projet, dans les réglages du projet (pour une session live par exemple). À trancher : isoler ou non les plugins du trajet qu'on écoute en direct, là où elle coûte le plus.

- **Ouverture sans limite de temps** : ouvrir un plugin, ou lui donner un état, attend son hôte indéfiniment (`Hosts::wait`). Un plugin qui se fige à l'ouverture fige ce qui l'attend. Voulu : après 10 s, demander « Ce plugin ne répond pas : attendre ou l'éteindre ? ». Éteint, il garde ses réglages, comme un plugin manquant.
- **Relance sans fin** : un plugin est abandonné au 3ᵉ plantage, mais seulement s'il a été identifié. S'il plante depuis son propre fil, personne n'est nommé, rien n'est compté, et l'hôte repart à chaque fois (`Hosts::revive`). À confirmer par les tests : le nombre de relances d'un hôte, et le sort de ses autres plugins. Piste : après 3 plantages non identifiés, chaque plugin repart seul dans son hôte, pour trouver le fautif.
- **Latence qui change en route** : l'hôte envoie la nouvelle latence, elle n'est pas lue (`kDirty`, `Hosts::listen`). Le plugin resterait décalé, contre S-PLG-04.
