//! Lecture d'un clip : le sinc de libsamplerate (mêmes tables, même arrondi des index), sans son
//! tampon circulaire. Les sources sont en mémoire : on lit directement autour de chaque position.
use crate::dsp::to_samples;
use std::sync::Arc;

#[derive(Clone, Copy)]
pub struct Source {
    pub ch: [*const f32; 2],
    pub frames: i64,
    pub sr: f64,
}

#[derive(Clone, Copy)]
pub struct Table {
    pub c: &'static [f32],
    pub inc: i32,
}

/// Quand le rapport de cadence vaut a/q avec q petit (1, 147/160, 3/2…), il n'y a que q phases :
/// leurs coefficients sont calculés une fois et partagés entre les clips.
pub struct Phases {
    q: usize,
    left: usize,
    len: usize,
    c: Vec<f32>,
}

const FP: f64 = 4096.0;

/// Coefficients d'une phase, dans l'ordre des échantillons. Rend (nb à gauche, nb total) :
/// le premier s'applique à `p - (nb_gauche - 1)`.
fn fill(t: Table, src_ratio: f64, frac: f64, out: &mut [f32]) -> (usize, usize) {
    let half = (t.c.len() as i32 - 2) << 12;
    let fi = t.inc as f64 * src_ratio.min(1.0);
    let inc = (fi * FP).round_ties_even() as i32;
    let start = (frac * fi * FP).round_ties_even() as i32;
    let scale = fi / t.inc as f64;
    let coef = |x: i32| {
        let i = (x >> 12) as usize;
        let f = (x & 4095) as f64 / FP;
        let (a, b) = (t.c[i], t.c[i + 1]);
        (scale * (a as f64 + f * (b - a) as f64)) as f32
    };
    let nl = ((half - start) / inc) as usize + 1;
    let r0 = inc - start;
    let nr = ((half - r0) / inc) as usize + 1;
    for k in 0..nl {
        out[nl - 1 - k] = coef(start + k as i32 * inc);
    }
    for k in 0..nr {
        out[nl + k] = coef(r0 + k as i32 * inc);
    }
    (nl, nl + nr)
}

fn max_taps(t: Table, src_ratio: f64) -> usize {
    2 * ((t.c.len() as f64 / t.inc as f64 / src_ratio.min(1.0)) as usize + 3)
}

impl Phases {
    pub fn new(t: Table, ratio: f64) -> Option<Phases> {
        let q = (1..=320usize).find(|q| ((ratio * *q as f64).round() - ratio * *q as f64).abs() < 1e-9 * *q as f64)?;
        let m = max_taps(t, 1.0 / ratio);
        let mut tmp = vec![0f32; m];
        // Même cadrage pour toutes les phases : `left` coefficients jusqu'à `p` compris.
        let left = m / 2;
        let len = (m + 7) & !7;
        let mut c = vec![0f32; q * len];
        for i in 0..q {
            let (nl, n) = fill(t, 1.0 / ratio, i as f64 / q as f64, &mut tmp);
            c[i * len + left - nl..][..n].copy_from_slice(&tmp[..n]);
        }
        Some(Phases { q, left, len, c })
    }
}

pub struct Clip {
    src: Source,
    start: f64,
    /// Quand il devient audible : son départ, ou celui du groupe qui s'ouvre après lui.
    opens: f64,
    offset: f64,
    speed: f64,
    ratio: f64,
    looped: Option<(i64, i64)>,
    table: Table,
    phases: Option<Arc<Phases>>,
    read_pos: f64,
    /// Lecture en cours : centre du filtre, et premier échantillon existant depuis la dernière
    /// pose (libsamplerate part d'un historique à zéro).
    p: i64,
    frac: f64,
    head: i64,
    win: [Vec<f32>; 2],
    coef: Vec<f32>,
}

/// Produit scalaire en 32 voies : le compilateur en fait du NEON ou du SSE.
#[inline(always)]
fn dot(c: &[f32], x: &[f32]) -> f32 {
    #[inline(always)]
    fn mac(acc: f32, a: f32, b: f32) -> f32 {
        if cfg!(target_feature = "neon") || cfg!(target_feature = "fma") { a.mul_add(b, acc) } else { acc + a * b }
    }
    let mut acc = [0f32; 32];
    let (cc, xc) = (c.chunks_exact(32), x.chunks_exact(32));
    let mut tail = 0f32;
    for (a, b) in cc.remainder().iter().zip(xc.remainder()) {
        tail += a * b;
    }
    for (a, b) in cc.zip(xc) {
        for i in 0..32 {
            acc[i] = mac(acc[i], a[i], b[i]);
        }
    }
    tail + acc.iter().sum::<f32>()
}

impl Clip {
    #[allow(clippy::too_many_arguments)]
    pub fn new(src: Source, start: f64, opens: f64, offset: f64, speed: f64, looped: Option<(f64, f64)>, sr: f64, block: usize,
               table: Table, phases: Option<Arc<Phases>>) -> Self {
        let ratio = src.sr / sr * speed;
        let taps = max_taps(table, 1.0 / ratio) + 8;
        let win = taps + (block as f64 * ratio) as usize + 8;
        Clip {
            src, start, opens, offset, speed, ratio, table, phases,
            looped: looped.map(|(a, b)| (to_samples(a, src.sr), to_samples(b, src.sr))).filter(|(a, b)| b > a),
            read_pos: -1e15, p: 0, // jamais posé
            frac: 0.0, head: 0,
            win: [vec![0.0; win], vec![0.0; win]],
            coef: vec![0.0; taps],
        }
    }

