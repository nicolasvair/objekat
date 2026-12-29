//! Les automations. Une courbe est évaluée ici et nulle part ailleurs, sur une grille posée sur la TIMELINE : le son ne
//! dépend pas de la taille des blocs. Gain, pan et envois sont ensuite lissés comme dans le moteur actuel.
use crate::dsp::{db_gain, pan_gains, to_samples, Ramp};
use crate::map::Run;

/// `t` en secondes de timeline ; `c` : la courbure du segment qui PART de ce point (±1 = marche).
#[repr(C)]
#[derive(Clone, Copy)]
pub struct OPPoint { pub t: f64, pub v: f32, pub c: f32 }
#[repr(C)]
#[derive(Clone, Copy)]
pub struct OPCurve { pub param: i32, pub num: i32, pub points: *const OPPoint }
/// Une tranche de bloc, et l'instant (échantillons de timeline) auquel y lire les courbes.
#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct OPTick { pub t: i64, pub off: i32, pub len: i32, pub turn: i32, pub run: i32, pub into: i32, pub playing: i32 }

pub const TICKS: usize = 64;
/// Les paramètres d'un gain (étage ou fader), et le seul d'un envoi.
pub const DB: usize = 0;
pub const PAN: usize = 1;
pub const MUTE: usize = 2;
pub const PARAMS: usize = 6;

pub fn grid(sr: f64) -> i64 { 128 * ((sr / 44100.0).round() as i64).max(1) }

/// Avant le premier point et après le dernier, un plateau. Pile sur un point, c'est encore le segment d'avant.
pub fn value(p: &[OPPoint], t: f64) -> f32 {
    let i = p.partition_point(|p| p.t < t);
    if i == 0 { return p[0].v; }
    if i == p.len() { return p[i - 1].v; }
    let (a, b) = (p[i - 1], p[i]);
    let u = (t - a.t) / (b.t - a.t);
    let c = a.c as f64;
    if c == 0.0 || a.v == b.v { return a.v + (b.v - a.v) * u as f32; }
    if c >= 1.0 { return a.v; }
    if c <= -1.0 { return b.v; }
    (a.v as f64 + (b.v as f64 - a.v as f64) * (u * (1.0 - c) / (1.0 + c - 2.0 * c * u))) as f32
}
#[no_mangle]
pub unsafe extern "C" fn op_curve_value(p: *const OPPoint, n: i32, t: f64) -> f32 { value(std::slice::from_raw_parts(p, n as usize), t) }

/// Découpe un bloc sur la grille. `phase` décale la grille (0, sauf pour imiter Tracktion). À l'arrêt, une seule tranche.
pub fn ticks(runs: &[Run], g: i64, phase: i64, out: &mut [OPTick]) -> usize { ticks_in(runs, g, phase, 0, out) }
/// `block` > 0 : comme Tracktion sous une boucle, la grille repart à chaque tour, puis retrouve celle des blocs du projet.
pub fn ticks_in(runs: &[Run], g: i64, phase: i64, block: i64, out: &mut [OPTick]) -> usize {
    let mut k = 0;
    for (i, u) in runs.iter().enumerate() {
        let mut done = 0;
        while done < u.len && k < out.len() {
            let t = u.t + if u.playing { done as i64 } else { 0 };
            let (mut phase, mut room) = (phase, i64::MAX);
            if block > 0 {
                phase -= u.skew;
                let b = (t - phase).div_euclid(block) * block + phase;
                if u.floor > b { (phase, room) = (u.floor, b + block - t); }
            }
            let base = (t - phase).div_euclid(g) * g + phase;
            let len = if u.playing && k + 1 < out.len() { ((base + g - t).min(room) as usize).min(u.len - done) } else { u.len - done };
            out[k] = OPTick { turn: (u.turn && done == 0) as i32, run: i as i32, t: if u.playing { base } else { t }, off: (u.off + done) as i32, len: len as i32, into: if u.playing { (t - base) as i32 } else { 0 }, playing: u.playing as i32 };
            k += 1;
            done += len;
        }
    }
    k
}

