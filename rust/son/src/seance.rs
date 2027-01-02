//! La séance : elle calcule en avance sur la carte, pose les gestes de transport, et passe d'un état du projet au suivant sans s'arrêter.
//! Un fil la fait tourner ; celui de la carte ne fait que lire ce qu'elle a préparé, et ne l'attend jamais.

use crate::etat::Etat;
use crate::graphe::Graphe;
use crate::horloge::Horloge;
use crate::postes::{ETAGES, NULLE_PART, PAS, Palier, Poste};
use moteur::api::Seg;
use std::ptr::null_mut;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicI64, AtomicPtr, AtomicU32, AtomicU64, AtomicUsize, Ordering::*};
use std::thread::JoinHandle;
use std::time::{Duration, Instant};

/// Un départ attend ses premiers sons au plus ça.
const PATIENCE: Duration = Duration::from_millis(400);
/// La plus petite avance d'un geste, en échantillons.
const MARGE: i64 = 256;
/// Blocs d'amorçage permis à ce qui entre en pleine lecture.
const AMORCE: i32 = 16;
/// Sous 5 ms, une boucle relancerait chaque son des dizaines de fois par bloc.
const BOUCLE_MINIMALE: f64 = 0.005;
/// Le silence qu'il faut, à l'arrêt, pour s'endormir, en secondes : plus que la mémoire d'un vu-mètre.
const SOMMEIL: f64 = 1.5;
/// Le temps que met le rideau à tomber, ou à se lever, en secondes.
const RIDEAU: f64 = 0.005;

/// Ce que se disent la séance, les fils des étages et celui de la carte.
pub struct Echange {
    pub horloge: Arc<Horloge>,
    pub frequence: f64,
    /// Le bloc de la carte.
    pub carte: i64,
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
    /// Rien ne reste à faire.
    pub calme: AtomicBool,

    pub postes: [Poste; ETAGES],
    /// Ceux qui servent.
    pub etages: AtomicUsize,
    /// Chaque étage a son fil ; sinon c'est celui de la séance.
    pub equipe: AtomicBool,
    pub joue: AtomicBool,
    /// La séance attend le prochain bloc d'un étage, n'importe lequel.
    pub attendu: AtomicBool,
    pub fini: AtomicBool,

    /// Arrêté, et plus rien ne sonne : la carte rend du silence sans rien calculer, et l'horloge attend.
    pub dort: AtomicBool,
    /// Ce qui est sorti de la carte pour la dernière fois sans être du silence.
    bruit: AtomicI64,

    /// Le rideau : ce qui sort se tait (`tombe`), plus rien ne tourne sur le fil de la carte (`tombe_fait`), puis le son remonte à
    /// l'horloge `leve`.
    tombe: AtomicBool,
    tombe_fait: AtomicBool,
    leve: AtomicI64,
    /// Au seul fil de la carte : ce qu'il laisse passer.
    ouverture: AtomicU32,
    commence: AtomicBool,
}

impl Echange {
    pub fn nouveau(frequence: f64, carte: usize) -> Self {
        Self {
            horloge: Arc::new(Horloge::de(Seg::default())),
            frequence,
            carte: carte as i64,
            maintenant: AtomicI64::new(0),
            trajet: AtomicPtr::new(null_mut()),
            suivant: AtomicPtr::new(null_mut()),
            bascule: AtomicI64::new(0),
            besoin: AtomicI64::new(NULLE_PART),
            presse: AtomicBool::new(false),
            calme: AtomicBool::new(false),
            postes: Default::default(),
            etages: AtomicUsize::new(0),
            equipe: AtomicBool::new(false),
            joue: AtomicBool::new(false),
            attendu: AtomicBool::new(false),
            fini: AtomicBool::new(false),
            dort: AtomicBool::new(false),
            bruit: AtomicI64::new(0),
            tombe: AtomicBool::new(false),
            tombe_fait: AtomicBool::new(false),
            leve: AtomicI64::new(NULLE_PART),
            ouverture: AtomicU32::new(1.0f32.to_bits()),
            commence: AtomicBool::new(false),
        }
    }

