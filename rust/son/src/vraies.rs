//! Les vraies cartes (`hote/cartes.cpp`). JUCE les mène depuis le fil principal : chaque appel y passe, et y attend son tour.

use crate::cartes::{Carte, Demande, Entree, Fiche, Machine};
use crate::hote;
use crate::lecture::Sortie;
use std::ffi::{CStr, CString, c_char, c_void};
use std::ptr::NonNull;
use std::sync::Arc;

/// Les sorties qu'on ouvre : toutes, jusque-là.
const SORTIES: i32 = 64;
type Averti = dyn Fn() + Send + Sync;

/// Fait tourner le fil principal pendant que `f` travaille sur un autre, et rend ce qu'il a rendu.
pub fn avec_le_fil_principal<T: Send>(f: impl FnOnce() -> T + Send) -> T {
    struct Fin;
    impl Drop for Fin {
        fn drop(&mut self) {
            unsafe { hote::hote_boucle_finir() }; // même si `f` panique : sinon l'app ne finirait jamais
        }
    }
    unsafe { hote::hote_boucle_preparer() };
    std::thread::scope(|s| {
        let modele = std::thread::Builder::new().name("modèle".into());
        let modele = modele.spawn_scoped(s, move || {
            let _fin = Fin;
            f()
        });
        unsafe { hote::hote_boucle() };
        modele.expect("le système donne un fil").join().unwrap_or_else(|e| std::panic::resume_unwind(e))
    })
}

extern "C" fn prevenir(qui: *mut c_void) {
    unsafe { (*qui.cast::<Arc<Averti>>())() }
}

/// La machine telle que le système la montre. Seulement sous [`avec_le_fil_principal`].
pub struct Vraies {
    machine: NonNull<c_void>,
    /// Une adresse qui ne bouge pas, pour le C++.
    averti: Box<Arc<Averti>>,
}

// Tout ce qui touche à JUCE se fait sur son fil.
unsafe impl Send for Vraies {}

type Ligne = (String, String, usize);

extern "C" fn noter(vers: *mut c_void, nom: *const c_char, uid: *const c_char, canaux: i32) {
    let mot = |p| unsafe { CStr::from_ptr(p) }.to_string_lossy().into_owned();
    unsafe { &mut *vers.cast::<Vec<Ligne>>() }.push((mot(nom), mot(uid), canaux.max(0) as usize));
}

impl Vraies {
    /// `averti` : des cartes vont et viennent, ou celle qui est ouverte a changé. Appelé d'un autre fil.
    pub fn nouvelles(averti: impl Fn() + Send + Sync + 'static) -> Option<Self> {
        let averti: Box<Arc<Averti>> = Box::new(Arc::new(averti));
        let machine = unsafe { hote::hote_machine_ouvrir(prevenir, (&raw const *averti).cast_mut().cast()) };
        Some(Self { machine: NonNull::new(machine)?, averti })
    }

    fn lister(&self) -> (Vec<Ligne>, i32) {
        let mut l: Vec<Ligne> = vec![];
        let n = unsafe { hote::hote_sorties(self.machine.as_ptr(), (&raw mut l).cast(), noter) };
        (l, n)
    }
}

impl Drop for Vraies {
    fn drop(&mut self) {
        unsafe { hote::hote_machine_fermer(self.machine.as_ptr()) };
    }
}

impl Machine for Vraies {
    fn sorties(&self) -> Vec<String> {
        self.lister().0.into_iter().map(|l| l.0).collect()
    }

    fn du_systeme(&self) -> Option<String> {
        let (l, n) = self.lister();
        l.into_iter().nth(usize::try_from(n).ok()?).map(|l| l.0)
    }

    fn entrees(&self, sortie: Option<&str>) -> Vec<Entree> {
        let (mut l, nom): (Vec<Ligne>, _) = (vec![], CString::new(sortie.unwrap_or_default()).unwrap_or_default());
        let meme = unsafe { hote::hote_entrees(self.machine.as_ptr(), nom.as_ptr(), (&raw mut l).cast(), noter) };
        let entree = |(k, (nom, uid, canaux)): (usize, Ligne)| Entree { uid, nom, canaux, la_sortie: k as i32 == meme };
        l.into_iter().enumerate().map(entree).collect()
    }

    fn ouvrir(&self, nom: &str, demande: Demande) -> Result<Box<dyn Carte>, String> {
        let (en_c, mut faute) = (CString::new(nom).map_err(|e| e.to_string())?, [0u8; 300]);
        let averti = Box::new((*self.averti).clone());
        let carte = unsafe {
            hote::hote_carte_ouvrir(
                self.machine.as_ptr(),
                en_c.as_ptr(),
                SORTIES,
                demande.frequence.unwrap_or(0.0),
                demande.bloc.unwrap_or(0) as i32,
                prevenir,
                (&raw const *averti).cast_mut().cast(),
                faute.as_mut_ptr().cast(),
                faute.len() as i32,
            )
        };
        let dite = || CStr::from_bytes_until_nul(&faute).unwrap_or_default().to_string_lossy().into_owned();
        let carte = NonNull::new(carte).ok_or_else(dite)?;
        let (mut canaux, mut frequences, mut blocs): (Vec<Ligne>, _, _) = (vec![], [0.0; 64], [0; 64]);
        let (mut nf, mut nb) = (0, 0);
        unsafe {
            let (f, b) = (frequences.as_mut_ptr(), blocs.as_mut_ptr());
            hote::hote_carte_offre(carte.as_ptr(), (&raw mut canaux).cast(), noter, f, &mut nf, b, &mut nb, 64);
        }
        let fiche = Fiche {
            nom: nom.into(),
            genre: if cfg!(windows) {
                "Windows Audio"
            } else if cfg!(target_os = "macos") {
                "CoreAudio"
            } else {
                "ALSA"
            }
            .into(),
            canaux: canaux.into_iter().map(|l| l.0).collect(),
            frequences: frequences[..nf as usize].to_vec(),
            blocs: blocs[..nb as usize].iter().map(|b| *b as usize).collect(),
            ..Fiche::default()
        };
        Ok(Box::new(Vraie { carte, fiche, _averti: averti, sortie: None }))
    }
}

struct Vraie {
    carte: NonNull<c_void>,
    fiche: Fiche,
    _averti: Box<Arc<Averti>>,
    sortie: Option<Box<Sortie>>,
}
unsafe impl Send for Vraie {}

/// Le fil de la carte.
extern "C" fn rappeler(sortie: *mut c_void, vers: *const *mut f32, canaux: i32, n: i32) {
    unsafe { (*sortie.cast::<Sortie>()).rappel(std::slice::from_raw_parts(vers, canaux as usize), n as usize) }
}

impl Carte for Vraie {
    fn fiche(&self) -> Fiche {
        let mut e = hote::EtatDeCarte::default();
        unsafe { hote::hote_carte_etat(self.carte.as_ptr(), &mut e) };
        Fiche {
            frequence: e.frequence,
            bloc: e.bloc as usize,
            sorties: e.sorties as usize,
            latence: e.latence as usize,
            marche: e.marche != 0,
            ..self.fiche.clone()
        }
    }

    fn jouer(&mut self, sortie: Sortie) {
        let sortie = self.sortie.insert(Box::new(sortie));
        unsafe { hote::hote_carte_jouer(self.carte.as_ptr(), rappeler, (&raw mut **sortie).cast()) };
    }
}

impl Drop for Vraie {
    fn drop(&mut self) {
        unsafe { hote::hote_carte_fermer(self.carte.as_ptr()) };
    }
}
