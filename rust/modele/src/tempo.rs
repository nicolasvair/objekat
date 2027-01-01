//! Où tombent les temps (M-TMP-01 à 05) : des points de tempo et des changements de mesure, comptés en NOIRES depuis le zéro de la carte.

use crate::json::{Brut, Curseur, Json, Liste};
use crate::objet;
use std::ops::Range;

pub const BPM_MIN: f64 = 20.0;
pub const BPM_MAX: f64 = 300.0;
/// Deux endroits plus proches que cela n'en font qu'un.
pub const PROCHE: f64 = 1e-9;

objet! {
    /// Le tempo à un endroit, en noires par minute.
    pub struct Point {
        at: f64 = "at" requis;
        bpm: f64 = "bpm" requis;
    }
}

objet! {
    /// La mesure qui vaut à partir d'un endroit ; elle y ouvre toujours une mesure.
    pub struct Mesure {
        at: f64 = "at" requis;
        numerator: i64 = "numerator" requis;
        denominator: i64 = "denominator" requis;
    }
}

objet! {
    pub struct CarteEcrite {
        points: Liste<Point> = "points" toujours(Liste::VIDE);
        signatures: Liste<Mesure> = "signatures" toujours(Liste::VIDE);
    }
}

objet! {
    /// Une carte posée sur la timeline : `origin` est la seconde où tombe son zéro.
    pub struct Cadre {
        map: Carte = "map" requis;
        origin: f64 = "origin" requis;
    }
}

impl Point {
    pub fn new(at: f64, bpm: f64) -> Self {
        Self { at, bpm, reste: Default::default() }
    }

    fn en(&self, at: f64) -> Self {
        Self { at, ..self.clone() }
    }
}

impl Mesure {
    pub fn new(at: f64, numerator: i64, denominator: i64) -> Self {
        Self { at, numerator, denominator, reste: Default::default() }
    }

    fn en(&self, at: f64) -> Self {
        Self { at, ..self.clone() }
    }

    /// En noires : 6/8 vaut trois noires, ses temps sont des croches (M-TMP-04).
    pub fn longueur(&self) -> f64 {
        self.numerator as f64 * self.temps()
    }

    pub fn temps(&self) -> f64 {
        4.0 / self.denominator as f64
    }

    fn meme(&self, autre: &Self) -> bool {
        (self.numerator, self.denominator) == (autre.numerator, autre.denominator)
    }
}

/// Toujours en ordre, jamais vide ; la première mesure est au zéro.
#[derive(Clone, Debug)]
pub struct Carte {
    /// Deux points au même endroit font un saut : le premier finit ce qui précède, le dernier ouvre ce qui suit.
    points: Vec<Point>,
    mesures: Vec<Mesure>,
    /// La seconde où tombe chaque point.
    secondes: Vec<f64>,
    reste: crate::json::Reste,
    /// Le texte lu, s'il ne se réécrirait pas pareil (désordre, élément illisible) : rendu tant que rien ne change.
    lu: Option<Brut>,
}

impl PartialEq for Carte {
    fn eq(&self, b: &Self) -> bool {
        self.points == b.points && self.mesures == b.mesures
    }
}

impl Json for Carte {
    fn lire(c: &mut Curseur) -> Option<Self> {
        let ecrite = CarteEcrite::lire(c)?;
        let brut = Brut::de(&ecrite);
        let mut carte = Self::new(ecrite.points.to_vec(), ecrite.signatures.to_vec());
        carte.reste = ecrite.reste;
        carte.lu = Some(brut).filter(|b| *b != Brut::de(&carte));
        Some(carte)
    }

    fn ecrire(&self, texte: &mut String) {
        if let Some(lu) = &self.lu {
            return lu.ecrire(texte);
        }
        let (points, signatures) = (self.points.clone().into(), self.mesures.clone().into());
        CarteEcrite { points, signatures, reste: self.reste.clone() }.ecrire(texte);
    }
}

fn borne(bpm: f64) -> f64 {
    bpm.clamp(BPM_MIN, BPM_MAX)
}