    /// Un bloc de la carte, sur son fil : deux canaux par paire. Faux : rien à jouer encore, et le temps n'avance pas.
    ///
    /// # Safety
    /// Un seul fil à la fois. Chaque adresse tient un bloc de la carte, et la séance n'a pas rendu ses graphes.
    pub unsafe fn bloc(&self, n: usize, sorties: &[*mut f32]) -> bool {
        if !self.commence.load(Acquire) {
            return false;
        }
        let c = self.maintenant.load(Relaxed);
        let mut t = self.trajet.load(Acquire);
        if t.is_null() {
            sorties.iter().for_each(|s| unsafe { s.write_bytes(0, n) });
            self.maintenant.store(c + n as i64, Release);
            return true;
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
            self.rideau(c, n, sorties);
        }
        if !self.joue.load(Relaxed)
            && sorties.iter().any(|s| unsafe { std::slice::from_raw_parts(*s, n) }.iter().any(|x| *x != 0.0))
        {
            self.bruit.store(c, Relaxed);
        }
        self.maintenant.store(c + n as i64, Release);
        true
    }

    /// # Safety
    /// Comme [`Self::bloc`].
    unsafe fn rideau(&self, c: i64, n: usize, sorties: &[*mut f32]) {
        let (tombe, mut g) = (self.tombe.load(Acquire), f32::from_bits(self.ouverture.load(Relaxed)));
        if !tombe && g >= 1.0 {
            return;
        }
        let (leve, pas) = (self.leve.load(Relaxed), (1.0 / (RIDEAU * self.frequence)) as f32);
        for i in 0..n {
            if tombe {
                g = (g - pas).max(0.0);
            } else if c + i as i64 >= leve {
                g = (g + pas).min(1.0);
            }
            sorties.iter().for_each(|s| unsafe { *s.add(i) *= g });
        }
        self.ouverture.store(g.to_bits(), Relaxed);
        if tombe && g <= 0.0 {
            self.trajet.store(null_mut(), Relaxed);
            self.tombe.store(false, Relaxed);
            self.tombe_fait.store(true, Release);
        }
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
    /// Il ne se raccorde pas : la carte se tait, et tout repart.
    Rideau,
}

/// Ce que `perf.audio_probe` en raconte.
#[derive(Default)]
pub struct Sonde {
    pub editions: AtomicU64,
    pub sauts: AtomicU64,
    pub manques: AtomicU64,
    pub amorce: AtomicI64,
    /// Microsecondes : le dernier bloc en moyenne, et le pire.
    pub cout: AtomicU64,
    pub pire: AtomicU64,
}

pub struct Seance {
    e: Arc<Echange>,
    sonde: Arc<Sonde>,
    etat: Box<Etat>,
    neuf: Option<Box<Etat>>,
    vieux: Option<Box<Etat>>,
    etape: Etape,
    equipiers: Vec<JoinHandle<()>>,
    /// Jusqu'où chaque étage se sert encore de l'état d'avant.
    besoins: [i64; ETAGES],
    segment: Seg,
    froid: Option<Instant>,
    /// Ceux des états déjà partis.
    manques: u64,
    /// Le dernier moment où l'on avait quelque chose à faire.
    eveil: i64,
}

impl Seance {
    pub fn commencer(etat: Box<Etat>, e: Arc<Echange>, sonde: Arc<Sonde>) -> Self {
        let mut s = Self {
            e,
            sonde,
            etat,
            neuf: None,
            vieux: None,
            etape: Etape::Repos,
            equipiers: vec![],
            besoins: [NULLE_PART; ETAGES],
            segment: Seg::default(),
            froid: None,
            manques: 0,
            eveil: 0,
        };
        s.installer(0);
        s.manque_en(s.segment.time);
        while !s.e.au_calme() {
            s.servir(&AtomicBool::new(false));
            if s.e.equipe.load(Relaxed) {
                std::thread::park_timeout(Duration::from_millis(1));
            }
        }
        s.e.trajet.store(&raw mut s.etat.trajet, Release);
        s.e.commence.store(true, Release);
        s
    }

