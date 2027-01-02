//! Des cartes simulées (`--virtual-audio`) : la même cadence que les vraies, sans rien toucher sur la machine, et ce qui en sort se relit.
//! Ses entrées viennent au lot 8 ; leur nombre se dit déjà.

use crate::cartes::{self, Demande, Entree, Fiche, Machine};
use crate::fils::temps_reel;
use crate::lecture::{Bande, Sortie};
use std::sync::atomic::{AtomicBool, AtomicI64, Ordering::*};
use std::sync::{Arc, Mutex};
use std::thread::JoinHandle;
use std::time::{Duration, Instant};

pub const FREQUENCES: [f64; 4] = [44_100.0, 48_000.0, 88_200.0, 96_000.0];
pub const BLOCS: [usize; 7] = [32, 64, 128, 256, 512, 1024, 2048];
/// La première carte, et le genre de toutes ; puis celle qui n'a que des sorties, et celle qui n'a que des entrées.
pub const NOM: &str = "OBJ Virtual";
pub const SORTIE2: &str = "OBJ Virtual Out 2";
pub const ENTREE2: &str = "OBJ Virtual In 2";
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
}

/// Ce qui change dans la pièce pendant un essai.
struct Branchees {
    entree2: bool,
    sortie2: bool,
    /// Dans la liste, mais elle refuse de s'ouvrir.
    sortie2_cassee: bool,
    /// Où chaque carte de sortie tourne, comme une vraie : elle le garde d'une ouverture à l'autre.
    frequences: [f64; 2],
}

struct Piece {
    reglage: Reglage,
    branchees: Mutex<Branchees>,
    images: AtomicI64,
    bande: Bande,
    averti: Box<dyn Fn() + Send + Sync>,
}

/// La machine simulée. Ses copies parlent de la même.
#[derive(Clone)]
pub struct Simulees(Arc<Piece>);

impl Simulees {
    /// `averti` : des cartes vont et viennent.
    pub fn nouvelles(reglage: Reglage, averti: impl Fn() + Send + Sync + 'static) -> Self {
        let frequences = [reglage.frequence, reglage.frequence2];
        let branchees = Mutex::new(Branchees { entree2: true, sortie2: true, sortie2_cassee: false, frequences });
        let (images, bande) = (AtomicI64::new(0), Bande::default());
        Self(Arc::new(Piece { reglage, branchees, images, bande, averti: Box::new(averti) }))
    }

    pub fn reglage(&self) -> &Reglage {
        &self.0.reglage
    }

    /// Branche ou débranche la deuxième carte d'entrée, ou de sortie. Faux : il n'y en a pas.
    pub fn brancher(&self, sortie: bool, la: bool, cassee: bool) -> bool {
        let r = &self.0.reglage;
        if if sortie { r.sorties2 } else { r.entrees2 } == 0 {
            return false;
        }
        {
            let mut b = self.0.branchees.lock().unwrap();
            if sortie { (b.sortie2, b.sortie2_cassee) = (la || cassee, cassee) } else { b.entree2 = la }
        }
        (self.0.averti)();
        true
    }

    /// Garde ce qui sort d'une paire de la carte ouverte, dès maintenant. Faux : c'est déjà en cours.
    pub fn capturer(&self, paire: usize, secondes: f64) -> bool {
        let libre = !self.0.bande.tourne();
        if libre {
            // Assez pour la plus haute des fréquences : elle peut changer en route.
            self.0.bande.tourner(paire, (secondes * FREQUENCES[3]) as usize, self.0.images.load(Relaxed));
        }
        libre
    }

    /// Ce qui a été gardé. Rien : aucune capture en cours.
    pub fn relire(&self) -> Option<[Vec<f32>; 2]> {
        self.0.bande.arreter().then(|| self.0.bande.copier())
    }
}

impl Machine for Simulees {
    fn sorties(&self) -> Vec<String> {
        let deux = self.0.reglage.sorties2 > 0 && self.0.branchees.lock().unwrap().sortie2;
        std::iter::once(NOM).chain(deux.then_some(SORTIE2)).map(String::from).collect()
    }

    fn du_systeme(&self) -> Option<String> {
        Some(NOM.into())
    }

