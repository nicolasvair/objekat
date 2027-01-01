//! Ce qu'un trou refermé, ou du temps inséré, fait de ce qui est posé dans le temps : courbes, marqueurs, commentaires, bornes (M-EDI-17 à 19).

use objekat_modele::courbes::{Commentaire, Courbe, Marqueur};
use objekat_modele::json::Liste;
use std::ops::Range;

const RIEN: f64 = 1e-9;
/// Plus courte, une région serait un marqueur.
const REGION_MIN: f64 = 1.0;

/// Où va l'instant `x` quand ce passage disparaît.
pub fn sans(x: f64, trou: &Range<f64>) -> f64 {
    if x <= trou.start {
        x
    } else if x >= trou.end {
        x - (trou.end - trou.start)
    } else {
        trou.start
    }
}

// Courbes et marqueurs : `trou` et `t` sont comptés comme eux, depuis leur origine.

pub fn fermer_les_courbes(courbes: &mut Liste<Courbe>, trou: &Range<f64>) {
    if trou.end - trou.start <= RIEN {
        return;
    }
    for c in courbes.iter_mut().filter(|c| !c.points.is_empty()) {
        let (mut points, mut suite) = (c.couper(trou.start).0.points, c.couper(trou.end).1);
        points.garder(|p| p.t < trou.start - RIEN);
        suite.decaler(-trou.start);
        points.extend(suite.points.iter().cloned());
        c.points = points;
    }
    courbes.garder(|c| !c.points.is_empty());
}

pub fn ouvrir_les_courbes(courbes: &mut Liste<Courbe>, t: f64, longueur: f64) {
    for c in courbes.iter_mut().filter(|c| c.points.iter().any(|p| p.t >= t)) {
        if c.points.iter().all(|p| p.t >= t) {
            c.decaler(-longueur);
            continue;
        }
        let (gauche, mut droite) = c.couper(t);
        droite.decaler(-(t + longueur));
        c.points = gauche.points;
        c.points.extend(droite.points.iter().cloned());
    }
    courbes.garder(|c| !c.points.is_empty());
}

pub fn fermer_les_marqueurs(marqueurs: &mut Liste<Marqueur>, trou: &Range<f64>) {
    let perdu = |m: &Marqueur| (m.time + m.duration).min(trou.end) - m.time.max(trou.start);
    marqueurs.garder(|m| {
        if m.est_region() { m.duration - perdu(m).max(0.0) > RIEN } else { m.time < trou.start || m.time >= trou.end }
    });
    for m in marqueurs.iter_mut() {
        let perdu = perdu(m);
        if m.est_region() && perdu > RIEN {
            (m.time, m.duration) = (m.time.min(trou.start), (m.duration - perdu).max(REGION_MIN));
        } else if m.time >= trou.end {
            m.time -= trou.end - trou.start;
        }
    }
}

pub fn ouvrir_les_marqueurs(marqueurs: &mut Liste<Marqueur>, t: f64, longueur: f64) {
    for m in marqueurs.iter_mut() {
        if m.time >= t {
            m.time += longueur;
        } else if m.est_region() && m.time + m.duration > t {
            m.duration += longueur;
        }
    }
}

// Commentaires et bornes : en temps du projet. Un commentaire suit son début (M-EDI-19).

/// Faux : il était dans le trou, il part avec.
pub fn fermer_un_commentaire(c: &mut Commentaire, trou: &Range<f64>) -> bool {
    if c.start_time >= trou.end {
        c.start_time -= trou.end - trou.start;
        return true;
    }
    c.start_time < trou.start
}

pub fn fermer_les_commentaires(notes: &mut Liste<Commentaire>, trou: &Range<f64>) {
    notes.garder(|c| c.start_time < trou.start || c.start_time >= trou.end);
    notes.iter_mut().for_each(|c| _ = fermer_un_commentaire(c, trou));
}

pub fn ouvrir_les_commentaires(notes: &mut Liste<Commentaire>, t: f64, longueur: f64) {
    notes.iter_mut().filter(|c| c.start_time >= t).for_each(|c| c.start_time += longueur);
}

/// Un passage, la boucle de lecture, dont un trou est retiré ; rien s'il n'en reste rien.
pub fn fermer_un_passage(p: (f64, f64), trou: &Range<f64>) -> Option<(f64, f64)> {
    let (de, a) = (sans(p.0, trou), sans(p.1, trou));
    (a - de > 1e-6).then_some((de, a))
}

pub fn ouvrir_un_passage((de, a): (f64, f64), t: f64, longueur: f64) -> (f64, f64) {
    (if de >= t { de + longueur } else { de }, if a > t { a + longueur } else { a })
}
