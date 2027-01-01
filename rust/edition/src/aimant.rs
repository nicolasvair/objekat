//! La grille, telle qu'elle se dessine et telle qu'elle attire (M-TMP-05, I-TMP-09, I-TMP-10). Traduit de `SnapGrid.swift`.

use objekat_modele::document::Grille;
use objekat_modele::tempo::Cadre;

/// L'écart minimal entre deux lignes, entre deux lignes marquées, et entre deux mesures encore lisibles, en points.
const LIGNE: f64 = 24.0;
const MARQUEE: f64 = 48.0;
const FANTOME: f64 = 10.0;

const MESURES: [i64; 6] = [1, 4, 8, 16, 32, 64];
const SECONDES: [f64; 17] =
    [0.01, 0.02, 0.05, 0.1, 0.2, 0.5, 1.0, 2.0, 5.0, 10.0, 30.0, 60.0, 120.0, 300.0, 600.0, 1800.0, 3600.0];

/// Le premier échelon assez large à l'écran ; au-delà du dernier, le dernier.
fn echelon<T: Copy>(echelle: &[T], assez: impl Fn(T) -> bool) -> T {
    *echelle.iter().find(|e| assez(**e)).unwrap_or(&echelle[echelle.len() - 1])
}

#[derive(Clone, Debug)]
pub enum Aimant {
    /// Des pas égaux, en secondes.
    Secondes { fin: f64, marque: f64 },
    /// Les mesures d'une carte ; chacune choisit ses divisions d'après sa propre largeur.
    Mesures { cadre: Cadre, zoom: f64 },
}

/// Ce qu'une mesure montre.
struct Mesure {
    debut: f64,
    fin: f64,
    /// Une ligne toutes les `tous` mesures, marquée toutes les `marque`.
    tous: i64,
    marque: i64,
    fantomes: bool,
    /// En noires depuis son début, le plus fin à la fin.
    pas: Vec<f64>,
}

impl Aimant {
    /// `zoom` en points par seconde.
    pub fn nouveau(grille: Grille, cadre: Cadre, zoom: f64) -> Self {
        match grille {
            Grille::Temps => Self::Secondes {
                fin: echelon(&SECONDES, |s| s * zoom >= LIGNE),
                marque: echelon(&SECONDES, |s| s * zoom >= MARQUEE),
            },
            Grille::Bpm => Self::Mesures { cadre, zoom },
        }
    }

    /// Les lignes de part et d'autre de `t` : la première à lui ou avant, la seconde après.
    pub fn case(&self, t: f64) -> (f64, f64) {
        match self {
            Self::Secondes { fin, .. } => {
                let k = (t / fin + 1e-9).floor();
                (k * fin, (k + 1.0) * fin)
            }
            Self::Mesures { cadre, zoom } => {
                let q = cadre.noire(t) + 1e-9;
                let n = cadre.map.numero(q);
                let m = mesure(n, cadre, *zoom);
                // La mesure montrée la plus proche, celle-ci comprise : chacune décide pour elle.
                let montree = |mut k: i64, sens: i64| loop {
                    let m = mesure(k, cadre, *zoom);
                    if m.fantomes || k.rem_euclid(m.tous) == 0 {
                        return cadre.seconde(m.debut);
                    }
                    k += sens;
                };
                let Some(pas) = m.pas.last() else { return (montree(n, -1), montree(n + 1, 1)) };
                let bas = m.debut + ((q - m.debut) / pas).floor() * pas;
                let haut = if bas + pas < m.fin - 1e-6 { cadre.seconde(bas + pas) } else { montree(n + 1, 1) };
                (cadre.seconde(bas), haut)
            }
        }
    }

    pub fn plus_proche(&self, t: f64) -> f64 {
        let (bas, haut) = self.case(t);
        if t - bas < haut - t { bas } else { haut }
    }

    /// Les pas montrés autour de `t`, en secondes, le plus large d'abord.
    pub fn pas(&self, t: f64) -> Vec<f64> {
        match self {
            Self::Secondes { fin, marque } if marque > fin => vec![*marque, *fin],
            Self::Secondes { fin, .. } => vec![*fin],
            Self::Mesures { cadre, zoom } => {
                let m = mesure(cadre.map.numero(cadre.noire(t)), cadre, *zoom);
                let noire = 60.0 / cadre.map.bpm_a(t - cadre.origin);
                let longueur = cadre.map.mesure_a(m.debut).longueur() * noire;
                let marque = (m.marque > m.tous).then_some(m.marque as f64 * longueur);
                let fantome = m.fantomes.then_some(longueur);
                let pas = m.pas.iter().map(|p| p * noire);
                marque.into_iter().chain([m.tous as f64 * longueur]).chain(fantome).chain(pas).collect()
            }
        }
    }
}

