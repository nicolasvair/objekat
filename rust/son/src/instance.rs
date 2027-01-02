//! Un plugin ouvert (`hote/plugins.cpp`).

use crate::fil;
use crate::hote::{self, FicheDePlugin};
use objekat_modele::etat::Etat;
use objekat_modele::internes::{self, Interne};
use std::ffi::{CStr, CString, c_char, c_void};
use std::ptr::NonNull;
use std::sync::atomic::{AtomicU64, Ordering::Relaxed};
use std::sync::{Arc, Mutex};

/// Ce que `nouvelles` dit.
pub const ETAT: u32 = 1;
pub const REGLE: u32 = 2;
pub const FORME: u32 = 4;

/// Lequel, et comment.
#[derive(Clone, Debug)]
pub struct Demande {
    pub format: String,
    pub identifiant: String,
    pub nom: String,
    pub instrument: bool,
    /// Aucun : il vient d'être posé, à ses réglages d'usine.
    pub etat: Option<Etat>,
    pub frequence: f64,
    pub bloc: usize,
    pub hors_temps: bool,
    /// Une main le pose : en stéréo s'il l'accepte (M-LIE-08).
    pub en_stereo: bool,
}

/// Les entrées et les sorties du bus principal.
pub type Largeur = (i32, i32);

/// Ce qu'une instance rend pour être gardé dans le projet.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Lu {
    octets: Vec<u8>,
    largeur: Vec<u8>,
    nom: String,
    maison: String,
    programme: Option<i32>,
}

/// Un réglage d'un plugin externe.
#[derive(Clone, Debug, PartialEq)]
pub struct Reglage {
    /// Son rang dans le plugin.
    pub rang: i32,
    pub nom: String,
    pub valeur: f32,
    pub defaut: f32,
    pub texte: String,
}

/// Un des bus d'un plugin, tel qu'il est ouvert.
#[derive(Clone, Debug, PartialEq)]
pub struct Bus {
    pub rang: i32,
    pub canaux: i32,
    pub allume: bool,
    pub allume_d_usine: bool,
    pub nom: String,
    pub forme: String,
}

/// Fermée sur le fil principal quand plus personne ne la tient.
pub struct Instance {
    la: NonNull<c_void>,
    /// Jamais deux fois le même.
    pub serie: u64,
    pub interne: Option<&'static Interne>,
}

/// Une instance prête à jouer, et ce qu'elle dit d'elle-même. La même tant que sa latence ne change pas.
#[derive(Clone, Debug)]
pub struct Ouverte {
    pub quoi: Arc<Instance>,
    pub fiche: FicheDePlugin,
}

impl PartialEq for Ouverte {
    fn eq(&self, b: &Self) -> bool {
        self.quoi.serie == b.quoi.serie && self.fiche == b.fiche
    }
}

/// Plus large, un plugin n'a pas de place dans la chaîne.
const CANAUX: i32 = 16;

impl Ouverte {
    pub fn de(quoi: Arc<Instance>) -> Self {
        let fiche = quoi.fiche();
        Self { quoi, fiche }
    }

    pub fn a_sa_place(&self) -> bool {
        self.fiche.entrees <= CANAUX && self.fiche.sorties <= CANAUX
    }
}

impl std::fmt::Debug for Instance {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "instance {}", self.serie)
    }
}

// Ce qui n'est pas permis de partout se fait sur le fil principal.
unsafe impl Send for Instance {}
unsafe impl Sync for Instance {}

fn c(t: &str) -> CString {
    CString::new(t.replace('\0', "")).unwrap_or_default()
}

pub(crate) fn mot(p: *const c_char) -> String {
    unsafe { CStr::from_ptr(p) }.to_string_lossy().into_owned()
}

pub(crate) extern "C" fn noter_octets(vers: *mut c_void, octets: *const c_void, n: i64) {
    if n > 0 {
        let lus = unsafe { std::slice::from_raw_parts(octets.cast::<u8>(), n as usize) };
        unsafe { &mut *vers.cast::<Vec<u8>>() }.extend_from_slice(lus);
    }
}

extern "C" fn noter_attribut(vers: *mut c_void, cle: *const c_char, valeur: *const c_char) {
    unsafe { &mut *vers.cast::<Vec<(String, String)>>() }.push((mot(cle), mot(valeur)));
}

