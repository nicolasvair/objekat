//! Ce qu'un clip lit de son fichier : la seule arithmétique du décalage, de la vitesse, de l'inversion et de la boucle.
//! Traduit de `ClipReading.swift`. Dans une boucle, le motif reste à sa place : un bord qui bouge ne fait qu'ouvrir la fenêtre (M-GRP-09).

use crate::vitesse::Vitesse;

#[derive(Clone, Debug, PartialEq)]
pub struct Lecture {
    /// Secondes de la source ; le début de la plage lue, à l'envers comme à l'endroit.
    pub decalage: f64,
    pub duree: f64,
    /// La durée du fichier ; 0 quand elle n'est pas connue.
    pub fichier: f64,
    pub vitesse: Vitesse,
    pub inverse: bool,
    /// Les bornes de la boucle, en secondes depuis le bord gauche.
    pub boucle: Option<(f64, f64)>,
}

/// Un tour de boucle, en secondes de source depuis l'entrée du clip.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Tour {
    pub debut: f64,
    pub longueur: f64,
}

impl Tour {
    /// D'où se comptent les tours : le bord gauche joue le début du motif quand celui-ci est plus loin.
    fn origine(&self) -> f64 {
        self.debut.min(0.0)
    }
}

/// `x` modulo `p` ; à un milliardième d'un tour entier, 0 : aller et revenir rend exactement le départ.
pub fn phase(x: f64, p: f64) -> f64 {
    if p <= 0.0 || (x - (x / p).round() * p).abs() < 1e-9 {
        return 0.0;
    }
    let r = x - (x / p).floor() * p;
    if r >= p { 0.0 } else { r.max(0.0) }
}

impl Lecture {
    /// Où la lecture entre dans le fichier.
    pub fn entree(&self) -> f64 {
        if self.inverse { self.decalage + self.vitesse.source(self.duree) } else { self.decalage }
    }

    /// Le décalage d'un clip qui entre en `entree`.
    fn entrer(&mut self, entree: f64) {
        self.decalage = if self.inverse { entree - self.vitesse.source(self.duree) } else { entree };
    }

    fn place(&self, consomme: f64) -> f64 {
        if self.inverse { self.entree() - consomme } else { self.entree() + consomme }
    }

    /// Le morceau du fichier que la boucle répète.
    pub fn motif(&self) -> Option<(f64, f64)> {
        let (a, b) = self.boucle?;
        let (u, v) = (self.place(self.vitesse.source(a)), self.place(self.vitesse.source(b)));
        let fin = if self.fichier > 0.0 { self.fichier.min(u.max(v)) } else { u.max(v) };
        Some((if self.fichier == f64::INFINITY { u.min(v) } else { u.min(v).max(0.0) }, fin))
    }

    pub fn tour(&self) -> Option<Tour> {
        let (a, b) = self.motif().filter(|(a, b)| b - a > 1e-6)?;
        Some(Tour { debut: if self.inverse { self.entree() - b } else { a - self.entree() }, longueur: b - a })
    }

    /// L'endroit du fichier entendu à `t` secondes du bord gauche.
    pub fn source(&self, t: f64) -> f64 {
        let x = self.vitesse.source(t);
        self.place(self.tour().map_or(x, |tour| tour.debut + phase(x - tour.origine(), tour.longueur)))
    }

    /// Les décalages que le contenu peut prendre sous sa fenêtre : ce qui est joué reste dans le fichier, le motif seul sous une boucle.
    pub fn course(&self) -> (f64, f64) {
        let Some((a, b)) = self.motif().filter(|(a, b)| b - a > 1e-6) else {
            return (0.0, (self.fichier - self.vitesse.source(self.duree)).max(0.0));
        };
        let (a, b) = if self.inverse { (a, b.max(self.entree())) } else { (a.min(self.decalage), b) };
        (self.decalage + (-a).min(0.0), self.decalage + (self.fichier - b).max(0.0))
    }

    /// Joué dans l'autre sens, chaque tour de boucle à sa place. Rien sans boucle.
    pub fn inverser_sur_place(&self) -> Option<Self> {
        let ((a, b), tour) = (self.motif()?, self.tour()?);
        let mut r = Self { inverse: !self.inverse, ..self.clone() };
        r.entrer(a + b - self.entree());
        // Les bornes disent ce qui s'entend : au-delà du fichier, elles feraient entrer une autre matière de l'autre côté.
        let vraies = (self.vitesse.instant(tour.debut), self.vitesse.instant(tour.debut + tour.longueur));
        r.boucle = self.boucle.map(|(a, b)| {
            let garder = |dite: f64, vraie: f64| if (vraie - dite).abs() > 1e-9 { vraie } else { dite };
            (garder(a, vraies.0), garder(b, vraies.1))
        });
        Some(r)
    }

