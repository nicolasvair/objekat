//! La référence d'accordage et ce qui la suit (M-MID-39 à 44) : des clips MPE dictent les hauteurs, les notes des autres prennent celles de
//! l'accord qui sonne là où elles partent. Rien n'est écrit dans le projet : la correction est retrouvée à chaque fois.
//! Trois règles : QUAND un contenu joue ([`Passage`]), QUEL accord vaut alors ([`Reference`]), et OÙ sonne chaque degré avec lui ([`ecarts`]).

use std::collections::{BTreeSet, HashMap};
use std::sync::{LazyLock, Mutex};

/// Un bout de la timeline où un contenu joue d'une traite : son temps à lui + `decale` = la timeline, sur `[de, a[`.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Passage {
    pub decale: f64,
    pub de: f64,
    pub a: f64,
}

/// Au-delà, le dernier continue.
const PASSAGES: usize = 20_000;

impl Passage {
    pub const TOUT: Self = Self { decale: 0.0, de: f64::NEG_INFINITY, a: f64::INFINITY };

    /// Le même contenu à travers une fenêtre `[debut, fin[` qui peut boucler (bornes depuis `debut`) : un groupe borné, ou un clip. Le bord
    /// gauche joue l'entrée de la boucle ; une entrée avant le bord commence au milieu d'un tour.
    pub fn a_travers(dehors: &[Self], debut: f64, fin: f64, boucle: Option<(f64, f64)>) -> Vec<Self> {
        let mut out: Vec<Self> = vec![];
        for o in dehors {
            let (bas, haut) = (o.de.max(debut + o.decale), o.a.min(fin + o.decale));
            if haut <= bas {
                continue;
            }
            let Some((entree, sortie)) = boucle.filter(|(a, b)| b - a > 1e-3 && bas.is_finite() && haut.is_finite()) else {
                out.push(Self { decale: o.decale, de: bas, a: haut });
                continue;
            };
            let (tour, zero) = (sortie - entree, debut + entree.min(0.0) + o.decale);
            let mut k = ((bas - zero) / tour + 1e-9).floor();
            while zero + k * tour < haut - 1e-9 && out.len() < PASSAGES {
                let t = zero + k * tour;
                out.push(Self { decale: t - (debut + entree), de: bas.max(t), a: haut.min(t + tour) });
                k += 1.0;
            }
        }
        out
    }
}

/// Les intervalles connus, dans l'octave, et ce que chacun coûte : d'autant plus que ses nombres pèsent, les octaves retirées.
static RAPPORTS: LazyLock<Vec<(f64, f64)>> = LazyLock::new(|| {
    let impair = |n: u32| f64::from(n >> n.trailing_zeros());
    let un = |&(n, d): &(u32, u32)| (12.0 * (f64::from(n) / f64::from(d)).log2(), (impair(n) * impair(d)).log2());
    #[rustfmt::skip]
    let tous = [(1, 1), (16, 15), (10, 9), (9, 8), (8, 7), (7, 6), (6, 5), (5, 4), (9, 7), (4, 3), (7, 5), (45, 32), (64, 45), (10, 7), (3, 2),
        (8, 5), (5, 3), (12, 7), (7, 4), (16, 9), (9, 5), (15, 8)];
    tous.iter().map(un).collect()
});
/// Un intervalle qui n'est aucun d'eux, et ce que coûte un demi-ton à côté de l'un d'eux.
const ETRANGER: f64 = 8.0;
const PAR_DEMI_TON: f64 = 50.0;

/// De -6 à 6.
fn replie(x: f64) -> f64 {
    x - 12.0 * (x / 12.0).round()
}

fn cout(intervalle: f64) -> f64 {
    RAPPORTS.iter().fold(ETRANGER, |m, (la, c)| m.min(c + replie(intervalle - la).abs() * PAR_DEMI_TON))
}

fn degre(hauteur: f64) -> usize {
    (hauteur.round() as i64).rem_euclid(12) as usize
}

/// De do à si, de combien chacun s'écarte du piano avec cet accord (des hauteurs, en demi-tons). Dans l'accord : comme là, à l'octave, et comme
/// la plus basse s'il y en a deux. Étranger : à un quart de ton au plus, là où ses rapports avec tout l'accord sont les plus simples ; à égalité,
/// au plus près du piano.
pub fn ecarts(accord: &[f64]) -> [f64; 12] {
    let mut accord = accord.to_vec();
    accord.sort_by(f64::total_cmp);
    if accord.is_empty() {
        return [0.0; 12];
    }
    std::array::from_fn(|d| {
        if let Some(h) = accord.iter().find(|h| degre(**h) == d) {
            return h - h.round();
        }
        let d = d as f64;
        let places = accord.iter().flat_map(|h| RAPPORTS.iter().map(move |(la, _)| replie(h + la - d)));
        let places = std::iter::once(0.0).chain(places).filter(|x| x.abs() <= 0.5 + 1e-9);
        let mut mieux = (0.0, f64::INFINITY);
        for x in places {
            let c = accord.iter().fold(0.0, |s, h| s + cout(d + x - h));
            if c < mieux.1 - 1e-6 || c < mieux.1 + 1e-6 && x.abs() < f64::abs(mieux.0) {
                mieux = (x, c);
            }
        }
        mieux.0
    })
}