extern "C" fn noter_reglage(vers: *mut c_void, rang: i32, nom: *const c_char, valeur: f32, defaut: f32, texte: *const c_char) {
    let r = Reglage { rang, nom: mot(nom), valeur, defaut, texte: mot(texte) };
    unsafe { &mut *vers.cast::<Vec<Reglage>>() }.push(r);
}

extern "C" fn noter_bus(
    vers: *mut c_void,
    rang: i32,
    canaux: i32,
    allume: i32,
    d_usine: i32,
    nom: *const c_char,
    forme: *const c_char,
) {
    let b = Bus { rang, canaux, allume: allume != 0, allume_d_usine: d_usine != 0, nom: mot(nom), forme: mot(forme) };
    unsafe { &mut *vers.cast::<Vec<Bus>>() }.push(b);
}

/// L'état d'un plugin jamais ouvert dans ce projet : sa description exacte. Rien : il n'est pas sur cette machine.
fn decrire(d: &Demande) -> Option<Etat> {
    let (format, identifiant, nom) = (c(&d.format), c(&d.identifiant), c(&d.nom));
    let mut dits: Vec<(String, String)> = vec![];
    let la = unsafe {
        let vers = (&raw mut dits).cast();
        hote::hote_plugin_decrire(format.as_ptr(), identifiant.as_ptr(), nom.as_ptr(), vers, noter_attribut)
    };
    let mut e = Etat::default();
    dits.into_iter().for_each(|(k, v)| e.poser(&k, v));
    (la != 0).then_some(e)
}

impl Instance {
    fn de(d: &hote::Demande, interne: Option<&'static Interne>) -> Result<Self, String> {
        static SERIES: AtomicU64 = AtomicU64::new(1);
        let mut faute = [0u8; 400];
        let la = unsafe { hote::hote_plugin_ouvrir(d, faute.as_mut_ptr().cast(), faute.len() as i32) };
        let dite = || CStr::from_bytes_until_nul(&faute).unwrap_or_default().to_string_lossy().into_owned();
        Ok(Self { la: NonNull::new(la).ok_or_else(dite)?, serie: SERIES.fetch_add(1, Relaxed), interne })
    }

    /// Un effet d'Objekat ; rien s'il n'a pas d'instance. Sur n'importe quel fil.
    pub fn interne(i: &'static Interne, etat: Option<&Etat>, frequence: f64) -> Option<Self> {
        (!i.dans_le_graphe).then_some(())?;
        let (identifiant, valeurs) = (c(i.id), i.valeurs(etat));
        let d = hote::Demande {
            format: c"".as_ptr(),
            identifiant: identifiant.as_ptr(),
            nom: c"".as_ptr(),
            unique: 0,
            ancien: 0,
            instrument: 0,
            programme: 0,
            hors_temps: 0,
            bloc: 0,
            frequence,
            etat: std::ptr::null(),
            largeur: std::ptr::null(),
            n_etat: 0,
            n_largeur: 0,
            reglages: valeurs.as_ptr(),
            n_reglages: valeurs.len() as i32,
        };
        Self::de(&d, Some(i)).ok()
    }

    /// Ouvre un plugin de la machine, et rend l'état d'où il part. Sur le fil principal.
    pub(crate) fn externe(d: &Demande) -> Result<(Self, Etat), String> {
        let (i, etat) = Self::externe_tel_quel(d)?;
        if d.en_stereo && !d.instrument && i.largeur() != (2, 2) {
            let autre = i.variante((2, 2)).and_then(|v| i.a_cette_largeur(d, &etat, &v, (2, 2)));
            return Ok((autre.unwrap_or(i), etat));
        }
        Ok((i, etat))
    }

