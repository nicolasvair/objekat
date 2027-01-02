//! Un fichier son ouvert, en lecture ou en écriture.

use crate::hote;
pub use crate::hote::Fiche;
use std::ffi::{CStr, CString, c_char, c_void};
use std::path::Path;
use std::ptr::NonNull;

fn en_c(chemin: &Path) -> Option<CString> {
    CString::new(chemin.to_str()?).ok()
}

/// Lus aussi, mais ce sont des films : on n'en parle pas comme de sons.
const FILMS: [&str; 8] = ["3g2", "3gp", "3gp2", "3gpp", "asf", "mov", "mp4", "wmv"];

/// Les extensions de ce que cette machine sait lire, en minuscules. Le contenu d'un fichier compte, pas son nom : elles servent à le dire.
pub fn formats() -> String {
    let mut texte = [0 as c_char; 2048];
    unsafe { hote::hote_formats(texte.as_mut_ptr(), texte.len() as i32) };
    unsafe { CStr::from_ptr(texte.as_ptr()) }.to_string_lossy().into_owned()
}

/// Ce qu'un fichier dit de lui, sans lire le son. Une erreur dit pourquoi il ne se lit pas.
pub fn fiche(chemin: &Path) -> Result<Fiche, String> {
    if let Err(e) = std::fs::File::open(chemin) {
        return Err(e.to_string());
    }
    Lecteur::ouvrir(chemin).map(|l| l.fiche).ok_or_else(|| {
        let fins = formats();
        let mut fins: Vec<&str> = fins.split_whitespace().filter(|f| !FILMS.contains(f)).collect();
        fins.sort_unstable();
        fins.dedup();
        format!("empty, damaged, or not a sound this system reads: {}", fins.join(", "))
    })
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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn every_system_reads_the_usual_formats() {
        let lus = formats();
        let lus: Vec<&str> = lus.split_whitespace().collect();
        let partout = ["wav", "aif", "aiff", "flac", "ogg", "mp3"];
        let ici: &[&str] = if cfg!(target_os = "macos") {
            &["m4a", "aac", "caf"]
        } else if cfg!(windows) {
            &["wma"]
        } else {
            &[]
        };
        assert!(partout.iter().chain(ici).all(|f| lus.contains(f)), "{lus:?}");
        let e = fiche(Path::new(concat!(env!("CARGO_MANIFEST_DIR"), "/Cargo.toml"))).err().unwrap();
        assert!(
            e.starts_with("empty, damaged, or not a sound this system reads: ") && e.contains("wav") && !e.contains("mp4"),
            "{e}"
        );
    }
}