/// Une coupure va vite, sa réouverture aussi (S-MIX-08) ; un mouvement de fader est lissé.
pub fn gain_to(r: &mut [Ramp; 2], a: f32, b: f32, sr: f64) {
    let cut = a == 0.0 && b == 0.0 || r[0].target() == 0.0 && r[1].target() == 0.0;
    let n = (if cut { 0.005 } else { 0.05 } * sr) as i32;
    r[0].set(a, n);
    r[1].set(b, n);
}

pub struct Auto {
    curves: Vec<(usize, Vec<OPPoint>)>,
    base: [f32; PARAMS],
    send: bool,
    sr: f64,
    pub g: i64,
    pub phase: i64,
    /// Le début de l'objet : rien ne s'entend avant.
    opens: i64,
    /// Horloge où le lissage continue ; ailleurs, il est refait.
    next: i64,
    /// Le geste de transport qu'on suivait, et la timeline où il en était : un départ ailleurs part au niveau exact (S-MIX-08), un tour de la boucle de lecture non.
    seg: u64,
    at: i64,
    hold: i64,
    /// Le pas sur lequel se cale l'ouverture : la grille, ou le bloc de Tracktion avec `compat`.
    pub snap: i64,
    /// `compat`, sous une boucle de groupe : le fader de Tracktion garde d'un tour à l'autre le niveau où il est resté. Où lire le tout
    /// premier.
    pub carry: Option<i64>,
}

impl Auto {
    pub unsafe fn new(c: &[OPCurve], base: [f32; PARAMS], send: bool, sr: f64, g: i64, opens: i64) -> Option<Auto> {
        let curves: Vec<_> = c.iter().filter(|c| c.num > 0).map(|c| (c.param as usize, std::slice::from_raw_parts(c.points, c.num as usize).to_vec())).collect();
        (!curves.is_empty()).then_some(Auto { curves, base, send, sr, g, phase: 0, opens, next: i64::MIN, seg: 0, at: i64::MIN, hold: i64::MIN, snap: g, carry: None })
    }
    pub fn read(&self, t: i64) -> [f32; PARAMS] {
        let mut v = self.base;
        for (k, p) in &self.curves { v[*k] = value(p, t as f64 / self.sr); }
        v
    }
    pub fn resume(&mut self, o: &Auto) { self.next = o.next; self.seg = o.seg; self.at = o.at; self.hold = o.hold; }

    fn aim(&self, r: &mut [Ramp; 2], t: i64) {
        let v = self.read(t);
        if self.send {
            let steps = |s: f64| (s * self.sr) as i32;
            let g = if v[DB] <= -60.0 { 0.0 } else { db_gain(v[DB]) };
            for r in r { r.set(g, steps(0.05)); }
            return;
        }
        let db = if v[MUTE] >= 0.5 { -96.0 } else { v[DB] };
        let (a, b) = pan_gains(db, v[PAN]);
        gain_to(r, a, b, self.sr);
    }

    /// Le lissage part de la valeur exacte à l'ouverture de l'objet. Reprise en cours de route : le même que si on avait lu
    /// depuis là ; une seconde en arrière suffit (20 constantes de temps).
    fn seed(&mut self, r: &mut [Ramp; 2], k: &OPTick) {
        let t = k.t;
        let (g, ph) = (self.g, self.phase);
        let snap = |t: i64| (t - ph).div_euclid(g) * g + ph;
        let open = (self.opens - ph).div_euclid(self.snap) * self.snap + ph;
        let at = snap(t).max(open);
        let far = at - (self.sr as i64).div_euclid(g) * g;
        let first = self.curves.iter().map(|c| c.1[0].t).fold(f64::MAX, f64::min);
        let last = self.curves.iter().map(|c| c.1[c.1.len() - 1].t).fold(f64::MIN, f64::max);
        let mut x = far.max(open).max(snap(to_samples(first, self.sr)));
        if x > at || to_samples(last, self.sr) < far { x = at; }
        *r = [Ramp::new(0.0); 2];
        self.aim(r, x);
        for r in r.iter_mut() { r.land(); }
        while x < at {
            self.aim(r, x);
            for r in r.iter_mut() { r.skip(g as i32); }
            x += g;
        }
        self.hold = at;
        // On entre au milieu d'un pas : le lissage a déjà fait ce bout de chemin.
        if k.into > 0 && t >= at { self.aim(r, t); for r in r.iter_mut() { r.skip(k.into); } }
    }

