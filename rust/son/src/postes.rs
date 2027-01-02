//! Qui calcule quoi. D'ordinaire le fil de la séance fait tout. Avec plusieurs étages (« Latence complexe »), chacun a son fil, car un gros
//! bloc ne doit pas faire attendre un petit, et celui de la séance ne fait plus que commander. Le fil de la carte ne prend jamais de verrou.

use crate::etat::Etage;
use crate::fils::{sans_minuscules, temps_reel};
use crate::graphe::Graphe;
use crate::seance::Echange;
use std::ptr::null_mut;
use std::sync::atomic::{AtomicBool, AtomicI64, AtomicU64, Ordering::*};
use std::sync::{Mutex, MutexGuard, OnceLock};
use std::thread::Thread;
use std::time::Instant;

/// Autant que de blocs possibles, d'une image à 2048.
pub const ETAGES: usize = 12;
/// Le pas des demandes au disque, et l'avance qu'elles prennent, en secondes.
pub const PAS: i64 = 4096;
const AVANCE: f64 = 2.0;
pub const NULLE_PART: i64 = i64::MIN;

/// Ce que coûte un bloc, en moyenne qui suit.
#[derive(Clone, Copy, Default)]
pub struct Cout {
    pub ms: f64,
    pub n: u32,
}

impl Cout {
    fn ajouter(&mut self, ms: f64) {
        self.n = self.n.saturating_add(1);
        self.ms += (1.0 / f64::from(self.n)).max(0.05) * (ms - self.ms);
    }
}

/// Ce qu'un étage calcule. On n'y touche que verrou tenu.
pub struct Palier {
    graphe: *mut Graphe,
    pub bloc: i64,
    pub amorce: i64,
    /// Jusqu'où le disque a été sollicité.
    pub demande: i64,
    pub a_l_arret: Cout,
    pub en_marche: Cout,
    gauche: Vec<f32>,
    droite: Vec<f32>,
}

// L'adresse est celle d'un état que la séance garde.
unsafe impl Send for Palier {}

impl Palier {
    pub fn viser(&mut self, e: &mut Etage) {
        self.graphe = &raw mut e.graphe;
        self.bloc = e.bloc as i64;
        self.amorce = i64::from(e.graphe.amorce()) * self.bloc;
        self.gauche.resize(e.bloc, 0.0);
        self.droite.resize(e.bloc, 0.0);
    }

    pub fn graphe(&self) -> *mut Graphe {
        self.graphe
    }

    /// Un étage dont on n'a rien mesuré coûte ce que coûtait celui-là, à la taille de son bloc.
    pub fn estimer(&mut self, (arret, marche, bloc): (Cout, Cout, i64)) {
        let echelle = self.bloc as f64 / bloc.max(1) as f64;
        self.a_l_arret = Cout { ms: arret.ms * echelle, n: arret.n.min(1) };
        self.en_marche = Cout { ms: marche.ms * echelle, n: marche.n.min(1) };
    }

    pub fn couts(&self) -> (Cout, Cout, i64) {
        (self.a_l_arret, self.en_marche, self.bloc)
    }

    /// Deux morceaux par bloc au plus : tout redemander d'un coup après un geste prendrait le temps de calculer ce qui presse.
    fn demander(&mut self, fait: i64, frequence: f64) {
        self.demande = self.demande.max(fait);
        for _ in 0..2 {
            if self.demande < fait + (AVANCE * frequence) as i64 {
                unsafe { (*self.graphe).demander(None, self.demande, PAS) };
                self.demande += PAS;
            }
        }
    }
}

/// La place d'un étage : ce que les autres fils en voient.
pub struct Poste {
    palier: Mutex<Palier>,
    /// La séance veut le verrou : son fil lui laisse la place.
    tenu: AtomicBool,
    pub bloc: AtomicI64,
    /// Jusqu'où c'est calculé, et où s'arrêter pour un raccord.
    pub fait: AtomicI64,
    pub arret: AtomicI64,
    /// Un bloc, en microsecondes : en moyenne, et le pire.
    pub cout: AtomicU64,
    pub pire: AtomicU64,
    pub fil: OnceLock<Thread>,
}

impl Default for Poste {
    fn default() -> Self {
        let palier = Palier {
            graphe: null_mut(),
            bloc: 0,
            amorce: 0,
            demande: NULLE_PART,
            a_l_arret: Cout::default(),
            en_marche: Cout::default(),
            gauche: vec![],
            droite: vec![],
        };
        Self {
            palier: Mutex::new(palier),
            tenu: AtomicBool::new(false),
            bloc: AtomicI64::new(0),
            fait: AtomicI64::new(0),
            arret: AtomicI64::new(i64::MAX),
            cout: AtomicU64::new(0),
            pire: AtomicU64::new(0),
            fil: OnceLock::new(),
        }
    }
}

