//! La séance : elle calcule en avance sur la carte, pose les gestes de transport, et passe d'un état du projet au suivant sans s'arrêter.
//! Un fil la fait tourner ; celui de la carte ne fait que lire ce qu'elle a préparé, et ne l'attend jamais.

use crate::etat::Etat;
use crate::graphe::Graphe;
use crate::horloge::Horloge;
use moteur::api::Seg;
use std::ptr::null_mut;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicI64, AtomicPtr, AtomicU64, Ordering::*};
use std::time::{Duration, Instant};

/// Jamais.
const NULLE_PART: i64 = i64::MIN;
/// Le pas des demandes au disque, et l'avance qu'elles prennent, en secondes.
const PAS: i64 = 4096;
const AVANCE: f64 = 2.0;
/// Un départ attend ses premiers sons au plus ça.
const PATIENCE: Duration = Duration::from_millis(400);
/// La plus petite avance d'un geste, en échantillons.
const MARGE: i64 = 256;
/// Blocs d'amorçage permis à ce qui entre en pleine lecture.
const AMORCE: i32 = 16;
/// Sous 5 ms, une boucle relancerait chaque son des dizaines de fois par bloc.
const BOUCLE_MINIMALE: f64 = 0.005;

/// Ce que se disent la séance et le fil de la carte.
pub struct Echange {
    pub horloge: Arc<Horloge>,
    /// Ce qui est sorti de la carte.
    pub maintenant: AtomicI64,
    /// Ce que la carte joue, puis ce qu'elle jouera à partir de `bascule`.
    trajet: AtomicPtr<Graphe>,
    suivant: AtomicPtr<Graphe>,
    bascule: AtomicI64,
    /// Jusqu'où le trajet neuf se sert encore de l'ancien.
    besoin: AtomicI64,
    /// Un raccord ou un départ attend : la séance veut être réveillée à chaque bloc.
    pub presse: AtomicBool,
    /// Jusqu'où c'est calculé, et si rien ne reste à faire.
    pub ecrit: AtomicI64,
    pub calme: AtomicBool,
}

impl Echange {
    pub fn nouveau() -> Self {
        Self {
            horloge: Arc::new(Horloge::de(Seg::default())),
            maintenant: AtomicI64::new(0),
            trajet: AtomicPtr::new(null_mut()),
            suivant: AtomicPtr::new(null_mut()),
            bascule: AtomicI64::new(0),
            besoin: AtomicI64::new(NULLE_PART),
            presse: AtomicBool::new(false),
            ecrit: AtomicI64::new(0),
            calme: AtomicBool::new(false),
        }
    }

    /// Un bloc de la carte, sur son fil : deux canaux par paire. Faux : rien à jouer encore, et le temps n'avance pas.
    ///
    /// # Safety
    /// Un seul fil à la fois. Chaque adresse tient un bloc de la carte, et la séance n'a pas rendu ses graphes.
    pub unsafe fn bloc(&self, n: usize, sorties: &[*mut f32]) -> bool {
        let c = self.maintenant.load(Relaxed);
        let mut t = self.trajet.load(Acquire);
        if t.is_null() {
            return false;
        }
        let suivant = self.suivant.load(Acquire);
        if !suivant.is_null() && c >= self.bascule.load(Relaxed) {
            self.besoin.store(unsafe { (*suivant).suivre(t, c, 0) }, Relaxed);
            t = suivant;
            self.trajet.store(t, Relaxed);
            self.suivant.store(null_mut(), Release);
        }
        unsafe {
            (*t).bloc_vers(c, sorties[0], sorties[1]);
            for (k, paire) in sorties.as_chunks::<2>().0.iter().enumerate().skip(1) {
                (*t).sortie_vers(k, paire[0], paire[1]);
            }
        }
        self.maintenant.store(c + n as i64, Release);
        true
    }
}

/// Ce que coûte un bloc, en moyenne qui suit.
#[derive(Default)]
struct Cout {
    ms: f64,
    n: u32,
}

impl Cout {
    fn ajouter(&mut self, ms: f64) {
        self.n = self.n.saturating_add(1);
        self.ms += (1.0 / f64::from(self.n)).max(0.05) * (ms - self.ms);
    }
}

/// Où en est un étage.
struct Palier {
    graphe: *mut Graphe,
    bloc: i64,
    amorce: i64,
    /// Jusqu'où c'est calculé, et où s'arrêter pour un raccord.
    fait: i64,
    arret: i64,
    /// Jusqu'où il se sert encore de l'état d'avant.
    besoin: i64,
    demande: i64,
    a_l_arret: Cout,
    en_marche: Cout,
    gauche: Vec<f32>,
    droite: Vec<f32>,
}

