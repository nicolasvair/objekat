//! Prototype jetable de la timeline d'Objekat.
//! `model`, `load`, `layout`, `snap`, `edit`, `stats`, `grid` : la logique, sans aucun type d'egui.
//! `wave` : les fichiers son, lus dans des fils à part. `ui` : le dessin et les gestes.
pub mod edit;
pub mod generate;
pub mod grid;
pub mod layout;
pub mod load;
pub mod model;
pub mod snap;
pub mod stats;
pub mod ui;
pub mod wave;
