//! La grille et la règle : mêmes échelles que `TimeLadder` et `BarLadder`.

const TIME_STEPS: [f64; 17] = [
    0.01, 0.02, 0.05, 0.1, 0.2, 0.5, 1.0, 2.0, 5.0, 10.0, 30.0, 60.0, 120.0, 300.0, 600.0, 1800.0, 3600.0,
];
const BAR_STEPS: [f64; 6] = [1.0, 4.0, 8.0, 16.0, 32.0, 64.0];
const FINE_PX: f64 = 24.0;
const MAJOR_PX: f64 = 48.0;

const GHOST_PX: f64 = 10.0;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Kind {
    Time,
    Bars,
    Ghost,
    HalfBar,
    Beat,
    HalfBeat,
    QuarterBeat,
}

/// Un niveau de la grille (`EditViewModel.gridLevels`). Le dernier est le plus fin : c'est lui que l'aimant suit.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Level {
    pub step: f64,
    pub opacity: f64,
    pub kind: Kind,
}

pub fn time_step(pps: f64, px: f64) -> f64 {
    TIME_STEPS.into_iter().find(|s| s * pps >= px).unwrap_or(3600.0)
}

pub fn bar_step(bar_px: f64, px: f64) -> f64 {
    BAR_STEPS.into_iter().find(|m| m * bar_px >= px).unwrap_or(64.0)
}

pub fn levels(pps: f64, in_bars: bool, tempo: f64, beats_per_bar: u32) -> Vec<Level> {
    let level = |step, opacity, kind| Level { step, opacity, kind };
    if !in_bars {
        let (fine, major) = (time_step(pps, FINE_PX), time_step(pps, MAJOR_PX));
        if fine == major {
            return vec![level(fine, 0.16, Kind::Time)];
        }
        return vec![level(major, 0.12, Kind::Time), level(fine, 0.08, Kind::Time)];
    }
    let beat = 60.0 / tempo.max(1.0);
    let bar = beat * f64::from(beats_per_bar.max(1));
    let (beat_px, bar_px) = (beat * pps, bar * pps);
    let (anchor, major) = (bar_step(bar_px, FINE_PX), bar_step(bar_px, MAJOR_PX));
    let mut out = vec![];
    if major > anchor {
        out.push(level(bar * major, 0.16, Kind::Bars));
    }
    out.push(level(bar * anchor, if major > anchor { 0.10 } else { 0.16 }, Kind::Bars));
    if anchor > 1.0 && bar_px >= GHOST_PX {
        out.push(level(bar, 0.05, Kind::Ghost));
    }
    let beats = beat_px > FINE_PX;
    if !beats && beats_per_bar >= 4 && bar_px / 2.0 > FINE_PX {
        out.push(level(bar / 2.0, 0.08, Kind::HalfBar));
    }
    for (step, opacity, kind) in
        [(beat, 0.16, Kind::Beat), (beat / 2.0, 0.08, Kind::HalfBeat), (beat / 4.0, 0.04, Kind::QuarterBeat)]
    {
        if step * pps > FINE_PX {
            out.push(level(step, opacity, kind));
        }
    }
    out
}

/// Les chiffres de la règle (`TimeRulerView`).
pub fn label(t: f64) -> String {
    if t >= 60.0 {
        format!("{}:{:02}", (t / 60.0) as i64, t as i64 % 60)
    } else if t >= 1.0 {
        if t.fract() < 0.001 { format!("{t:.0}s") } else { format!("{t:.1}s") }
    } else {
        format!("{:.0}ms", t * 1000.0)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn steps(pps: f64, bars: bool) -> Vec<f64> {
        levels(pps, bars, 120.0, 4).iter().map(|l| l.step).collect()
    }

    #[test]
    fn steps_follow_the_zoom() {
        assert_eq!(steps(100.0, false), [0.5]);
        assert_eq!(steps(30.0, false), [2.0, 1.0]);
        // À 120 BPM, une noire = 0,5 s : 50 px, donc la croche (25 px) est encore lisible.
        assert_eq!(steps(100.0, true), [2.0, 0.5, 0.25]);
        // La mesure sous 24 px : repères toutes les 4 mesures, mesures en fantôme.
        assert_eq!(steps(10.0, true), [8.0, 2.0]);
        // Dézoomé très loin, le dernier échelon sert de plancher.
        assert_eq!(steps(1e-4, false), [3600.0]);
    }

    #[test]
    fn labels() {
        assert_eq!([0.0, 0.25, 1.5, 12.0, 65.0].map(label), ["0ms", "250ms", "1.5s", "12s", "1:05"]);
    }
}
