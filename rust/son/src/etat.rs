//! Un état du projet, monté pour être joué : des étages calculés en avance, et le trajet qui va jusqu'à la carte. Les uns déposent dans des
//! anneaux, l'autre les relit sans jamais attendre.

use crate::graphe::{Anneau, Graphe, Montage, Reglages};
use crate::horloge::Horloge;
use crate::plan::{MAIN, Nom, Plan, op_vide};
use std::collections::HashMap;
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

fn cle_du_lecteur(numero: i32) -> i32 {
    2 * ((1 << 28) + numero)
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
    /// Celui des étages : un multiple.
    pub bloc: usize,
    pub paires: usize,
    pub fils: usize,
    pub fin: bool,
}

/// Ce qui se calcule à un même bloc, en avance sur la carte.
pub struct Etage {
    pub graphe: Graphe,
    pub bloc: usize,
    /// Ceux qu'il écrit.
    pub anneaux: Vec<Arc<Anneau>>,
}

pub struct Etat {
    pub etages: Vec<Etage>,
    /// Au bloc de la carte, sur son fil. Ses premiers nœuds sont les paires de sortie, dans l'ordre.
    pub trajet: Graphe,
    /// De combien le trajet lit en avance, au plus.
    pub avance: i64,
}

impl Etat {
    pub fn monter(plan: &Arc<Plan>, cles: &mut Cles, c: &Cadre, horloge: &Arc<Horloge>) -> Self {
        let numeros = cles.numeros(plan);
        let reglages = |bloc, fils| Reglages { frequence: c.frequence, bloc, fils, hors_temps: false, fin: c.fin };

        let mut trajet = Montage::default();
        for k in 0..c.paires {
            let mut sortie = op_vide(MAIN, -1);
            sortie.key = cle_de_la_paire(k);
            trajet.ajouter(sortie, None);
        }
        let mut lecteurs = vec![];
        for r in &plan.racines {
            let Some(paire) = r.paire else { continue };
            let mut n = op_vide(LECTEUR, paire as i32);
            n.key = cle_du_lecteur(numeros[r.noeud]);
            lecteurs.push((trajet.ajouter(n, None), r.noeud));
        }
        // Lui d'abord : l'étage doit savoir de combien on lit ses anneaux en avance.
        let mut trajet = Graphe::monter(plan, &trajet, reglages(c.carte, 0), horloge);

        let mut etage = Montage::entier(plan);
        etage.noeuds.iter_mut().zip(&numeros).for_each(|((op, _), n)| op.key = cle_du_noeud(*n));
        let mut avance = 0;
        for &(lecteur, noeud) in &lecteurs {
            etage.noeuds[noeud].0.lead = trajet.avance(lecteur);
            avance = avance.max(i64::from(trajet.avance(lecteur)));
        }
        let mut graphe = Graphe::monter(plan, &etage, reglages(c.bloc, c.fils), horloge);
        // Assez long pour le plus lointain des départs.
        let longueur = (8 * c.bloc + 2 * avance as usize).max(ANNEAU);
        let poser = |&(lecteur, noeud): &(usize, usize)| {
            let a = Anneau::de(longueur);
            graphe.brancher(noeud, &a);
            trajet.brancher(lecteur, &a);
            a
        };
        let anneaux = lecteurs.iter().map(poser).collect();
        Self { etages: vec![Etage { graphe, bloc: c.bloc, anneaux }], trajet, avance }
    }

    /// Combien de fois le trajet a lu ce qui n'était pas prêt.
    pub fn manques(&self) -> u64 {
        self.etages.iter().flat_map(|e| &e.anneaux).map(|a| u64::from(a.manques())).sum()
    }
}