impl Carte {
    pub fn new(mut points: Vec<Point>, mesures: Vec<Mesure>) -> Self {
        points.retain(|p| p.at.is_finite() && p.bpm.is_finite());
        points.iter_mut().for_each(|p| p.bpm = borne(p.bpm));
        points.sort_by(|a, b| a.at.total_cmp(&b.at)); // stable : l'ordre de deux points au même endroit EST le saut
        if points.is_empty() {
            points.push(Point::new(0.0, 120.0));
        }

        let mut valides: Vec<Mesure> =
            mesures.into_iter().filter(|m| m.at.is_finite() && m.numerator > 0 && m.denominator > 0).collect();
        valides.sort_by(|a, b| a.at.total_cmp(&b.at));
        let mut mesures: Vec<Mesure> = vec![];
        for mut m in valides {
            m.at = m.at.max(0.0);
            if let Some(d) = mesures.pop_if(|d| (d.at - m.at).abs() < PROCHE) {
                m.at = d.at;
            }
            mesures.push(m);
        }
        if mesures.first().is_none_or(|m| m.at > 0.0) {
            mesures.insert(0, Mesure::new(0.0, 4, 4));
        }

        // Comptées du premier point, puis le tout posé pour que la noire 0 tombe à la seconde 0.
        let mut secondes = vec![0.0];
        for (i, p) in points.windows(2).enumerate() {
            secondes.push(secondes[i] + duree(&p[0], &p[1]));
        }
        let mut carte = Self { points, mesures, secondes, reste: Default::default(), lu: None };
        let zero = carte.seconde(0.0);
        carte.secondes.iter_mut().for_each(|s| *s -= zero);
        carte
    }

    /// Un seul tempo, une seule mesure.
    pub fn simple(bpm: f64, numerator: i64, denominator: i64) -> Self {
        Self::new(vec![Point::new(0.0, bpm)], vec![Mesure::new(0.0, numerator, denominator)])
    }

    pub fn points(&self) -> &[Point] {
        &self.points
    }

    pub fn mesures(&self) -> &[Mesure] {
        &self.mesures
    }

    /// Ce que la carte porte d'inconnu : elle s'écrit alors même si rien n'y varie.
    pub fn a_garder(&self) -> bool {
        self.lu.is_some()
            || !self.reste.is_empty()
            || self.points.iter().any(|p| !p.reste.is_empty())
            || self.mesures.iter().any(|m| !m.reste.is_empty())
    }

    pub fn avec_points(&self, points: Vec<Point>) -> Self {
        Self { reste: self.reste.clone(), ..Self::new(points, self.mesures.clone()) }
    }

    pub fn avec_mesures(&self, mesures: Vec<Mesure>) -> Self {
        Self { reste: self.reste.clone(), ..Self::new(self.points.clone(), mesures) }
    }

    // Noires ↔ secondes

    /// La seconde où tombe la noire `q`.
    pub fn seconde(&self, q: f64) -> f64 {
        let Some(i) = self.points.partition_point(|p| p.at <= q).checked_sub(1) else {
            return self.secondes[0] + (q - self.points[0].at) * 60.0 / self.points[0].bpm;
        };
        let (a, d) = (&self.points[i], q - self.points[i].at);
        match self.points.get(i + 1) {
            None => self.secondes[i] + d * 60.0 / a.bpm,
            Some(_) => self.secondes[i] + 120.0 * d / (a.bpm + self.bpm_dedans(i, d)),
        }
    }

    /// La noire qui tombe à la seconde `t`.
    pub fn noire(&self, t: f64) -> f64 {
        let Some(i) = self.secondes.partition_point(|s| *s <= t).checked_sub(1) else {
            return self.points[0].at + (t - self.secondes[0]) * self.points[0].bpm / 60.0;
        };
        let (a, d) = (&self.points[i], t - self.secondes[i]);
        match self.points.get(i + 1) {
            Some(b) if self.secondes[i + 1] > self.secondes[i] => {
                let pente = (b.bpm - a.bpm) / (self.secondes[i + 1] - self.secondes[i]);
                a.at + d * (a.bpm + pente * d / 2.0) / 60.0
            }
            _ => a.at + d * a.bpm / 60.0,
        }
    }

