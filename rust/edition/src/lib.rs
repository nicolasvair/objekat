//! Les gestes (docs/portage/lot-2.md, point 3) : un document et des paramètres donnent un nouveau document, ou un refus avec sa raison.
//! Ni API, ni écran, ni moteur ici.

pub mod aimant;
pub mod arbre;
pub mod bords;
pub mod historique;
pub mod midi;
pub mod tempo;

pub use historique::Historique;
use objekat_modele::Id;
use std::fmt;

/// D'où viennent les identifiants neufs.
pub type Ids<'a> = &'a mut dyn FnMut() -> Id;

/// Pourquoi un geste n'a pas lieu. Le texte est celui de l'API ; l'écran aura le sien.
#[derive(Clone, Debug, PartialEq)]
pub enum Refus {
    GroupeInconnu(Id),
    /// M-TMP-17
    TempoSurInfini,
    PasDeTempoPropre,
}

impl Refus {
    /// Ce qui est désigné n'existe pas.
    pub fn introuvable(&self) -> bool {
        matches!(self, Self::GroupeInconnu(_))
    }
}

impl fmt::Display for Refus {
    fn fmt(&self, f: &mut fmt::Formatter) -> fmt::Result {
        match self {
            Self::GroupeInconnu(id) => write!(f, "unknown group: {id}"),
            Self::TempoSurInfini => f.write_str("an infinite group cannot have its own tempo"),
            Self::PasDeTempoPropre => f.write_str("the group has no tempo of its own: group.set_own_tempo first"),
        }
    }
}