    pub fn run(&mut self, r: &mut [Ramp; 2], clock: i64, runs: &[Run], ticks: &[OPTick], a: &mut [f32], b: &mut [f32]) {
        if let Some(t) = self.carry {
            if self.next == i64::MIN { self.aim(r, t); for r in r.iter_mut() { r.land(); } }
        } else if clock != self.next { self.seed(r, &ticks[0]); }
        let mut fresh = self.next != clock;
        self.next = clock + a.len() as i64;
        for k in ticks {
            let (u, t) = (&runs[k.run as usize], k.t + k.into as i64);
            if !fresh && self.carry.is_none() && u.playing && u.seg != self.seg && t != self.at { self.seed(r, k); }
            (fresh, self.seg, self.at) = (false, u.seg, if u.playing { t + k.len as i64 } else { t });
            // Chaque tour d'une boucle de groupe part au niveau exact, comme le premier.
            if k.turn > 0 && self.carry.is_none() { self.seed(r, k); }
            let w = k.off as usize..(k.off + k.len) as usize;
            if k.t >= self.hold && k.turn >= 0 {
                self.hold = i64::MIN;
                self.aim(r, k.t);
                r[0].apply(&mut a[w.clone()]);
                r[1].apply(&mut b[w]);
            } else {
                // Avant le début de l'objet : le niveau attend, sans avancer.
                r[0].still(&mut a[w.clone()]);
                r[1].still(&mut b[w]);
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::map::Run;
    /// Le gain entendu sur [from, to), lu par blocs.
    fn heard(from: i64, to: i64, block: usize) -> Vec<f32> {
        let p = [OPPoint { t: 0.0, v: -30.0, c: 0.0 }, OPPoint { t: 0.4, v: 0.0, c: 0.0 }, OPPoint { t: 0.6, v: -20.0, c: 0.0 }];
        let c = [OPCurve { param: DB as i32, num: 3, points: p.as_ptr() }];
        let mut a = unsafe { Auto::new(&c, [0.0; PARAMS], false, 48000.0, grid(48000.0), 0) }.unwrap();
        let (mut r, mut v, mut t) = ([Ramp::new(0.0); 2], vec![], from);
        while t < to {
            let mut k = [OPTick::default(); TICKS];
            let n = ticks(&[Run { len: block, t, playing: true, ..Run::default() }], a.g, 0, &mut k);
            let (mut x, mut y) = (vec![1.0; block], vec![1.0; block]);
            a.run(&mut r, t, &[Run { len: block, t, playing: true, ..Run::default() }], &k[..n], &mut x, &mut y);
            v.extend(x);
            t += block as i64;
        }
        v.truncate((to - from) as usize);
        v
    }
    #[test]
    fn same_gain_wherever_playing_starts() {
        let whole = heard(0, 40000, 512);
        for (from, block) in [(0, 100), (12800, 512), (12801, 512), (12927, 64), (20000, 1000)] {
            for (i, x) in heard(from, 40000, block).iter().enumerate() { let y = whole[from as usize + i]; assert!((x - y).abs() < 5e-5, "départ {from}, bloc {block}, {i} : {x} au lieu de {y}"); }
        }
    }
    /// La courbure entre deux points : la même formule que l'app (`bend`), que `--compat` ne fait jamais passer par ici.
    #[test]
    fn a_bent_segment() {
        for c in [-0.9f32, -0.3, 0.3, 0.6, 0.95] {
            let p = [OPPoint { t: 1.0, v: -30.0, c }, OPPoint { t: 3.0, v: 10.0, c: 0.0 }];
            assert!((value(&p, 2.0) - (-30.0 + 40.0 * (1.0 - c) / 2.0)).abs() < 1e-4 && value(&p, 1.0) == -30.0 && (value(&p, 3.0) - 10.0).abs() < 1e-4, "{c}");
            assert!((1..200).all(|k| value(&p, 1.0 + k as f64 * 0.01) > value(&p, 0.99 + k as f64 * 0.01)), "{c} : la courbe recule");
        }
    }
}