impl Palier {
    fn de(e: &mut crate::etat::Etage) -> Self {
        let mut p = Self {
            graphe: null_mut(),
            bloc: e.bloc as i64,
            amorce: 0,
            fait: 0,
            arret: i64::MAX,
            besoin: NULLE_PART,
            demande: NULLE_PART,
            a_l_arret: Cout::default(),
            en_marche: Cout::default(),
            gauche: vec![0.0; e.bloc],
            droite: vec![0.0; e.bloc],
        };
        p.viser(&mut e.graphe);
        p
    }

    fn viser(&mut self, g: &mut Graphe) {
        self.graphe = g;
        self.amorce = i64::from(g.amorce()) * self.bloc;
    }
}

#[derive(PartialEq)]
enum Etape {
    Repos,
    /// Un état est prêt, il attend qu'on ait assez d'avance pour s'y raccorder.
    Pret,
    /// Chaque étage y passe à son tour, à la même horloge.
    Cascade(usize),
    /// Au tour de la carte, puis que l'ancien ait fini de s'éteindre.
    Carte,
}

/// Ce que `perf.audio_probe` en raconte.
#[derive(Default)]
pub struct Sonde {
    pub editions: AtomicU64,
    pub manques: AtomicU64,
    pub amorce: AtomicI64,
    /// Microsecondes : le dernier bloc en moyenne, et le pire.
    pub cout: AtomicU64,
    pub pire: AtomicU64,
}

pub struct Seance {
    e: Arc<Echange>,
    sonde: Arc<Sonde>,
    frequence: f64,
    carte: i64,
    etat: Box<Etat>,
    neuf: Option<Box<Etat>>,
    vieux: Option<Box<Etat>>,
    etape: Etape,
    paliers: Vec<Palier>,
    segment: Seg,
    froid: Option<Instant>,
    /// Ceux des états déjà partis.
    manques: u64,
    pire: f64,
}

// Les adresses qu'elle garde sont celles de ses propres états.
unsafe impl Send for Seance {}

impl Seance {
    pub fn commencer(mut etat: Box<Etat>, e: Arc<Echange>, sonde: Arc<Sonde>, frequence: f64, carte: usize) -> Self {
        let paliers = etat.etages.iter_mut().map(Palier::de).collect();
        let mut s = Self {
            e,
            sonde,
            frequence,
            carte: carte as i64,
            etat,
            neuf: None,
            vieux: None,
            etape: Etape::Repos,
            paliers,
            segment: Seg::default(),
            froid: None,
            manques: 0,
            pire: 0.0,
        };
        s.manque_en(s.segment.time);
        s.servir(&AtomicBool::new(false));
        s.e.trajet.store(&raw mut s.etat.trajet, Release);
        s
    }

    fn ici(&self) -> i64 {
        self.e.maintenant.load(Acquire)
    }

    pub fn joue(&self) -> bool {
        self.segment.playing != 0
    }

    /// Un raccord est en cours : les gestes de transport attendent qu'il soit fini.
    pub fn occupee(&self) -> bool {
        self.etape != Etape::Repos
    }

    // ---- calculer

    fn regard(&self, p: &Palier) -> i64 {
        2 * p.bloc
    }

    fn reste(&self, p: &Palier) -> bool {
        // Vers un raccord : au plus vite.
        p.fait < p.arret && (p.arret != i64::MAX || p.fait < self.ici() + self.carte + self.regard(p))
    }

    /// Un étage attend ceux qu'il lit.
    fn peut(&self, t: usize) -> bool {
        let p = &self.paliers[t];
        self.reste(p) && self.paliers[..t].iter().all(|u| u.fait >= p.fait + p.bloc)
    }

    pub fn au_calme(&self) -> bool {
        !self.paliers.iter().any(|p| self.reste(p))
    }

    fn bloc(&mut self, t: usize) {
        let (debut, p) = (Instant::now(), &mut self.paliers[t]);
        unsafe { (*p.graphe).bloc(p.fait, &mut p.gauche, &mut p.droite) };
        let ms = debut.elapsed().as_secs_f64() * 1e3;
        if self.segment.playing != 0 { &mut p.en_marche } else { &mut p.a_l_arret }.ajouter(ms);
        p.fait += p.bloc;
        self.pire = self.pire.max(ms);
        if t == 0 {
            self.e.ecrit.store(p.fait, Release);
        }
    }

    fn servir(&mut self, quitter: &AtomicBool) {
        let mut encore = true;
        while encore {
            encore = false;
            for t in 0..self.paliers.len() {
                while !quitter.load(Relaxed) && self.peut(t) {
                    self.demander_d_avance();
                    self.bloc(t);
                    encore = true;
                }
            }
        }
    }

