//! Les plugins de la machine, sans en charger un seul : ce que le système en dit, et ce qu'un VST3 dit de lui dans son paquet.

use crate::instance::{mot, noter_octets};
use crate::{fil, hote};
use objekat_modele::internes;
use std::ffi::{CString, c_char, c_void};
use std::fs::{self, File};
use std::io::Read;
use std::path::{Path, PathBuf};

pub const AU: &str = "AudioUnit";
pub const VST3: &str = "VST3";

/// Un plugin qu'on peut poser. `identifiant` et `format` le nomment ; deux formats partagent souvent le même nom.
#[derive(Clone, Debug, PartialEq)]
pub struct Type {
    pub nom: String,
    pub fabricant: String,
    pub identifiant: String,
    pub format: String,
    pub instrument: bool,
    /// Sait servir de source (Melodyne).
    pub ara: bool,
}

/// Ceux d'Objekat.
pub fn internes() -> impl Iterator<Item = Type> {
    internes::TOUS.iter().filter(|i| !i.nom.is_empty()).map(|i| Type {
        nom: i.nom.into(),
        fabricant: "Tracktion".into(),
        identifiant: i.id.into(),
        format: internes::FORMAT.into(),
        instrument: false,
        ara: false,
    })
}

type Ligne = (String, String, String, bool);

extern "C" fn noter(vers: *mut c_void, nom: *const c_char, fabricant: *const c_char, id: *const c_char, instrument: i32) {
    unsafe { &mut *vers.cast::<Vec<Ligne>>() }.push((mot(nom), mot(fabricant), mot(id), instrument != 0));
}

fn audio_units() -> Vec<Ligne> {
    let mut l: Vec<Ligne> = vec![];
    unsafe { hote::hote_audio_units((&raw mut l).cast(), noter) };
    l
}

/// Les VST3 d'un dossier et de ses sous-dossiers. Un VST3 est un dossier, ou un fichier sous Windows.
fn vst3(dossier: &Path, profondeur: usize, vers: &mut Vec<PathBuf>) {
    let Ok(la) = fs::read_dir(dossier) else { return };
    for p in la.flatten().map(|e| e.path()) {
        let cache = p.file_name().is_some_and(|n| n.to_string_lossy().starts_with('.'));
        if p.extension().is_some_and(|e| e.eq_ignore_ascii_case("vst3")) {
            vers.extend((!cache).then_some(p));
        } else if !cache && profondeur > 0 && p.is_dir() {
            vst3(&p, profondeur - 1, vers);
        }
    }
}

fn dossiers() -> Vec<PathBuf> {
    let mut l: Vec<Vec<u8>> = vec![];
    extern "C" fn un(vers: *mut c_void, octets: *const c_void, n: i64) {
        let mut v: Vec<u8> = vec![];
        noter_octets((&raw mut v).cast(), octets, n);
        unsafe { &mut *vers.cast::<Vec<Vec<u8>>>() }.push(v);
    }
    fil::sur(|| unsafe { hote::hote_dossiers_vst3((&raw mut l).cast(), un) });
    let mut d: Vec<PathBuf> = l.into_iter().map(|v| String::from_utf8_lossy(&v).into_owned().into()).collect();
    d.sort();
    d.dedup();
    d
}

/// Un instrument se déclare dans ses sous-catégories. Le fichier n'est pas toujours du JSON correct.
fn est_instrument(info: &str) -> bool {
    info.split("\"Sub Categories\"").skip(1).any(|s| s.split(']').next().is_some_and(|l| l.contains("\"Instrument\"")))
}

/// Le texte est quelque part dans ce fichier ; lu par morceaux.
fn contient(fichier: &Path, texte: &[u8]) -> bool {
    let Ok(mut f) = File::open(fichier) else { return false };
    let (mut tampon, mut garde) = (vec![0u8; 1 << 20], 0);
    while let Ok(n @ 1..) = f.read(&mut tampon[garde..]) {
        let fin = garde + n;
        let (premier, suite) = (texte[0], &texte[1..]);
        let mut la = &tampon[..fin];
        while let Some(i) = la.iter().position(|o| *o == premier) {
            la = &la[i + 1..];
            if la.starts_with(suite) {
                return true;
            }
        }
        garde = suite.len().min(fin);
        tampon.copy_within(fin - garde..fin, 0);
    }
    false
}

