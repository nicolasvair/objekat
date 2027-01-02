//! Le cadre à huit poignées autour de points pris (I-CRB-17) : ce qu'il fait de leurs temps et de leurs valeurs.
//! Les temps sont ceux du projet, les valeurs des proportions de 0 à 1. Le ⇧ et le dessin sont au lot 5.

use crate::copie::Atelier;
use crate::courbes::{Pris, courbe_mut, plage, sur_les_pris};
use objekat_modele::Document;
use objekat_modele::courbes::Point;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Bord {
    Debut,
    Fin,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Poignee {
    /// Tire le début ou la fin jusqu'à cet instant ; l'autre bout ne bouge pas.
    Temps(Bord, f64),
    /// Multiplie la distance au bord d'en face, qui ne bouge pas. Un coin : en plein à son bord, plus rien à l'autre.
    Valeur { haut: bool, coin: Option<Bord>, facteur: f64 },
}

/// Un geste du cadre, le même pour toutes les courbes prises. Il se lit toujours sur les points du départ.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Etirement {
    poignee: Poignee,
    debut: f64,
    fin: f64,
}

impl Etirement {
    /// `debut` et `fin` : du premier au dernier des points pris, toutes courbes ensemble.
    pub fn nouveau(poignee: Poignee, debut: f64, fin: f64) -> Self {
        Self { poignee, debut, fin }
    }

    /// Jamais de miroir : au-delà du bord d'en face, tout s'y écrase. Des points au même instant se déplacent.
    pub fn temps(&self, t: f64) -> f64 {
        let Poignee::Temps(bord, cible) = self.poignee else { return t };
        let (tire, ancre) = if bord == Bord::Debut { (self.debut, self.fin) } else { (self.fin, self.debut) };
        if (tire - ancre).abs() <= 1e-12 {
            return t + cible - tire;
        }
        ancre + (t - ancre) * ((cible - ancre) / (tire - ancre)).max(0.0)
    }

    pub fn valeur(&self, t: f64, n: f64) -> f64 {
        let Poignee::Valeur { haut, coin, facteur } = self.poignee else { return n };
        let (k, etendue) = (facteur.max(0.0), self.fin - self.debut);
        let loin = match coin {
            Some(_) if etendue < 1e-12 => 0.0,
            Some(Bord::Debut) => ((t - self.debut) / etendue).clamp(0.0, 1.0),
            Some(Bord::Fin) => ((self.fin - t) / etendue).clamp(0.0, 1.0),
            None => 0.0,
        };
        let k = k + (1.0 - k) * loin;
        (if haut { n * k } else { 1.0 - (1.0 - n) * k }).clamp(0.0, 1.0)
    }
}

/// Du premier au dernier des points pris.
pub fn etendue(doc: &Document, pris: &[Pris]) -> Option<(f64, f64)> {
    let temps = pris.iter().flat_map(|p| p.instants(doc));
    temps.fold(None, |e, t| Some(e.map_or((t, t), |(a, b): (f64, f64)| (a.min(t), b.max(t)))))
}

/// Un geste du cadre sur les points pris. Chaque courbe garde sa plage : mêmes proportions, pas mêmes valeurs.
pub fn tirer(a: &mut Atelier, pris: &[Pris], poignee: Poignee) {
    let Some((debut, fin)) = etendue(&a.doc, pris) else { return };
    let geste = Etirement::nouveau(poignee, debut, fin);
    sur_les_pris(a, pris, |o, p| {
        let (origine, (bas, haut)) = (crate::courbes::origine(o), plage(p.param.parametre()));
        let (bas, haut) = (f64::from(bas), f64::from(haut));
        let Some(c) = courbe_mut(o, p.param.parametre()) else { return };
        for i in &p.rangs {
            if let Some(Point { t, v, .. }) = c.points.get_mut(*i) {
                let (la, n) = (*t + origine, (f64::from(*v) - bas) / (haut - bas));
                (*t, *v) = (geste.temps(la) - origine, (bas + geste.valeur(la, n) * (haut - bas)) as f32);
            }
        }
    });
}

