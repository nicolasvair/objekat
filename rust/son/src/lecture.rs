//! Le lecteur : ce que l'app pilote. Trois fils à lui : la séance calcule d'avance, l'atelier monte chaque nouvel état du projet, et la carte
//! appelle [`Sortie`]. L'app n'attend aucun des trois.

use crate::effets::ecouter;
pub use crate::etat::latence_jouee;
use crate::etat::{Cadre, Cles, Etat};
use crate::fils::{aides, sans_minuscules, temps_reel};
use crate::metre::Metres;
use crate::plan::{Contexte, Nom, Plan};
use crate::seance::{Echange, Seance, Sonde};
use crate::sons::Sons;
use objekat_modele::Document;
use objekat_modele::Id;
use std::collections::VecDeque;
use std::sync::atomic::{AtomicBool, AtomicI64, AtomicU8, AtomicU64, AtomicUsize, Ordering::*};
use std::sync::{Arc, Condvar, Mutex};
use std::thread::{JoinHandle, Thread};
use std::time::{Duration, Instant};

/// Le moteur compte ses blocs jusque-là : une carte qui en rend de plus gros est servie en plusieurs fois.
const BLOC_MAXIMAL: usize = 4096;
/// Les étages calculent au moins à ce bloc.
const BLOC_DE_SEANCE: usize = 512;
/// Les canaux d'une carte, au plus.
const CANAUX: usize = 64;

#[derive(Clone, Copy, Debug)]
pub struct Reglage {
    pub frequence: f64,
    /// Le bloc de la carte.
    pub bloc: usize,
    pub paires: usize,
    /// Lire les sons avec le filtre des rendus, plus lent : pour comparer les deux au bit près.
    pub fin: bool,
}

enum Geste {
    Jouer(i64),
    Aller(i64),
    Arreter,
    Boucler(i64, i64),
}

type Entendu = Box<dyn FnOnce() -> (Document, Contexte) + Send>;

/// Ce qui attend l'atelier.
struct Chantier {
    document: Option<(u64, Entendu)>,
    /// La séance peut prendre un autre état.
    libre: bool,
    vieux: Option<Box<Etat>>,
}

struct Partage {
    echange: Arc<Echange>,
    sonde: Arc<Sonde>,
    gestes: Mutex<VecDeque<Geste>>,
    chantier: Mutex<Chantier>,
    au_travail: Condvar,
    /// Monté par l'atelier, à prendre par la séance, avec le numéro du document d'où il vient.
    neuf: Mutex<Option<(u64, Box<Etat>)>>,
    /// Les derniers états, gardés tant que la carte peut les lire.
    #[allow(clippy::vec_box)] // la carte en tient l'adresse
    restes: Mutex<Vec<Box<Etat>>>,
    quitter: AtomicBool,
    /// Le dernier geste posé, et l'horloge où il s'entend.
    faits: AtomicU64,
    atterri: AtomicI64,
    /// Le dernier document qui s'entend.
    servi: AtomicU64,
    /// Ce qu'a pris la préparation du dernier état, en microsecondes.
    prepare: AtomicU64,
    metres: Metres,
    averti: Box<dyn Fn() + Send + Sync>,
    bande: Bande,
    blocs: AtomicU64,
    retards: AtomicU64,
    travers: AtomicU64,
    charge: Arc<Charge>,
}

/// La machine suit-elle ? Au-delà de la limite, le son est coupé le temps d'un bloc (S-AUD-06). La même d'une carte à l'autre.
pub struct Charge {
    /// La part d'un bloc que le fil de la carte peut prendre, en f64.
    limite: AtomicU64,
    coupes: AtomicU64,
}

impl Default for Charge {
    fn default() -> Self {
        Self { limite: AtomicU64::new(0.98f64.to_bits()), coupes: AtomicU64::new(0) }
    }
}

impl Charge {
    pub fn limiter(&self, part: f64) {
        self.limite.store(part.to_bits(), Relaxed);
    }

    /// Les blocs coupés depuis le lancement.
    pub fn coupes(&self) -> u64 {
        self.coupes.load(Relaxed)
    }
}

impl Partage {
    fn servir(&self, numero: u64) {
        self.servi.store(numero, Release);
        (self.averti)();
    }

