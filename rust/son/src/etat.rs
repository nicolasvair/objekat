//! Un état du projet, monté pour être joué : des étages calculés en avance, et le trajet qui va jusqu'à la carte. Les uns déposent dans des
//! anneaux, l'autre les relit sans jamais attendre.

use crate::effets::Sorte;
use crate::graphe::{Anneau, Graphe, Montage, Reglages, Trajet};
use crate::horloge::Horloge;
use crate::plan::{GROUPE, MAIN, NOTES, Nom, Plan, op_vide};
use moteur::api::OPNode;
use std::collections::{HashMap, HashSet};
use std::sync::Arc;

/// Un nœud qui lit un anneau.
const LECTEUR: i32 = 5;
/// Un anneau tient au moins ça, en échantillons.
const ANNEAU: usize = 65536;

/// Le numéro de chaque nœud, le même d'un état du projet au suivant : il vient de son nom, pas de son rang.
#[derive(Default)]
pub struct Cles(HashMap<(Nom, u32), i32>);

impl Cles {
    fn numeros(&mut self, plan: &Plan) -> Vec<i32> {
        let mut vus: HashMap<Nom, u32> = HashMap::with_capacity(plan.noeuds.len());
        let un = |n: &Nom| {
            let fois = vus.entry(*n).or_default();
            *fois += 1;
            let suivant = self.0.len() as i32 + 1;
            *self.0.entry((*n, *fois)).or_insert(suivant)
        };
        plan.noeuds.iter().map(|n| n.nom).collect::<Vec<_>>().iter().map(un).collect()
    }
}

fn cle_du_noeud(numero: i32) -> i32 {
    2 * numero
}

/// Un bus peut lire plusieurs étages : un lecteur pour chacun.
fn cle_du_lecteur(numero: i32, etage: usize) -> i32 {
    2 * ((1 << 28) + numero + etage as i32 * (1 << 24))
}

/// Le lecteur de la clé que `de` donne à `vers` : le même tant que ces deux-là sont là, quels que soient les autres.
fn cle_de_cote(de: i32, vers: i32, etage: usize, pris: &mut HashSet<i32>) -> i32 {
    let m = (1 << 29) - 1;
    let mut h = (((de as u64) << 32) | vers as u64).wrapping_mul(0x9E37_79B9_7F4A_7C15);
    h ^= h >> 32;
    let mut k = (h.wrapping_mul(8).wrapping_add(etage as u64) & m) as i32;
    while !pris.insert(k) {
        k = (k + 8) & m as i32;
    }
    (1 << 30) + 2 * k
}

fn cle_de_la_paire(k: usize) -> i32 {
    2 * ((1 << 28) - k as i32)
}

/// Ce que la carte impose, et de quoi calculer.
#[derive(Clone, Copy)]
pub struct Cadre {
    pub frequence: f64,
    /// Le bloc de la carte.
    pub carte: usize,
    /// Celui de l'étage, quand il n'y en a qu'un : un multiple.
    pub bloc: usize,
    pub paires: usize,
    pub fils: usize,
    pub fin: bool,
}

/// La plus grande latence qui se choisit.
pub const LATENCE_MAXIMALE: usize = 2048;

/// Le bloc d'une latence : celui de la carte, doublé jusqu'à l'atteindre. Chaque étage est ainsi un multiple des suivants.
pub fn latence_jouee(voulue: usize, carte: usize) -> usize {
    let mut b = carte.max(1);
    while b < voulue && 2 * b <= LATENCE_MAXIMALE {
        b *= 2;
    }
    b
}

/// Ce qui se calcule à un même bloc, en avance sur la carte.
pub struct Etage {
    pub graphe: Graphe,
    pub bloc: usize,
    /// Ceux qu'il écrit.
    pub anneaux: Vec<Arc<Anneau>>,
}

pub struct Etat {
    /// Du plus grand bloc au plus petit. Un seul, sauf « Latence complexe » : un par latence choisie. Un étage lit ceux d'avant.
    pub etages: Vec<Etage>,
    /// Au bloc de la carte, sur son fil. Ses premiers nœuds sont les paires de sortie, dans l'ordre.
    pub trajet: Graphe,
    /// De combien on lit un étage en avance, au plus.
    pub avance: i64,
    /// L'étage de chaque nœud, par son numéro.
    rangs: HashMap<i32, usize>,
    /// Il ne se raccorde pas à celui d'avant : on passe de l'un à l'autre par un court silence.
    pub saute: bool,
}

/// Ce qui donne des messages à celui du dessus : des notes, et chaque groupe sans instrument qui en contient.
fn donnent_des_notes(plan: &Plan) -> Vec<bool> {
    let mut v = vec![false; plan.noeuds.len()];
    for (i, x) in plan.noeuds.iter().enumerate().filter(|(_, x)| x.op.kind == NOTES) {
        v[i] = true;
        let mut g = usize::try_from(x.op.parent).ok();
        while let Some(i) = g.filter(|i| !v[*i] && plan.noeuds[*i].op.kind == GROUPE) {
            if matches!(plan.noeuds[i].effets.first().map(|e| &e.sorte), Some(Sorte::Plugin(b)) if b.instrument) {
                break;
            }
            v[i] = true;
            g = usize::try_from(plan.noeuds[i].op.parent).ok();
        }
    }
    v
}