    /// Un tour de la séance.
    pub fn avancer(&mut self, quitter: &AtomicBool) {
        self.raccorder();
        self.servir(quitter);
        self.raccorder();
        while matches!(self.etape, Etape::Cascade(_)) && !self.au_calme() && !quitter.load(Relaxed) {
            self.servir(quitter);
            self.raccorder();
        }
    }

    // ---- les longs fichiers

    /// Deux morceaux par bloc au plus : tout redemander d'un coup après un geste prendrait le temps de calculer ce qui presse.
    fn demander_d_avance(&mut self) {
        let avance = (AVANCE * self.frequence) as i64;
        for p in &mut self.paliers {
            p.demande = p.demande.max(p.fait);
            for _ in 0..2 {
                if p.demande < p.fait + avance {
                    unsafe { (*p.graphe).demander(None, p.demande, PAS) };
                    p.demande += PAS;
                }
            }
        }
    }

    fn redemander(&mut self) {
        self.paliers.iter_mut().for_each(|p| p.demande = NULLE_PART);
    }

    /// Combien de morceaux manquent encore à un départ en `temps` ; ils sont demandés.
    fn manque_en(&self, temps: i64) -> i32 {
        let prevue = Horloge::de(Seg { time: temps, ..Seg::default() });
        prevue.poser(&Seg { clock: 0, time: temps, playing: 1, ..self.segment });
        let fin = (0.35 * self.frequence) as i64;
        let pas = (0..fin).step_by(PAS as usize);
        pas.flat_map(|c| self.etat.etages.iter().map(move |e| (c, e)))
            .map(|(c, e)| e.graphe.demander(Some(&prevue), c, PAS))
            .sum()
    }

    /// Vrai : tout est là, ou on a assez attendu. Ce qui joue continue pendant ce temps.
    fn chaud(&mut self, manque: i32) -> bool {
        if manque > 0 && self.froid.get_or_insert_with(Instant::now).elapsed() < PATIENCE {
            return false;
        }
        self.froid = None;
        true
    }

    /// Un départ en `temps` peut-il avoir lieu ?
    pub fn prete_a_partir(&mut self, temps: i64) -> bool {
        let manque = self.manque_en(temps);
        self.chaud(manque)
    }

    pub fn presse(&self) -> bool {
        self.occupee() || self.froid.is_some()
    }

    // ---- le transport

    /// L'avance d'un geste : le temps mesuré qu'il faut pour refaire ce qui était prêt, une fois et demie.
    fn delai(&self, joue: bool) -> i64 {
        let un = |p: &Palier| {
            let (arret, marche) = (p.a_l_arret.ms, p.en_marche.ms);
            let ms = match (joue, p.en_marche.n) {
                (false, _) => arret,
                (true, 0) => 4.0 * arret, // jamais joué : on n'a rien mesuré
                (true, _) => marche.max(arret),
            };
            1.5 * ms * (p.amorce / p.bloc + 2) as f64
        };
        MARGE.max((self.paliers.iter().map(un).sum::<f64>() * self.frequence / 1000.0) as i64)
    }

    /// Partir, sauter ou s'arrêter, au plus tôt : ce qui était prêt d'avance est refait à partir de là. `temps` absent : où l'on est.
    /// Rend l'horloge où cela s'entend.
    pub fn poser(&mut self, temps: Option<i64>, joue: bool) -> i64 {
        let haut = self.paliers[0].bloc;
        let c = (self.ici() + self.carte + self.etat.avance + self.delai(joue) + haut - 1) / haut * haut;
        let s = &mut self.segment;
        s.time = temps.unwrap_or_else(|| self.e.horloge.lire(c).0);
        (s.clock, s.playing) = (c, i32::from(joue));
        self.e.horloge.poser(s);
        for (p, e) in self.paliers.iter_mut().zip(&self.etat.etages) {
            if c - p.amorce < p.fait {
                e.anneaux.iter().for_each(|a| a.rembobiner(c));
                p.fait = c - p.amorce;
            }
        }
        self.e.ecrit.store(self.paliers[0].fait, Release);
        self.redemander();
        if !joue {
            self.manque_en(self.segment.time);
        }
        c
    }

    /// Une boucle qui change ne refait rien : elle vaut à partir de ce qui n'est pas encore calculé, et jamais avant le dernier geste.
    pub fn boucler(&mut self, a: i64, b: i64) {
        let b = if b > a { b.max(a + (BOUCLE_MINIMALE * self.frequence) as i64) } else { b };
        let h = self.paliers.iter().map(|p| p.fait + p.amorce).fold(self.segment.clock, i64::max);
        let (temps, joue) = self.e.horloge.lire(h);
        self.segment = Seg { clock: h, time: temps, loop_in: a, loop_out: b, playing: i32::from(joue), pad: 0 };
        self.e.horloge.poser(&self.segment);
        self.redemander();
    }