    /// Le tempo `d` noires après le point `i` : c'est son CARRÉ qui va droit le long des noires.
    fn bpm_dedans(&self, i: usize, d: f64) -> f64 {
        let (a, b) = (&self.points[i], &self.points[i + 1]);
        if b.at <= a.at {
            return b.bpm;
        }
        (a.bpm * a.bpm + (b.bpm * b.bpm - a.bpm * a.bpm) * d / (b.at - a.at)).sqrt()
    }

    /// Le tempo à la noire `q` ; sur un saut, celui qui suit.
    pub fn bpm(&self, q: f64) -> f64 {
        match self.points.partition_point(|p| p.at <= q).checked_sub(1) {
            None => self.points[0].bpm,
            Some(i) if i + 1 < self.points.len() => self.bpm_dedans(i, q - self.points[i].at),
            Some(i) => self.points[i].bpm,
        }
    }

    pub fn bpm_a(&self, t: f64) -> f64 {
        self.bpm(self.noire(t))
    }

    /// Le tempo, s'il ne varie jamais.
    pub fn bpm_constant(&self) -> Option<f64> {
        let bpm = self.points[0].bpm;
        self.points.iter().all(|p| p.bpm == bpm).then_some(bpm)
    }

    pub fn est_simple(&self) -> bool {
        self.bpm_constant().is_some() && self.mesures.len() == 1
    }

    // Mesures

    /// La mesure qui vaut à la noire `q` ; avant 0, la première.
    pub fn mesure_a(&self, q: f64) -> &Mesure {
        &self.mesures[self.rang(q)]
    }

    fn rang(&self, q: f64) -> usize {
        self.mesures.iter().rposition(|m| m.at <= q + PROCHE).unwrap_or(0)
    }

    /// Combien de mesures le changement `i` ouvre avant le suivant, la dernière écourtée s'il le faut (M-TMP-05).
    fn combien(&self, i: usize) -> i64 {
        let Some(b) = self.mesures.get(i + 1) else { return i64::MAX };
        (((b.at - self.mesures[i].at) / self.mesures[i].longueur() - 1e-6).ceil() as i64).max(1)
    }

    /// Le début et la fin de la mesure `n`, en noires. La mesure 0 s'ouvre à 0 ; avant, elles sont négatives.
    pub fn mesure(&self, n: i64) -> (f64, f64) {
        let (mut i, mut premiere) = (0, 0);
        while i + 1 < self.mesures.len() && n >= premiere + self.combien(i) {
            premiere += self.combien(i);
            i += 1;
        }
        let m = &self.mesures[i];
        let debut = m.at + (n - premiere) as f64 * m.longueur();
        let fin = debut + m.longueur();
        (debut, self.mesures.get(i + 1).map_or(fin, |b| fin.min(b.at)))
    }

    /// La mesure où est la noire `q`.
    pub fn numero(&self, q: f64) -> i64 {
        let i = self.rang(q);
        let n = ((q - self.mesures[i].at) / self.mesures[i].longueur() + 1e-9).floor() as i64;
        (0..i).map(|k| self.combien(k)).sum::<i64>() + if i + 1 < self.mesures.len() { n.min(self.combien(i) - 1) } else { n }
    }

    // La changer

    /// Sans les points qu'une opération a posés pour tenir un passage déjà plat ; `siens` : où sont ceux de la personne.
    fn sans_les_ajouts(self, siens: &[f64]) -> Self {
        let p = &self.points;
        if p.len() < 2 {
            return self;
        }
        let plat = |i: usize| {
            (i == 0 || p[i - 1].bpm == p[i].bpm)
                && (i == p.len() - 1 || p[i + 1].bpm == p[i].bpm)
                && !siens.iter().any(|a| (a - p[i].at).abs() < PROCHE)
        };
        let gardes: Vec<Point> = (0..p.len()).filter(|i| !plat(*i)).map(|i| p[i].clone()).collect();
        if gardes.is_empty() || gardes.len() == p.len() { self } else { self.avec_points(gardes) }
    }

