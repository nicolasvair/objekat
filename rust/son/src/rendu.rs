//! Un rendu : le projet joué hors du temps, à côté de la lecture et sans rien lui prendre, avec sa propre horloge.

use crate::fichiers::{Ecrivain, Format};
use crate::graphe::{Graphe, Reglages, entrer};
use crate::plan::Plan;
use moteur::api::{Map, Seg};
use std::path::Path;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering::Relaxed};

const BLOC: usize = 512;
/// Le pas des demandes au disque, et l'avance qu'elles prennent.
const PAS: i64 = 4096;
const AVANCE: f64 = 8.0;
/// L'en-tête d'un WAV est remis à jour toutes les six secondes de son.
const ENTETE: f64 = 6.0;

/// Ce qu'on demande : de `de` à `a`, en secondes.
#[derive(Clone, Copy, Debug)]
pub struct Demande {
    pub de: f64,
    pub a: f64,
    pub frequence: f64,
    pub format: Format,
    pub bits: i32,
    pub tramage: bool,
    /// Le projet entier : après `a`, on laisse les queues finir (M-EXP-14).
    pub queues: bool,
}

/// Le plus qu'on laisse à une queue, et ce qu'il faut de silence pour la dire finie, en secondes.
const QUEUE: f64 = 10.0;
const CALME: f64 = 0.5;
/// Le silence : sous -90 dBFS.
const SEUIL: f32 = 3.162_277_6e-5;

/// Retient ce qui n'est peut-être que le silence de la fin.
struct Fin {
    de: i64,
    besoin: usize,
    pas: f32,
    calme: usize,
    retenu: [Vec<f32>; 2],
}

impl Fin {
    /// Prend un bloc, écrit ce qui est sûr. Vrai : les queues sont éteintes.
    fn prendre(&mut self, a: i64, blocs: [&[f32]; 2], f: &mut Ecrivain, ecrit: &mut bool) -> bool {
        // Le son tel qu'il sera dans le fichier, au nombre de bits près.
        let muet = |x: f32| ((x / self.pas).floor() * self.pas).abs() < SEUIL;
        let n = blocs[0].len();
        let fini = (0..n).position(|i| {
            let calme = a + i as i64 >= self.de && blocs.iter().all(|b| muet(b[i]));
            self.calme = if calme { self.calme + 1 } else { 0 };
            self.calme >= self.besoin
        });
        let pris = fini.map_or(n, |i| i + 1);
        self.retenu.iter_mut().zip(blocs).for_each(|(r, b)| r.extend_from_slice(&b[..pris]));
        self.ecrire(self.calme, f, ecrit);
        fini.is_some()
    }