fn le_binaire(paquet: &Path) -> Option<PathBuf> {
    if paquet.is_file() {
        return Some(paquet.into());
    }
    // `MacOS`, `x86_64-win`, `x86_64-linux`…
    let du_code =
        |p: &PathBuf| p.extension().is_none() && p.file_name().is_some_and(|n| n == "MacOS" || n.to_string_lossy().contains('-'));
    let dossiers = fs::read_dir(paquet.join("Contents")).ok()?.flatten().map(|e| e.path()).filter(du_code);
    let fichier = |d: PathBuf| fs::read_dir(d).ok()?.flatten().map(|e| e.path()).find(|p| p.is_file());
    dossiers.filter(|p| p.is_dir()).find_map(fichier)
}

fn lire_vst3(chemin: &Path) -> Type {
    let identifiant = chemin.to_string_lossy().into_owned();
    let mut dit: Vec<Ligne> = vec![];
    if let Ok(c) = CString::new(identifiant.as_str()) {
        unsafe { hote::hote_paquet(c.as_ptr(), (&raw mut dit).cast(), noter) };
    }
    let (nom, fabricant) = dit.pop().map(|l| (l.0, l.1)).unwrap_or_default();
    let info = ["Contents/Resources/moduleinfo.json", "Contents/moduleinfo.json"];
    let info = info.iter().find_map(|i| fs::read_to_string(chemin.join(i)).ok()).unwrap_or_default();
    let ara = match info.is_empty() {
        false => info.contains("ARA Main Factory Class"),
        true => le_binaire(chemin).is_some_and(|b| contient(&b, b"ARA Main Factory")),
    };
    let du_fichier = || chemin.file_stem().unwrap_or_default().to_string_lossy().into_owned();
    Type {
        nom: if nom.is_empty() { du_fichier() } else { nom },
        fabricant,
        identifiant,
        format: VST3.into(),
        instrument: est_instrument(&info),
        ara,
    }
}

/// Cherche tout, en disant où il en est : (nom, faits, total). Le dernier trouvé est le premier rendu, comme dans l'app Swift.
pub fn chercher(mut dire: impl FnMut(&str, usize, usize)) -> Vec<Type> {
    let (unites, mut paquets) = (audio_units(), vec![]);
    for d in dossiers() {
        let de = paquets.len();
        vst3(&d, 6, &mut paquets);
        paquets[de..].sort();
    }
    let total = unites.len() + paquets.len();
    let mut l: Vec<Type> = Vec::with_capacity(total);
    for (nom, fabricant, identifiant, instrument) in unites {
        dire(&nom, l.len(), total);
        l.push(Type { nom, fabricant, identifiant, format: AU.into(), instrument, ara: false });
    }
    for p in paquets {
        dire(&p.file_stem().unwrap_or_default().to_string_lossy(), l.len(), total);
        l.push(lire_vst3(&p));
    }
    let mut vus = std::collections::HashSet::new();
    l.retain(|t| vus.insert((t.format.clone(), t.identifiant.clone())));
    l.reverse();
    l
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_bundle_says_what_it_is_without_being_loaded() {
        assert!(est_instrument(r#"{"Sub Categories": ["Fx"],}, {"Sub Categories": ["Instrument", "Synth",],}"#));
        assert!(!est_instrument(r#"{"Name": "Instrument", "Sub Categories": ["Fx"]}"#));
        let d = std::env::temp_dir().join(format!("objekat-catalogue-{}", std::process::id()));
        let paquet = d.join("Maison/Un.vst3");
        fs::create_dir_all(paquet.join("Contents/MacOS")).unwrap();
        fs::create_dir_all(d.join(".Cache.vst3")).unwrap();
        // À cheval sur deux lectures.
        let mut octets = vec![b'A'; (1 << 20) - 5];
        octets.extend(b"ARA Main Factory\0");
        fs::write(paquet.join("Contents/MacOS/Un"), octets).unwrap();
        let mut l = vec![];
        vst3(&d, 6, &mut l);
        assert_eq!(l, std::slice::from_ref(&paquet));
        let t = lire_vst3(&paquet);
        assert_eq!((t.nom.as_str(), t.ara, t.instrument), ("Un", true, false));
        fs::remove_dir_all(d).unwrap();
    }
}