    /// De la matière insérée en `q` : elle prend le tempo et la mesure de l'endroit, la suite garde les siens (M-TMP-12).
    pub fn inserer(&self, longueur: f64, q: f64) -> Self {
        if longueur <= 0.0 {
            return self.clone();
        }
        let mut carte = self.coupee(q);
        if carte.bpm_constant().is_none() {
            let p = &carte.points;
            let (avant, apres) = (p.partition_point(|p| p.at < q), p.partition_point(|p| p.at <= q));
            let sur = &p[avant..apres];
            let tenu = match self.points.iter().rfind(|p| p.at <= q) {
                Some(d) if self.points.iter().any(|p| p.at == q) => d.bpm,
                _ => self.bpm(q),
            };
            let ouvre = sur.first().cloned().unwrap_or(Point::new(q, tenu));
            let ferme = sur.last().map_or(Point::new(q + longueur, tenu), |p| p.en(q + longueur));
            let trou = vec![ouvre, Point::new(q, tenu), Point::new(q + longueur, tenu), ferme];
            let points =
                p[..avant].iter().cloned().chain(sans_repetition(trou)).chain(p[apres..].iter().map(|p| p.en(p.at + longueur)));
            let siens: Vec<f64> = self
                .points
                .iter()
                .flat_map(|p| match p.at {
                    a if a < q => vec![a],
                    a if a > q => vec![a + longueur],
                    _ => vec![q, q + longueur],
                })
                .collect();
            carte = carte.avec_points(points.collect()).sans_les_ajouts(&siens);
        }
        let plus_loin = |m: &Mesure| if m.at > (q - PROCHE).max(0.0) && m.at > 0.0 { m.en(m.at + longueur) } else { m.clone() };
        carte.avec_mesures(self.mesures.iter().map(plus_loin).collect())
    }

    /// De la matière retirée : la suite garde son tempo et sa mesure.
    pub fn retirer(&self, passage: Range<f64>) -> Self {
        let (lo, hi, longueur) = (passage.start, passage.end, passage.end - passage.start);
        if longueur <= 0.0 {
            return self.clone();
        }
        let mut carte = self.clone();
        if self.bpm_constant().is_none() {
            let coupee = self.coupee(lo).coupee(hi);
            // Sur les bords, le premier point est à ce qui précède, le dernier à ce qui suit.
            let avant = coupee.points.iter().filter(|p| p.at < lo).chain(coupee.points.iter().find(|p| p.at == lo)).cloned();
            let joint = coupee.points.iter().rfind(|p| p.at == hi).map(|p| p.en(lo));
            let apres = coupee.points.iter().filter(|p| p.at > hi).map(|p| p.en(p.at - longueur));
            let siens: Vec<f64> = self
                .points
                .iter()
                .filter_map(|p| match p.at {
                    a if a < lo => Some(a),
                    a if a > hi => Some(a - longueur),
                    a if a == lo || a == hi => Some(lo),
                    _ => None,
                })
                .collect();
            let points = sans_repetition(avant.chain(joint).chain(apres).collect());
            carte = carte.avec_points(points).sans_les_ajouts(&siens);
        }
        let mut mesures: Vec<Mesure> = self.mesures.iter().filter(|m| m.at < lo - PROCHE).cloned().collect();
        let ouvre = self.mesures.iter().any(|m| m.at > lo - PROCHE && m.at <= hi + PROCHE);
        if mesures.is_empty() || ouvre {
            mesures.push(self.mesure_a(hi).en(lo.max(0.0)));
        }
        mesures.extend(self.mesures.iter().filter(|m| m.at > hi + PROCHE).map(|m| m.en(m.at - longueur)));
        carte.avec_mesures(mesures)
    }

