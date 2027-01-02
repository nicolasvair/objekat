//! Les courbes d'automation : poser, tenir un point, courber, copier un passage (M-CRB-01 à 12, I-CRB-04, I-CRB-06).

use crate::bords::DUREE_MIN;
use crate::copie::Atelier;
use crate::zone::Zone;
use crate::{Refus, allure, arbre, croises};
use objekat_modele::courbes::{Cible, Courbe, Parametre, Point};
use objekat_modele::montre;
use objekat_modele::vitesse::{DEMI_TONS, Vitesse, reporter};
use objekat_modele::{Document, Genre, Id, Objet};
use std::collections::BTreeSet;

/// Les valeurs d'un paramètre : des dB, un côté, des demi-tons ; de 0 à 1 pour un plugin et une image.
pub fn plage(p: Parametre) -> (f32, f32) {
    match p {
        Parametre::Volume => (*crate::reglages::GAIN.start(), *crate::reglages::GAIN.end()),
        Parametre::Pan => (-1.0, 1.0),
        Parametre::Vitesse => (-DEMI_TONS as f32, DEMI_TONS as f32),
        Parametre::EntreeChaine | Parametre::SortieChaine => (-24.0, 24.0),
        Parametre::Envoi(_) => (*crate::envois::NIVEAU.start(), *crate::envois::NIVEAU.end()),
        Parametre::Plugin(..) | Parametre::EffetImage(..) | Parametre::Inconnu(_) => (0.0, 1.0),
    }
}

pub fn points<'a>(o: &'a Objet, p: Parametre) -> &'a [Point] {
    o.automation.iter().find(|c| c.param.parametre() == p).map_or(&[], |c| &c.points)
}

/// Change les courbes d'un objet. Une courbe vide s'en va (M-CRB-02) ; une vitesse qui change emporte le reste avec sa matière.
fn regler(a: &mut Atelier, id: Id, f: impl FnOnce(&mut Objet)) {
    let Some(avant) = a.doc.trouver(id) else { return };
    let mut neuf = avant.clone();
    f(&mut neuf);
    neuf.automation.garder(|c| !c.points.rien());
    if neuf.clip().is_none() || points(avant, Parametre::Vitesse) == points(&neuf, Parametre::Vitesse) {
        arbre::modifier(&mut a.doc, id, |o| *o = neuf);
        return;
    }
    suivre_la_matiere(&mut neuf, avant, allure::place(&a.doc, avant));
    croises::en_suivant(a, &[id], |a| arbre::modifier(&mut a.doc, id, |o| *o = neuf));
}

fn bornee(p: Point, param: Parametre) -> Point {
    let (bas, haut) = plage(param);
    Point { v: p.v.clamp(bas, haut), c: p.c.clamp(-1.0, 1.0), ..p }
}

/// La matière de l'objet reste la même, sa durée en découle, rognée au voisin (M-CRB-10) ; courbes, marqueurs, fondus et boucle la suivent.
fn suivre_la_matiere(o: &mut Objet, avant: &Objet, place: f64) {
    let Some(c) = avant.clip() else { return };
    let (decalage, fixe) = (c.source_offset, c.speed_ratio);
    let (vieille, jadis) = (avant.vitesse(), points(avant, Parametre::Vitesse));
    let reportes = reporter(jadis, points(o, Parametre::Vitesse), &vieille);
    let neuve = Vitesse::courbe(&reportes, fixe);
    let porter = |t: f64| neuve.instant(vieille.source(t));
    let matiere = vieille.source(avant.duration);
    let duree = neuve.instant(matiere).min(place).max(DUREE_MIN);
    for c in o.automation.iter_mut() {
        if c.param.parametre() == Parametre::Vitesse {
            *c.points = reportes.clone();
        } else {
            c.points.iter_mut().for_each(|p| p.t = porter(p.t));
        }
    }
    for m in o.markers.iter_mut() {
        let (a, b) = (porter(m.time), porter(m.time + m.duration));
        m.time = a;
        if m.duration > 0.0 {
            m.duration = (b - a).max(0.0);
        }
    }
    o.fade_in = porter(avant.fade_in).min(duree).max(0.0);
    let sortie = if avant.fade_out > 0.0 { duree - porter(avant.duration - avant.fade_out) } else { 0.0 };
    o.fade_out = sortie.clamp(0.0, duree - o.fade_in);
    o.duration = duree;
    o.loop_range_start = avant.loop_range_start.map(porter);
    o.loop_range_end = avant.loop_range_end.map(porter);
    let boucle = o.loop_enabled;
    if let Genre::Clip(c) = &mut o.kind
        && c.is_reversed
    {
        // À l'envers, le bord gauche joue la fin de la plage lue.
        let recule = decalage + matiere - neuve.source(duree);
        c.source_offset = if boucle { recule } else { recule.max(0.0) };
    }
}

