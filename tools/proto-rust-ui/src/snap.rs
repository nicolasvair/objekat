//! L'aimant (I-TIM-26 à 28), d'après `SnapReach.swift` et `ObjectMoveSnap.swift`.
//! Les marqueurs ne sont pas lus par le prototype : restent les bords des blocs, puis la grille.

pub const REACH_PX: f64 = 5.0;

#[derive(Clone, Debug, Default)]
pub struct Snap {
    pub enabled: bool,
    pub edges: Vec<f64>,
    pub grid: f64,
    /// Portée d'un bord, en secondes.
    pub tolerance: f64,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Landing {
    pub time: f64,
    /// Où tracer le repère.
    pub guide: f64,
    /// Posé sur un bord (et non sur la grille ou sur rien).
    pub on_edge: bool,
}

impl Snap {
    pub fn on_grid(&self, t: f64) -> f64 {
        if self.grid > 0.0 { (t / self.grid).round() * self.grid } else { t }
    }

    fn edge(&self, t: f64) -> Option<f64> {
        self.edges
            .iter()
            .copied()
            .filter(|e| (e - t).abs() < self.tolerance)
            .min_by(|a, b| (a - t).abs().total_cmp(&(b - t).abs()))
    }

    /// Un seul instant : le bord qu'on rogne.
    pub fn time(&self, t: f64) -> Landing {
        if !self.enabled {
            return Landing { time: t, guide: t, on_edge: false };
        }
        let e = self.edge(t);
        let time = e.unwrap_or_else(|| self.on_grid(t));
        Landing { time, guide: time, on_edge: e.is_some() }
    }

    /// Un objet qu'on déplace : son début d'abord, puis sa fin, puis la grille sur le début.
    pub fn object(&self, start: f64, duration: f64) -> Landing {
        if !self.enabled {
            return Landing { time: start, guide: start, on_edge: false };
        }
        if let Some(e) = self.edge(start) {
            return Landing { time: e, guide: e, on_edge: true };
        }
        if let Some(e) = self.edge(start + duration) {
            return Landing { time: e - duration, guide: e, on_edge: true };
        }
        let g = self.on_grid(start);
        Landing { time: g, guide: g, on_edge: false }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn snap() -> Snap {
        Snap { enabled: true, edges: vec![10.0, 20.0], grid: 1.0, tolerance: 0.1 }
    }

    #[test]
    fn start_wins_even_if_the_end_is_nearer() {
        // début à 0,08 de 10 ; fin à 0,01 de 20
        let l = snap().object(9.92, 10.09);
        assert_eq!((l.time, l.guide, l.on_edge), (10.0, 10.0, true));
    }

    #[test]
    fn then_the_end_then_the_grid() {
        let l = snap().object(15.5, 4.45);
        assert!((l.time - 15.55).abs() < 1e-9 && l.guide == 20.0);
        let l = snap().object(3.4, 0.7);
        assert_eq!((l.time, l.on_edge), (3.0, false));
    }

    #[test]
    fn off_follows_the_hand() {
        let s = Snap { enabled: false, ..snap() };
        assert_eq!(s.object(9.99, 1.0).time, 9.99);
        assert_eq!(s.time(9.99).time, 9.99);
    }

    #[test]
    fn nearest_edge_within_reach() {
        let s = Snap { edges: vec![9.95, 10.02], ..snap() };
        assert_eq!(s.time(10.0).time, 10.02);
    }
}
