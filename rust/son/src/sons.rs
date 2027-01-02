//! Les fichiers son d'un projet : entiers en mémoire, ou lus par pages s'ils sont longs. Partagés entre la lecture et les rendus.

use crate::fichiers::Lecteur;
use moteur::api::OPSource;
use std::collections::HashMap;
use std::ffi::c_void;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, OnceLock};

/// Plus gros que ça une fois décodé, un WAV ou un AIFF reste sur le disque. Les autres formats ne se lisent pas par morceaux à l'image près.
fn seuil() -> i64 {
    static OCTETS: OnceLock<i64> = OnceLock::new();
    let lu = || std::env::var("OP_STREAM_MB").ok().and_then(|x| x.parse::<f64>().ok());
    *OCTETS.get_or_init(|| (lu().unwrap_or(4.0) * 1_048_576.0) as i64)
}

pub struct Son {
    pub frequence: f64,
    pub images: i64,
    canaux: Vec<Vec<f32>>,
    /// Lu par pages : au moteur, rendu à la fin.
    flux: *const c_void,
}

// Plus rien n'y change une fois ouvert ; le flux est fait pour plusieurs fils.
unsafe impl Send for Son {}
unsafe impl Sync for Son {}

impl Drop for Son {
    fn drop(&mut self) {
        if !self.flux.is_null() {
            unsafe { moteur::api::op_stream_release(self.flux.cast()) };
        }
    }
}

impl Son {
    pub fn ouvrir(chemin: &Path) -> Option<Self> {
        let mut lecteur = Lecteur::ouvrir(chemin)?;
        let (fiche, canaux) = (lecteur.fiche, lecteur.fiche.canaux.min(2) as usize);
        let par_pages = fiche.par_morceaux != 0 && fiche.images * canaux as i64 * 4 >= seuil() && fiche.images <= 1 << 36;
        let mut son = Self { frequence: fiche.frequence, images: fiche.images, canaux: vec![], flux: std::ptr::null() };
        if par_pages {
            let (disque, date) = etat(chemin);
            let long = Box::new(Long { chemin: chemin.into(), canaux, lu: Mutex::new((lecteur, date)) });
            son.flux =
                moteur::api::op_stream_create(fiche.images, canaux as i32, disque, lire, lacher, Box::into_raw(long).cast())
                    .cast();
            return Some(son);
        }
        let n = usize::try_from(fiche.images).ok().filter(|n| *n <= i32::MAX as usize)?;
        son.canaux = vec![vec![0.0; n]; canaux];
        let mut vers: Vec<&mut [f32]> = son.canaux.iter_mut().map(|c| &mut c[..]).collect();
        lecteur.lire(0, &mut vers);
        // Un NaN ou un infini dans le fichier passerait pour toujours dans l'état des effets.
        son.canaux.iter_mut().flatten().filter(|x| !x.is_finite()).for_each(|x| *x = 0.0);
        Some(son)
    }

    pub fn duree(&self) -> f64 {
        self.images as f64 / self.frequence
    }

    pub(crate) fn source(&self) -> OPSource {
        let canal = |c: usize| self.canaux.get(c).map_or(std::ptr::null(), |v| v.as_ptr());
        OPSource { ch: [canal(0), canal(1)], frames: self.images, sr: self.frequence, stream: self.flux.cast() }
    }

    /// Combien de morceaux le disque a refusés.
    pub(crate) fn refus(&self) -> u32 {
        if self.flux.is_null() { 0 } else { unsafe { moteur::api::op_stream_failed(self.flux.cast()) } }
    }
}

/// Un long fichier. Il reste ouvert : effacé ou remplacé, il garde le son qu'il avait, jusqu'à ce que l'app le relise.
struct Long {
    chemin: PathBuf,
    canaux: usize,
    lu: Mutex<(Lecteur, Etat)>,
}

type Etat = Option<(u64, u64, Option<std::time::SystemTime>)>;

/// Le disque d'un fichier, et ce qui dit qu'il a été réécrit sur place.
fn etat(chemin: &Path) -> (i64, Etat) {
    let Ok(m) = std::fs::metadata(chemin) else { return (0, None) };
    #[cfg(unix)]
    let (disque, numero) = {
        use std::os::unix::fs::MetadataExt;
        (m.dev() as i64, m.ino())
    };
    // La lettre ou le partage réseau : le numéro du volume demanderait d'ouvrir le fichier.
    #[cfg(windows)]
    let (disque, numero) = {
        use std::hash::{DefaultHasher, Hash, Hasher};
        let mut h = DefaultHasher::new();
        chemin.components().next().hash(&mut h);
        (h.finish() as i64, 0)
    };
    (disque, Some((numero, m.len(), m.modified().ok())))
}

impl Long {
    fn lire(&self, de: i64, n: i32, vers: *const *mut f32) -> bool {
        let mut lu = self.lu.lock().unwrap();
        let neuf = etat(&self.chemin).1;
        // Réécrit sur place : la taille des échantillons a pu changer, on relit l'en-tête avant la suite.
        let meme_fichier = neuf.zip(lu.1).is_some_and(|(a, b)| a.0 == b.0);
        if meme_fichier && neuf != lu.1 {
            match Lecteur::ouvrir(&self.chemin).filter(|l| l.fiche.canaux.min(2) as usize == self.canaux) {
                Some(l) => *lu = (l, neuf),
                None => return false,
            }
        }
        unsafe { lu.0.lire_brut(de, n, vers, self.canaux as i32) }
    }
}

extern "C" fn lire(l: *mut c_void, de: i64, n: i32, vers: *const *mut f32) -> i32 {
    i32::from(unsafe { &*l.cast::<Long>() }.lire(de, n, vers))
}

extern "C" fn lacher(l: *mut c_void) {
    drop(unsafe { Box::from_raw(l.cast::<Long>()) });
}

/// Ceux qui sont ouverts, par chemin. Un fichier illisible n'est pas retenu : il sera peut-être là la fois suivante.
#[derive(Clone, Default)]
pub struct Sons(Arc<Mutex<HashMap<String, Arc<Son>>>>);

impl Sons {
    pub fn prendre(&self, chemin: &str) -> Option<Arc<Son>> {
        if objekat_systeme::disques::est_ferme(Path::new(chemin)) {
            return None;
        }
        if let Some(s) = self.0.lock().unwrap().get(chemin) {
            return Some(s.clone());
        }
        let son = Arc::new(Son::ouvrir(Path::new(chemin))?);
        self.0.lock().unwrap().insert(chemin.into(), son.clone());
        Some(son)
    }

    /// Le fichier a changé : le prochain graphe le relit. L'ancien reste à qui le joue encore.
    pub fn oublier(&self, chemin: &str) {
        self.0.lock().unwrap().remove(chemin);
    }

    /// Ce que plus aucun graphe ne joue s'en va, et son fichier se referme : un disque dont un fichier est ouvert ne s'éjecte pas.
    pub fn balayer(&self) {
        self.0.lock().unwrap().retain(|_, s| Arc::strong_count(s) > 1);
    }
}