    /// Le passage recopié à sa propre fin ; ce qui le suivait va plus loin.
    pub fn dupliquer(&self, passage: Range<f64>) -> Self {
        let (lo, q, longueur) = (passage.start, passage.end, passage.end - passage.start);
        if longueur <= 0.0 {
            return self.clone();
        }
        let mut carte = self.clone();
        if self.bpm_constant().is_none() {
            let coupee = self.coupee(lo).coupee(q);
            let p = &coupee.points;
            let (sur_lo, sur_q) = (p.iter().rfind(|p| p.at == lo), p.iter().find(|p| p.at == q));
            let tete = p.iter().filter(|p| p.at < q).chain(sur_q).cloned();
            let zone = sur_lo.into_iter().chain(p.iter().filter(|p| p.at > lo && p.at < q)).chain(sur_q);
            let queue = p.iter().rfind(|p| p.at == q).into_iter().chain(p.iter().filter(|p| p.at > q));
            let points = tete.chain(zone.chain(queue).map(|p| p.en(p.at + longueur)));
            let siens: Vec<f64> = self
                .points
                .iter()
                .flat_map(|p| match p.at {
                    a if a < lo => vec![a],
                    a if a <= q => vec![a, a + longueur],
                    a => vec![a + longueur],
                })
                .collect();
            carte = carte.avec_points(sans_repetition(points.collect())).sans_les_ajouts(&siens);
        }
        let plus_loin = |m: &Mesure| m.en(m.at + longueur);
        let mut mesures: Vec<Mesure> = self.mesures.iter().filter(|m| m.at < q - PROCHE).cloned().collect();
        if self.mesures.len() > 1 {
            // La copie s'ouvre comme la zone, et la suite continue comme avant.
            let premiere = self.mesure_a(lo);
            if !premiere.meme(self.mesure_a(q - 2.0 * PROCHE)) {
                mesures.push(premiere.en(q));
            }
        }
        let dans_la_zone = |m: &&Mesure| m.at >= lo - PROCHE && m.at < q - PROCHE && (m.at > 0.0 || lo > 0.0);
        mesures.extend(self.mesures.iter().filter(dans_la_zone).map(plus_loin));
        mesures.extend(self.mesures.iter().filter(|m| m.at >= q - PROCHE && m.at > 0.0).map(plus_loin));
        carte.avec_mesures(mesures)
    }

    /// Un passage reçoit un tempo, une mesure, ou les deux ; ce qui valait après vaut de nouveau à sa fin (I-TMP-04).
    pub fn passage(&self, passage: Range<f64>, bpm: Option<f64>, mesure: Option<(i64, i64)>) -> Self {
        let (lo, hi) = (passage.start, passage.end);
        if hi <= lo {
            return self.clone();
        }
        let mut carte = self.clone();
        if let Some(bpm) = bpm.filter(|b| self.bpm_constant() != Some(*b)) {
            let la = |p: Option<&Point>, q: f64| p.cloned().unwrap_or_else(|| Point::new(q, self.bpm(q)));
            let mut points: Vec<Point> = self.points.iter().filter(|p| p.at < lo).cloned().collect();
            // Rien n'est avant le début : pas de saut là.
            if !(points.is_empty() && lo <= 0.0) {
                points.push(la(self.points.iter().find(|p| p.at == lo), lo));
            }
            points.extend([Point::new(lo, bpm), Point::new(hi, bpm), la(self.points.iter().rfind(|p| p.at == hi), hi)]);
            points.extend(self.points.iter().filter(|p| p.at > hi).cloned());
            carte = carte.avec_points(sans_repetition(points));
        }
        if let Some((n, d)) = mesure {
            let mut mesures: Vec<Mesure> = self.mesures.iter().filter(|m| m.at < lo - PROCHE).cloned().collect();
            mesures.extend([Mesure::new(lo, n, d), self.mesure_a(hi).en(hi)]);
            mesures.extend(self.mesures.iter().filter(|m| m.at > hi + PROCHE).cloned());
            // Sans les changements, à ces deux endroits, qui redisent ce qui vaut déjà.
            let rangees = self.avec_mesures(mesures).mesures;
            let mut gardees: Vec<Mesure> = vec![];
            for m in rangees {
                let bord = [lo, hi].iter().any(|b| (b - m.at).abs() < PROCHE);
                if !(bord && gardees.last().is_some_and(|g| g.meme(&m))) {
                    gardees.push(m);
                }
            }
            carte = carte.avec_mesures(gardees);
        }
        carte
    }

