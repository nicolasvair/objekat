//! Ce qui est en C++ : JUCE pour les fichiers (`hote/fichiers.cpp`) et les cartes (`hote/cartes.cpp`), et les tables de sinc.

use std::ffi::{c_char, c_void};

#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Fiche {
    pub frequence: f64,
    pub images: i64,
    pub canaux: i32,
    /// Il se lit par morceaux à l'image près (WAV, AIFF).
    pub par_morceaux: i32,
    /// Par échantillon ; 0 : compressé.
    pub bits: i32,
    pub flottant: i32,
}

#[repr(C)]
#[derive(Clone, Copy, Debug, Default)]
pub struct EtatDeCarte {
    pub frequence: f64,
    pub bloc: i32,
    pub sorties: i32,
    pub latence: i32,
    pub marche: i32,
}

pub type Averti = extern "C" fn(*mut c_void);
pub type Rappel = extern "C" fn(*mut c_void, *const *mut f32, i32, i32);
pub type Nomme = extern "C" fn(*mut c_void, *const c_char, *const c_char, i32);

unsafe extern "C" {
    pub fn hote_boucle_preparer();
    pub fn hote_boucle();
    pub fn hote_boucle_finir();
    pub fn hote_machine_ouvrir(averti: Averti, qui: *mut c_void) -> *mut c_void;
    pub fn hote_machine_fermer(m: *mut c_void);
    pub fn hote_sorties(m: *mut c_void, qui: *mut c_void, dire: Nomme) -> i32;
    pub fn hote_entrees(m: *mut c_void, sortie: *const c_char, qui: *mut c_void, dire: Nomme) -> i32;
    #[allow(clippy::too_many_arguments)]
    pub fn hote_carte_ouvrir(
        m: *mut c_void,
        nom: *const c_char,
        sorties: i32,
        frequence: f64,
        bloc: i32,
        averti: Averti,
        qui: *mut c_void,
        pourquoi: *mut c_char,
        place: i32,
    ) -> *mut c_void;
    pub fn hote_carte_jouer(c: *mut c_void, rappel: Rappel, sortie: *mut c_void);
    pub fn hote_carte_fermer(c: *mut c_void);
    pub fn hote_carte_etat(c: *mut c_void, e: *mut EtatDeCarte);
    #[allow(clippy::too_many_arguments)]
    pub fn hote_carte_offre(
        c: *mut c_void,
        qui: *mut c_void,
        dire: Nomme,
        frequences: *mut f64,
        nf: *mut i32,
        blocs: *mut i32,
        nb: *mut i32,
        place: i32,
    );
    pub fn hote_lire_ouvrir(chemin: *const c_char, fiche: *mut Fiche) -> *mut c_void;
    pub fn hote_formats(vers: *mut c_char, place: i32);
    pub fn hote_lire(l: *mut c_void, de: i64, n: i32, vers: *const *mut f32, canaux: i32) -> i32;
    pub fn hote_lire_fermer(l: *mut c_void);
    pub fn hote_ecrire_ouvrir(chemin: *const c_char, flac: i32, frequence: f64, bits: i32, depart: i64) -> *mut c_void;
    pub fn hote_ecrire(e: *mut c_void, ch: *const *mut f32, n: i32) -> i32;
    pub fn hote_ecrire_vider(e: *mut c_void) -> i32;
    pub fn hote_ecrire_fermer(e: *mut c_void);
    pub fn op_sinc_table(fine: i32, longueur: *mut i32, pas: *mut i32) -> *const f32;
}