/// Les mêmes accords reviennent d'un geste à l'autre : un calcul par accord.
fn ecarts_connus(accord: &[f64]) -> [f64; 12] {
    static CONNUS: LazyLock<Mutex<HashMap<Vec<u64>, [f64; 12]>>> = LazyLock::new(Mutex::default);
    let cle = accord.iter().map(|h| h.to_bits()).collect();
    let mut connus = CONNUS.lock().unwrap();
    if connus.len() > 10_000 {
        connus.clear();
    }
    *connus.entry(cle).or_insert_with(|| ecarts(accord))
}

/// Une note de la référence : secondes de la timeline, et sa hauteur là où elle se met à sonner, en demi-tons.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Tenue {
    pub debut: f64,
    pub fin: f64,
    pub hauteur: f64,
}

/// Les accords de la référence le long de la timeline. Le premier vaut avant, le dernier après.
#[derive(Clone, Debug, PartialEq)]
pub struct Reference {
    instants: Vec<f64>,
    degres: Vec<[f64; 12]>,
}

/// Un accord qui arrive si peu après une note est déjà le sien : deux mains ne frappent jamais ensemble.
const TOT: f64 = 0.05;

impl Reference {
    /// Nul : rien ne dicte.
    pub fn de(notes: &[Tenue]) -> Option<Self> {
        let notes: Vec<&Tenue> = notes.iter().filter(|n| n.fin > n.debut).collect();
        let rangs = |cle: fn(&Tenue) -> f64| {
            let mut v: Vec<usize> = (0..notes.len()).collect();
            v.sort_by(|a, b| cle(notes[*a]).total_cmp(&cle(notes[*b])));
            v
        };
        let (debuts, fins) = (rangs(|n| n.debut), rangs(|n| n.fin));
        let (mut i, mut j, mut tenues) = (0, 0, BTreeSet::new());
        let mut etats: Vec<(f64, bool, Vec<f64>)> = vec![];
        let mut r = Self { instants: vec![], degres: vec![] };
        while j < fins.len() {
            let t = debuts.get(i).map_or(f64::INFINITY, |k| notes[*k].debut).min(notes[fins[j]].fin);
            let mut frappe = false;
            while i < debuts.len() && notes[debuts[i]].debut <= t + 1e-6 {
                tenues.insert(debuts[i]);
                (i, frappe) = (i + 1, true);
            }
            while j < fins.len() && notes[fins[j]].fin <= t + 1e-6 {
                tenues.remove(&fins[j]);
                j += 1;
            }
            let mut accord: Vec<f64> = tenues.iter().map(|k: &usize| notes[*k].hauteur).collect();
            accord.sort_by(f64::total_cmp);
            if accord.is_empty() {
                // Un silence garde le dernier accord : celui d'avant que les doigts se lèvent, l'un après l'autre.
                let Some(mut k) = etats.len().checked_sub(1) else { continue };
                while k > 0 && !etats[k].1 && etats[k].0 > t - TOT {
                    k -= 1;
                }
                accord.clone_from(&etats[k].2);
            }
            let d = ecarts_connus(&accord);
            etats.push((t, frappe, accord));
            if r.degres.last() != Some(&d) {
                r.instants.push(t);
                r.degres.push(d);
            }
        }
        (!r.instants.is_empty()).then_some(r)
    }

    /// Où sonne une note qui part à `t`, près de `hauteur`.
    pub fn hauteur(&self, hauteur: f64, t: f64) -> f64 {
        let k = self.instants.partition_point(|x| *x <= t + TOT + 1e-9).saturating_sub(1);
        hauteur.round() + self.degres[k][degre(hauteur)]
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn pres(a: f64, b: f64) -> bool {
        (a - b).abs() < 1e-9
    }

    #[test]
    fn a_loop_plays_its_content_several_times() {
        let p = Passage::a_travers(&[Passage::TOUT], 10.0, 15.0, Some((1.0, 3.0)));
        assert_eq!(
            p.iter().map(|p| (p.decale, p.de, p.a)).collect::<Vec<_>>(),
            [(-1.0, 10.0, 12.0), (1.0, 12.0, 14.0), (3.0, 14.0, 15.0)]
        );
        // Une entrée avant le bord : le premier tour est déjà commencé.
        let p = Passage::a_travers(&[Passage::TOUT], 10.0, 12.0, Some((-0.5, 1.0)));
        assert_eq!(p.iter().map(|p| (p.decale, p.de, p.a)).collect::<Vec<_>>(), [(0.0, 10.0, 11.0), (1.5, 11.0, 12.0)]);
    }

    #[test]
    fn a_major_chord_makes_its_third_just() {
        let d = ecarts(&[60.0, 67.0]);
        assert!(pres(d[0], 0.0) && pres(d[4], 12.0 * 1.25f64.log2() - 4.0), "{d:?}");
        assert!(pres(ecarts(&[60.0, 63.9])[4], -0.1), "a degree of the chord stays where the chord has it");
    }

    #[test]
    fn a_note_takes_the_chord_that_holds_where_it_starts() {
        let n = |debut, fin, hauteur| Tenue { debut, fin, hauteur };
        let r = Reference::de(&[n(0.0, 1.0, 60.2), n(1.0, 2.0, 60.4)]).unwrap();
        assert!(pres(r.hauteur(72.0, 0.5), 72.2) && pres(r.hauteur(72.0, 0.96), 72.4) && pres(r.hauteur(48.0, 9.0), 48.4));
        assert!(Reference::de(&[n(1.0, 1.0, 60.0)]).is_none());
    }
}