/// Les blocs des étages, et celui de chaque nœud : le plus grand de ceux qui le reçoivent, donc prêt à temps pour tous.
fn ranger(plan: &Plan, c: &Cadre, complexe: bool) -> (Vec<usize>, Vec<usize>) {
    let n = plan.noeuds.len();
    if !complexe {
        return (vec![c.bloc], vec![0; n]);
    }
    let du_bus = |latence| latence_jouee(latence, c.carte);
    let mut blocs: Vec<usize> = plan.racines.iter().map(|r| du_bus(r.latence)).collect();
    blocs.sort_unstable_by(|a, b| b.cmp(a));
    blocs.dedup();
    let mut rangs = vec![blocs.len() - 1; n];
    for r in &plan.racines {
        rangs[r.noeud] = blocs.iter().position(|b| *b == du_bus(r.latence)).expect("pris dans la même liste");
    }
    let mut encore = blocs.len() > 1;
    // Un message ne passe pas d'un étage à l'autre : des notes et leur instrument restent ensemble.
    let notes = if encore { donnent_des_notes(plan) } else { vec![] };
    while encore {
        encore = false;
        let mut suivre = |i: usize, k: usize| {
            if rangs[i] > rangs[k] {
                rangs[i] = rangs[k];
                encore = true;
            }
        };
        for (i, x) in plan.noeuds.iter().enumerate().rev() {
            if let Ok(parent) = usize::try_from(x.op.parent) {
                suivre(i, parent);
                if notes[i] {
                    suivre(parent, i);
                }
            }
        }
        plan.envois.iter().for_each(|e| suivre(e.de, e.vers));
    }
    (blocs, rangs)
}

/// Le double d'un bus, dans un étage qui lui envoie du son : il additionne, et dépose pour l'étage où le bus se calcule.
fn double(kind: i32, numero: i32) -> OPNode {
    let kind = if kind == MAIN { MAIN } else { GROUPE };
    OPNode { start: -1e5, duration: 2e5, key: cle_du_noeud(numero) + 1, ..op_vide(kind, -1) }
}

/// Un anneau : qui l'écrit, dans quel étage, et qui le lit (au-delà du dernier étage : le trajet).
struct Lien {
    ecrit: (usize, usize),
    lit: (usize, usize),
}