    fn liberer(&self, vieux: Option<Box<Etat>>) {
        let mut c = self.chantier.lock().unwrap();
        (c.libre, c.vieux) = (true, vieux);
        self.au_travail.notify_one();
    }
}

/// Le fil du modèle la tient.
pub struct Lecteur {
    p: Arc<Partage>,
    fils: Vec<JoinHandle<()>>,
    seance: Thread,
    pub reglage: Reglage,
    pub bloc_de_seance: usize,
    postes: u64,
    documents: u64,
    joue: bool,
    /// Ce que la main a demandé, tant que le geste n'est pas entendu.
    voulu: i64,
    boucle: (i64, i64),
}

impl Lecteur {
    /// Le lecteur, et ce que la carte doit appeler.
    /// `averti` : le dernier état donné s'entend.
    pub fn nouveau(
        reglage: Reglage,
        sons: Sons,
        charge: Arc<Charge>,
        averti: impl Fn() + Send + Sync + 'static,
    ) -> (Self, Sortie) {
        let bloc = (1..).map(|k| reglage.bloc / k).find(|b| *b <= BLOC_MAXIMAL && reglage.bloc.is_multiple_of(*b));
        let bloc = bloc.expect("un bloc d'une image convient toujours");
        let bloc_de_seance = if bloc >= BLOC_DE_SEANCE { bloc } else { BLOC_DE_SEANCE.div_ceil(bloc) * bloc };
        let cadre = Cadre {
            frequence: reglage.frequence,
            carte: bloc,
            bloc: bloc_de_seance,
            paires: reglage.paires.clamp(1, CANAUX / 2),
            fils: aides(),
            fin: reglage.fin,
        };
        let p = Arc::new(Partage {
            echange: Arc::new(Echange::nouveau(reglage.frequence, bloc)),
            sonde: Arc::default(),
            gestes: Mutex::default(),
            chantier: Mutex::new(Chantier { document: None, libre: true, vieux: None }),
            au_travail: Condvar::new(),
            neuf: Mutex::new(None),
            restes: Mutex::default(),
            quitter: AtomicBool::new(false),
            faits: AtomicU64::new(0),
            atterri: AtomicI64::new(i64::MIN),
            servi: AtomicU64::new(0),
            prepare: AtomicU64::new(0),
            metres: Metres::a(reglage.frequence),
            averti: Box::new(averti),
            bande: Bande::default(),
            blocs: AtomicU64::new(0),
            retards: AtomicU64::new(0),
            travers: AtomicU64::new(0),
            charge,
        });
        let lancer = |nom: &str, f: Box<dyn FnOnce() + Send>| {
            std::thread::Builder::new().name(nom.into()).spawn(f).expect("le système donne un fil")
        };
        let q = p.clone();
        let seance = lancer("séance", Box::new(move || seance(&q, &cadre)));
        let (q, fil) = (p.clone(), seance.thread().clone());
        let atelier = lancer("atelier", Box::new(move || atelier(&q, &cadre, &sons, &fil)));
        let sortie = Sortie {
            p: p.clone(),
            seance: seance.thread().clone(),
            bloc,
            paires: cadre.paires,
            frequence: reglage.frequence,
            entre: false,
            dernier: None,
            usage: 0.0,
        };
        let moi = Self {
            p,
            seance: seance.thread().clone(),
            fils: vec![seance, atelier],
            reglage,
            bloc_de_seance,
            postes: 0,
            documents: 0,
            joue: false,
            voulu: 0,
            boucle: (0, 0),
        };
        (moi, sortie)
    }

    /// Le projet tel qu'il est maintenant. Un état plus récent remplace celui qui attendait encore.
    /// `entendu` donne le document à jouer et ce qu'il faut en savoir ; il est appelé sur un autre fil, et pas du tout si un plus récent arrive.
    pub fn suivre(&mut self, entendu: impl FnOnce() -> (Document, Contexte) + Send + 'static) {
        self.documents += 1;
        self.p.chantier.lock().unwrap().document = Some((self.documents, Box::new(entendu)));
        self.p.au_travail.notify_one();
    }

    /// Le dernier état donné s'entend déjà.
    pub fn a_jour(&self) -> bool {
        self.p.servi.load(Acquire) == self.documents
    }