    fn externe_tel_quel(d: &Demande) -> Result<(Self, Etat), String> {
        let etat = d.etat.clone().or_else(|| decrire(d)).ok_or("this plugin is not installed")?;
        let (format, identifiant) = (c(&d.format), c(&d.identifiant));
        // Un VST3 peut en contenir plusieurs, et son fichier s'appeler autrement.
        let nom = c(etat.get("name").filter(|_| d.format == "VST3").unwrap_or(&d.nom));
        let (octets, largeur) = (etat.octets(), etat.largeur().unwrap_or_default());
        let demande = hote::Demande {
            format: format.as_ptr(),
            identifiant: identifiant.as_ptr(),
            nom: nom.as_ptr(),
            unique: etat.hexa("uniqueId"),
            ancien: etat.hexa("uid"),
            instrument: i32::from(d.instrument),
            programme: etat.nombre("programNum").unwrap_or(0.0) as i32,
            hors_temps: i32::from(d.hors_temps),
            bloc: d.bloc as i32,
            frequence: d.frequence,
            etat: octets.as_ptr().cast(),
            largeur: largeur.as_ptr().cast(),
            n_etat: octets.len() as i64,
            n_largeur: largeur.len() as i64,
            reglages: std::ptr::null(),
            n_reglages: 0,
        };
        Ok((Self::de(&demande, None)?, etat))
    }

    /// Une autre du même plugin, dans le même état et à cette largeur ; rien s'il ne la prend pas finalement. `etat` : ce que le projet sait de
    /// lui. Sur le fil principal.
    pub(crate) fn a_cette_largeur(&self, d: &Demande, etat: &Etat, bus: &[u8], voulue: Largeur) -> Option<Self> {
        let mut etat = etat.clone();
        self.lire().noter(&mut etat, &d.identifiant);
        etat.poser_largeur(bus);
        let (neuve, _) = Self::externe_tel_quel(&Demande { etat: Some(etat), ..d.clone() }).ok()?;
        (neuve.largeur() == voulue).then_some(neuve)
    }

    /// Les entrées et les sorties de son bus principal.
    pub fn largeur(&self) -> Largeur {
        let f = self.fiche();
        (f.entrees_principales, f.sorties_principales)
    }

    /// Ses bus tels que l'état les garde.
    pub(crate) fn bus(&self) -> Vec<u8> {
        self.lire().largeur
    }

    /// Ses bus à cette autre largeur, s'il l'accepte.
    pub(crate) fn variante(&self, (entrees, sorties): Largeur) -> Option<Vec<u8>> {
        let mut out: Vec<u8> = vec![];
        let dire = || unsafe { hote::hote_plugin_variante(self.ici(), entrees, sorties, (&raw mut out).cast(), noter_octets) };
        fil::sur(dire);
        (!out.is_empty()).then_some(out)
    }

    pub fn les_bus(&self, entrees: bool) -> Vec<Bus> {
        let mut out: Vec<Bus> = vec![];
        fil::sur(|| unsafe { hote::hote_plugin_bus(self.ici(), i32::from(entrees), (&raw mut out).cast(), noter_bus) });
        out
    }

    /// Son propre interrupteur le contourne.
    pub fn contourne(&self) -> bool {
        self.interne.is_none() && fil::sur(|| unsafe { hote::hote_plugin_contourne(self.ici()) }) != 0
    }

    pub(crate) fn ici(&self) -> *mut c_void {
        self.la.as_ptr()
    }

    /// Ce qui est arrivé depuis la dernière fois : [`ETAT`], [`REGLE`], [`FORME`].
    pub fn nouvelles(&self) -> u32 {
        unsafe { hote::hote_plugin_nouvelles(self.ici()) }
    }

    pub fn fiche(&self) -> FicheDePlugin {
        let mut f = FicheDePlugin::default();
        let mut lire = || unsafe { hote::hote_plugin_fiche(self.ici(), &mut f) };
        if self.interne.is_some() {
            lire()
        } else {
            fil::sur(lire)
        };
        f
    }

    /// Ce qu'un effet d'Objekat doit jouer.
    pub fn regler(&self, valeurs: &[f32]) {
        let change = |(k, v): &(usize, &f32)| unsafe { hote::hote_plugin_lire(self.ici(), *k as i32) } != **v;
        for (k, v) in valeurs.iter().enumerate().filter(change) {
            unsafe { hote::hote_plugin_poser(self.ici(), k as i32, *v) };
        }
    }

    /// Ses réglages pilotables. Un plugin externe seulement.
    pub fn reglages(&self, textes: bool) -> Vec<Reglage> {
        let mut out: Vec<Reglage> = vec![];
        fil::sur(|| unsafe {
            hote::hote_plugin_reglages(self.ici(), i32::from(textes), (&raw mut out).cast(), noter_reglage);
        });
        out
    }

    /// De 0 à 1.
    pub fn poser(&self, rang: i32, valeur: f32) {
        fil::sur(|| unsafe { hote::hote_plugin_poser(self.ici(), rang, valeur) });
    }