    /// Le même son par une autre fenêtre : bord gauche `delta` plus loin, `duree` de long, sa courbe de vitesse vue de là.
    pub fn fenetre(&self, delta: f64, duree: f64, vitesse: Vitesse) -> Self {
        let autre = vitesse != self.vitesse;
        let mut r = Self { duree, vitesse, ..self.clone() };
        let parcouru = self.vitesse.source(delta);
        let Some(tour) = self.tour() else {
            let immobile = if self.inverse { (delta + duree - self.duree).abs() < 1e-12 && !autre } else { delta == 0.0 };
            if !immobile {
                r.entrer(self.place(parcouru));
                r.decalage = r.decalage.max(0.0);
            }
            return r;
        };
        if delta.abs() <= 1e-12 {
            if self.inverse {
                r.entrer(self.entree());
            }
            if let (true, Some((a, b))) = (autre, self.boucle) {
                r.boucle = Some((r.vitesse.instant(self.vitesse.source(a)), r.vitesse.instant(self.vitesse.source(b))));
            }
            return r;
        }
        let phase = phase(parcouru - tour.origine(), tour.longueur);
        r.entrer(self.place(tour.debut + phase));
        let debut = if phase == 0.0 { 0.0 } else { r.vitesse.instant(-phase) };
        r.boucle = Some((debut, r.vitesse.instant(tour.longueur - phase)));
        r
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::vitesse::tests::pt;

    /// Un tirage reproductible (SplitMix64).
    struct Hasard(u64);
    impl Hasard {
        fn suivant(&mut self) -> u64 {
            self.0 = self.0.wrapping_add(0x9E37_79B9_7F4A_7C15);
            let mut z = self.0;
            z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
            z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
            z ^ (z >> 31)
        }
        fn entre(&mut self, a: f64, b: f64) -> f64 {
            a + (b - a) * (self.suivant() >> 11) as f64 / (1u64 << 53) as f64
        }
    }

    fn clip(h: &mut Hasard, boucle: bool, inverse: bool, courbe: bool) -> Lecture {
        let vitesse = if courbe {
            let n = 1 + h.suivant() % 4;
            let points: Vec<_> = (0..n)
                .map(|i| {
                    let c = if i % 2 == 0 { 0.0 } else { h.entre(-0.9, 0.9) };
                    pt(h.entre(-2.0, 8.0), h.entre(-9.0, 9.0) as f32, c as f32)
                })
                .collect();
            Vitesse::courbe(&points, 1.0)
        } else {
            Vitesse::fixe(h.entre(0.4, 2.5))
        };
        let a = h.entre(-1.5, 1.0);
        let b = a + h.entre(0.1, 1.0);
        let duree = if boucle { h.entre(1.0, 12.0) } else { vitesse.instant(h.entre(0.3, 2.9)) };
        let boucle = boucle.then(|| (vitesse.instant(a), vitesse.instant(b)));
        let mut c = Lecture { decalage: 0.0, duree, fichier: 8.0, vitesse, inverse, boucle };
        c.entrer(h.entre(3.0, 5.0));
        c
    }

    // tools/test_clip_reading.swift : le même son par une autre fenêtre, puis retour à la première.
    #[test]
    fn another_window_on_the_same_sound() {
        let mut h = Hasard(20261227);
        for n in 0..4000 {
            let c = clip(&mut h, n & 1 != 0, n & 2 != 0, n & 4 != 0);
            let l = c.boucle.is_some();
            let delta = if l { h.entre(-3.0, (c.duree * 0.9).min(3.0)) } else { h.entre(0.0, c.duree * 0.6) };
            let d = if l { h.entre(0.2, 12.0) } else { h.entre(0.05, c.duree - delta) };
            let w = c.fenetre(delta, d, c.vitesse.depuis(delta));
            let tour = c.tour().map(|t| t.longueur);
            let ecart = |a: f64, b: f64| tour.map_or((a - b).abs(), |t| (a - b).abs().min(((a - b).abs() - t).abs()));
            let (lo, hi) = (delta.max(0.0), c.duree.min(delta + d).max(delta.max(0.0)));
            for _ in 0..30 {
                let t = h.entre(lo, hi);
                assert!(ecart(c.source(t), w.source(t - delta)) < 1e-7, "#{n} à {t}, delta {delta}");
            }
            let retour = w.fenetre(-delta, c.duree, c.vitesse.clone());
            for _ in 0..5 {
                let t = h.entre(0.0, c.duree);
                assert!(ecart(retour.source(t), c.source(t)) < 1e-6, "#{n}");
            }
        }
    }

    // tools/test_loop_retrim.swift, T1 à T4 et T6.
    #[test]
    fn the_pattern_is_anchored() {
        let base = |v: f64, b: f64| Lecture {
            decalage: 0.0,
            duree: 4.0,
            fichier: 0.0,
            vitesse: Vitesse::fixe(v),
            inverse: false,
            boucle: Some((0.0, b)),
        };
        let vers = |c: &Lecture, d: f64| c.fenetre(d, c.duree - d, c.vitesse.clone());
        let dit = |c: &Lecture| [c.decalage, c.boucle.unwrap().0, c.boucle.unwrap().1];
        let pres = |a: [f64; 3], b: [f64; 3]| a.iter().zip(b).all(|(a, b)| (a - b).abs() < 1e-9);
        let c = base(1.0, 1.0);
        assert!(pres(dit(&vers(&c, 0.25)), [0.25, -0.25, 0.75]));
        assert!(pres(dit(&vers(&c, 1.5)), [0.5, -0.5, 0.5]));
        assert!(pres(dit(&vers(&c, -1.0)), [0.0, 0.0, 1.0]));
        assert!(pres(dit(&vers(&c, -0.25)), [0.75, -0.75, 0.25]));
        assert!(pres(dit(&vers(&base(2.0, 0.5), 0.2)), [0.4, -0.2, 0.3]));
        for d in [0.25, 1.5, 0.1, 0.3333333333, 2.7] {
            assert!(pres(dit(&vers(&vers(&c, d), -d)), [0.0, 0.0, 1.0]), "{d}");
        }
    }
}
