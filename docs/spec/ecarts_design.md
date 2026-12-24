# Écarts au système de design

Relevé du 24 décembre 2026, par lecture du code et des textes français. Règles : [systeme.md](interface/systeme.md). Rien n'a été regardé à l'écran.

## Couleurs

| Règle | Endroits | À faire |
|---|---|---|
| Sélection en bleu (I-SYS-15) | notes `PianoRollView`, points `AutomationBandView`, expressions `MidiExpressionBand` | jaune → bleu |
| Objet infini (I-SYS-15) | `InfiniteBusBandView` | contour bleu → couleur plus dense seule |
| Jaune = solo (I-SYS-16) | coupe et aimant `TimelineView`, `TimelineHoverLayers` ; repères I et O `SoundLibraryView` ; repères `ExtensionCanvasPlotView` | jaune → blanc |
| Envois (I-SYS-17) | `ToolSendLayer`, liens de l'outil Aux dans `TimelineView` | rouge → couleur de l'aux |
| Annuler (I-SYS-17) | `ExtensionPanelWindow`, `ExtensionCanvasWindow` | retirer le rouge |
| Boucle (I-SYS-18) | `TransportView`, `ClipEditZonesOverlay` | orange → bleu |
| Mapping (I-SYS-18) | `MappingHighlight`, `MidiMappingView`, `CustomScriptsSheet` | orange → rose |
| Refus (I-SYS-18) | `RecordZoneOverlays` | rouge → orange |
| Consolidé (I-SYS-20) | contour `SoundBlockView`, `TimelineView` | indigo → violet |
| Effets image (I-SYS-20) | cartes `VideoSynopticView` | violet → autre couleur, à choisir |

## États

- **Opacité (I-SYS-23)** : 40 % `InputStrip`, `SynopticView`, `ToolSendLayer` ; 45 % `PluginBrowserPages`, `SynopticZoneViews`, `ExportRegionPicker`, `PluginExpertBar` ; 55 à 60 % `SynopticSendViews`, `SynopticFXBlockViews`, `SynopticCardViews`, `ObjectInspectorView`. → 50 %.
- **Refus muets (I-SYS-25)**, un bip sans raison :
  - déplacer dans un groupe à instrument ou dans un consolidé ouvert ;
  - toute action interdite pendant l'édition d'un consolidé ;
  - insérer ou supprimer du temps ;
  - grouper une zone qui recouvrirait un objet ;
  - ajouter, coller, dupliquer ou déplacer des plugins dans un envoi ;
  - changer le point de prise ou la cible d'un envoi, coller des envois ;
  - créer une branche, créer ou rejoindre un FX link, poser un étage de gain ;
  - ⌘Z pendant un enregistrement.
- **Alertes au lieu d'un petit message (I-SYS-31)** : infini, canaux, groupe à instrument, enregistrement, Melodyne, changement d'onglet.

## Composants

- **Curseurs coulissants (I-SYS-28)** sans double-clic ni ⇧ : volume du Finder, éditeur des plugins intégrés, datamosh, panneaux d'extension. L'écoute d'une extension a le double-clic, pas ⇧.
- **Aide au survol (I-SYS-32)** absente : lecture, flèches de la barre des stems, fermer l'état d'export, pré-écoute du Finder, vider le filtre des objets, valider un commentaire, boutons du piano-roll.

## Mesures (I-SYS-33)

- Textes et icônes hors règle : taille 8 (33 fois), 7 (7), 13 et plus (10).
- Arrondis hors règle : 5 (28 fois), 7 (27), 3 (22), 8 (18), 9 (6), autres (6).
- Passer de 7 ou 8 à 9 peut faire déborder un texte : à regarder à l'écran.

## Mots

- « FX link » : 14 textes disent « fx link », 1 « lien FX ».
- « Enregistrer » : 8 textes disent « sauvegarder », tous dans la question à la fermeture d'un projet.
- « Retirer » au lieu de « supprimer » : FX link d'un seul objet. « Supprimer le mapping » au lieu de « enlever ».
- Vouvoiement : l'aide de « Custom scripts » dit « Tes scripts ».
- Bouton « OK » : renommer plusieurs objets. → « Renommer ».
- Jargon : « sidecar » (2 messages), « voir la console » (1), « voir le journal » (1), « Diagnostic (console) » (1).

## Conforme

- Les confirmations relevées portent sur un effet lointain ou impossible à annuler.
- Trois points de suspension : bien employés, sous un seul caractère.
- ⇧ fin, ⌘ grand pas, double-clic et ⌫ au neutre sont communs à toutes les cases de valeur.

## Pas vérifié

- Les textes anglais et espagnols.
- Les commandes impossibles cachées au lieu d'être grisées (I-SYS-24).
- Les attentes sans progression (I-SYS-27), l'équilibre visuel, la lisibilité.