fn mesure(n: i64, cadre: &Cadre, zoom: f64) -> Mesure {
    let (debut, fin) = cadre.map.mesure(n);
    let signature = cadre.map.mesure_a(debut);
    let temps = signature.temps();
    // Une mesure écourtée est aussi dense qu'une entière.
    let large = (cadre.map.seconde(fin) - cadre.map.seconde(debut)) * zoom * temps / (fin - debut);
    let entiere = large * signature.numerator as f64;
    let tous = echelon(&MESURES, |m| m as f64 * entiere >= LIGNE);
    let marque = echelon(&MESURES, |m| m as f64 * entiere >= MARQUEE);
    let mut pas = vec![];
    if tous == 1 {
        if large <= LIGNE && signature.numerator >= 4 && entiere / 2.0 > LIGNE {
            pas.push(signature.longueur() / 2.0);
        }
        pas.extend([1.0, 2.0, 4.0].into_iter().filter(|d| large / d > LIGNE).map(|d| temps / d));
    }
    Mesure { debut, fin, tous, marque, fantomes: tous > 1 && entiere >= FANTOME, pas }
}

#[cfg(test)]
mod tests {
    use super::*;
    use objekat_modele::tempo::{Carte, Mesure as Signature, Point};

    fn pres(a: f64, b: f64) -> bool {
        (a - b).abs() < 1e-4
    }

    // tools/test_snap_grid.swift
    #[test]
    fn one_tempo_is_an_even_grid() {
        for (bpm, num, den) in [(120.0, 4, 4), (97.0, 3, 4), (140.0, 6, 8), (60.0, 7, 8), (200.0, 5, 4)] {
            let cadre = Cadre::new(Carte::simple(bpm, num, den), 0.0);
            for zoom in [0.5, 2.0, 5.0, 11.0, 20.0, 40.0, 55.0, 90.0, 160.0, 300.0, 900.0] {
                let temps = 60.0 / bpm * 4.0 / den as f64;
                let longueur = temps * num as f64;
                let (t_px, m_px) = (temps * zoom, longueur * zoom);
                let tous = [1.0, 4.0, 8.0, 16.0, 32.0, 64.0].into_iter().find(|m| m * m_px >= 24.0).unwrap_or(64.0);
                let mut pas = longueur * tous;
                for (oui, valeur) in [
                    (tous > 1.0 && m_px >= 10.0, longueur),
                    (t_px <= 24.0 && num >= 4 && m_px / 2.0 > 24.0, longueur / 2.0),
                    (t_px > 24.0, temps),
                    (t_px / 2.0 > 24.0, temps / 2.0),
                    (t_px / 4.0 > 24.0, temps / 4.0),
                ] {
                    if oui {
                        pas = valeur;
                    }
                }
                let aimant = Aimant::nouveau(Grille::Bpm, cadre.clone(), zoom);
                for k in 0..400 {
                    let t = f64::from(k) * 0.3137159 + 0.0111;
                    let dedans = pas < longueur;
                    let base = if dedans { (t / longueur).floor() * longueur } else { 0.0 };
                    let mut voulu = base + ((t - base) / pas).round() * pas;
                    if dedans {
                        voulu = voulu.min(base + longueur);
                        if base + longueur - t < (voulu - t).abs() {
                            voulu = base + longueur;
                        }
                    }
                    assert!(pres(aimant.plus_proche(t), voulu), "{bpm} {num}/{den} zoom {zoom} à {t}");
                }
            }
        }
        let s = Aimant::nouveau(Grille::Temps, Cadre::new(Carte::simple(120.0, 4, 4), 0.0), 100.0);
        assert!(pres(s.plus_proche(1.3), 1.5) && pres(s.plus_proche(-0.2), 0.0));
    }

    #[test]
    fn the_bars_stand_on_the_map() {
        let points = vec![Point::new(0.0, 120.0), Point::new(8.0, 120.0), Point::new(8.0, 60.0)];
        let mesures = vec![Signature::new(0.0, 4, 4), Signature::new(10.0, 3, 4)];
        let saut = |mesures, zoom| Aimant::nouveau(Grille::Bpm, Cadre::new(Carte::new(points.clone(), mesures), 0.0), zoom);
        let g = saut(vec![], 60.0);
        assert!(pres(g.case(1.1).0, 1.0) && pres(g.case(1.1).1, 1.5) && pres(g.case(5.1).1, 5.5));
        // scenario_group_tempo.py, G : une mesure écourtée par un 3/4.
        let g = saut(mesures, 10.0);
        assert_eq!([g.case(3.4), g.case(5.0), g.case(6.5)], [(2.0, 4.0), (4.0, 6.0), (6.0, 9.0)]);
    }
}
