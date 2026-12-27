# FX link, canaux, Melodyne : moteur

Modèle : [../modele/liens.md](../modele/liens.md)

- **S-LIE-01** Chaque objet d'un FX link a ses propres exemplaires des plugins : les sons ne se mélangent pas, seuls les réglages sont communs.
- **S-LIE-02** Un réglage lié change tous les exemplaires presque au même moment, pas à l'échantillon près.
- **S-LIE-03** Gauche ou droite : ce canal va des deux côtés. Somme : la moitié de chaque canal, sur les deux ; un son centré garde son niveau, un son présent d'un seul côté baisse de 6 dB.
- **S-LIE-04** Un plugin à une entrée placé sur un signal stéréo reçoit la somme, sauf choix contraire.
- **S-LIE-05** Un clip retouché par Melodyne donne le même son à l'export qu'à la lecture. Melodyne passe avant les effets, les fondus et le gain.