    /// Pose l'état tout entier, chaque étage à sa place, calculé jusqu'à `fait`.
    fn installer(&mut self, fait: i64) {
        let (e, n) = (self.e.clone(), self.etat.etages.len());
        {
            let mut t = e.tenir(0..ETAGES);
            let modele = t.paliers[0].couts();
            for (k, etage) in self.etat.etages.iter_mut().enumerate() {
                let p = &mut *t.paliers[k];
                let avant = if k < e.etages.load(Relaxed) { p.couts() } else { modele };
                p.viser(etage);
                p.estimer(avant);
                p.demande = NULLE_PART;
                e.postes[k].bloc.store(p.bloc, Relaxed);
                e.postes[k].arret.store(i64::MAX, Relaxed);
                e.postes[k].fait.store(fait, Release);
            }
            e.etages.store(n, Release);
            self.sonde.amorce.store(t.paliers[..n].iter().map(|p| p.amorce).max().unwrap_or(0), Relaxed);
            e.equipe.store(n > 1, Release);
        }
        for t in if n > 1 { self.equipiers.len()..n } else { 0..0 } {
            let (e, moi) = (self.e.clone(), std::thread::current());
            let fil = std::thread::Builder::new().name(format!("étage {}", t + 1));
            let fil = fil.spawn(move || e.tenir_poste(t, &moi)).expect("le système donne un fil");
            let _ = self.e.postes[t].fil.set(fil.thread().clone());
            self.equipiers.push(fil);
        }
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

    /// Rien ne joue, rien n'attend, et le silence dure : dormir. La moindre demande réveille.
    pub fn sommeille(&mut self) -> bool {
        let ici = self.ici();
        if self.joue() || self.presse() {
            self.eveil = ici;
        }
        let depuis = self.eveil.max(self.segment.clock).max(self.e.bruit.load(Relaxed));
        ici > depuis + (SOMMEIL * self.e.frequence) as i64
    }

    /// Plus rien à calculer sur ce fil.
    pub fn au_calme(&self) -> bool {
        self.e.equipe.load(Relaxed) || self.e.au_calme()
    }

    fn servir(&mut self, quitter: &AtomicBool) {
        if self.e.equipe.load(Relaxed) {
            self.e.actifs().iter().for_each(Poste::reveiller);
        } else {
            while !quitter.load(Relaxed) && self.e.calculer(0) {}
        }
    }

    /// Un tour de la séance.
    pub fn avancer(&mut self, quitter: &AtomicBool) {
        self.raccorder();
        self.servir(quitter);
        self.raccorder();
    }

    // ---- les longs fichiers

    fn redemander(&mut self) {
        self.e.tenir(0..self.etat.etages.len()).paliers.iter_mut().for_each(|p| p.demande = NULLE_PART);
    }

    /// Combien de morceaux manquent encore à un départ en `temps` ; ils sont demandés.
    fn manque_en(&self, temps: i64) -> i32 {
        let prevue = Horloge::de(Seg { time: temps, ..Seg::default() });
        prevue.poser(&Seg { clock: 0, time: temps, playing: 1, ..self.segment });
        let fin = (0.35 * self.e.frequence) as i64;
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

    /// L'avance d'un geste : le temps mesuré qu'il faut pour refaire ce qui était prêt, une fois et demie. Un étage attend ceux qu'il lit :
    /// leurs avances s'ajoutent.
    fn delai<'a>(&self, paliers: impl Iterator<Item = &'a Palier>, joue: bool) -> i64 {
        let un = |p: &Palier| {
            let (arret, marche) = (p.a_l_arret.ms, p.en_marche.ms);
            let ms = match (joue, p.en_marche.n) {
                (false, _) => arret,
                (true, 0) => 4.0 * arret, // jamais joué : on n'a rien mesuré
                (true, _) => marche.max(arret),
            };
            1.5 * ms * (p.amorce / p.bloc + 2) as f64
        };
        MARGE.max((paliers.map(un).sum::<f64>() * self.e.frequence / 1000.0) as i64)
    }

    /// Partir, sauter ou s'arrêter, au plus tôt : ce qui était prêt d'avance est refait à partir de là. `temps` absent : où l'on est.
    /// Rend l'horloge où cela s'entend.
    pub fn poser(&mut self, temps: Option<i64>, joue: bool) -> i64 {
        let e = self.e.clone();
        let mut t = e.tenir(0..self.etat.etages.len());
        let haut = t.paliers[0].bloc;
        let delai = self.delai(t.paliers.iter().map(|p| &**p), joue);
        let c = (self.ici() + e.carte + self.etat.avance + delai + haut - 1) / haut * haut;
        let s = &mut self.segment;
        s.time = temps.unwrap_or_else(|| e.horloge.lire(c).0);
        (s.clock, s.playing) = (c, i32::from(joue));
        e.horloge.poser(s);
        e.joue.store(joue, Relaxed);
        for ((p, etage), poste) in t.paliers.iter_mut().zip(&self.etat.etages).zip(&e.postes) {
            if c - p.amorce < poste.fait.load(Relaxed) {
                etage.anneaux.iter().for_each(|a| a.rembobiner(c));
                poste.fait.store(c - p.amorce, Release);
            }
            p.demande = NULLE_PART;
        }
        drop(t);
        if !joue {
            self.manque_en(self.segment.time);
        }
        c
    }

    /// Une boucle qui change ne refait rien : elle vaut à partir de ce qui n'est pas encore calculé, et jamais avant le dernier geste.
    pub fn boucler(&mut self, a: i64, b: i64) {
        let e = self.e.clone();
        let b = if b > a { b.max(a + (BOUCLE_MINIMALE * e.frequence) as i64) } else { b };
        let mut t = e.tenir(0..self.etat.etages.len());
        let prets = t.paliers.iter().zip(&e.postes).map(|(p, poste)| poste.fait.load(Relaxed) + p.amorce);
        let h = prets.fold(self.segment.clock, i64::max);
        let (temps, joue) = e.horloge.lire(h);
        self.segment = Seg { clock: h, time: temps, loop_in: a, loop_out: b, playing: i32::from(joue), pad: 0 };
        e.horloge.poser(&self.segment);
        t.paliers.iter_mut().for_each(|p| p.demande = NULLE_PART);
    }

    // ---- passer à l'état suivant

    /// Un état du projet, préparé pour suivre celui-ci. Seulement au repos.
    pub fn recevoir(&mut self, neuf: Box<Etat>) {
        debug_assert!(!self.occupee());
        if neuf.saute {
            self.e.tombe.store(true, Release);
            self.etape = Etape::Rideau;
        } else {
            self.etape = Etape::Pret;
        }
        self.neuf = Some(neuf);
    }

    /// Celui qui ne sert plus à rien, à détruire ailleurs.
    pub fn rendre(&mut self) -> Option<Box<Etat>> {
        self.vieux.take_if(|_| self.etape == Etape::Repos)
    }

    /// Chaque étage a-t-il un peu d'avance sur la carte, et le premier, que les autres lisent, est-il le plus avancé ? Sinon, le prochain
    /// bloc de l'un d'eux nous rappelle : c'est dit avant de regarder.
    fn assez_d_avance(&self) -> bool {
        self.e.attendu.store(true, SeqCst);
        let (ici, carte, postes) = (self.ici(), self.e.carte, self.e.actifs());
        let haut = postes[0].fait.load(Acquire);
        let tot = |p: &Poste| {
            let fait = p.fait.load(Acquire);
            fait < ici + (4 * carte).min(carte + Echange::regard(p.bloc.load(Relaxed))) || fait > haut
        };
        let assez = !postes.iter().any(tot);
        if assez {
            self.e.attendu.store(false, Relaxed);
        }
        assez
    }

    fn raccorder(&mut self) {
        let e = self.e.clone();
        if self.etape == Etape::Pret {
            if !self.assez_d_avance() {
                return;
            }
            let (haut, neuf) = (e.postes[0].fait.load(Acquire), self.neuf.as_ref().expect("prêt"));
            let pas = (haut..haut + (0.25 * e.frequence) as i64).step_by(PAS as usize);
            let manque = pas.map(|c| neuf.etages.iter().map(|e| e.graphe.demander(None, c, PAS)).sum::<i32>()).sum();
            if !self.chaud(manque) {
                return;
            }
            e.besoin.store(NULLE_PART, Relaxed);
            let mut t = e.tenir(0..1);
            // Les autres s'y arrêteront : ils ne dépassent jamais le premier.
            let w = e.postes[0].fait.load(Acquire);
            e.bascule.store(w, Relaxed);
            e.actifs()[1..].iter().for_each(|p| p.arret.store(w, Release));
            self.passer(0, &mut t.paliers[0], w);
            self.etape = Etape::Cascade(0);
        }
        while let Etape::Cascade(k) = self.etape {
            let w = e.bascule.load(Relaxed);
            let Some(p) = e.actifs().get(k + 1) else {
                self.a_la_carte();
                break;
            };
            // L'ancien s'éteint en lisant déjà ce que l'étage du dessus vient d'écrire.
            if p.fait.load(Acquire) != w || e.postes[k].fait.load(Acquire) == w {
                e.attendu.store(true, Release);
                if p.fait.load(Acquire) != w || e.postes[k].fait.load(Acquire) == w {
                    break;
                }
            }
            let mut t = e.tenir(k + 1..k + 2);
            self.passer(k + 1, &mut t.paliers[0], w);
            p.arret.store(i64::MAX, Release);
            self.etape = Etape::Cascade(k + 1);
        }
        if self.etape == Etape::Carte && e.suivant.load(Acquire).is_null() {
            self.finir();
        }
        if self.etape == Etape::Rideau && e.tombe_fait.swap(false, AcqRel) {
            self.repartir();
        }
    }

    /// Un étage passe à l'état suivant, à l'horloge où il s'est arrêté.
    fn passer(&mut self, t: usize, p: &mut Palier, w: i64) {
        let etage = &mut self.neuf.as_mut().expect("un état attend").etages[t];
        self.sonde.amorce.store(i64::from(etage.graphe.amorce()) * p.bloc, Relaxed);
        self.besoins[t] = unsafe { etage.graphe.suivre(p.graphe(), w, if t == 0 { AMORCE } else { 0 }) };
        p.viser(etage);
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
        let (e, besoin) = (self.e.clone(), self.e.besoin.load(Relaxed));
        let encore = |(p, b): (&Poste, &i64)| p.fait.load(Acquire) < *b;
        if e.actifs().iter().zip(&self.besoins).any(encore) || self.ici() < besoin.saturating_add(e.carte) {
            return;
        }
        e.tenir(0..self.etat.etages.len()).paliers.iter().for_each(|p| unsafe { (*p.graphe()).lacher() });
        self.sonde.editions.fetch_add(1, Relaxed);
        self.etape = Etape::Repos;
        self.compter_les_manques();
    }

    fn compter_les_manques(&mut self) {
        self.manques += self.vieux.as_ref().map_or(0, |v| v.manques());
    }

    /// Le rideau est tombé : plus rien ne tourne sur le fil de la carte. L'état suivant prend la place, un peu plus loin.
    fn repartir(&mut self) {
        let e = self.e.clone();
        let mut neuf = self.neuf.take().expect("un état attend");
        {
            let _t = e.tenir(0..ETAGES);
            unsafe { neuf.heriter(&self.etat) };
            // Plus personne ne calcule l'ancien.
            e.actifs().iter().for_each(|p| p.arret.store(NULLE_PART, Release));
        }
        self.vieux = Some(std::mem::replace(&mut self.etat, neuf));
        self.installer(i64::MAX / 4);
        let c = self.poser(None, self.joue());
        e.leve.store(c, Relaxed);
        e.trajet.store(&raw mut self.etat.trajet, Release);
        self.sonde.sauts.fetch_add(1, Relaxed);
        self.etape = Etape::Repos;
        self.compter_les_manques();
    }

    pub fn raconter(&self) {
        let (s, e) = (&self.sonde, &self.e);
        s.manques.store(self.manques + self.etat.manques(), Relaxed);
        let plus = |f: fn(&Poste) -> u64| e.actifs().iter().map(f).max().unwrap_or(0);
        s.cout.store(plus(|p| p.cout.load(Relaxed)), Relaxed);
        s.pire.store(plus(|p| p.pire.load(Relaxed)), Relaxed);
        e.calme.store(e.au_calme() && !self.presse(), Release);
    }

    /// Ses états, à garder tant que la carte peut encore les lire.
    #[allow(clippy::vec_box)] // elle en tient l'adresse
    pub fn restes(mut self) -> Vec<Box<Etat>> {
        self.e.fini.store(true, Release);
        self.e.postes.iter().for_each(Poste::reveiller);
        self.equipiers.drain(..).for_each(|f| _ = f.join());
        [Some(self.etat), self.neuf, self.vieux].into_iter().flatten().collect()
    }
}