    /// Copie `[from, from + n)` de la source, silence hors du fichier et avant `head`.
    unsafe fn gather(&mut self, from: i64, n: usize, chans: usize) {
        for c in 0..chans {
            let w = &mut self.win[c][..n];
            let s = std::slice::from_raw_parts(self.src.ch[c], self.src.frames as usize);
            if let Some((a, b)) = self.looped {
                for (i, w) in w.iter_mut().enumerate() {
                    let k = from + i as i64;
                    let j = if k < self.head { -1 } else { a + k.rem_euclid(b - a) };
                    *w = if j >= 0 && j < self.src.frames { s[j as usize] } else { 0.0 };
                }
                continue;
            }
            let lo = (self.head.max(0) - from).clamp(0, n as i64) as usize;
            let hi = (self.src.frames - from).clamp(lo as i64, n as i64) as usize;
            w[..lo].fill(0.0);
            if hi > lo {
                w[lo..hi].copy_from_slice(&s[(from + lo as i64) as usize..(from + hi as i64) as usize]);
            }
            w[hi..].fill(0.0);
        }
    }

    /// Rend un bloc commençant à `pos` (échantillons, temps local du parent).
    pub unsafe fn render(&mut self, pos: i64, sr: f64, l: &mut [f32], r: &mut [f32], compat: bool) {
        let n = l.len();
        let t = to_samples((pos as f64 / sr - self.start) * self.speed + self.offset, sr);
        if (t - (self.read_pos + 0.5) as i64).abs() > 1 {
            let x = if compat {
                // Tracktion arrondit la tête de lecture à un échantillon de source au début du bloc (de SA grille)
                // où le clip s'ouvre : la phase, à ±½ échantillon près, dépend du bloc. Notre avance décale la
                // pose, on retrouve la sienne. Le bloc se cherche en secondes, comme chez lui.
                let at = |b: i64| (b * n as i64) as f64 / sr;
                let o = if pos <= to_samples(self.opens, sr) { self.opens } else { pos as f64 / sr };
                let mut b = (o * sr / n as f64).floor() as i64;
                if at(b) > o { b -= 1 } else if at(b + 1) <= o { b += 1 }
                let mut t = to_samples((at(b) - self.start) * self.speed + self.offset, sr);
                if t.abs() <= 1 { t = 0 } // sa tête neuve se croit déjà posée en 0
                let d = (pos - b * n as i64) as f64;
                self.read_pos = t as f64 + d * self.speed;
                self.head = to_samples(t as f64 / sr, self.src.sr);
                self.head as f64 + d * self.ratio
            } else {
                // Position exacte : le son ne dépend ni du bloc, ni de l'endroit d'où l'on part.
                self.read_pos = t as f64;
                let q = self.phases.as_ref().map_or(1048576.0, |p| p.q as f64);
                let s_in = to_samples(self.start, sr);
                // La fraction d'échantillon du départ compte aussi ; à rapport entier, elle s'arrondit et la copie reste exacte.
                let first = ((self.offset * self.src.sr + (s_in as f64 - self.start * sr) * self.ratio) * q).round() / q;
                self.head = i64::MIN; // le filtre voit la vraie matière d'avant la coupe
                first + (pos - s_in) as f64 * self.ratio
            };
            self.p = x.floor() as i64;
            self.frac = x - x.floor();
        }
        self.read_pos += n as f64 * self.speed;

        let stereo = !self.src.ch[1].is_null();
        let chans = 1 + stereo as usize;
        let p0 = self.p;
        let span = (n as f64 * self.ratio + self.frac) as usize + 2;
        let ph = self.phases.clone();
        let (left, len) = match &ph {
            Some(ph) => (ph.left, ph.len),
            None => (self.coef.len() / 2, self.coef.len()),
        };
        self.gather(p0 + 1 - left as i64, len + span, chans);
        for i in 0..n {
            let at = (self.p - p0) as usize;
            match &ph {
                Some(ph) => {
                    let mut k = (self.frac * ph.q as f64).round() as usize;
                    let mut at_next = false;
                    if k == ph.q {
                        k = 0; // arrondi : la phase suivante
                        at_next = true;
                    }
                    let c = &ph.c[k * ph.len..][..ph.len];
                    let at = at + at_next as usize;
                    l[i] = dot(c, &self.win[0][at..at + len]);
                    if stereo {
                        r[i] = dot(c, &self.win[1][at..at + len]);
                    }
                }
                None => {
                    let (nl, m) = fill(self.table, 1.0 / self.ratio, self.frac, &mut self.coef);
                    let o = at + left - nl;
                    l[i] = dot(&self.coef[..m], &self.win[0][o..o + m]);
                    if stereo {
                        r[i] = dot(&self.coef[..m], &self.win[1][o..o + m]);
                    }
                }
            }
            let x = self.frac + self.ratio;
            let f = x - x.round_ties_even();
            let f = if f < 0.0 { f + 1.0 } else { f };
            self.p += (x - f).round_ties_even() as i64;
            self.frac = f;
        }
        if !stereo {
            r.copy_from_slice(l);
        }
    }
}
