//! Le document (docs/portage/lot-1.md). Ne lit aucun disque, ne connaît ni l'API ni l'écran.
//!
//! Les champs portent le nom de leur clé dans le fichier ; la notice ([`notice`]) dit ce que chacun veut dire.

pub mod accords;
pub mod anciens;
pub mod branches;
pub mod chemins;
pub mod courbes;
pub mod document;
pub mod doublons;
pub mod etat;
mod id;
pub mod image;
pub mod internes;
pub mod json;
pub mod lecture;
pub mod midi;
pub mod montre;
pub mod notice;
pub mod objet;
pub mod tempo;
pub mod vitesse;

pub use document::{Document, Stem};
pub use id::Id;
pub use objet::{Genre, Objet, Plugin};
