# Export et marqueurs : moteur

Modèle : [../modele/export.md](../modele/export.md) · Export = lecture, solo mis à part : S-MIX-27

- **S-EXP-01** Un export commence exactement au début demandé, latences retirées, et dure exactement la plage demandée.
- **S-EXP-02** Un passage exporté seul est identique au même passage dans l'export entier, tant que rien ne sonne avant lui. Une queue commencée avant le début demandé n'est pas dans le fichier.
- **S-EXP-03** Tout export rééchantillonne avec la meilleure qualité, en direct comme en arrière-plan. **[écart E-EXP-01]**
- **S-EXP-04** Le solo n'a aucun effet sur l'export, son et image : le fichier est le même avec ou sans. Les mutes, eux, comptent. **[écart E-EXP-02]**
- **S-EXP-05** Le niveau sonore est mesuré selon EBU R128.
- **S-EXP-06** En 16 ou 24 bits, ce qui dépasse 0 dBFS est écrêté au fichier, pas avant.
