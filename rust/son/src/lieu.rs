//! Où un plugin se trouve dans le temps : la carte qu'il suit, et ce qu'il en lit à chaque bloc (S-TMP-03 à 05).

use crate::hote::Moment;
use moteur::api::OPFold;
use objekat_modele::tempo::Cadre;
use std::sync::Arc;

/// `tours` : sous un groupe qui a sa carte, les groupes bornés qui contiennent le plugin, du plus grand au plus petit. La position y repart à
/// chaque tour. Aucun : elle suit le projet, boucles ou non.
#[derive(Clone)]
pub struct Lieu {
    pub cadre: Arc<Cadre>,
    pub tours: Arc<[OPFold]>,
}

impl PartialEq for Lieu {
    fn eq(&self, b: &Self) -> bool {
        let bords = |f: &OPFold| (f.start, f.end, f.loop_in, f.loop_out);
        self.cadre == b.cadre && self.tours.iter().map(bords).eq(b.tours.iter().map(bords))
    }
}

/// Le temps du contenu d'un groupe, à l'instant `t` du dehors. Le même compte que le moteur (`map.rs`).
fn dedans(f: &OPFold, t: f64) -> f64 {
    let tour = f.loop_out - f.loop_in;
    if tour <= 0.0 {
        return t;
    }
    let depuis = t - f.start.min(f.loop_in);
    let k = if t < f.start { 0.0 } else { (depuis / tour + 1e-9).floor() };
    f.loop_in + depuis - k * tour
}

impl Lieu {
    /// Ce que lit un plugin dont la tête est à l'échantillon `t` du projet. Rien n'y est réservé : c'est sur un fil audio.
    pub(crate) fn moment(&self, t: i64, frequence: f64, joue: bool) -> Moment {
        let dehors = t as f64 / frequence;
        let secondes = self.tours.iter().fold(dehors, |t, f| dedans(f, t)) - self.cadre.origin;
        let carte = &self.cadre.map;
        let noire = carte.noire(secondes);
        let m = carte.mesure_a(noire);
        Moment {
            tempo: carte.bpm(noire),
            secondes,
            noire,
            mesure: m.at + ((noire - m.at) / m.longueur()).floor() * m.longueur(),
            image: if secondes == dehors { t } else { (secondes * frequence).round() as i64 },
            temps: m.numerator as i32,
            unite: m.denominator as i32,
            joue: i32::from(joue),
            _rien: 0,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use objekat_modele::tempo::{Carte, Mesure, Point};

    fn lieu(carte: Carte, origine: f64, tours: &[(f64, f64, f64, f64)]) -> Lieu {
        let un = |&(start, end, loop_in, loop_out): &_| OPFold { start, end, loop_in, loop_out };
        Lieu { cadre: Arc::new(Cadre::new(carte, origine)), tours: tours.iter().map(un).collect() }
    }

    #[test]
    fn a_plain_project_counts_from_its_start() {
        let m = lieu(Carte::simple(90.0, 3, 4), 0.0, &[]).moment(240_000, 48_000.0, true);
        assert_eq!((m.tempo, m.secondes, m.noire, m.mesure, m.image, m.temps, m.joue), (90.0, 5.0, 7.5, 6.0, 240_000, 3, 1));
    }

    #[test]
    fn a_ramp_gives_the_tempo_of_the_block_and_an_exact_place() {
        let carte = Carte::new(vec![Point::new(0.0, 60.0), Point::new(8.0, 120.0)], vec![Mesure::new(0.0, 4, 4)]);
        let (la, t) = (lieu(carte.clone(), 0.0, &[]), 3.0);
        let m = la.moment(144_000, 48_000.0, true);
        assert!(m.tempo > 60.0 && m.tempo < 120.0 && (carte.seconde(m.noire) - t).abs() < 1e-9, "{m:?}");
    }

    #[test]
    fn a_group_with_its_own_tempo_starts_again_at_each_turn() {
        // De 10 à 20 s, en boucle sur [10, 12], dans un groupe du projet lui-même en boucle sur [8, 24].
        let la = lieu(Carte::simple(120.0, 4, 4), 10.0, &[(8.0, 100.0, 8.0, 24.0), (10.0, 20.0, 10.0, 12.0)]);
        for (t, voulu) in [(10.0, 0.0), (11.5, 1.5), (12.0, 0.0), (15.0, 1.0), (26.0, 0.0), (29.5, 1.5)] {
            let m = la.moment((t * 48_000.0) as i64, 48_000.0, true);
            assert!((m.secondes - voulu).abs() < 1e-9 && m.image == (voulu * 48_000.0) as i64, "{t}: {m:?}");
        }
    }
}
