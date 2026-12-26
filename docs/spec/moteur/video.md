# Vidéo : rendu

Modèle : [../modele/video.md](../modele/video.md)

- **S-VID-01** L'image suit le son : c'est l'horloge audio qui commande.
- **S-VID-02** Si la machine ne suit pas, on saute des images, jamais du son.
- **S-VID-03** Images superposées : celle du dessus recouvre l'autre, sans limite de nombre. Une image entièrement cachée n'est pas calculée. **[écart E-VID-05]**
- **S-VID-04** Un fondu d'image va vers le noir, ou vers l'image du dessous.
- **S-VID-05** L'export MP4 donne la même image que l'aperçu, effets et superposition compris, en H.264 avec son AAC. **[écart E-VID-01]**
- **S-VID-06** Un groupe muet ou hors de sa fenêtre cache aussi ses images.