/// Remplace toute la courbe d'un paramètre ; sans point, elle s'en va.
pub fn poser(a: &mut Atelier, id: Id, cible: &Cible, points: Vec<Point>) -> Result<(), Refus> {
    let o = a.doc.trouver(id).ok_or(Refus::ObjetInconnu(id))?;
    let param = cible.parametre();
    if param == Parametre::Vitesse && !points.is_empty() && !o.resout(cible) {
        return Err(if o.ara_source.is_some() { Refus::AraCourbe } else { Refus::CourbeDeVitesse });
    }
    let points = points.into_iter().map(|p| bornee(p, param)).collect::<Vec<_>>();
    regler(a, id, |o| remplacer(o, cible, points));
    Ok(())
}

fn remplacer(o: &mut Objet, cible: &Cible, points: Vec<Point>) {
    match courbe_mut(o, cible.parametre()) {
        Some(c) => *c.points = points,
        None if points.is_empty() => {}
        None => {
            let mut c = Courbe { param: cible.clone(), points: objekat_modele::json::Liste::VIDE, reste: Default::default() };
            *c.points = points;
            o.automation.push(c);
        }
    }
}

/// La main tient un point. Celui d'une courbe de vitesse s'arrête à la fin du son (M-CRB-11).
pub fn tenir(a: &mut Atelier, id: Id, cible: &Cible, rang: usize, t: f64, v: Option<f32>) {
    let param = cible.parametre();
    regler(a, id, |o| {
        let avant = o.clone();
        let Some(c) = courbe_mut(o, param) else { return };
        let Some(p) = c.points.get_mut(rang) else { return };
        p.t = t;
        *p = bornee(Point { v: v.unwrap_or(p.v), ..p.clone() }, param);
        if param == Parametre::Vitesse && t > 0.0 && t != points(&avant, param)[rang].t {
            retenir(&mut c.points, rang, &avant);
        }
    });
}

/// Ramène le point tenu à la fin du son, si sa courbe le met au-delà.
fn retenir(pris: &mut [Point], rang: usize, avant: &Objet) {
    let (vieille, fixe) = (avant.vitesse(), avant.clip().map_or(1.0, |c| c.speed_ratio));
    let (jadis, matiere) = (points(avant, Parametre::Vitesse), vieille.source(avant.duration));
    let demande = pris[rang].t;
    let mut tient = |t: f64| {
        pris[rang].t = t;
        t <= Vitesse::courbe(&reporter(jadis, pris, &vieille), fixe).instant(matiere) + 1e-9
    };
    if tient(demande) {
        return;
    }
    let (mut bas, mut haut) = (0.0, demande);
    for _ in 0..48 {
        let milieu = (bas + haut) / 2.0;
        if tient(milieu) { bas = milieu } else { haut = milieu }
    }
    pris[rang].t = bas;
}

// Courber

/// La main tourne un bouton de -1 à 1 : fin près du droit, presque une marche au bout.
pub fn courbure(bouton: f64) -> f64 {
    let b = bouton.clamp(-1.0, 1.0);
    ((1.2 * b + 4.1 * b * b * b) / 2.0).tanh()
}

pub fn bouton(courbure_voulue: f64) -> f64 {
    let a = courbure_voulue.abs();
    if a == 0.0 {
        return 0.0;
    }
    let (mut bas, mut haut) = (0.0, 1.0);
    if a >= courbure(1.0) {
        return courbure_voulue.signum();
    }
    for _ in 0..60 {
        let milieu = (bas + haut) / 2.0;
        if courbure(milieu) < a { bas = milieu } else { haut = milieu }
    }
    courbure_voulue.signum() * (bas + haut) / 2.0
}

const CRAN: f64 = 0.05;