    fn ecrire(&mut self, garder: usize, f: &mut Ecrivain, ecrit: &mut bool) {
        let [g, d] = &mut self.retenu;
        let sur = g.len() - garder;
        *ecrit &= sur == 0 || f.ecrire(&mut g[..sur], &mut d[..sur]);
        g.drain(..sur);
        d.drain(..sur);
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Echec {
    Arrete,
    DestinationOccupee,
    Preparation,
    Ecriture,
    /// Le disque a refusé un morceau de son : mieux vaut pas de fichier qu'un fichier troué.
    SonIllisible,
}

impl Echec {
    pub fn message(self) -> &'static str {
        match self {
            Self::Arrete => "Cancelled",
            Self::DestinationOccupee => "the destination exists and cannot be replaced",
            Self::Preparation => "the file could not be created",
            Self::Ecriture => "writing failed (disk full?)",
            Self::SonIllisible => "a sound could not be read to its end (disk unplugged?)",
        }
    }
}

/// L'horloge d'un rendu : arrêtée au départ pendant que le graphe s'amorce, puis en marche.
struct Horloge(*mut Map);

impl Horloge {
    fn de(depart: i64) -> Self {
        let h = Self(moteur::api::op_map_create());
        for (clock, playing) in [(-(1 << 40), 0), (0, 1)] {
            let s = Seg { clock, time: depart, playing, ..unsafe { std::mem::zeroed() } };
            unsafe { moteur::api::op_map_push(h.0, &s) };
        }
        h
    }
}

impl Drop for Horloge {
    fn drop(&mut self) {
        unsafe { moteur::api::op_map_destroy(self.0) };
    }
}

/// Joue `plan` et donne chaque bloc à `vers`, avec sa place dans le rendu ; `vers` rend faux pour s'arrêter. Rend vrai si tout a été lu.
/// Le fil qui appelle y perd ses nombres minuscules : lui en donner un.
pub fn jouer(
    plan: Arc<Plan>,
    frequence: f64,
    de: i64,
    total: i64,
    mut vers: impl FnMut(i64, &mut [f32], &mut [f32]) -> bool,
) -> bool {
    let fils = std::thread::available_parallelism().map_or(1, |n| n.get().saturating_sub(2).clamp(1, 6));
    let horloge = Horloge::de(de);
    let refus = |p: &Plan| p.sons.iter().map(|s| s.refus()).sum::<u32>();
    let avant = refus(&plan);
    // L'horloge est libérée après lui : les variables partent dans l'ordre inverse de leur naissance.
    let mut g = unsafe { Graphe::monter(plan, Reglages { frequence, bloc: BLOC, fils, hors_temps: true }, horloge.0) };
    entrer(std::ptr::null_mut(), -1);
    let (mut gauche, mut droite) = (vec![0.0; BLOC], vec![0.0; BLOC]);
    let (mut a, avance) = (-i64::from(g.amorce()) * BLOC as i64, (AVANCE * frequence) as i64);
    let mut vu = a;
    while a < total {
        while vu < a + avance {
            g.demander(vu, PAS as i32);
            vu += PAS;
        }
        g.bloc(a, &mut gauche, &mut droite);
        if a >= 0 {
            let n = (total - a).min(BLOC as i64) as usize;
            if !vers(a, &mut gauche[..n], &mut droite[..n]) {
                break;
            }
        }
        a += BLOC as i64;
    }
    refus(g.plan()) == avant
}

/// Rend `plan` dans un fichier. Sur un fil à lui.
pub fn exporter(plan: Arc<Plan>, chemin: &Path, d: &Demande, arret: &AtomicBool) -> Result<(), Echec> {
    let images = |s: f64| (s * d.frequence).round() as i64;
    let (de, contenu) = (images(d.de), images(d.a - d.de));
    let total = if d.queues { images(d.a + QUEUE - d.de) } else { contenu };
    if chemin.is_file() && std::fs::remove_file(chemin).is_err() {
        return Err(Echec::DestinationOccupee);
    }
    let _ = chemin.parent().map(std::fs::create_dir_all);
    let mut fichier = Ecrivain::ouvrir(chemin, d.format, d.frequence, d.bits, de).ok_or(Echec::Preparation)?;
    let tramer = d.tramage && d.bits < 32;
    let mut trames = [Trame::new(d.bits, 1), Trame::new(d.bits, 2)];
    let (mut ecrit, mut eteint, mut entete) = (true, false, images(ENTETE));
    let pas = 1.0 / 2f32.powi(d.bits - 1);
    let mut queue = d.queues.then(|| Fin {
        de: contenu,
        besoin: (CALME * d.frequence).ceil() as usize,
        pas,
        calme: 0,
        retenu: [vec![], vec![]],
    });
    let lu = jouer(plan, d.frequence, de, total, |a, g, dr| {
        if tramer {
            trames.iter_mut().zip([&mut *g, &mut *dr]).for_each(|(t, x)| t.passer(x));
        }
        let fin = a + g.len() as i64;
        eteint = match &mut queue {
            Some(q) => q.prendre(a, [&*g, &*dr], &mut fichier, &mut ecrit),
            None => {
                ecrit = fichier.ecrire(g, dr);
                false
            }
        };
        if d.format == Format::Wav && fin >= entete {
            entete = fin + images(ENTETE);
            fichier.vider();
        }
        ecrit && !eteint && !arret.load(Relaxed)
    });
    if let Some(q) = queue.as_mut().filter(|_| ecrit && !eteint) {
        q.ecrire(0, &mut fichier, &mut ecrit);
    }
    drop(fichier);
    let arrete = arret.load(Relaxed);
    let bilan = match (arrete, ecrit, lu) {
        (true, ..) => Err(Echec::Arrete),
        (_, false, _) => Err(Echec::Ecriture),
        (.., false) => Err(Echec::SonIllisible),
        _ => Ok(()),
    };
    if bilan.is_err() {
        let _ = std::fs::remove_file(chemin);
    }
    bilan
}

/// Le tramage de Tracktion Engine (GPLv3, voir NOTICE) : un bruit d'un pas de large, mis en forme ; un silence exact en reste un.
struct Trame {
    pas: f32,
    hier: f32,
    s1: f32,
    s2: f32,
    graine: u64,
}

impl Trame {
    fn new(bits: i32, graine: u64) -> Self {
        Self { pas: 1.0 / 2f32.powi(bits - 1), hier: 0.0, s1: 0.0, s2: 0.0, graine: graine.wrapping_mul(0x9E37_79B9_7F4A_7C15) }
    }

    fn hasard(&mut self) -> f32 {
        self.graine ^= self.graine << 13;
        self.graine ^= self.graine >> 7;
        self.graine ^= self.graine << 17;
        (self.graine >> 40) as f32 / (1u64 << 24) as f32
    }

    fn passer(&mut self, x: &mut [f32]) {
        for x in x {
            let neuf = self.hasard();
            let bruit = self.pas * 0.5 + self.pas * (neuf - self.hier);
            self.hier = neuf;
            let entre = *x + 0.5 * (self.s1 + self.s1 - self.s2);
            let sort = entre + bruit;
            if x.abs() > 0.000_001 {
                *x = sort;
            }
            (self.s2, self.s1) = (self.s1, entre - sort);
        }
    }
}