impl Etat {
    pub fn monter(plan: &Arc<Plan>, cles: &mut Cles, c: &Cadre, complexe: bool, horloge: &Arc<Horloge>) -> Self {
        let numeros = cles.numeros(plan);
        let (blocs, rangs) = ranger(plan, c, complexe);
        let (n, noeuds) = (blocs.len(), &plan.noeuds);
        // Le dernier est le trajet.
        let mut m: Vec<Montage> = (0..=n).map(|_| Montage::default()).collect();
        for k in 0..c.paires {
            m[n].ajouter(OPNode { key: cle_de_la_paire(k), ..op_vide(MAIN, -1) }, None);
        }

        let mut recoit = vec![vec![false; noeuds.len()]; n];
        for (i, x) in noeuds.iter().enumerate() {
            if let Ok(parent) = usize::try_from(x.op.parent) {
                recoit[rangs[i]][parent] = rangs[parent] != rangs[i];
            }
        }
        for e in plan.envois.iter().filter(|e| e.cle == 0 && rangs[e.de] != rangs[e.vers]) {
            recoit[rangs[e.de]][e.vers] = true;
        }

        // Où est chaque nœud, ou son double, dans chaque étage.
        let mut places = vec![vec![usize::MAX; noeuds.len()]; n];
        for (i, x) in noeuds.iter().enumerate() {
            for t in 0..n {
                places[t][i] = if t == rangs[i] {
                    m[t].ajouter(OPNode { key: cle_du_noeud(numeros[i]), ..x.op }, Some(i))
                } else if recoit[t][i] {
                    m[t].ajouter(double(x.op.kind, numeros[i]), None)
                } else {
                    continue;
                };
            }
        }
        for (i, x) in noeuds.iter().enumerate() {
            let (t, parent) = (rangs[i], usize::try_from(x.op.parent));
            m[t].noeuds[places[t][i]].0.parent = parent.map_or(-1, |p| places[t][p] as i32);
        }
        // Une clé calculée par un étage pour un effet d'un autre : un double la dépose dans son anneau à elle, un lecteur la relit.
        let (mut liens, mut pris) = (vec![], HashSet::new());
        for (rang, e) in plan.envois.iter().enumerate() {
            let (t, v) = (rangs[e.de], rangs[e.vers]);
            if e.cle == 0 || t == v {
                m[t].envois.push(Trajet { rang, de: places[t][e.de], vers: places[t][e.vers], entree: e.cle });
                continue;
            }
            let depose = m[t].ajouter(double(GROUPE, numeros[e.vers]), None);
            m[t].envois.push(Trajet { rang, de: places[t][e.de], vers: depose, entree: 0 });
            let cle = cle_de_cote(numeros[e.de], numeros[e.vers], t, &mut pris);
            let lit = m[v].ajouter(OPNode { key: cle, ..op_vide(LECTEUR, -1) }, None);
            m[v].envois.push(Trajet { rang, de: lit, vers: places[v][e.vers], entree: e.cle });
            liens.push(Lien { ecrit: (t, depose), lit: (v, lit) });
        }
        for m in m[..n].iter_mut().filter(|m| m.noeuds.iter().all(|(op, _)| op.kind != MAIN)) {
            m.ajouter(OPNode { key: cle_du_lecteur(0, 0), ..op_vide(MAIN, -1) }, None); // un moteur veut une sortie
        }

        let mut relier = |i: usize, t: usize, vers: usize, parent: usize| {
            let lecteur = OPNode { key: cle_du_lecteur(numeros[i], t), ..op_vide(LECTEUR, parent as i32) };
            liens.push(Lien { ecrit: (t, places[t][i]), lit: (vers, m[vers].ajouter(lecteur, None)) });
        };
        for r in &plan.racines {
            if let Some(paire) = r.paire {
                relier(r.noeud, rangs[r.noeud], n, paire);
            }
        }
        for (t, recoit) in recoit.iter().enumerate() {
            for i in (0..noeuds.len()).filter(|i| recoit[*i]) {
                relier(i, t, rangs[i], places[rangs[i]][i]);
            }
        }

        // Du plus petit bloc au plus grand : un étage doit savoir de combien on lit ses anneaux en avance.
        let mut graphes: Vec<Option<Graphe>> = (0..=n).map(|_| None).collect();
        let mut avance = 0;
        for t in (0..=n).rev() {
            for l in liens.iter().filter(|l| l.ecrit.0 == t) {
                let lu = graphes[l.lit.0].as_ref().expect("monté avant celui qu'il lit").avance(l.lit.1);
                m[t].noeuds[l.ecrit.1].0.lead = lu;
                avance = avance.max(i64::from(lu));
            }
            let (bloc, fils) = if t == n { (c.carte, 0) } else { (blocs[t], if n == 1 { c.fils } else { c.fils.min(1) }) };
            let reglages = Reglages { frequence: c.frequence, bloc, fils, hors_temps: false, fin: c.fin };
            graphes[t] = Some(Graphe::monter(plan, &m[t], reglages, horloge));
        }
        let mut graphes: Vec<Graphe> = graphes.into_iter().flatten().collect();

        // Assez long pour le plus lointain des départs.
        let longueur = (8 * blocs[0] + 2 * avance as usize).max(ANNEAU);
        let mut anneaux: Vec<Vec<Arc<Anneau>>> = vec![vec![]; n];
        for l in &liens {
            let a = Anneau::de(longueur);
            graphes[l.ecrit.0].brancher(l.ecrit.1, &a);
            graphes[l.lit.0].brancher(l.lit.1, &a);
            anneaux[l.ecrit.0].push(a);
        }
        let trajet = graphes.pop().expect("le trajet");
        let etages = graphes.into_iter().zip(blocs).zip(anneaux).map(|((graphe, bloc), anneaux)| Etage { graphe, bloc, anneaux });
        Self { etages: etages.collect(), trajet, avance, rangs: numeros.into_iter().zip(rangs).collect(), saute: false }
    }

    /// Étage par étage, d'avance : ce qui change de `ancien` à celui-ci. Un nœud qui change d'étage n'a pas de raccord.
    ///
    /// # Safety
    /// `ancien` vit encore, et peut jouer ; celui-ci n'a pas commencé.
    pub unsafe fn preparer(&mut self, ancien: &Self) {
        let meme = |(k, t): (&i32, &usize)| ancien.rangs.get(k).is_none_or(|avant| avant == t);
        self.saute = !self.etages.iter().map(|e| e.bloc).eq(ancien.etages.iter().map(|e| e.bloc)) || !self.rangs.iter().all(meme);
        if self.saute {
            return;
        }
        unsafe {
            self.etages.iter_mut().zip(&ancien.etages).for_each(|(a, b)| a.graphe.preparer(&b.graphe));
            self.trajet.preparer(&ancien.trajet);
        }
    }

    /// Après un silence, avec un autre partage en étages.
    ///
    /// # Safety
    /// Aucun des deux ne joue.
    pub unsafe fn heriter(&mut self, ancien: &Self) {
        let anciens = || ancien.etages.iter().map(|e| &e.graphe).chain([&ancien.trajet]);
        for g in self.etages.iter_mut().map(|e| &mut e.graphe).chain([&mut self.trajet]) {
            anciens().for_each(|a| unsafe { g.heriter(a) });
        }
    }

    /// Combien de fois on a lu ce qui n'était pas prêt.
    pub fn manques(&self) -> u64 {
        self.etages.iter().flat_map(|e| &e.anneaux).map(|a| u64::from(a.manques())).sum()
    }
}