/// Où en est une molette qui courbe. Le droit la retient un cran de plus.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Molette {
    pub bouton: f64,
    retenue: f64,
}

impl Molette {
    pub fn sur(c: f32) -> Self {
        Self { bouton: bouton(f64::from(c)), retenue: 0.0 }
    }

    pub fn tourner(&mut self, crans: i64) {
        let sens = crans.signum() as f64;
        for _ in 0..crans.unsigned_abs().min(100) {
            let suivant = self.bouton + sens * CRAN;
            if self.bouton == 0.0 {
                if std::mem::take(&mut self.retenue) != sens {
                    self.bouton = suivant;
                }
            } else if suivant.abs() < CRAN * 1e-6 || (suivant > 0.0) != (self.bouton > 0.0) {
                (self.bouton, self.retenue) = (0.0, sens);
            } else {
                self.bouton = suivant.clamp(-1.0, 1.0);
            }
        }
    }

    pub fn courbure(&self) -> f32 {
        let c = courbure(self.bouton);
        if c.abs() < 1e-6 { 0.0 } else { c as f32 }
    }
}

/// Le sens où tourner pour que le passage ouvert par ce point monte à l'écran ; rien s'il est plat, ou s'il n'y en a pas.
pub fn sens(points: &[Point], rang: usize) -> Option<i64> {
    let p = points.get(rang)?;
    let q = points.iter().filter(|q| q.t > p.t).min_by(|a, b| a.t.total_cmp(&b.t))?;
    (q.v != p.v).then_some(if q.v > p.v { -1 } else { 1 })
}

pub fn courber(a: &mut Atelier, id: Id, param: Parametre, rang: usize, c: f32) {
    regler(a, id, |o| {
        if let Some(p) = courbe_mut(o, param).and_then(|c| c.points.get_mut(rang)) {
            p.c = c;
        }
    });
}

// Des points sélectionnés

/// Des points pris sur une courbe, par leur rang.
#[derive(Clone, Debug, PartialEq)]
pub struct Pris {
    pub objet: Id,
    pub param: Cible,
    pub rangs: BTreeSet<usize>,
    /// Combien la courbe en avait : si ce n'est plus le même compte, ces rangs ne nomment plus les mêmes.
    sur: usize,
}

impl Pris {
    pub fn nouveau(o: &Objet, param: Cible, rangs: BTreeSet<usize>) -> Self {
        let sur = points(o, param.parametre()).len();
        Self { objet: o.id, param, rangs, sur }
    }

    pub fn tient(&self, doc: &Document) -> bool {
        doc.trouver(self.objet).is_some_and(|o| points(o, self.param.parametre()).len() == self.sur)
    }

    /// Leurs instants dans le projet.
    pub fn instants(&self, doc: &Document) -> Vec<f64> {
        let Some(o) = doc.trouver(self.objet) else { return vec![] };
        let points = points(o, self.param.parametre());
        self.rangs.iter().filter_map(|i| points.get(*i)).map(|p| p.t + origine(o)).collect()
    }

    /// Les passages dont les deux bouts sont pris, par leur premier point.
    pub fn passages(&self, doc: &Document) -> BTreeSet<usize> {
        let Some(o) = doc.trouver(self.objet) else { return BTreeSet::new() };
        let points = points(o, self.param.parametre());
        let mut ordre: Vec<usize> = (0..points.len()).collect();
        ordre.sort_by(|a, b| points[*a].t.total_cmp(&points[*b].t));
        let pris = |v: &&[usize]| v.iter().all(|i| self.rangs.contains(i)) && points[v[0]].t < points[v[1]].t;
        ordre.windows(2).filter(pris).map(|v| v[0]).collect()
    }
}

pub(crate) fn courbe_mut<'a>(o: &'a mut Objet, p: Parametre) -> Option<&'a mut Courbe> {
    o.automation.iter_mut().find(|c| c.param.parametre() == p)
}

/// Un geste sur chaque courbe qui a des points pris, un objet à la fois.
pub(crate) fn sur_les_pris(a: &mut Atelier, pris: &[Pris], f: impl Fn(&mut Objet, &Pris)) {
    let objets: BTreeSet<Id> = pris.iter().map(|p| p.objet).collect();
    for id in objets {
        regler(a, id, |o| pris.iter().filter(|p| p.objet == id).for_each(|p| f(o, p)));
    }
}