    fn poster(&mut self, g: Geste) {
        self.postes += u64::from(!matches!(g, Geste::Boucler(..)));
        {
            let mut gestes = self.p.gestes.lock().unwrap();
            gestes.push_back(g);
            self.p.echange.dort.store(false, Release);
        }
        self.seance.unpark();
    }

    fn images(&self, secondes: f64) -> i64 {
        (secondes * self.reglage.frequence).round() as i64
    }

    pub fn joue(&self) -> bool {
        self.joue
    }

    /// La tête, telle qu'on l'entend, en échantillons de la timeline.
    pub fn tete(&self) -> i64 {
        let (e, p) = (&self.p.echange, &self.p);
        let ici = e.maintenant.load(Acquire);
        if p.faits.load(Acquire) != self.postes || ici < p.atterri.load(Relaxed) { self.voulu } else { e.horloge.lire(ici).0 }
    }

    pub fn position(&self) -> f64 {
        self.tete() as f64 / self.reglage.frequence
    }

    pub fn jouer(&mut self) {
        if !self.joue {
            self.voulu = self.tete();
            self.joue = true;
            self.p.metres.vider(self.p.echange.maintenant.load(Acquire));
            self.poster(Geste::Jouer(self.voulu));
        }
    }

    pub fn arreter(&mut self) {
        if self.joue {
            self.voulu = self.tete();
            self.joue = false;
            self.poster(Geste::Arreter);
        }
    }

    /// S'arrête, et rend la main quand plus rien ne s'entend : la carte peut partir sans claquer. Un peu plus si elle ne répond plus.
    pub fn se_taire(&mut self) {
        let fin = Instant::now() + Duration::from_millis(300);
        self.arreter();
        let (p, reste) = (&self.p, self.images(0.01));
        let tu = || p.faits.load(Acquire) == self.postes && p.echange.maintenant.load(Acquire) >= p.atterri.load(Relaxed) + reste;
        while !tu() && Instant::now() < fin {
            std::thread::sleep(Duration::from_millis(1));
        }
    }

    pub fn aller(&mut self, secondes: f64) {
        self.voulu = self.images(secondes);
        self.poster(Geste::Aller(self.voulu));
    }

    /// Boucle entre `a` et `b` sans jamais bouger la tête. Aucune : plus de boucle. Une tête déjà au bout ou après continue tout droit :
    /// la boucle n'est alors pas prise, et c'est faux.
    pub fn boucler(&mut self, bornes: Option<(f64, f64)>) -> bool {
        let bornes = bornes.map(|(a, b)| (self.images(a), self.images(b))).filter(|(a, b)| b > a && self.tete() < *b);
        self.boucle = bornes.unwrap_or_default();
        self.poster(Geste::Boucler(self.boucle.0, self.boucle.1));
        bornes.is_some()
    }

    /// Vide s'il n'y en a pas.
    pub fn boucle(&self) -> (i64, i64) {
        self.boucle
    }

    /// Le plus fort de ce qu'on a entendu d'un bus depuis la dernière lecture, une seconde au plus : 1 = plein niveau.
    pub fn crete(&self, bus: Id) -> f32 {
        self.p.metres.lire(bus, self.p.echange.maintenant.load(Acquire), self.reglage.frequence as i64)
    }

    /// La même chose d'un plugin, à sa sortie, s'il est demandé à [`Self::mesures_des_plugins`].
    pub fn crete_d_un_plugin(&self, id: Id) -> f32 {
        self.p.metres.lire_un_plugin(id, self.p.echange.maintenant.load(Acquire), self.reglage.frequence as i64)
    }

    pub fn mesures_des_plugins(&self) -> &Metres {
        &self.p.metres
    }

    /// Garde ce qui sort de la paire `paire`, à partir du prochain départ.
    pub fn enregistrer(&self, paire: usize, secondes: f64) {
        self.p.bande.preparer(paire.min(self.reglage.paires - 1), (secondes * self.reglage.frequence) as usize, ATTEND);
    }

    /// Ce qui a été gardé, gauche et droite.
    pub fn bande(&self) -> [Vec<f32>; 2] {
        self.p.bande.copier()
    }

