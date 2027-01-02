//! Du document au moteur (`tools/moteur-rust-proto/engine`) : le graphe d'un projet, ses fichiers son, et son rendu dans un fichier.
//!
//! Traduit de `host.cpp`, `session.h` et `bounce.h`, sans passer par le JSON : le document est lu tel qu'il est en mémoire.

pub mod cartes;
pub mod catalogue;
pub mod effets;
mod empreinte;
mod etat;
pub mod fichiers;
pub mod fil;
mod fils;
mod graphe;
mod horloge;
mod hote;
pub mod instance;
pub mod lecture;
mod lieu;
pub mod metre;
pub mod notes;
pub mod oreille;
pub mod plan;
pub mod plugins;
mod postes;
pub mod rendu;
mod seance;
pub mod simulee;
pub mod sons;
pub mod vraies;

pub use moteur::api::{OPCurve, OPFold, OPKnot, OPNode, OPPoint, OPSend};