pub fn redresser(a: &mut Atelier, passages: &[Pris]) {
    sur_les_pris(a, passages, |o, p| {
        let Some(c) = courbe_mut(o, p.param.parametre()) else { return };
        p.rangs.iter().filter_map(|i| c.points.get_mut(*i).map(|p| p.c = 0.0)).for_each(drop);
    });
}

pub fn effacer(a: &mut Atelier, pris: &[Pris]) {
    sur_les_pris(a, pris, |o, p| {
        let Some(c) = courbe_mut(o, p.param.parametre()) else { return };
        let mut i = 0;
        c.points.retain(|_| (!p.rangs.contains(&i), i += 1).0);
    });
}

/// L'instant du zéro de ses courbes (M-CRB-06).
pub fn origine(o: &Objet) -> f64 {
    if o.is_infinite { 0.0 } else { o.start_time }
}

// Les rangées à l'écran

/// Une rangée d'automation, sous son objet.
#[derive(Clone, Copy, Debug)]
pub struct Rangee<'a> {
    pub objet: &'a Objet,
    pub param: Parametre<'a>,
    pub affichee: i64,
}

impl Rangee<'_> {
    pub fn origine(&self) -> f64 {
        origine(self.objet)
    }

    /// Le temps où elle existe ; tout le temps, sous un infini.
    pub fn portee(&self) -> (f64, f64) {
        let (o, infini) = (self.objet, f64::INFINITY);
        if o.is_infinite { (-infini, infini) } else { (o.start_time, o.start_time + o.duration.max(0.0)) }
    }

    fn touche(&self, debut: f64, fin: f64) -> bool {
        const PRES: f64 = 1e-9;
        let (a, b) = self.portee();
        if fin - debut <= PRES { (a..=b).contains(&debut) } else { a < fin - PRES && b > debut + PRES }
    }

    fn points(&self) -> &[Point] {
        points(self.objet, self.param)
    }
}

/// De haut en bas.
pub fn rangees(doc: &Document) -> Vec<Rangee<'_>> {
    let mut out = vec![];
    for l in montre::lignes(doc).into_iter().filter(|l| l.objet.automation_open) {
        let rangs = montre::rangees(l.objet).into_iter().zip(l.affichee + 1..);
        out.extend(rangs.map(|(param, affichee)| Rangee { objet: l.objet, param, affichee }));
    }
    out
}

/// Deux objets d'une même ligne ont leurs rangées à la même hauteur : la zone choisit aussi par le temps.
pub fn sous_la_zone<'a>(doc: &'a Document, zone: &Zone) -> Vec<Rangee<'a>> {
    let mut r = rangees(doc);
    r.retain(|r| zone.lignes.contains(&r.affichee) && r.touche(zone.debut, zone.fin));
    r
}

/// Les points qu'une zone prend (I-CRB-06).
pub fn pris_par_la_zone(doc: &Document, zone: &Zone) -> Vec<Pris> {
    let pris = sous_la_zone(doc, zone).into_iter().map(|r| {
        let dedans = |p: &Point| (zone.debut..=zone.fin).contains(&(p.t + r.origine()));
        let rangs = r.points().iter().enumerate().filter(|(_, p)| dedans(p)).map(|(i, _)| i).collect();
        Pris::nouveau(r.objet, Cible::nouvelle(r.param), rangs)
    });
    pris.filter(|p| !p.rangs.is_empty()).collect()
}

/// La rangée où le dernier clic a laissé le point d'insertion ; s'il y en a deux, celle d'un objet sélectionné.
pub fn au_curseur<'a>(doc: &'a Document, ligne: i64, t: f64, selection: &[Id]) -> Option<Rangee<'a>> {
    let mut la = rangees(doc);
    la.retain(|r| r.affichee == ligne && r.touche(t, t));
    la.iter().find(|r| selection.contains(&r.objet.id)).or(la.first()).copied()
}

// Copier un passage

/// Un passage de courbes : ses lignes de haut en bas, le temps compté depuis son début.
pub struct Passage {
    pub courbes: Vec<Courbe>,
    pub duree: f64,
}

/// Où va un passage, ou d'où il vient.
pub struct Endroit<'a> {
    pub rangees: Vec<Rangee<'a>>,
    pub debut: f64,
    pub duree: f64,
}

