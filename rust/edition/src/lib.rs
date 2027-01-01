//! Les gestes (docs/portage/lot-2.md, point 3) : un document et des paramètres donnent un nouveau document, ou un refus avec sa raison.
//! Ni API, ni écran, ni moteur ici.

pub mod aimant;
pub mod arbre;
pub mod bords;
pub mod copie;
pub mod coupe;
pub mod croises;
pub mod historique;
pub mod midi;
pub mod objets;
pub mod place;
pub mod recouvre;
pub mod reglages;
pub mod selection;
pub mod tempo;

pub use copie::Atelier;
pub use historique::Historique;
use objekat_modele::Id;
pub use selection::Selection;
use std::fmt;

/// D'où viennent les identifiants neufs.
pub type Ids<'a> = &'a mut dyn FnMut() -> Id;

/// Pourquoi un geste n'a pas lieu. Le texte est celui de l'API ; l'écran aura le sien.
#[derive(Clone, Debug, PartialEq)]
pub enum Refus {
    ObjetInconnu(Id),
    ClipInconnu(Id),
    GroupeInconnu(Id),
    /// M-TMP-17
    TempoSurInfini,
    PasDeTempoPropre,
    /// Ce que l'objet a d'interdit sous un groupe qui porte un instrument.
    GroupeInstrument(&'static str),
    /// M-GRP-14
    LigneInfinie,
    /// Un bus infini ne va que sur une ligne libre.
    LigneOccupee(i64),
    TempsVerrouille,
    AraInverse,
}

impl Refus {
    /// Ce qui est désigné n'existe pas.
    pub fn introuvable(&self) -> bool {
        matches!(self, Self::ObjetInconnu(_) | Self::ClipInconnu(_) | Self::GroupeInconnu(_))
    }

    /// La raison en un mot, pour un script.
    pub fn raison(&self) -> Option<&'static str> {
        match self {
            Self::GroupeInstrument(faute) => Some(faute),
            Self::LigneInfinie => Some("infiniteRow"),
            Self::AraInverse => Some("reversed"),
            _ => None,
        }
    }
}

impl fmt::Display for Refus {
    fn fmt(&self, f: &mut fmt::Formatter) -> fmt::Result {
        match self {
            Self::ObjetInconnu(id) => write!(f, "unknown object: {id}"),
            Self::ClipInconnu(id) => write!(f, "unknown audio clip: {id}"),
            Self::GroupeInconnu(id) => write!(f, "unknown group: {id}"),
            Self::TempoSurInfini => f.write_str("an infinite group cannot have its own tempo"),
            Self::PasDeTempoPropre => f.write_str("the group has no tempo of its own: group.set_own_tempo first"),
            Self::GroupeInstrument(_) => f.write_str("refused by an instrument group"),
            Self::LigneInfinie => f.write_str("the row of an infinite bus takes nothing else"),
            Self::LigneOccupee(l) => write!(f, "lane {l} is not free for an infinite bus"),
            Self::TempsVerrouille => f.write_str("time is locked: only the lane can move"),
            Self::AraInverse => f.write_str("an ARA source cannot be used on a reversed object"),
        }
    }
}