    /// La même carte avec un point posé en `q`, sur sa propre ligne : elle sonne pareil.
    fn coupee(&self, q: f64) -> Self {
        if self.bpm_constant().is_some() || self.points.iter().any(|p| p.at == q) {
            return self.clone();
        }
        let mut points = self.points.clone();
        points.push(Point::new(q, self.bpm(q)));
        self.avec_points(points)
    }

    // « mesure:temps:tic »

    /// Mesures et temps comptés depuis 1, tics depuis 0 (960 par temps).
    pub fn timecode(&self, t: f64) -> String {
        let q = self.noire(t.max(0.0));
        let mut n = self.numero(q);
        let (debut, fin) = self.mesure(n);
        let unite = self.mesure_a(debut).temps();
        let temps = ((q - debut) / unite).max(0.0);
        let (mut rang, mut tic) = (temps.floor() as i64, (temps.fract() * TICS).round() as i64);
        // L'arrondi du tic peut passer au temps suivant, et celui du temps à la mesure suivante.
        if tic >= TICS as i64 {
            (tic, rang) = (0, rang + 1);
        }
        if rang as f64 * unite >= fin - debut - 1e-9 {
            (rang, n) = (0, n + 1);
        }
        format!("{}:{}:{tic:03}", n + 1, rang + 1)
    }

    /// « 5 », « 5:3 » ou « 5:3:480 ». Une valeur trop grande est reportée : en 4/4, « 1:9 » est « 3:1 ».
    pub fn lire_timecode(&self, texte: &str) -> Option<f64> {
        let parts: Option<Vec<f64>> =
            texte.trim().split(':').map(|p| p.trim().parse().ok().filter(|v: &f64| v.is_finite())).collect();
        let parts = parts.filter(|p| p.len() <= 3)?;
        let premiere = Some(parts[0]).filter(|n| n.abs() < 1e6)?;
        let (debut, _) = self.mesure(premiere.floor() as i64 - 1);
        let m = self.mesure_a(debut);
        let temps = (premiere - premiere.floor()) * m.numerator as f64 + parts.get(1).map_or(0.0, |b| b - 1.0);
        let q = debut + (temps + parts.get(2).unwrap_or(&0.0) / TICS) * m.temps();
        Some(self.seconde(q.max(0.0)))
    }
}

const TICS: f64 = 960.0;

/// Le tempo va en ligne droite dans le TEMPS : un passage dure ses noires à la moyenne de ses deux tempos.
fn duree(a: &Point, b: &Point) -> f64 {
    120.0 * (b.at - a.at) / (a.bpm + b.bpm)
}

fn sans_repetition(mut points: Vec<Point>) -> Vec<Point> {
    points.dedup_by(|b, a| (a.at, a.bpm) == (b.at, b.bpm));
    points
}

impl Cadre {
    pub fn new(map: Carte, origin: f64) -> Self {
        Self { map, origin, reste: Default::default() }
    }

    pub fn noire(&self, t: f64) -> f64 {
        self.map.noire(t - self.origin)
    }

    pub fn seconde(&self, q: f64) -> f64 {
        self.map.seconde(q) + self.origin
    }

    /// Les noires entre deux instants.
    pub fn noires(&self, a: f64, b: f64) -> f64 {
        self.noire(b) - self.noire(a)
    }

    /// L'instant `noires` après `t`.
    pub fn apres(&self, t: f64, noires: f64) -> f64 {
        self.seconde(self.noire(t) + noires)
    }