    fn entrees(&self, sortie: Option<&str>) -> Vec<Entree> {
        let (r, la) = (&self.0.reglage, self.0.branchees.lock().unwrap().entree2);
        let entree = |nom: &str, canaux, la_sortie| Entree { uid: nom.into(), nom: nom.into(), canaux, la_sortie };
        let une = entree(NOM, r.entrees, sortie.is_none_or(|s| s == NOM));
        let deux = entree(ENTREE2, r.entrees2, false);
        [(une, true), (deux, la)].into_iter().filter(|(e, la)| *la && e.canaux > 0).map(|(e, _)| e).collect()
    }

    fn ouvrir(&self, nom: &str, demande: Demande) -> Result<Box<dyn cartes::Carte>, String> {
        if !self.sorties().iter().any(|s| s == nom) {
            return Err("no such output device".into());
        }
        let (r, mut b, deux) = (&self.0.reglage, self.0.branchees.lock().unwrap(), nom == SORTIE2);
        if deux && b.sortie2_cassee {
            return Err("the virtual card refuses to open".into());
        }
        let sienne = &mut b.frequences[usize::from(deux)];
        *sienne = demande.frequence.filter(|f| FREQUENCES.contains(f)).unwrap_or(*sienne);
        let bloc = demande.bloc.filter(|b| BLOCS.contains(b)).unwrap_or(r.bloc);
        let sorties = if deux { r.sorties2 } else { r.sorties };
        let fiche = Fiche {
            nom: nom.into(),
            genre: NOM.into(),
            frequence: *sienne,
            bloc,
            sorties,
            canaux: (1..=sorties).map(|k| format!("Out {k}")).collect(),
            frequences: FREQUENCES.to_vec(),
            blocs: BLOCS.to_vec(),
            latence: r.latence_sortie + bloc,
            marche: false,
        };
        Ok(Box::new(Carte { fiche, piece: self.0.clone(), arret: Arc::default(), fil: None }))
    }
}

struct Carte {
    fiche: Fiche,
    piece: Arc<Piece>,
    arret: Arc<AtomicBool>,
    fil: Option<JoinHandle<()>>,
}

impl cartes::Carte for Carte {
    fn fiche(&self) -> Fiche {
        Fiche { marche: self.fil.as_ref().is_some_and(|f| !f.is_finished()), ..self.fiche.clone() }
    }

    fn jouer(&mut self, sortie: Sortie) {
        let (piece, arret) = (self.piece.clone(), self.arret.clone());
        let (bloc, canaux, frequence) = (self.fiche.bloc, self.fiche.sorties, self.fiche.frequence);
        let fil = std::thread::Builder::new().name("carte simulée".into());
        let fil = fil.spawn(move || tourner(&piece, &arret, sortie, bloc, canaux, frequence));
        self.fil = Some(fil.expect("le système donne un fil"));
    }
}

impl Drop for Carte {
    fn drop(&mut self) {
        self.arret.store(true, Release);
        let _ = self.fil.take().map(JoinHandle::join);
    }
}

/// Une échéance absolue par bloc, quoi que le précédent ait coûté.
fn tourner(e: &Piece, arret: &AtomicBool, mut sortie: Sortie, bloc: usize, canaux: usize, frequence: f64) {
    temps_reel(1000.0 * bloc as f64 / frequence);
    // Deux canaux au moins : une carte à une seule sortie laisse tomber le second.
    let mut sons = vec![vec![0.0f32; bloc]; canaux.next_multiple_of(2)];
    let adresses: Vec<*mut f32> = sons.iter_mut().map(|s| s.as_mut_ptr()).collect();
    let (mut ancre, mut k) = (Instant::now(), 0u64);
    while !arret.load(Acquire) {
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
        assert_eq!((r.sorties2, r.frequence2, r.entrees_a_part), (2, 96_000.0, true));
        assert_eq!(Reglage::lire(""), Reglage::default());
        assert_eq!(Reglage::lire("sr:12345,bs:100,bogus:3,nothing"), Reglage::default());
        assert_eq!(Reglage::lire("in:60,in2:60").entrees2, 4);
    }
}