    pub fn mesures(&self) -> Mesures {
        let (p, s, ms) = (&self.p, &self.p.sonde, |x: &AtomicU64| x.load(Relaxed) as f64 / 1e3);
        Mesures {
            horloge: p.echange.maintenant.load(Relaxed),
            blocs: p.blocs.load(Relaxed),
            retards: p.retards.load(Relaxed),
            travers: p.travers.load(Relaxed),
            manques: s.manques.load(Relaxed),
            editions: s.editions.load(Relaxed),
            sauts: s.sauts.load(Relaxed),
            amorce: s.amorce.load(Relaxed),
            prepare: ms(&p.prepare),
            cout: ms(&s.cout),
            pire: ms(&s.pire),
            depart: p.bande.depart.load(Relaxed),
            garde: p.bande.garde.load(Relaxed) as i64,
        }
    }
}

impl Drop for Lecteur {
    fn drop(&mut self) {
        self.p.quitter.store(true, Release);
        self.seance.unpark();
        // Sous le verrou, sinon l'atelier pourrait s'endormir juste après avoir regardé.
        drop(self.p.chantier.lock());
        self.p.au_travail.notify_one();
        self.fils.drain(..).for_each(|f| _ = f.join());
    }
}

/// Ce que `perf.audio_probe` montre.
#[derive(Clone, Copy, Debug)]
pub struct Mesures {
    pub horloge: i64,
    pub blocs: u64,
    /// Appels de la carte venus plus d'un bloc et demi après le précédent.
    pub retards: u64,
    /// Ceux d'une taille que le lecteur ne sait pas servir.
    pub travers: u64,
    /// Blocs joués sans que la séance les ait préparés à temps.
    pub manques: u64,
    pub editions: u64,
    /// Ceux qui ont passé par un court silence.
    pub sauts: u64,
    pub amorce: i64,
    /// La préparation du dernier état du projet, en ms.
    pub prepare: f64,
    /// Un bloc de la séance, en ms : en moyenne, et le pire.
    pub cout: f64,
    pub pire: f64,
    pub depart: i64,
    pub garde: i64,
}

// ---- le fil de la séance

fn seance(p: &Partage, cadre: &Cadre) {
    temps_reel(1000.0 * cadre.carte as f64 / cadre.frequence);
    sans_minuscules();
    let (mut seance, mut numero): (Option<Seance>, u64) = (None, 0);
    while !p.quitter.load(Acquire) {
        let Some(s) = &mut seance else {
            let premier = p.neuf.lock().unwrap().take();
            match premier {
                Some((n, etat)) => {
                    seance = Some(Seance::commencer(etat, p.echange.clone(), p.sonde.clone()));
                    p.servir(n);
                    p.liberer(None);
                }
                None => std::thread::park(),
            }
            continue;
        };
        while !s.occupee() {
            let premier = p.gestes.lock().unwrap().front().map(|g| match g {
                Geste::Jouer(t) => Some(*t),
                Geste::Aller(t) if s.joue() => Some(*t),
                _ => None,
            });
            // Un départ dont les sons ne sont pas encore lus attend un peu.
            let Some(depart) = premier else { break };
            if depart.is_some_and(|t| !s.prete_a_partir(t)) {
                break;
            }
            let g = p.gestes.lock().unwrap().pop_front().expect("seul ce fil en enlève");
            executer(p, s, &g);
        }
        if !s.occupee()
            && let Some((n, etat)) = p.neuf.lock().unwrap().take()
        {
            s.recevoir(etat);
            numero = n;
        }
        s.avancer(&p.quitter);
        if let Some(vieux) = s.rendre() {
            p.servir(numero);
            p.liberer(Some(vieux));
        }
        s.raconter();
        p.echange.presse.store(s.presse(), Release);
        if s.sommeille() {
            let (gestes, neuf) = (p.gestes.lock().unwrap(), p.neuf.lock().unwrap());
            p.echange.dort.store(gestes.is_empty() && neuf.is_none(), Release);
        }
        if s.au_calme() && (s.presse() || p.gestes.lock().unwrap().is_empty()) {
            std::thread::park();
        }
    }
    *p.restes.lock().unwrap() = seance.map(Seance::restes).unwrap_or_default();
}

