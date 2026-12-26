//! Les traitements « maison » : enveloppe (fenêtre et fondus), gain/pan lissé, compresseur.
//! Chaque formule suit celle du moteur actuel, arrondis compris : c'est lui la référence.

use crate::map::Run;

/// `tracktion::toSamples` : au plus proche, symétrique autour de zéro.
#[inline]
pub fn to_samples(t: f64, sr: f64) -> i64 {
    (t * sr + if t >= 0.0 { 0.5 } else { -0.5 }) as i64
}

#[derive(Clone, Copy)]
pub struct Envelope {
    pub start: f64,
    pub end: f64,
    pub s_in: i64,
    pub s_out: i64,
    fade_in: f64,
    fade_out: f64,
    curve_in: i32,
    curve_out: i32,
    exp_in: f32,
    exp_out: f32,
}

fn curve_gain(curve: i32, p: f32, a: f32) -> f32 {
    let s = |e: f32| if a < 0.5 { 0.5 * (2.0 * a).powf(e) } else { 1.0 - 0.5 * (2.0 - 2.0 * a).powf(e) };
    match curve {
        1 => a.powf(1.0 / p),
        2 => a.powf(p),
        3 => s(p),
        4 => s(1.0 / p),
        _ => a,
    }
}

impl Envelope {
    #[allow(clippy::too_many_arguments)]
    pub fn new(start: f64, end: f64, sr: f64, fi: f64, fo: f64, ci: i32, co: i32, bi: f32, bo: f32) -> Self {
        let exp = |b: f32| 8f32.powf(b.clamp(0.0, 1.0));
        Envelope {
            start, end, s_in: to_samples(start, sr), s_out: to_samples(end, sr),
            fade_in: fi, fade_out: fo, curve_in: ci, curve_out: co, exp_in: exp(bi), exp_out: exp(bo),
        }
    }

    /// La part d'un morceau qui tombe dans la fenêtre.
    pub fn inside(&self, u: &Run) -> (usize, usize) {
        let n = u.len as i64;
        if !u.playing { return if u.t >= self.s_in && u.t < self.s_out { (0, u.len) } else { (0, 0) }; }
        let a = (self.s_in - u.t).clamp(0, n);
        (a as usize, (self.s_out - u.t).clamp(a, n) as usize)
    }

    /// Un bloc que la timeline coupe en morceaux. À l'arrêt, la fenêtre ouvre ou ferme, sans fondu.
    pub fn apply_runs(&self, runs: &[Run], sr: f64, l: &mut [f32], r: &mut [f32]) {
        for u in runs {
            let (l, r) = (&mut l[u.off..u.off + u.len], &mut r[u.off..u.off + u.len]);
            if u.playing { self.apply(u.t, sr, l, r); } else if self.inside(u).1 == 0 { l.fill(0.0); r.fill(0.0); }
        }
    }

    /// Applique fenêtre et fondus à un bloc dont le premier échantillon est à `pos` (temps local).
    pub fn apply(&self, pos: i64, sr: f64, l: &mut [f32], r: &mut [f32]) {
        let n = l.len() as i64;
        let a = (self.s_in - pos).clamp(0, n) as usize;
        let b = (self.s_out - pos).clamp(a as i64, n) as usize;
        for c in [&mut *l, &mut *r] {
            c[..a].fill(0.0);
            c[b..].fill(0.0);
        }
        // Marge d'un échantillon : le test exact est fait plus bas, en temps continu.
        let fi_end = if self.fade_in > 0.0 { to_samples(self.start + self.fade_in, sr) + 2 } else { i64::MIN };
        let fo_start = if self.fade_out > 0.0 { to_samples(self.end - self.fade_out, sr) - 2 } else { i64::MAX };
        for i in a..b {
            let k = pos + i as i64;
            if k > fi_end && k < fo_start {
                continue;
            }
            let t = (k as f64 / sr).clamp(self.start, self.end);
            let mut g = 1f32;
            if self.fade_in > 0.0 && t < self.start + self.fade_in {
                g *= curve_gain(self.curve_in, self.exp_in, ((t - self.start) / self.fade_in) as f32);
            }
            if self.fade_out > 0.0 && t > self.end - self.fade_out {
                g *= curve_gain(self.curve_out, self.exp_out, ((self.end - t) / self.fade_out) as f32);
            }
            let g = g.clamp(0.0, 1.0);
            l[i] *= g;
            r[i] *= g;
        }
    }
}

/// Équivalent de `juce::SmoothedValue` linéaire.
#[derive(Clone, Copy)]
pub struct Ramp {
    cur: f32,
    target: f32,
    step: f32,
    left: i32,
}