    // ---- passer à l'état suivant

    /// Un état du projet, préparé pour suivre celui-ci. Seulement au repos.
    pub fn recevoir(&mut self, neuf: Box<Etat>) {
        debug_assert!(!self.occupee());
        self.neuf = Some(neuf);
        self.etape = Etape::Pret;
    }

    /// Celui qui ne sert plus à rien, à détruire ailleurs.
    pub fn rendre(&mut self) -> Option<Box<Etat>> {
        self.vieux.take_if(|_| self.etape == Etape::Repos)
    }

    fn raccorder(&mut self) {
        if self.etape == Etape::Pret {
            // Il faut un peu d'avance sur la carte, et que le premier étage, que les autres lisent, soit le plus avancé.
            let (ici, haut) = (self.ici(), self.paliers[0].fait);
            let tot = |p: &Palier| p.fait < ici + (4 * self.carte).min(self.carte + self.regard(p)) || p.fait > haut;
            if self.paliers.iter().any(tot) {
                return;
            }
            let neuf = self.neuf.as_ref().expect("prêt");
            let pas = (haut..haut + (0.25 * self.frequence) as i64).step_by(PAS as usize);
            let manque = pas.map(|c| neuf.etages.iter().map(|e| e.graphe.demander(None, c, PAS)).sum::<i32>()).sum();
            if !self.chaud(manque) {
                return;
            }
            self.e.besoin.store(NULLE_PART, Relaxed);
            self.e.bascule.store(haut, Relaxed);
            self.paliers[1..].iter_mut().for_each(|p| p.arret = haut);
            self.passer(0);
            self.etape = Etape::Cascade(0);
        }
        while let Etape::Cascade(t) = self.etape {
            let w = self.e.bascule.load(Relaxed);
            let Some(p) = self.paliers.get(t + 1) else {
                self.a_la_carte();
                break;
            };
            // L'ancien s'éteint en lisant déjà ce que l'étage du dessus vient d'écrire.
            if p.fait != w || self.paliers[t].fait == w {
                break;
            }
            self.passer(t + 1);
            self.paliers[t + 1].arret = i64::MAX;
            self.etape = Etape::Cascade(t + 1);
        }
        if self.etape == Etape::Carte && self.e.suivant.load(Acquire).is_null() {
            self.finir();
        }
    }

    /// Un étage passe à l'état suivant, à l'horloge où il s'est arrêté.
    fn passer(&mut self, t: usize) {
        let (p, neuf) = (&mut self.paliers[t], self.neuf.as_mut().expect("un état attend"));
        let g = &mut neuf.etages[t].graphe;
        p.besoin = unsafe { g.suivre(p.graphe, p.fait, if t == 0 { AMORCE } else { 0 }) };
        p.viser(g);
    }

    fn a_la_carte(&mut self) {
        let mut neuf = self.neuf.take().expect("un état attend");
        self.e.suivant.store(&raw mut neuf.trajet, Release);
        self.vieux = Some(std::mem::replace(&mut self.etat, neuf));
        self.etape = Etape::Carte;
        self.redemander();
        if !self.joue() {
            self.manque_en(self.segment.time);
        }
    }

    fn finir(&mut self) {
        // L'ancien s'éteint encore dans le neuf.
        let besoin = self.e.besoin.load(Relaxed);
        if self.paliers.iter().any(|p| p.fait < p.besoin) || self.ici() < besoin.saturating_add(self.carte) {
            return;
        }
        self.paliers.iter_mut().for_each(|p| unsafe { (*p.graphe).lacher() });
        self.manques += self.vieux.as_ref().map_or(0, |v| v.manques());
        self.sonde.editions.fetch_add(1, Relaxed);
        self.etape = Etape::Repos;
    }

    pub fn raconter(&self) {
        let ms = |p: &Palier| if p.en_marche.n > 0 { p.en_marche.ms } else { p.a_l_arret.ms };
        let s = &self.sonde;
        s.manques.store(self.manques + self.etat.manques(), Relaxed);
        s.amorce.store(self.paliers.iter().map(|p| p.amorce).max().unwrap_or(0), Relaxed);
        s.cout.store((self.paliers.iter().map(ms).fold(0.0, f64::max) * 1e3) as u64, Relaxed);
        s.pire.store((self.pire * 1e3) as u64, Relaxed);
        self.e.calme.store(self.au_calme() && !self.presse(), Release);
    }

    /// Ses états, à garder tant que la carte peut encore les lire.
    #[allow(clippy::vec_box)] // elle en tient l'adresse
    pub fn restes(self) -> Vec<Box<Etat>> {
        [Some(self.etat), self.neuf, self.vieux].into_iter().flatten().collect()
    }
}
