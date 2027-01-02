//! Ce qui est en C++ : JUCE pour les fichiers (`hote/fichiers.cpp`) et les cartes (`hote/cartes.cpp`), et les tables de sinc.

use moteur::api::{OPMidi, OPPoint, OPTick};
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

/// Ce qu'il faut pour ouvrir un plugin. `format` vide : un effet d'Objekat, réglé par `reglages`.
#[repr(C)]
pub struct Demande {
    pub format: *const c_char,
    pub identifiant: *const c_char,
    pub nom: *const c_char,
    pub unique: i32,
    pub ancien: i32,
    pub instrument: i32,
    pub programme: i32,
    pub hors_temps: i32,
    pub bloc: i32,
    pub frequence: f64,
    pub etat: *const c_void,
    pub largeur: *const c_void,
    pub n_etat: i64,
    pub n_largeur: i64,
    pub reglages: *const f32,
    pub n_reglages: i32,
}

#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct FicheDePlugin {
    /// Ce qu'il sonne encore après la fin, en secondes.
    pub queue: f64,
    pub latence: i32,
    pub entrees: i32,
    pub sorties: i32,
    pub entrees_principales: i32,
    pub sorties_principales: i32,
    pub programmes: i32,
    pub programme: i32,
    pub reglages: i32,
}

/// Un bus d'un plugin : rang, canaux, allumé, allumé d'usine, nom, disposition.
pub type UnBus = extern "C" fn(*mut c_void, i32, i32, i32, i32, *const c_char, *const c_char);

/// Où en est la tête, pour le plugin qui joue. `noire`, `mesure` : sa place, et celle où sa mesure a commencé.
#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Moment {
    pub tempo: f64,
    pub secondes: f64,
    pub noire: f64,
    pub mesure: f64,
    pub image: i64,
    pub temps: i32,
    pub unite: i32,
    pub joue: i32,
    pub _rien: i32,
}

#[repr(C)]
pub struct CourbeDeVoie {
    pub rang: i32,
    pub n: i32,
    pub points: *const OPPoint,
}

/// Un plugin à sa place dans une chaîne. Le moteur donne `valeur` : le C++ ne connaît pas ses noms.
#[repr(C)]
pub struct ReglageDeVoie {
    pub entree_db: f32,
    pub sortie_db: f32,
    pub sec: f32,
    pub mouille: f32,
    pub instrument: i32,
    pub repli: i32,
    pub courbes: i32,
    pub _rien: i32,
    pub suite: *const CourbeDeVoie,
    pub valeur: unsafe extern "C" fn(*const OPPoint, i32, f64) -> f32,
    pub frequence: f64,
}

pub type Octets = extern "C" fn(*mut c_void, *const c_void, i64);
pub type Attribut = extern "C" fn(*mut c_void, *const c_char, *const c_char);
pub type Reglage = extern "C" fn(*mut c_void, i32, *const c_char, f32, f32, *const c_char);
pub type Trouve = extern "C" fn(*mut c_void, *const c_char, *const c_char, *const c_char, i32);
pub type Averti = extern "C" fn(*mut c_void);
pub type Rappel = extern "C" fn(*mut c_void, *const *mut f32, i32, i32);
pub type Nomme = extern "C" fn(*mut c_void, *const c_char, *const c_char, i32);

unsafe extern "C" {
    pub fn hote_fil(f: extern "C" fn(*mut c_void), quoi: *mut c_void, attendre: i32);
    pub fn hote_audio_units(qui: *mut c_void, dire: Trouve);
    pub fn hote_paquet(chemin: *const c_char, qui: *mut c_void, dire: Trouve);
    pub fn hote_dossiers_vst3(qui: *mut c_void, dire: Octets);
    pub fn hote_plugin_decrire(
        format: *const c_char,
        identifiant: *const c_char,
        nom: *const c_char,
        qui: *mut c_void,
        dire: Attribut,
    ) -> i32;
    pub fn hote_plugin_ouvrir(d: *const Demande, pourquoi: *mut c_char, place: i32) -> *mut c_void;
    pub fn hote_plugin_fermer(i: *mut c_void);
    pub fn hote_plugin_nouvelles(i: *mut c_void) -> u32;
    pub fn hote_plugin_redire(i: *mut c_void, reglages: i32);
    pub fn hote_plugin_fiche(i: *mut c_void, f: *mut FicheDePlugin);
    pub fn hote_plugin_reglages(i: *mut c_void, textes: i32, qui: *mut c_void, dire: Reglage);
    pub fn hote_plugin_lire(i: *mut c_void, k: i32) -> f32;
    pub fn hote_plugin_poser(i: *mut c_void, k: i32, v: f32);
    pub fn hote_plugin_etat(i: *mut c_void, qui: *mut c_void, dire: Octets);
    pub fn hote_plugin_etat_poser(i: *mut c_void, octets: *const c_void, n: i64, avec_programme: i32, k: i32) -> i32;
    pub fn hote_plugin_largeur(i: *mut c_void, qui: *mut c_void, dire: Octets);
    pub fn hote_plugin_variante(i: *mut c_void, entrees: i32, sorties: i32, qui: *mut c_void, dire: Octets);
    pub fn hote_plugin_bus(i: *mut c_void, entrees: i32, qui: *mut c_void, dire: UnBus);
    pub fn hote_plugin_contourne(i: *mut c_void) -> i32;
    pub fn hote_plugin_nom(i: *mut c_void, qui: *mut c_void, dire: Attribut);
    pub fn hote_plugin_preparer(i: *mut c_void, frequence: f64, bloc: i32);
    pub fn hote_tempo(t: f64);
    pub fn hote_forme(f: extern "C" fn());
    pub fn hote_voie(i: *mut c_void, r: *const ReglageDeVoie) -> *mut c_void;
    pub fn hote_voie_fermer(v: *mut c_void);
    pub fn hote_voie_jouer(
        v: *mut c_void,
        quand: *const Moment,
        ch: *const *mut f32,
        key: *const *const f32,
        n: i32,
        notes: *const OPMidi,
        n_notes: i32,
        pas: *const OPTick,
        n_pas: i32,
    );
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