impl Ramp {
    pub fn new(v: f32) -> Self {
        Ramp { cur: v, target: v, step: 0.0, left: 0 }
    }
    pub fn set(&mut self, v: f32, steps: i32) {
        if v != self.target {
            self.target = v;
            self.left = steps;
            self.step = (v - self.cur) / steps as f32;
        }
    }
    pub fn apply(&mut self, b: &mut [f32]) {
        let mut i = 0;
        while self.left > 0 && i < b.len() {
            self.left -= 1;
            self.cur = if self.left == 0 { self.target } else { self.cur + self.step };
            b[i] *= self.cur;
            i += 1;
        }
        if self.target != 1.0 {
            for x in &mut b[i..] {
                *x *= self.target;
            }
        }
    }
    pub fn land(&mut self) { *self = Ramp::new(self.target); }
    /// Avance sans rien traiter.
    pub fn skip(&mut self, n: i32) {
        if self.left <= n { self.land() } else { self.left -= n; self.cur += self.step * n as f32; }
    }
    pub fn still(&self, b: &mut [f32]) { for x in b { *x *= self.cur; } }
    pub fn target(&self) -> f32 { self.target }
    pub fn silent(&self) -> bool {
        self.left == 0 && self.target == 0.0
    }
}

/// Au-delà de 200 dB le gain déborderait en infini, qui empoisonne tout ce qui suit.
pub fn db_gain(db: f32) -> f32 {
    if db > -96.0 { 10f32.powf(db.min(200.0) * 0.05) } else { 0.0 }
}

/// Un son qui n'est plus un nombre se tait, au lieu de passer pour toujours dans l'état de ce qui le reçoit.
pub fn tame(b: &mut [f32]) {
    if b.iter().fold(0u32, |m, x| m.max(x.to_bits() & 0x7fff_ffff)) >= 0x7f80_0000 { b.fill(0.0); }
}

/// Loi de pan linéaire, celle d'Objekat aujourd'hui.
pub fn pan_gains(db: f32, pan: f32) -> (f32, f32) {
    let g = db_gain(db);
    (g * (1.0 - pan), g * (1.0 + pan))
}

/// Le compresseur de Tracktion, au calcul près.
pub struct Compressor {
    thresh: f32,
    ratio: f32,
    attack: f64,
    release: f64,
    level: f64,
    last: f32,
    out: f32,
    input: f32,
    p: [f32; 6],
    sr: f64,
}

impl Compressor {
    pub fn new(p: [f32; 6], sr: f64) -> Self {
        let mut c = Compressor { thresh: 0.0, ratio: 0.0, attack: 0.0, release: 0.0, level: 0.0, last: 0.0, out: 1.0, input: 1.0, p: [f32::NAN; 6], sr };
        c.set(p);
        c
    }
    /// Seuil, ratio, attaque ms, relâche ms, sortie dB.
    pub fn set(&mut self, p: [f32; 6]) {
        if p == self.p { return; }
        let f = |ms: f32| 10f64.powf(0.01f64.log10() / (ms as f64 * self.sr / 1000.0));
        (self.thresh, self.ratio, self.attack, self.release) = (p[0], p[1], f(p[2]), f(p[3]));
        self.out = 10f32.powf(p[4] * 0.05);
        self.input = 10f32.powf(p[5] * 0.05);
        self.p = p;
    }
    pub fn resume(&mut self, o: &Self) { self.level = o.level; self.last = o.last; }
    /// Avec une clé, c'est elle qu'on mesure : ses deux côtés additionnés, après le gain d'entrée p[5].
    pub fn process(&mut self, l: &mut [f32], r: &mut [f32], key: Option<[&[f32]; 2]>) {
        const PRE: f32 = 0.9;
        let thresh = self.thresh as f64;
        for i in 0..l.len() {
            let a = (l[i] + 1.0) - 1.0;
            let b = (r[i] + 1.0) - 1.0;
            let mut avg = self.last * PRE + match key {
                Some([x, y]) => ((x[i] + y[i]) * self.input).abs() * (1.0 - PRE),
                None => (a + b).abs() * ((1.0 - PRE) * 0.5),
            };
            if cfg!(target_arch = "x86_64") {
                avg = (avg + 0.1) - 0.1; // JUCE_UNDENORMALISE : Intel seulement
            }
            self.last = avg;
            let x = avg as f64;
            self.level = (self.level - x) * (if avg > self.thresh { self.attack } else { self.release }) + x;
            let mut g = self.out;
            if self.level > thresh {
                g *= ((thresh + (self.level - thresh) * self.ratio as f64) / self.level) as f32;
            }
            l[i] = a * g;
            r[i] = b * g;
        }
    }
}