    /// Sur le fil principal.
    pub(crate) fn lire(&self) -> Lu {
        let (mut l, mut noms): (Lu, Vec<(String, String)>) = Default::default();
        let mut f = FicheDePlugin::default();
        unsafe {
            hote::hote_plugin_etat(self.ici(), (&raw mut l.octets).cast(), noter_octets);
            hote::hote_plugin_largeur(self.ici(), (&raw mut l.largeur).cast(), noter_octets);
            hote::hote_plugin_nom(self.ici(), (&raw mut noms).cast(), noter_attribut);
            hote::hote_plugin_fiche(self.ici(), &mut f);
        }
        (l.nom, l.maison) = noms.pop().unwrap_or_default();
        l.programme = (f.programmes > 0).then_some(f.programme);
        l
    }

    /// L'état binaire, tel qu'il est maintenant.
    pub fn octets(&self) -> Vec<u8> {
        let mut out: Vec<u8> = vec![];
        fil::sur(|| unsafe { hote::hote_plugin_etat(self.ici(), (&raw mut out).cast(), noter_octets) });
        out
    }

    /// Pose un état ; celui qu'il a déjà n'est pas reposé.
    pub fn reprendre(&self, e: &Etat) {
        let (octets, programme) = (e.octets(), e.nombre("programNum"));
        if !octets.is_empty() {
            let (n, avec, k) = (octets.len() as i64, i32::from(programme.is_some()), programme.unwrap_or(0.0) as i32);
            fil::sur(|| unsafe { hote::hote_plugin_etat_poser(self.ici(), octets.as_ptr().cast(), n, avec, k) });
        }
    }

    /// Pour les essais : il s'annonce changé sans l'être.
    pub fn redire(&self, reglages: bool) {
        fil::sur(|| unsafe { hote::hote_plugin_redire(self.ici(), i32::from(reglages)) });
    }

    /// Une autre carte. Plus personne ne la joue à cet instant.
    pub(crate) fn preparer(&self, frequence: f64, bloc: usize) {
        fil::sur(|| unsafe { hote::hote_plugin_preparer(self.ici(), frequence, bloc as i32) });
    }
}

impl Drop for Instance {
    fn drop(&mut self) {
        struct A(*mut c_void);
        unsafe impl Send for A {}
        let a = A(self.ici());
        if self.interne.is_some() {
            return unsafe { hote::hote_plugin_fermer(a.0) };
        }
        fil::poster(move || {
            let a = a;
            unsafe { hote::hote_plugin_fermer(a.0) }
        });
    }
}

impl Lu {
    pub(crate) fn octets(&self) -> &[u8] {
        &self.octets
    }

    /// Ce que l'état devient. Un plugin qui ne rend rien (encore) garde le dernier connu.
    pub(crate) fn noter(&self, e: &mut Etat, identifiant: &str) {
        if self.octets.is_empty() {
            return;
        }
        e.poser("manufacturer", self.maison.as_str());
        e.poser("name", self.nom.as_str());
        if e.get("filename").is_none() {
            e.poser("filename", identifiant);
        }
        if let Some(k) = self.programme {
            e.poser("programNum", k.to_string());
        }
        e.poser_octets(&self.octets);
        e.poser_largeur(&self.largeur);
    }
}

/// Celui qu'un plugin lit quand rien ne joue.
pub(crate) fn tempo(bpm: f64) {
    unsafe { hote::hote_tempo(bpm) };
}

/// `f` : la latence d'un plugin a changé. Appelé sur le fil principal.
pub(crate) fn ecouter_les_formes(f: Arc<dyn Fn() + Send + Sync>) {
    static QUI: Mutex<Option<Arc<dyn Fn() + Send + Sync>>> = Mutex::new(None);
    extern "C" fn dire() {
        let f = QUI.lock().unwrap().clone();
        f.iter().for_each(|f| f());
    }
    *QUI.lock().unwrap() = Some(f);
    unsafe { hote::hote_forme(dire) };
}

/// Un effet d'Objekat de ce nom, pour les essais et les chaînes.
pub fn effet(id: &str, etat: Option<&Etat>, frequence: f64) -> Option<Arc<Instance>> {
    Instance::interne(internes::trouver(id)?, etat, frequence).map(Arc::new)
}
