//! Ce qui est en C++ : JUCE pour les fichiers (`hote/fichiers.cpp`), et les tables de sinc.

use std::ffi::{c_char, c_void};

#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Fiche {
    pub frequence: f64,
    pub images: i64,
    pub canaux: i32,
    /// Il se lit par morceaux à l'image près (WAV, AIFF).
    pub par_morceaux: i32,
}

unsafe extern "C" {
    pub fn hote_lire_ouvrir(chemin: *const c_char, fiche: *mut Fiche) -> *mut c_void;
    pub fn hote_lire(l: *mut c_void, de: i64, n: i32, vers: *const *mut f32, canaux: i32) -> i32;
    pub fn hote_lire_fermer(l: *mut c_void);
    pub fn hote_ecrire_ouvrir(chemin: *const c_char, flac: i32, frequence: f64, bits: i32, depart: i64) -> *mut c_void;
    pub fn hote_ecrire(e: *mut c_void, ch: *const *mut f32, n: i32) -> i32;
    pub fn hote_ecrire_vider(e: *mut c_void) -> i32;
    pub fn hote_ecrire_fermer(e: *mut c_void);
    pub fn op_sinc_table(fine: i32, longueur: *mut i32, pas: *mut i32) -> *const f32;
}