fn executer(p: &Partage, s: &mut Seance, g: &Geste) {
    let a = match *g {
        Geste::Boucler(a, b) => return s.boucler(a, b),
        Geste::Jouer(t) => s.poser(Some(t), true),
        // À l'arrêt, un déplacement ne refait rien entendre.
        Geste::Aller(t) => s.poser(Some(t), s.joue()),
        Geste::Arreter => s.poser(None, false),
    };
    if matches!(g, Geste::Jouer(_)) {
        p.bande.partir(a);
    }
    p.atterri.store(a, Relaxed);
    p.faits.fetch_add(1, Release);
}

// ---- l'atelier

fn atelier(p: &Partage, cadre: &Cadre, sons: &Sons, seance: &Thread) {
    let (mut cles, mut en_place) = (Cles::default(), std::ptr::null::<Etat>());
    loop {
        let (numero, entendu) = {
            let mut c = p.chantier.lock().unwrap();
            loop {
                if let Some(vieux) = c.vieux.take() {
                    drop(c);
                    drop(vieux);
                    sons.balayer();
                    p.metres.balayer();
                    c = p.chantier.lock().unwrap();
                    continue;
                }
                if p.quitter.load(Acquire) {
                    return;
                }
                if c.libre && c.document.is_some() {
                    c.libre = false;
                    break c.document.take().expect("vu à l'instant");
                }
                c = p.au_travail.wait(c).unwrap();
            }
        };
        let debut = Instant::now();
        let (doc, mut contexte) = entendu();
        contexte.paires = Some(cadre.paires);
        let Some(mut plan) = Plan::de(&doc, sons, &contexte) else {
            p.servir(numero); // sans Main, rien ne se joue : on garde ce qui s'entend
            p.liberer(None);
            continue;
        };
        for n in &mut plan.noeuds {
            if let Nom::Stem(bus) = n.nom {
                n.metre = Some(p.metres.prendre(bus));
            }
            ecouter(&mut n.effets, &|id| p.metres.prise(id));
        }
        let mut neuf = Box::new(Etat::monter(&Arc::new(plan), &mut cles, cadre, contexte.complexe, &p.echange.horloge));
        // Celui que la séance joue : elle le garde tant qu'on ne lui en donne pas un autre.
        if let Some(ancien) = unsafe { en_place.as_ref() } {
            unsafe { neuf.preparer(ancien) };
        }
        p.prepare.store(debut.elapsed().as_micros() as u64, Relaxed);
        en_place = &raw const *neuf;
        {
            let mut place = p.neuf.lock().unwrap();
            *place = Some((numero, neuf));
            p.echange.dort.store(false, Release);
        }
        seance.unpark();
    }
}

// ---- le fil de la carte

/// Ce que la carte appelle. Ni attente, ni mémoire demandée : ce qui n'est pas prêt est du silence.
pub struct Sortie {
    p: Arc<Partage>,
    seance: Thread,
    bloc: usize,
    paires: usize,
    frequence: f64,
    entre: bool,
    dernier: Option<Instant>,
    /// La part d'un bloc que prend celui-ci, lissée.
    usage: f64,
}

impl Sortie {
    /// Remplit `n` images de chaque canal : deux par paire ouverte.
    ///
    /// # Safety
    /// Chaque adresse tient `n` images.
    pub unsafe fn rappel(&mut self, canaux: &[*mut f32], n: usize) {
        let p = &*self.p;
        if !std::mem::replace(&mut self.entre, true) {
            sans_minuscules();
        }
        let debut = Instant::now();
        let trop = 1.5 * n as f64 / self.frequence;
        if self.dernier.replace(debut).is_some_and(|d| (debut - d).as_secs_f64() > trop) {
            p.retards.fetch_add(1, Relaxed);
        }
        p.blocs.fetch_add(1, Relaxed);
        let m = 2 * self.paires;
        let juste = n.is_multiple_of(self.bloc) && canaux.len() >= m;
        if !juste {
            p.travers.fetch_add(1, Relaxed);
        }
        let silence = |de: usize| canaux.iter().for_each(|c| unsafe { c.add(de).write_bytes(0, n - de) });
        if !juste || p.echange.dort.load(Acquire) {
            return silence(0);
        }
        if self.usage > f64::from_bits(p.charge.limite.load(Relaxed)) {
            p.charge.coupes.fetch_add(1, Relaxed);
            self.usage = (self.usage * 0.99).min(0.9); // le suivant est essayé
            return silence(0);
        }
        canaux[m..].iter().for_each(|c| unsafe { c.write_bytes(0, n) });
        let mut la = [std::ptr::null_mut(); CANAUX];
        for k in (0..n).step_by(self.bloc) {
            la.iter_mut().zip(&canaux[..m]).for_each(|(l, c)| *l = unsafe { c.add(k) });
            let (e, c) = (&p.echange, p.echange.maintenant.load(Relaxed));
            if !unsafe { e.bloc(self.bloc, &la[..m]) } {
                return silence(k);
            }
            unsafe { p.bande.garder(c, &la[..m], self.bloc) };
            if e.passer_la_main(c, self.bloc as i64) || e.presse.load(Acquire) {
                self.seance.unpark();
            }
        }
        let part = debut.elapsed().as_secs_f64() * self.frequence / n as f64;
        self.usage += 0.2 * (part - self.usage);
    }

