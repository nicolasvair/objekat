//! La vitesse d'un clip, fixe ou en courbe : ce qu'il a consommé de sa source à chaque instant. Traduit de `SpeedWarp.swift`.
//!
//! Le moteur, le dessin et les gestes lisent les mêmes nœuds : un passage courbé devient partout les mêmes morceaux droits en demi-tons.

use crate::courbes::Point;

/// La plage d'une courbe de vitesse, en demi-tons.
pub const DEMI_TONS: f64 = 48.0;
const MORCEAUX: usize = 32;
/// La largeur du bord d'une marche, en fraction du passage.
const BORD: f64 = 1e-6;

/// Où en est un passage de courbe, de 0 à 1, à la fraction `u` de sa durée. `c` : 0 droit, positif retient la valeur de départ,
/// ±1 une marche (`AutomationCurveShape.swift`).
pub fn progression(u: f64, c: f64) -> f64 {
    let u = u.clamp(0.0, 1.0);
    match c {
        0.0 => u,
        c if c >= 1.0 => f64::from(u >= 1.0),
        c if c <= -1.0 => f64::from(u > 0.0),
        c => u * (1.0 - c) / (1.0 + c - 2.0 * c * u),
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct Vitesse {
    /// Secondes dans le clip, et demi-tons. Aucun nœud : la vitesse est `fixe`.
    noeuds: Vec<(f64, f64)>,
    /// Ce qui est consommé entre le premier nœud et chacun.
    cumul: Vec<f64>,
    origine: f64,
    fixe: f64,
}

fn rapport(demi_tons: f64) -> f64 {
    (demi_tons / 12.0).exp2()
}

/// Ce que consomment `d` secondes quand la vitesse va droit de `a` à `b` demi-tons.
fn consomme(a: f64, b: f64, d: f64) -> f64 {
    if d <= 0.0 {
        return 0.0;
    }
    if (b - a).abs() < 1e-9 {
        return rapport(a) * d;
    }
    12.0 / ((b - a) / d * std::f64::consts::LN_2) * (rapport(b) - rapport(a))
}

/// Les nœuds d'un passage, sans le dernier.
fn noeuds(p: &Point, q: &Point) -> Vec<(f64, f64)> {
    let (a, b, c) = (f64::from(p.v), f64::from(q.v), f64::from(p.c));
    if c == 0.0 || a == b || q.t <= p.t {
        return vec![(0.0, a)];
    }
    let us =
        if c.abs() >= 1.0 { vec![0.0, BORD, 1.0 - BORD] } else { (0..MORCEAUX).map(|i| i as f64 / MORCEAUX as f64).collect() };
    us.into_iter().map(|u| (u, a + (b - a) * progression(u, c))).collect()
}

impl Vitesse {
    pub fn fixe(rapport: f64) -> Self {
        Self { noeuds: vec![], cumul: vec![], origine: 0.0, fixe: rapport.max(1e-6) }
    }

    /// Une courbe de vitesse ; sans point, la vitesse fixe.
    pub fn courbe(points: &[Point], fixe: f64) -> Self {
        let mut v = Self::fixe(fixe);
        let mut tries: Vec<&Point> = points.iter().collect();
        tries.sort_by(|a, b| a.t.total_cmp(&b.t));
        let mut poser = |t: f64, st: f64| {
            let st = st.clamp(-DEMI_TONS, DEMI_TONS);
            match v.noeuds.last_mut() {
                Some(d) if t < d.0 => {}
                Some(d) if t == d.0 => d.1 = st,
                _ => v.noeuds.push((t, st)),
            }
        };
        for i in 0..tries.len() {
            match tries.get(i + 1) {
                Some(q) => noeuds(tries[i], q).into_iter().for_each(|(u, st)| poser(tries[i].t + u * (q.t - tries[i].t), st)),
                None => poser(tries[i].t, f64::from(tries[i].v)),
            }
        }
        if v.noeuds.is_empty() {
            return v;
        }
        v.cumul.push(0.0);
        for (i, n) in v.noeuds.windows(2).enumerate() {
            v.cumul.push(v.cumul[i] + consomme(n[0].1, n[1].1, n[1].0 - n[0].0));
        }
        v.origine = v.depuis_le_premier(0.0);
        v
    }

    /// Instant et demi-tons de chaque nœud, droit de l'un à l'autre. Vide : la vitesse est fixe.
    pub fn noeuds(&self) -> &[(f64, f64)] {
        &self.noeuds
    }

    fn depuis_le_premier(&self, t: f64) -> f64 {
        let (Some(premier), Some(dernier)) = (self.noeuds.first(), self.noeuds.last()) else { return t * self.fixe };
        if t <= premier.0 {
            return rapport(premier.1) * (t - premier.0);
        }
        if t >= dernier.0 {
            return self.cumul[self.cumul.len() - 1] + rapport(dernier.1) * (t - dernier.0);
        }
        let i = self.noeuds.partition_point(|n| n.0 <= t) - 1;
        let (a, b, d) = (self.noeuds[i], self.noeuds[i + 1], t - self.noeuds[i].0);
        self.cumul[i] + consomme(a.1, a.1 + (b.1 - a.1) / (b.0 - a.0) * d, d)
    }

    /// Secondes de source consommées du début du clip à `t` (négatif avant).
    pub fn source(&self, t: f64) -> f64 {
        if self.noeuds.is_empty() { t * self.fixe } else { self.depuis_le_premier(t) - self.origine }
    }

    /// L'instant où `s` secondes de source ont été consommées.
    pub fn instant(&self, s: f64) -> f64 {
        let (Some(premier), Some(dernier)) = (self.noeuds.first(), self.noeuds.last()) else { return s / self.fixe };
        let c = s + self.origine;
        if c <= 0.0 {
            return premier.0 + c / rapport(premier.1);
        }
        let fin = self.cumul[self.cumul.len() - 1];
        if c >= fin {
            return dernier.0 + (c - fin) / rapport(dernier.1);
        }
        let i = self.cumul.partition_point(|x| *x <= c) - 1;
        let (a, b, x) = (self.noeuds[i], self.noeuds[i + 1], c - self.cumul[i]);
        let depart = rapport(a.1);
        if (b.1 - a.1).abs() < 1e-9 {
            return a.0 + x / depart;
        }
        let pente = (b.1 - a.1) / (b.0 - a.0);
        a.0 + 12.0 / pente * (1.0 + x * pente * std::f64::consts::LN_2 / (12.0 * depart)).max(1e-300).log2()
    }

    /// La même, vue d'un bord gauche posé `delta` secondes plus loin.
    pub fn depuis(&self, delta: f64) -> Self {
        let mut v = self.clone();
        v.noeuds.iter_mut().for_each(|n| n.0 -= delta);
        if !v.noeuds.is_empty() {
            v.origine = v.depuis_le_premier(0.0);
        }
        v
    }

    /// Ce qui s'entend à `t` : 2 est une octave au-dessus.
    pub fn rapport(&self, t: f64) -> f64 {
        let (Some(premier), Some(dernier)) = (self.noeuds.first(), self.noeuds.last()) else { return self.fixe };
        if t <= premier.0 {
            return rapport(premier.1);
        }
        if t >= dernier.0 {
            return rapport(dernier.1);
        }
        let i = self.noeuds.partition_point(|n| n.0 <= t) - 1;
        let (a, b) = (self.noeuds[i], self.noeuds[i + 1]);
        rapport(a.1 + (b.1 - a.1) * (t - a.0) / (b.0 - a.0))
    }
}

/// Ce que consomme un passage, par seconde.
fn moyenne(p: &Point, q: &Point) -> f64 {
    let mut n = noeuds(p, q);
    n.push((1.0, f64::from(q.v)));
    n.windows(2).map(|n| consomme(n[0].1, n[1].1, n[1].0 - n[0].0)).sum::<f64>().max(1e-12)
}

/// La courbe `neuve`, mise à la place d'`ancienne` : un point laissé tel quel suit sa matière, celui qu'on a touché reste où on l'a mis
/// (M-CRB-11). Si rien n'est resté, c'est une autre courbe, et rien ne bouge.
pub fn reporter(ancienne: &[Point], neuve: &[Point], avant: &Vitesse) -> Vec<Point> {
    let mut restants: Vec<&Point> = ancienne.iter().collect();
    let intacts: Vec<bool> =
        neuve.iter().map(|p| restants.iter().position(|o| *o == p).map(|j| restants.remove(j)).is_some()).collect();
    let mut out = neuve.to_vec();
    if !intacts.contains(&true) {
        return out;
    }
    let mut ordre: Vec<usize> = (0..neuve.len()).collect();
    ordre.sort_by(|a, b| neuve[*a].t.total_cmp(&neuve[*b].t));
    const ECART: f64 = 1e-6;
    // Le point d'avant, et la source consommée jusqu'à lui : maintenant, et par l'ancienne courbe.
    let mut precedent: Option<(Point, f64, f64)> = None;
    let mut glisse = 0.0;
    for k in ordre {
        let mut p = neuve[k].clone();
        let jadis = avant.source(p.t);
        let ici = if p.t <= 0.0 && precedent.as_ref().is_none_or(|(d, ..)| d.t <= 0.0) {
            jadis
        } else if intacts[k] {
            let mut u = jadis + glisse;
            p.t = match &precedent {
                Some((d, la, _)) => {
                    // Sa matière est déjà passée : il garde son écart avec celui d'avant.
                    if let (true, Some((_, _, avant))) = (u <= la + ECART, &precedent) {
                        let apres = la + (jadis - avant).max(ECART);
                        glisse += apres - u;
                        u = apres;
                    }
                    d.t + (u - la) / moyenne(d, &p)
                }
                None => u / rapport(f64::from(p.v)),
            };
            u
        } else {
            match &precedent {
                Some((d, la, _)) => la + (p.t - d.t) * moyenne(d, &p),
                None => p.t * rapport(f64::from(p.v)),
            }
        };
        out[k] = p.clone();
        precedent = Some((p, ici, jadis));
    }
    out
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;

    pub(crate) fn pt(t: f64, v: f32, c: f32) -> Point {
        Point { t, v, c, reste: Default::default() }
    }

    fn pres(a: f64, b: f64) -> bool {
        (a - b).abs() < 1e-9
    }

    // tools/test_speed_warp.swift, cas 1 à 6.
    #[test]
    fn what_a_speed_consumes() {
        let plate = Vitesse::courbe(&[], 2.0);
        assert!(pres(plate.source(3.0), 6.0) && pres(plate.instant(6.0), 3.0));
        let un = Vitesse::courbe(&[pt(1.0, 12.0, 0.0)], 1.0);
        assert!(pres(un.source(2.0), 4.0) && pres(un.source(0.0), 0.0) && pres(un.source(-1.0), -2.0));
        let (rampe, ln2) = (Vitesse::courbe(&[pt(0.0, 0.0, 0.0), pt(2.0, 12.0, 0.0)], 1.0), 2f64.ln());
        assert!(pres(rampe.source(2.0), 2.0 / ln2) && pres(rampe.source(3.0) - rampe.source(2.0), 2.0));
        assert!(pres(rampe.instant(2.0), 2.0 * (1.0 + ln2).log2()));
        assert_eq!(Vitesse::courbe(&[pt(0.0, 90.0, 0.0)], 1.0).source(1.0), 16.0);
        assert_eq!(Vitesse::courbe(&[pt(0.0, -48.0, 0.0)], 1.0).source(1.0), 1.0 / 16.0);
    }

    #[test]
    fn a_bent_curve_and_its_inverse() {
        let v = Vitesse::courbe(&[pt(0.5, -7.0, 0.6), pt(1.7, 19.0, -0.3), pt(2.2, 3.0, 1.0), pt(3.0, -24.0, 0.0)], 1.0);
        for i in -20..=60 {
            let t = f64::from(i) * 0.07;
            assert!(pres(v.instant(v.source(t)), t), "{t}");
            assert!(v.source(t) < v.source(t + 0.01));
        }
        let pas = 2.9 / 200_000.0;
        let somme: f64 = (0..200_000).map(|i| v.rapport((f64::from(i) + 0.5) * pas) * pas).sum();
        assert!((somme - v.source(2.9)).abs() < 1e-6);
        assert!(pres(v.depuis(0.8).source(1.0), v.source(1.8) - v.source(0.8)));
    }

    // Les cas 7 à 11.
    #[test]
    fn the_other_points_follow_their_matter() {
        let plate: Vec<Point> = (0..4).map(|t| pt(f64::from(t), 0.0, 0.0)).collect();
        let avant = Vitesse::courbe(&plate, 1.0);
        let touchee = |t: f64, v: f32| {
            let mut c = plate.clone();
            (c[1].t, c[1].v) = (t, v);
            reporter(&plate, &c, &avant)
        };
        for (t, v) in [(1.0, 12.0), (1.5, -12.0)] {
            let r = touchee(t, v);
            let apres = Vitesse::courbe(&r, 1.0);
            assert_eq!((r[0].t, r[1].t, r[1].v), (0.0, t, v));
            assert!(pres(apres.source(r[2].t), 2.0) && pres(apres.source(r[3].t), 3.0));
            assert_eq!(r[2].t < 2.0 && r[3].t < 3.0, v > 0.0); // plus vite, ce qui suit arrive plus tôt
        }
        let autre = [pt(0.3, 5.0, 0.0), pt(1.1, -5.0, 0.0)];
        assert_eq!(reporter(&plate, &autre, &avant), autre);
        let r = touchee(1.0, 48.0); // la matière du suivant est déjà passée
        assert!(r.windows(2).all(|p| p[0].t < p[1].t), "{r:?}");
        let premier = Vitesse::courbe(&[pt(0.7, (12.0 * 1.5f64.log2()) as f32, 0.0)], 1.5);
        assert!((premier.source(2.0) - 3.0).abs() < 1e-6);
    }
}