    /// La même carte, sa mesure 1 en `t` : chaque noire d'après tombe où elle tombait (M-TMP-13).
    pub fn depuis(&self, t: f64) -> Self {
        let q = self.noire(t);
        let map = match q {
            q if q > 0.0 => self.map.retirer(0.0..q),
            q if q < 0.0 => self.map.inserer(-q, 0.0),
            _ => self.map.clone(),
        };
        Self::new(map, t)
    }

    /// Un seul et même tempo partout : une seconde vaut autant de noires dans l'un que dans l'autre.
    pub fn meme_tempo(&self, autre: &Self) -> bool {
        self.map.bpm_constant().is_some_and(|b| autre.map.bpm_constant() == Some(b))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn pres(a: f64, b: f64) -> bool {
        (a - b).abs() < 1e-9
    }

    fn carte(points: &[(f64, f64)]) -> Carte {
        Carte::new(points.iter().map(|(q, b)| Point::new(*q, *b)).collect(), vec![])
    }

    fn endroits(c: &Carte) -> Vec<f64> {
        c.mesures.iter().map(|m| m.at).collect()
    }

    // Traduits de tools/test_tempo_map.swift.

    #[test]
    fn crotchets_and_seconds() {
        let une = Carte::simple(120.0, 4, 4);
        assert!(pres(une.seconde(4.0), 2.0) && pres(une.noire(2.0), 4.0) && pres(une.noire(-1.0), -2.0));
        // De 60 à 120 en 6 noires, à 90 de moyenne : 4 s.
        let rampe = carte(&[(0.0, 60.0), (6.0, 120.0)]);
        assert!(pres(rampe.seconde(6.0), 4.0) && pres(rampe.bpm_a(2.0), 90.0));
        assert!(pres(rampe.seconde(8.0), 5.0) && pres(rampe.seconde(-1.0), -1.0));
        for i in -200..=1200 {
            let q = i as f64 / 100.0;
            assert!(pres(rampe.noire(rampe.seconde(q)), q), "{q}");
        }
        let somme: f64 = (0..400_000).map(|i| rampe.bpm_a((i as f64 + 0.5) * 1e-5) / 60.0 * 1e-5).sum();
        assert!((somme - 6.0).abs() < 1e-6, "the beats are the integral of the tempo: {somme}");
        let saut = carte(&[(0.0, 60.0), (4.0, 60.0), (4.0, 120.0)]);
        assert!(pres(saut.seconde(4.0), 4.0) && pres(saut.seconde(6.0), 5.0) && saut.bpm(4.0) == 120.0);
        assert!(pres(saut.noire(3.0), 3.0) && pres(saut.noire(5.0), 6.0));
        let tard = carte(&[(4.0, 60.0), (8.0, 120.0)]);
        assert!(pres(tard.seconde(0.0), 0.0) && pres(tard.seconde(4.0), 4.0));
        assert_eq!((carte(&[(0.0, 5.0)]).points[0].bpm, carte(&[(0.0, 999.0)]).points[0].bpm), (20.0, 300.0));
        let pose = Cadre::new(rampe, 10.0);
        assert!(pres(pose.seconde(6.0), 14.0) && pres(pose.apres(10.0, 6.0), 14.0) && pres(pose.noires(10.0, 14.0), 6.0));
    }

    fn trois_quatre() -> Carte {
        Carte::simple(120.0, 4, 4).avec_mesures(vec![Mesure::new(0.0, 4, 4), Mesure::new(10.0, 3, 4)])
    }

    #[test]
    fn bars() {
        let six = Carte::simple(120.0, 6, 8);
        assert!(pres(six.mesure(1).0, 3.0) && pres(six.mesures[0].temps(), 0.5));
        let m = trois_quatre();
        assert_eq!((m.mesure(2), m.mesure(3).0, m.mesure(4).0), ((8.0, 10.0), 10.0, 13.0));
        assert_eq!((m.numero(9.9), m.numero(10.0), m.numero(-1.0)), (2, 3, -1));
        assert_eq!(
            (m.timecode(0.25), m.timecode(5.0), m.timecode(4.9999999)),
            ("1:1:480".into(), "4:1:000".into(), "4:1:000".into())
        );
        assert_eq!(
            (m.lire_timecode("4"), m.lire_timecode(" 1:9 "), m.lire_timecode("1:1:480")),
            (Some(5.0), Some(4.0), Some(0.25))
        );
        assert_eq!((m.lire_timecode("x"), m.lire_timecode("1:2:3:4"), m.lire_timecode("1e9")), (None, None, None));
    }

    #[test]
    fn time_inserted_removed_duplicated() {
        let saut = carte(&[(0.0, 60.0), (4.0, 60.0), (4.0, 120.0)]);
        let rampe = carte(&[(0.0, 60.0), (6.0, 120.0)]);
        let i = saut.inserer(2.0, 2.0);
        assert!(pres(i.seconde(6.0), 6.0) && pres(i.seconde(8.0), 7.0) && i.points.len() == 3, "{i:?}");
        let i = rampe.inserer(3.0, 6.0);
        assert!(pres(i.seconde(6.0), 4.0) && pres(i.seconde(9.0), 5.5), "{i:?}");
        let (milieu, v) = (rampe.inserer(2.0, 3.0), rampe.bpm(3.0));
        assert!(pres(milieu.seconde(5.0), rampe.seconde(3.0) + 120.0 / v));
        assert!(pres(milieu.seconde(8.0) - milieu.seconde(5.0), 4.0 - rampe.seconde(3.0)));
        assert!(pres(milieu.retirer(3.0..5.0).seconde(6.0), 4.0));
        let r = saut.retirer(3.0..5.0);
        assert!(pres(r.seconde(3.0), 3.0) && pres(r.seconde(5.0), 4.0), "{r:?}");
        let d = saut.dupliquer(3.0..5.0);
        assert!(pres(d.seconde(5.0), 4.5) && pres(d.seconde(6.0), 5.5) && pres(d.seconde(7.0), 6.0), "{d:?}");
        let m = trois_quatre();
        assert_eq!(endroits(&m.inserer(4.0, 4.0)), [0.0, 14.0]);
        let r = m.retirer(8.0..11.0);
        assert!(endroits(&r) == [0.0, 8.0] && r.mesures[1].numerator == 3);
        assert_eq!(endroits(&m.dupliquer(8.0..13.0)), [0.0, 10.0, 13.0, 15.0]);
    }

    #[test]
    fn a_passage_then_what_held_before() {
        let c = Carte::simple(120.0, 4, 4).passage(4.0..10.0, Some(90.0), Some((3, 4)));
        let points: Vec<_> = c.points.iter().map(|p| (p.at, p.bpm)).collect();
        assert_eq!(points, [(0.0, 120.0), (4.0, 120.0), (4.0, 90.0), (10.0, 90.0), (10.0, 120.0)]);
        assert_eq!(endroits(&c), [0.0, 4.0, 10.0]);
        // Une mesure redite disparaît, et au tout début il n'y a pas de saut.
        let c = Carte::simple(120.0, 4, 4).passage(0.0..2.0, Some(60.0), Some((4, 4)));
        assert_eq!((c.points.len(), c.mesures.len()), (3, 1));
    }

    #[test]
    fn what_is_read_is_written_back_until_it_changes() {
        let texte = r#"{"points":[{"at":4,"bpm":90,"x":1},{"at":0,"bpm":120},7],"signatures":[],"y":2}"#;
        let c: Carte = crate::json::lire(texte).unwrap();
        assert_eq!(&*Brut::de(&c).0, texte);
        assert!(c.points[0].at == 0.0 && c.a_garder());
        let change = Brut::de(&c.avec_mesures(vec![])).0;
        assert!(change.contains("\"x\":1") && change.contains("\"y\":2"), "{change}");
        let propre = r#"{"points":[{"at":0,"bpm":60},{"at":6,"bpm":120}],"signatures":[{"at":0,"numerator":4,"denominator":4}]}"#;
        let c: Carte = crate::json::lire(propre).unwrap();
        assert!(!c.a_garder() && &*Brut::de(&c).0 == propre);
    }
}
