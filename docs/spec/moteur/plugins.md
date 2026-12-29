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

## Plugins isolés

Lesquels : M-AUD-14. Preuve : `tools/scenario_plugin_isolation.py`.

- **S-PLG-10** Un plugin isolé tourne hors de l'application. Le son est le même, sans latence ajoutée, et l'export aussi. Seuls les plugins externes s'isolent : ni les effets intégrés, ni Melodyne.
- **S-PLG-11** Il plante : lui seul, et ceux qui partagent son processus, se taisent un instant, puis reviennent avec leurs réglages. L'application et la lecture continuent.
- **S-PLG-12** Au 3ᵉ plantage rapproché, il est éteint et garde ses réglages. Un plantage dont on ne connaît pas le coupable compte pour tous les plugins du processus ; au 3ᵉ, chacun repart seul, ce qui désigne le coupable. Rien n'est relancé sans fin.
- **S-PLG-13** Il ne répond plus depuis 10 s : l'application le demande, « attendre » ou « l'éteindre », et le redemande chaque minute. En attendant, elle reste utilisable. Éteint, il garde ses réglages.
- **S-PLG-14** Un plugin éteint par S-PLG-12 ou 13 laisse passer le son, comme un plugin absent (S-PLG-06), mais n'est pas listé comme manquant. Ouvrir sa fenêtre le rallume.
- **S-PLG-15** Une latence qui change en route est relue, et le projet recalé (S-PLG-04, S-PLG-08).
- **S-PLG-16** Un plugin qui s'arrête pendant un export : aucun fichier n'est écrit, et le message le nomme. Un plantage dans ce qu'on écoute ne touche pas l'export en cours.
- **S-PLG-17** « Tout sauf le monitoring » : le Main, les entrées, et tout plugin que traverse une entrée écoutée restent dans l'application. Un plugin isolé y revient dès que l'écoute le traverse, et y reste jusqu'à sa prochaine ouverture.