impl Poste {
    pub fn reveiller(&self) {
        if let Some(f) = self.fil.get() {
            f.unpark();
        }
    }
}

/// Des étages à l'arrêt, le temps d'y toucher.
pub struct Tenue<'a> {
    pub paliers: Vec<MutexGuard<'a, Palier>>,
    postes: &'a [Poste],
}

impl Drop for Tenue<'_> {
    fn drop(&mut self) {
        self.postes.iter().for_each(|p| p.tenu.store(false, Release));
        self.paliers.clear();
        self.postes.iter().for_each(Poste::reveiller);
    }
}

impl Echange {
    pub fn tenir(&self, lesquels: std::ops::Range<usize>) -> Tenue<'_> {
        let postes = &self.postes[lesquels];
        let un = |p: &'_ Poste| p.tenu.store(true, Release);
        postes.iter().for_each(un);
        Tenue { paliers: postes.iter().map(|p| p.palier.lock().unwrap()).collect(), postes }
    }

    pub fn actifs(&self) -> &[Poste] {
        &self.postes[..self.etages.load(Acquire)]
    }

    /// De combien un étage précède la carte : un petit bloc a droit à quelques millisecondes de plus.
    pub fn regard(bloc: i64) -> i64 {
        (2 * bloc).max(256)
    }

    pub fn reste(&self, p: &Poste) -> bool {
        let (fait, arret) = (p.fait.load(Acquire), p.arret.load(Acquire));
        // Vers un raccord : au plus vite.
        fait < arret
            && (arret != i64::MAX || fait < self.maintenant.load(Acquire) + self.carte + Self::regard(p.bloc.load(Relaxed)))
    }

    /// Un étage attend ceux qu'il lit.
    fn peut(&self, t: usize) -> bool {
        let postes = self.actifs();
        let Some(p) = postes.get(t) else { return false };
        let jusque = p.fait.load(Acquire) + p.bloc.load(Relaxed);
        self.reste(p) && postes[..t].iter().all(|u| u.fait.load(Acquire) >= jusque)
    }

    pub fn au_calme(&self) -> bool {
        !self.actifs().iter().any(|p| self.reste(p))
    }

    /// Un bloc de cet étage, s'il y en a un à faire.
    pub fn calculer(&self, t: usize) -> bool {
        let p = &self.postes[t];
        if p.tenu.load(Acquire) {
            return false;
        }
        let mut g = p.palier.lock().unwrap();
        if p.tenu.load(Acquire) || !self.peut(t) {
            return false;
        }
        let (q, a) = (&mut *g, p.fait.load(Relaxed));
        q.demander(a, self.frequence);
        let debut = Instant::now();
        unsafe { (*q.graphe).bloc(a, &mut q.gauche, &mut q.droite) };
        let ms = debut.elapsed().as_secs_f64() * 1e3;
        let c = if self.joue.load(Relaxed) { &mut q.en_marche } else { &mut q.a_l_arret };
        c.ajouter(ms);
        p.cout.store((c.ms * 1e3) as u64, Relaxed);
        p.pire.fetch_max((ms * 1e3) as u64, Relaxed);
        p.fait.store(a + q.bloc, Release);
        true
    }

    /// Le fil d'un étage.
    pub fn tenir_poste(&self, t: usize, seance: &Thread) {
        temps_reel(1000.0 * self.carte as f64 / self.frequence);
        sans_minuscules();
        let p = &self.postes[t];
        while !self.fini.load(Acquire) {
            if !(self.equipe.load(Acquire) && self.calculer(t)) {
                std::thread::park();
                continue;
            }
            self.postes[t + 1..].iter().for_each(Poste::reveiller);
            if p.fait.load(Relaxed) >= p.arret.load(Acquire) || self.attendu.swap(false, AcqRel) {
                seance.unpark();
            }
        }
    }

    /// La carte vient de jouer `n` images à l'horloge `c` : à qui est-ce le tour ? Vrai : aussi au fil de la séance.
    pub fn passer_la_main(&self, c: i64, n: i64) -> bool {
        let equipe = self.equipe.load(Acquire);
        let mut premier = false;
        for (t, p) in self.actifs().iter().enumerate() {
            let b = p.bloc.load(Relaxed).max(1);
            if c / b != (c + n) / b {
                premier |= t == 0;
                if equipe {
                    p.reveiller();
                }
            }
        }
        premier
    }
}
