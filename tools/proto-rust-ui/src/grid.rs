//! La grille et la règle : mêmes échelles que `TimeLadder` et `BarLadder`.

const TIME_STEPS: [f64; 17] = [
    0.01, 0.02, 0.05, 0.1, 0.2, 0.5, 1.0, 2.0, 5.0, 10.0, 30.0, 60.0, 120.0, 300.0, 600.0, 1800.0, 3600.0,
];
const BAR_STEPS: [f64; 6] = [1.0, 4.0, 8.0, 16.0, 32.0, 64.0];
const FINE_PX: f64 = 24.0;
const MAJOR_PX: f64 = 48.0;

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Grid {
    /// Le pas le plus fin : c'est lui que l'aimant suit.
    pub fine: f64,
    /// Celui qui porte les chiffres de la règle.
    pub major: f64,
}

pub fn grid(pps: f64, in_bars: bool, tempo: f64, beats_per_bar: u32) -> Grid {
    if !in_bars {
        let step = |px: f64| TIME_STEPS.into_iter().find(|s| s * pps >= px).unwrap_or(3600.0);
        return Grid { fine: step(FINE_PX), major: step(MAJOR_PX) };
    }
    let beat = 60.0 / tempo.max(1.0);
    let bar = beat * f64::from(beats_per_bar.max(1));
    let step = |px: f64| bar * BAR_STEPS.into_iter().find(|m| m * bar * pps >= px).unwrap_or(64.0);
    let fine = [beat / 4.0, beat / 2.0, beat]
        .into_iter()
        .find(|s| s * pps > FINE_PX)
        .unwrap_or_else(|| step(FINE_PX));
    Grid { fine, major: step(MAJOR_PX) }
}

pub fn label(t: f64, in_bars: bool, tempo: f64, beats_per_bar: u32) -> String {
    if in_bars {
        let bar = 60.0 / tempo.max(1.0) * f64::from(beats_per_bar.max(1));
        return format!("{}", (t / bar).round() as i64 + 1);
    }
    let sign = if t < -1e-9 { "-" } else { "" };
    let cs = (t.abs() * 100.0).round() as i64;
    let (m, s, c) = (cs / 6000, cs / 100 % 60, cs % 100);
    if c == 0 { format!("{sign}{m}:{s:02}") } else { format!("{sign}{m}:{s:02}.{c:02}") }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn steps_follow_the_zoom() {
        assert_eq!(grid(100.0, false, 120.0, 4), Grid { fine: 0.5, major: 0.5 });
        assert_eq!(grid(30.0, false, 120.0, 4), Grid { fine: 1.0, major: 2.0 });
        // À 120 BPM, une noire = 0,5 s : 50 px, donc la croche (25 px) est encore lisible.
        assert_eq!(grid(100.0, true, 120.0, 4), Grid { fine: 0.25, major: 2.0 });
        // Dézoomé très loin, le dernier échelon sert de plancher.
        assert_eq!(grid(1e-4, false, 120.0, 4).fine, 3600.0);
    }

    #[test]
    fn labels() {
        assert_eq!(label(65.0, false, 120.0, 4), "1:05");
        assert_eq!(label(0.25, false, 120.0, 4), "0:00.25");
        assert_eq!(label(-2.0, false, 120.0, 4), "-0:02");
        assert_eq!(label(4.0, true, 120.0, 4), "3");
    }
}