/// La zone si elle prend des rangées, sinon les points pris.
pub fn endroit<'a>(doc: &'a Document, zone: Option<&Zone>, pris: &[Pris]) -> Option<Endroit<'a>> {
    if let Some(z) = zone {
        let rangees = sous_la_zone(doc, z);
        return (!rangees.is_empty()).then(|| Endroit { rangees, debut: z.debut, duree: (z.fin - z.debut).max(0.0) });
    }
    let mut rangees = rangees(doc);
    let (mut debut, mut fin) = (f64::INFINITY, f64::NEG_INFINITY);
    rangees.retain(|r| {
        let les_siens = pris.iter().find(|p| p.objet == r.objet.id && p.param.parametre() == r.param);
        for p in les_siens.iter().flat_map(|p| &p.rangs).filter_map(|i| r.points().get(*i)) {
            (debut, fin) = (debut.min(p.t + r.origine()), fin.max(p.t + r.origine()));
        }
        les_siens.is_some()
    });
    (debut <= fin).then_some(Endroit { rangees, debut, duree: fin - debut })
}

impl Passage {
    pub fn copier(la: &Endroit, pris: &[Pris]) -> Self {
        let courbe = |r: &Rangee| {
            let les_siens = pris.iter().find(|p| p.objet == r.objet.id && p.param.parametre() == r.param);
            let points = les_siens.iter().flat_map(|p| &p.rangs).filter_map(|i| r.points().get(*i));
            let mut points: Vec<Point> = points.map(|p| Point { t: p.t + r.origine() - la.debut, ..p.clone() }).collect();
            points.sort_by(|a, b| a.t.total_cmp(&b.t));
            let mut c =
                Courbe { param: Cible::nouvelle(r.param), points: objekat_modele::json::Liste::VIDE, reste: Default::default() };
            *c.points = points;
            c
        };
        Self { courbes: la.rangees.iter().map(courbe).collect(), duree: la.duree }
    }