#[cfg(test)]
mod tests {
    use super::*;
    use Bord::{Debut, Fin};

    fn valeur(haut: bool, coin: Option<Bord>, facteur: f64) -> Poignee {
        Poignee::Valeur { haut, coin, facteur }
    }

    fn jouer(p: Poignee, points: &[(f64, f64)]) -> Vec<(f64, f64)> {
        let (a, b) = points.iter().fold((f64::MAX, f64::MIN), |(a, b), p| (a.min(p.0), b.max(p.0)));
        let geste = Etirement::nouveau(p, a, b);
        points.iter().map(|(t, n)| (geste.temps(*t), (geste.valeur(*t, *n) * 1e9).round() / 1e9)).collect()
    }

    #[test]
    fn a_corner_fades_towards_the_other_side() {
        let plateau = [(0.0, 1.0), (0.5, 1.0), (1.0, 1.0)];
        assert_eq!(jouer(valeur(true, Some(Debut), 0.5), &plateau), [(0.0, 0.5), (0.5, 0.75), (1.0, 1.0)]);
        assert_eq!(jouer(valeur(true, Some(Fin), 0.5), &plateau), [(0.0, 1.0), (0.5, 0.75), (1.0, 0.5)]);
        let milieu = [(0.0, 0.5), (1.0, 0.5), (2.0, 0.5)];
        assert_eq!(jouer(valeur(false, Some(Debut), 0.5), &milieu), [(0.0, 0.75), (1.0, 0.625), (2.0, 0.5)]);
        // Au même instant, un coin agit partout en plein.
        assert_eq!(jouer(valeur(true, Some(Debut), 0.5), &[(3.0, 1.0), (3.0, 0.5)]), [(3.0, 0.5), (3.0, 0.25)]);
    }

    #[test]
    fn top_and_bottom_scale_from_the_opposite_bound() {
        let monte = [(0.0, 0.0), (1.0, 0.4), (2.0, 1.0)];
        assert_eq!(jouer(valeur(true, None, 0.5), &monte), [(0.0, 0.0), (1.0, 0.2), (2.0, 0.5)]);
        assert_eq!(jouer(valeur(true, None, 3.0), &monte), [(0.0, 0.0), (1.0, 1.0), (2.0, 1.0)]);
        assert_eq!(jouer(valeur(true, None, 1.0), &monte), monte);
        assert_eq!(jouer(valeur(true, None, -3.0), &monte), [(0.0, 0.0), (1.0, 0.0), (2.0, 0.0)]); // jamais de miroir
        assert_eq!(jouer(valeur(false, None, 0.5), &monte), [(0.0, 0.5), (1.0, 0.7), (2.0, 1.0)]);
    }

    #[test]
    fn the_sides_stretch_time() {
        let p = [(1.0, 0.2), (2.0, 0.5), (3.0, 0.9)];
        assert_eq!(jouer(Poignee::Temps(Fin, 5.0), &p), [(1.0, 0.2), (3.0, 0.5), (5.0, 0.9)]);
        assert_eq!(jouer(Poignee::Temps(Debut, -1.0), &p), [(-1.0, 0.2), (1.0, 0.5), (3.0, 0.9)]);
        assert_eq!(jouer(Poignee::Temps(Fin, -10.0), &p), [(1.0, 0.2), (1.0, 0.5), (1.0, 0.9)]);
        assert_eq!(jouer(Poignee::Temps(Debut, -1.5), &[(2.0, 0.3), (2.0, 0.8)]), [(-1.5, 0.3), (-1.5, 0.8)]);
        assert_eq!(jouer(Poignee::Temps(Fin, 1.5), &[(-0.5, 0.4), (0.5, 0.8)]), [(-0.5, 0.4), (1.5, 0.8)]);
    }
}
