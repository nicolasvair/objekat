//! Une carte simulée (`--virtual-audio`) : la même cadence qu'une vraie, sans rien toucher sur la machine, et ce qui en sort peut se relire.
//! Ses entrées viennent au lot 8 ; leur nombre se dit déjà.

use crate::fils::temps_reel;
use crate::lecture::{Bande, Sortie};
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicI64, Ordering::*};
use std::thread::JoinHandle;
use std::time::{Duration, Instant};

pub const FREQUENCES: [f64; 4] = [44_100.0, 48_000.0, 88_200.0, 96_000.0];
pub const BLOCS: [usize; 7] = [32, 64, 128, 256, 512, 1024, 2048];
const ENTREES: usize = 64;
/// Plus en retard que ça (un débogueur, un portable endormi), la carte repart de maintenant au lieu de rattraper d'un coup.
const DECROCHAGE: Duration = Duration::from_millis(100);

/// `in:4,out:2,in2:0,out2:0,sr:48000,sr2:48000,bs:256,inlat:64,outlat:96`, et les cas particuliers d'une vraie machine.
#[derive(Clone, Debug, PartialEq)]
pub struct Reglage {
    pub entrees: usize,
    pub sorties: usize,
    /// Une deuxième carte, qui n'a que des entrées, et une autre, qui n'a que des sorties.
    pub entrees2: usize,
    pub sorties2: usize,
    pub frequence: f64,
    pub frequence2: f64,
    /// La seule fréquence de la deuxième carte d'entrée ; 0 : celles de toutes.
    pub frequence_entree2: f64,
    pub bloc: usize,
    pub latence_entree: usize,
    pub latence_sortie: usize,
    /// Ses entrées sont sur un autre appareil du même nom (des AirPods).
    pub entrees_a_part: bool,
    /// Un casque Bluetooth : ouvrir son micro le fait changer de profil, et `hfp_coupe` fait partir sa sortie un instant.
    pub hfp: bool,
    pub hfp_coupe: bool,
    /// La deuxième sortie est elle-même un groupe d'appareils (AirPlay).
    pub groupe: bool,
}

impl Default for Reglage {
    fn default() -> Self {
        Self {
            entrees: 4,
            sorties: 2,
            entrees2: 0,
            sorties2: 0,
            frequence: 48_000.0,
            frequence2: 48_000.0,
            frequence_entree2: 0.0,
            bloc: 256,
            latence_entree: 64,
            latence_sortie: 96,
            entrees_a_part: false,
            hfp: false,
            hfp_coupe: false,
            groupe: false,
        }
    }
}

impl Reglage {
    /// Ce qui est inconnu ou mal écrit est ignoré : une faute de frappe n'empêche pas un essai de démarrer.
    pub fn lire(texte: &str) -> Self {
        let mut r = Self::default();
        for (cle, v) in texte.split(',').filter_map(|m| m.split_once(':')) {
            let v = v.trim().parse::<f64>().unwrap_or(0.0);
            let n = v.max(0.0) as usize;
            let frequence = FREQUENCES.into_iter().find(|f| (f - v).abs() < 0.5);
            match cle {
                "in" => r.entrees = n.min(ENTREES),
                "out" => r.sorties = n.clamp(1, 32),
                "in2" => r.entrees2 = n.min(ENTREES),
                "out2" => r.sorties2 = n.min(32),
                "sr" => r.frequence = frequence.unwrap_or(r.frequence),
                "sr2" => r.frequence2 = frequence.unwrap_or(r.frequence2),
                "insr2" => r.frequence_entree2 = v.max(0.0),
                "bs" if BLOCS.contains(&n) => r.bloc = n,
                "inlat" => r.latence_entree = n,
                "outlat" => r.latence_sortie = n,
                "splitin" => r.entrees_a_part = v != 0.0,
                "hfp" => r.hfp = v != 0.0,
                "hfpdrop" => r.hfp_coupe = v != 0.0,
                "group" => r.groupe = v != 0.0,
                _ => {}
            }
        }
        r.entrees2 = r.entrees2.min(ENTREES - r.entrees);
        r
    }

