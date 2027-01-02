//! Un fichier son ouvert, en lecture ou en écriture.

use crate::hote::{self, Fiche};
use std::ffi::{CString, c_void};
use std::path::Path;
use std::ptr::NonNull;

fn en_c(chemin: &Path) -> Option<CString> {
    CString::new(chemin.to_str()?).ok()
}

pub struct Lecteur {
    ouvert: NonNull<c_void>,
    pub fiche: Fiche,
}

// Un fil à la fois s'en sert : il n'est jamais partagé, seulement déplacé.
unsafe impl Send for Lecteur {}

impl Lecteur {
    pub fn ouvrir(chemin: &Path) -> Option<Self> {
        let (chemin, mut fiche) = (en_c(chemin)?, Fiche::default());
        let ouvert = NonNull::new(unsafe { hote::hote_lire_ouvrir(chemin.as_ptr(), &mut fiche) })?;
        Some(Self { ouvert, fiche })
    }

    /// Lit à partir de l'image `de`, une tranche par canal, toutes de la même longueur. Faux : le disque a refusé.
    pub fn lire(&mut self, de: i64, vers: &mut [&mut [f32]]) -> bool {
        let n = vers.first().map_or(0, |v| v.len());
        assert!(vers.iter().all(|v| v.len() == n));
        let ou: Vec<*mut f32> = vers.iter_mut().map(|v| v.as_mut_ptr()).collect();
        unsafe { self.lire_brut(de, n as i32, ou.as_ptr(), ou.len() as i32) }
    }

    /// # Safety
    /// `vers` : `canaux` adresses de `n` échantillons.
    pub(crate) unsafe fn lire_brut(&mut self, de: i64, n: i32, vers: *const *mut f32, canaux: i32) -> bool {
        unsafe { hote::hote_lire(self.ouvert.as_ptr(), de, n, vers, canaux) != 0 }
    }
}

impl Drop for Lecteur {
    fn drop(&mut self) {
        unsafe { hote::hote_lire_fermer(self.ouvert.as_ptr()) };
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Format {
    Wav,
    Flac,
}

/// Un fichier stéréo en cours d'écriture.
pub struct Ecrivain(NonNull<c_void>);
unsafe impl Send for Ecrivain {}

impl Ecrivain {
    /// `depart` : où il commence sur la timeline, en images (référence BWAV). Le chemin doit être libre : JUCE écrirait à la suite.
    pub fn ouvrir(chemin: &Path, format: Format, frequence: f64, bits: i32, depart: i64) -> Option<Self> {
        let (chemin, flac) = (en_c(chemin)?, i32::from(format == Format::Flac));
        NonNull::new(unsafe { hote::hote_ecrire_ouvrir(chemin.as_ptr(), flac, frequence, bits, depart) }).map(Self)
    }

    pub fn ecrire(&mut self, g: &mut [f32], d: &mut [f32]) -> bool {
        assert_eq!(g.len(), d.len());
        let n = g.len() as i32;
        unsafe { hote::hote_ecrire(self.0.as_ptr(), [g.as_mut_ptr(), d.as_mut_ptr()].as_ptr(), n) != 0 }
    }

    /// Met l'en-tête à jour : le fichier s'écoute pendant qu'il grandit.
    pub fn vider(&mut self) -> bool {
        unsafe { hote::hote_ecrire_vider(self.0.as_ptr()) != 0 }
    }
}

impl Drop for Ecrivain {
    fn drop(&mut self) {
        unsafe { hote::hote_ecrire_fermer(self.0.as_ptr()) };
    }
}
