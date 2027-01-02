//! Les gestes (docs/portage/lot-2.md, point 3) : un document et des paramètres donnent un nouveau document, ou un refus avec sa raison.
//! Ni API, ni écran, ni moteur ici.

pub mod aimant;
pub mod allure;
pub mod arbre;
pub mod bords;
pub mod bus;
pub mod cadre;
pub mod canaux;
pub mod chaines;
pub mod copie;
pub mod coupe;
pub mod courbes;
pub mod croises;
pub mod divergences;
pub mod eclate;
pub mod envois;
pub mod etages;
pub mod fichiers;
pub mod groupes;
pub mod historique;
pub mod lacher;
pub mod liens;
pub mod midi;
pub mod notes;
pub mod objets;
pub mod place;
pub mod presse;
pub mod recouvre;
pub mod reglages;
pub mod reperes;
pub mod reunir;
pub mod routes;
pub mod selection;
pub mod solo;
pub mod tempo;
pub mod temps;
pub mod trous;
pub mod zone;

pub use copie::Atelier;
pub use historique::{Boucle, Historique, Suivie};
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
    MidiInconnu(Id),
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
    AraVitesse,
    AraCourbe,
    /// M-CRB-12
    CourbeDeVitesse,
    AraEnBoucle,
    AraSousUneBoucle,
    /// Il n'existe pas, ou ne peut pas boucler.
    SansBoucle(Id),
    /// M-TMP-17, dans l'autre sens.
    InfiniAvecTempo,
    /// I-GRP-01
    ParentsDifferents,
    /// M-EDI-20
    TempsDansUneBoucle,
    /// M-EDI-21 à 23
    ReunirDeux,
    ReunirParents,
    ReunirPasASuivre,
    ReunirGenres,
    ReunirObstacle,
    ReunirSons,
    ReunirImpossible,
    /// Il faudrait écrire dans les notes la hauteur que la référence leur donne (lot 5).
    ReunirAccord,
    /// La même chose en collant dans un autre projet (M-MID-44).
    CollerAccord,
    /// M-MIX-05
    StemDUnEnfant,
    StemDUneImage,
    EclaterBoucle,
    EclaterCoupes,
    EclaterLignes,
    EclaterCourt,
}

impl Refus {
    /// Ce qui est désigné n'existe pas.
    pub fn introuvable(&self) -> bool {
        matches!(
            self,
            Self::ObjetInconnu(_) | Self::ClipInconnu(_) | Self::GroupeInconnu(_) | Self::MidiInconnu(_) | Self::SansBoucle(_)
        )
    }

    /// C'est la demande qui est fausse, pas l'état du projet.
    pub fn mal_demande(&self) -> bool {
        matches!(self, Self::EclaterCoupes | Self::EclaterLignes | Self::EclaterCourt)
    }

    /// La raison en un mot, pour un script.
    pub fn raison(&self) -> Option<&'static str> {
        match self {
            Self::GroupeInstrument(faute) => Some(faute),
            Self::LigneInfinie => Some("infiniteRow"),
            Self::AraInverse => Some("reversed"),
            Self::AraVitesse => Some("speedNotOne"),
            Self::AraCourbe => Some("speedCurve"),
            Self::AraEnBoucle => Some("looped"),
            Self::AraSousUneBoucle => Some("ancestorLooped"),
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
            Self::MidiInconnu(id) => write!(f, "unknown MIDI clip: {id}"),
            Self::TempoSurInfini => f.write_str("an infinite group cannot have its own tempo"),
            Self::PasDeTempoPropre => f.write_str("the group has no tempo of its own: group.set_own_tempo first"),
            Self::GroupeInstrument(_) => f.write_str("refused by an instrument group"),
            Self::LigneInfinie => f.write_str("the row of an infinite bus takes nothing else"),
            Self::LigneOccupee(l) => write!(f, "lane {l} is not free for an infinite bus"),
            Self::TempsVerrouille => f.write_str("time is locked: only the lane can move"),
            Self::AraInverse => f.write_str("an ARA source cannot be used on a reversed object"),
            Self::AraVitesse => f.write_str("an ARA source needs a speed of 1 (reset the speed first)"),
            Self::AraCourbe => {
                f.write_str("an ARA source needs a constant speed of 1: it does not go with a speed curve")
            }
            Self::CourbeDeVitesse => f.write_str("only an audio clip takes a speed curve"),
            Self::AraEnBoucle => f.write_str("an ARA source cannot be used on a looping object (loops are not supported yet)"),
            Self::AraSousUneBoucle => {
                f.write_str("an ARA source cannot be used inside a looping group (loops are not supported yet)")
            }
            Self::SansBoucle(id) => write!(f, "unknown loopable object: {id}"),
            Self::InfiniAvecTempo => {
                f.write_str("a group with its own tempo cannot be infinite: group.set_own_tempo on=false first")
            }
            Self::ParentsDifferents => f.write_str("the objects are not in the same group"),
            Self::TempsDansUneBoucle => f.write_str("no time is inserted or removed inside a looping group"),
            Self::ReunirDeux => f.write_str("at least two objects are needed to join"),
            Self::ReunirParents => f.write_str("the objects do not share the same parent"),
            Self::ReunirPasASuivre => {
                f.write_str("the objects cannot be joined (they must follow each other on one lane, without overlapping)")
            }
            Self::ReunirGenres => f.write_str("objects of different kinds cannot be joined"),
            Self::ReunirObstacle => f.write_str("another object lies between them on the lane"),
            Self::ReunirSons => f.write_str("audio clips join only when they are one source, continuous and touching"),
            Self::ReunirImpossible => f.write_str("a looping object, an infinite bus, a consolidated group, an open session, an ARA source or a render under way prevents the join"),
            Self::ReunirAccord => f.write_str("an MPE clip that follows the tuning reference cannot be joined to one that does not yet"),
            Self::CollerAccord => f.write_str("an MPE clip that follows the tuning reference cannot be pasted into another project yet"),
            Self::StemDUnEnfant => f.write_str("an object in a group follows its group's stem"),
            Self::StemDUneImage => f.write_str("a picture has no stem"),
            Self::EclaterBoucle => f.write_str("a looping object cannot be exploded"),
            Self::EclaterCoupes => f.write_str("'cuts' must be strictly increasing and strictly inside the object"),
            Self::EclaterLignes => {
                f.write_str("'lanes' (and 'names', if given) must match the number of pieces/sub-lanes")
            }
            Self::EclaterCourt => f.write_str("a resulting piece would be shorter than 5 ms"),
        }
    }
}