    /// Hors du temps, pour les essais : attend que la séance ait fini tout ce qu'elle peut faire d'ici au prochain bloc. Faux : rien n'est
    /// venu en dix secondes.
    pub fn attendre(&self) -> bool {
        let e = &self.p.echange;
        let debut = Instant::now();
        let pret = || {
            let loin = e.maintenant.load(Relaxed) + self.bloc as i64;
            e.actifs().iter().all(|p| p.fait.load(Acquire) >= loin + p.bloc.load(Relaxed))
        };
        while !pret() {
            if debut.elapsed() > Duration::from_secs(10) {
                return false;
            }
            self.seance.unpark();
            std::thread::yield_now();
        }
        true
    }
}

// ---- la preuve : ce qui sort

const ARRETEE: u8 = 0;
const ATTEND: u8 = 1;
const TOURNE: u8 = 2;

/// Ce qui sort de la carte, gardé pour le relire. Rien n'est réservé tant qu'on ne demande rien.
#[derive(Default)]
pub(crate) struct Bande {
    etat: AtomicU8,
    paire: AtomicUsize,
    depart: AtomicI64,
    garde: AtomicUsize,
    /// Entrelacé. Le fil de la carte ne fait qu'essayer de le prendre.
    son: Mutex<Vec<f32>>,
}

impl Bande {
    fn preparer(&self, paire: usize, images: usize, etat: u8) {
        self.etat.store(ARRETEE, Release);
        *self.son.lock().unwrap() = vec![0.0; 2 * images];
        self.garde.store(0, Relaxed);
        self.paire.store(paire, Relaxed);
        self.etat.store(etat, Release);
    }

    pub(crate) fn tourne(&self) -> bool {
        self.etat.load(Acquire) == TOURNE
    }

    /// Dès maintenant, `depart` étant la prochaine image.
    pub(crate) fn tourner(&self, paire: usize, images: usize, depart: i64) {
        self.depart.store(depart, Relaxed);
        self.preparer(paire, images, TOURNE);
    }

    pub(crate) fn arreter(&self) -> bool {
        self.etat.swap(ARRETEE, AcqRel) != ARRETEE
    }

    fn partir(&self, a: i64) {
        if self.etat.load(Acquire) == ATTEND {
            self.depart.store(a, Relaxed);
            self.etat.store(TOURNE, Release);
        }
    }

    /// # Safety
    /// Chaque adresse tient `n` images.
    pub(crate) unsafe fn garder(&self, c: i64, canaux: &[*mut f32], n: usize) {
        if self.etat.load(Acquire) != TOURNE {
            return;
        }
        let Ok(mut son) = self.son.try_lock() else { return };
        let (k, a) = (2 * self.paire.load(Relaxed), self.depart.load(Relaxed));
        let (Some(&g), Some(&d)) = (canaux.get(k), canaux.get(k + 1)) else { return };
        for i in 0..n {
            let Ok(j) = usize::try_from(c + i as i64 - a) else { continue };
            let Some(image) = son.get_mut(2 * j..2 * j + 2) else { break };
            (image[0], image[1]) = unsafe { (*g.add(i), *d.add(i)) };
            self.garde.store(j + 1, Release);
        }
    }

    pub(crate) fn copier(&self) -> [Vec<f32>; 2] {
        let (n, son) = (self.garde.load(Acquire), self.son.lock().unwrap());
        [0, 1].map(|c| son.iter().skip(c).step_by(2).take(n).copied().collect())
    }
}
