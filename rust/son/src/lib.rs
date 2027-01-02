//! Du document au moteur (`tools/moteur-rust-proto/engine`) : le graphe d'un projet, ses fichiers son, et son rendu dans un fichier.
//!
//! Traduit de `host.cpp`, `session.h` et `bounce.h`, sans passer par le JSON : le document est lu tel qu'il est en mémoire.

mod effets;
pub mod fichiers;
mod graphe;
mod hote;
pub mod plan;
pub mod rendu;
pub mod sons;

pub use moteur::api::{OPCurve, OPFold, OPKnot, OPNode, OPPoint, OPSend};