    /// Remplace ce qu'il y avait sous lui ; vers un autre paramètre, les valeurs gardent leur proportion (I-CRB-06). Rend la zone qu'il
    /// couvre, rien si toutes ses rangées sont parties. `vers` : objet et paramètre, l'origine de chaque rangée à part.
    pub fn coller(&self, a: &mut Atelier, vers: &[(Id, Cible, f64)], debut: f64) -> Option<Zone> {
        let objets: BTreeSet<Id> = vers.iter().map(|v| v.0).collect();
        let paires = || self.courbes.iter().zip(vers);
        for id in objets {
            regler(a, id, |o| {
                for (de, (_, cible, origine)) in paires().filter(|(_, v)| v.0 == id) {
                    let ancre = debut - origine;
                    let ((a0, a1), (b0, b1)) = (plage(de.param.parametre()), plage(cible.parametre()));
                    let valeur = |v: f32| {
                        if de.param.parametre() == cible.parametre() {
                            return v;
                        }
                        let n = (f64::from(v) - f64::from(a0)) / (f64::from(a1) - f64::from(a0));
                        (f64::from(b0) + n * (f64::from(b1) - f64::from(b0))) as f32
                    };
                    let mut points = points(o, cible.parametre()).to_vec();
                    points.retain(|p| p.t < ancre - 1e-9 || p.t > ancre + self.duree + 1e-9);
                    let neufs = de.points.iter().map(|p| Point { t: ancre + p.t, v: valeur(p.v), ..p.clone() });
                    points.extend(neufs.map(|p| bornee(p, cible.parametre())));
                    remplacer(o, cible, points);
                }
            });
        }
        // Une courbe vidée a retiré sa rangée, et fait monter les suivantes.
        let la = rangees(&a.doc);
        let sienne = |r: &&Rangee| paires().any(|(_, (id, c, _))| *id == r.objet.id && c.parametre() == r.param);
        let lignes: BTreeSet<i64> = la.iter().filter(sienne).map(|r| r.affichee).collect();
        (!lignes.is_empty()).then_some(Zone { debut, fin: debut + self.duree, lignes, regle: false })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    const CRAN_A: fn(i32) -> f64 = |n| courbure(f64::from(n) * CRAN);

    fn rouler(c: f64, crans: &[i64]) -> Vec<f64> {
        let mut m = Molette { bouton: c, retenue: 0.0 };
        crans.iter().map(|n| (m.tourner(*n), m.bouton).1).collect()
    }

    #[test]
    fn the_knob_is_fine_near_straight_and_almost_a_step_at_its_end() {
        assert_eq!((courbure(0.0), bouton(1.0), bouton(-1.0)), (0.0, 1.0, -1.0));
        assert!((0.985..0.995).contains(&courbure(1.0)));
        for k in -100..=100 {
            let b = f64::from(k) / 100.0;
            assert!((bouton(courbure(b)) - b).abs() < 1e-9 && (k == 100 || courbure(b) < courbure(b + 0.01)), "{k}");
        }
        // Le milieu du passage bouge à chaque cran, sans saut ; vingt crans font toute la course.
        let pas: Vec<f64> = (0..20).map(|n| (CRAN_A(n + 1) - CRAN_A(n)) / 2.0).collect();
        assert!(pas[0] < 0.025 && pas.iter().all(|p| (0.003..0.06).contains(p)), "{pas:?}");
        assert!((CRAN_A(20) - courbure(1.0)).abs() < 1e-12);
    }

    #[test]
    fn the_wheel_lands_on_straight_and_stays_one_more_notch() {
        let pres = |a: Vec<f64>, b: &[f64]| assert!(a.iter().zip(b).all(|(a, b)| (a - b * CRAN).abs() < 1e-12), "{a:?}");
        pres(rouler(3.0 * CRAN, &[-1; 6]), &[2.0, 1.0, 0.0, 0.0, -1.0, -2.0]);
        pres(rouler(0.0, &[1; 3]), &[1.0, 2.0, 3.0]);
        pres(rouler(CRAN, &[-1, 1]), &[0.0, 1.0]); // repartir en arrière le quitte aussitôt
        pres(rouler(3.0 * CRAN, &[-6]), &[-2.0]);
        // Un bouton laissé entre deux crans s'y arrête tout autant.
        for k in 0..28 {
            let depart = 0.012 + 0.0137 * f64::from(k);
            assert_eq!(rouler(depart, &[-1; 20]).iter().filter(|b| **b == 0.0).count(), 2, "{depart}");
        }
        assert_eq!((rouler(0.98, &[1, 1]), rouler(-0.98, &[-1, -1])), (vec![1.0; 2], vec![-1.0; 2]));
    }

    #[test]
    fn a_passage_is_held_by_both_its_ends() {
        let point = |t, v| json!({"t": t, "v": v, "c": 0});
        let volume = json!({"param": {"type": "volume"}, "points": [point(2, 1), point(0, 0), point(1, 3), point(3, 0)]});
        let o = json!({"id": "00000001-0000-4000-8000-000000000000", "startTime": 5, "duration": 4, "lane": 0, "volume": 0, "pan": 0,
            "kind": {"type": "clip", "filePath": "/nulle/part.wav"}, "automation": [volume], "automationOpen": true});
        let doc = Document::lire(json!({"version": 61, "tempo": 120, "items": [o]}).to_string().as_bytes()).unwrap();
        let pris = |rangs: &[usize]| {
            Pris::nouveau(&doc.items[0], Cible::nouvelle(Parametre::Volume), rangs.iter().copied().collect()).passages(&doc)
        };
        assert_eq!((pris(&[0, 1, 2, 3]), pris(&[0, 1, 3])), ([0, 1, 2].into(), [0].into()));
        assert!(pris(&[2]).is_empty() && pris(&[]).is_empty());

        // Une zone prend une rangée par sa ligne et par le temps ; au bord commun de deux objets, seulement celle qu'elle couvre.
        let sous =
            |a: f64, b: f64, l: i64| sous_la_zone(&doc, &Zone { debut: a, fin: b, lignes: [l].into(), regle: false }).len();
        assert_eq!([sous(6.0, 7.0, 1), sous(6.0, 7.0, 0), sous(4.0, 5.0, 1), sous(9.0, 12.0, 1)], [1, 0, 0, 0]);
        assert_eq!([sous(5.0, 5.0, 1), sous(9.0, 9.0, 1), sous(9.5, 9.5, 1), sous(0.0, 5.001, 1)], [1, 1, 0, 1]);
    }
}