    /// Ce qui sépare une image sortie de la même revenue par une entrée en boucle.
    pub fn aller_retour(&self) -> usize {
        2 * self.bloc + self.latence_entree + self.latence_sortie
    }
}

#[derive(Default)]
struct Etat {
    arret: AtomicBool,
    images: AtomicI64,
    bande: Bande,
}

/// Une carte ouverte, qui joue jusqu'à ce qu'on la lâche.
pub struct Carte {
    pub reglage: Reglage,
    etat: Arc<Etat>,
    fil: Option<JoinHandle<()>>,
}

impl Carte {
    pub fn ouvrir(reglage: Reglage, sortie: Sortie) -> Self {
        let etat = Arc::new(Etat::default());
        let (e, bloc, canaux, frequence) = (etat.clone(), reglage.bloc, reglage.sorties, reglage.frequence);
        let fil = std::thread::Builder::new().name("carte simulée".into());
        let fil = fil.spawn(move || tourner(&e, sortie, bloc, canaux, frequence)).expect("le système donne un fil");
        Self { reglage, etat, fil: Some(fil) }
    }

    /// Garde ce qui sort d'une paire, dès maintenant. Faux : c'est déjà en cours.
    pub fn capturer(&self, paire: usize, secondes: f64) -> bool {
        let (bande, libre) = (&self.etat.bande, !self.etat.bande.tourne());
        if libre {
            bande.tourner(paire, (secondes * self.reglage.frequence) as usize, self.etat.images.load(Relaxed));
        }
        libre
    }

    /// Ce qui a été gardé. Rien : aucune capture en cours.
    pub fn relire(&self) -> Option<[Vec<f32>; 2]> {
        self.etat.bande.arreter().then(|| self.etat.bande.copier())
    }
}

impl Drop for Carte {
    fn drop(&mut self) {
        self.etat.arret.store(true, Release);
        let _ = self.fil.take().map(JoinHandle::join);
    }
}

/// Une échéance absolue par bloc, quoi que le précédent ait coûté.
fn tourner(e: &Etat, mut sortie: Sortie, bloc: usize, canaux: usize, frequence: f64) {
    temps_reel(1000.0 * bloc as f64 / frequence);
    // Deux canaux au moins : une carte à une seule sortie laisse tomber le second.
    let mut sons = vec![vec![0.0f32; bloc]; canaux.next_multiple_of(2)];
    let adresses: Vec<*mut f32> = sons.iter_mut().map(|s| s.as_mut_ptr()).collect();
    let (mut ancre, mut k) = (Instant::now(), 0u64);
    while !e.arret.load(Acquire) {
        unsafe {
            sortie.rappel(&adresses, bloc);
            e.bande.garder(e.images.fetch_add(bloc as i64, Relaxed), &adresses, bloc);
        }
        k += 1;
        let echeance = ancre + Duration::from_secs_f64(k as f64 * bloc as f64 / frequence);
        let maintenant = Instant::now();
        if maintenant > echeance + DECROCHAGE {
            (ancre, k) = (maintenant, 0);
        } else if let Some(reste) = echeance.checked_duration_since(maintenant) {
            std::thread::sleep(reste);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_configuration_is_read_and_its_mistakes_are_left_out() {
        let r = Reglage::lire("in:8,out:6,sr:44100,bs:64,inlat:10,outlat:20,out2:2,sr2:96000,splitin:1");
        assert_eq!((r.entrees, r.sorties, r.frequence, r.bloc), (8, 6, 44_100.0, 64));
        assert_eq!((r.sorties2, r.frequence2, r.entrees_a_part, r.aller_retour()), (2, 96_000.0, true, 158));
        assert_eq!(Reglage::lire(""), Reglage::default());
        assert_eq!(Reglage::lire("sr:12345,bs:100,bogus:3,nothing"), Reglage::default());
        assert_eq!(Reglage::lire("in:60,in2:60").entrees2, 4);
    }
}
