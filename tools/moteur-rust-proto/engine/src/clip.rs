//! Lecture d'un clip : le sinc de libsamplerate (mêmes tables, même arrondi des index), sans son
//! tampon circulaire. Un son court est en mémoire, on lit directement autour de chaque position ; un long vient par pages (disk.rs).
use crate::disk::{Look, Stream, FOREVER};
use crate::map::{Fold, Run};
use crate::dsp::to_samples;
use std::sync::Arc;

#[derive(Clone, Copy)]
pub struct Source {
    pub ch: [*const f32; 2],
    pub frames: i64,
    pub sr: f64,
    /// Nul : le son est en mémoire, dans `ch`.
    pub stream: *const Stream,
}
impl Source {
    fn stereo(&self) -> bool { if self.stream.is_null() { !self.ch[1].is_null() } else { unsafe { (*self.stream).ch == 2 } } }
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

/// Un nœud d'une courbe de vitesse : demi-tons, droite entre deux nœuds.
#[repr(C)]
#[derive(Clone, Copy)]
pub struct OPKnot { pub t: f64, pub st: f64 }

/// W(t) : la source parcourue depuis le bord gauche, intégrale de la vitesse. Le miroir de SpeedWarp.swift.
pub struct Warp { k: Vec<OPKnot>, sum: Vec<f64>, origin: f64 }

fn rate(st: f64) -> f64 { (st / 12.0).exp2() }

impl Warp {
    pub fn new(k: &[OPKnot]) -> Option<Warp> {
        let mut w = Warp { k: Vec::with_capacity(k.len()), sum: vec![], origin: 0.0 };
        for k in k {
            if w.k.last().is_none_or(|l| k.t > l.t) { w.k.push(OPKnot { t: k.t, st: k.st.clamp(-48.0, 48.0) }); }
        }
        if w.k.is_empty() { return None; }
        w.sum.push(0.0);
        for i in 1..w.k.len() { let s = w.sum[i - 1] + w.part(i - 1, w.k[i].t); w.sum.push(s); }
        w.origin = w.total(0.0).0;
        Some(w)
    }
    fn part(&self, i: usize, t: f64) -> f64 {
        let (a, b) = (self.k[i], self.k[i + 1]);
        let d = t - a.t;
        if (b.st - a.st).abs() < 1e-9 { return rate(a.st) * d; }
        let s = (b.st - a.st) / (b.t - a.t);
        12.0 / (s * std::f64::consts::LN_2) * (rate(a.st + s * d) - rate(a.st))
    }
    /// L'intégrale depuis le premier nœud, et la vitesse à cet instant.
    fn total(&self, t: f64) -> (f64, f64) {
        let (a, n) = (self.k[0], self.k.len());
        if t <= a.t { let r = rate(a.st); return (r * (t - a.t), r); }
        let z = self.k[n - 1];
        if t >= z.t { let r = rate(z.st); return (self.sum[n - 1] + r * (t - z.t), r); }
        let i = self.k.partition_point(|k| k.t <= t) - 1;
        let (a, b) = (self.k[i], self.k[i + 1]);
        (self.sum[i] + self.part(i, t), rate(a.st + (b.st - a.st) * (t - a.t) / (b.t - a.t)))
    }
    pub fn at(&self, t: f64) -> (f64, f64) { let (s, r) = self.total(t); (s - self.origin, r) }
    pub fn fastest(&self) -> f64 { self.k.iter().map(|k| rate(k.st)).fold(0.0, f64::max) }
}

#[no_mangle]
pub unsafe extern "C" fn op_warp_source(k: *const OPKnot, n: i32, t: f64) -> f64 { Warp::new(std::slice::from_raw_parts(k, n as usize)).map_or(t, |w| w.at(t).0) }

/// Un échantillon à calculer : centre du filtre, et rapport de cadence de sortie sur celle de la source.
#[derive(Clone, Copy)]
struct Spot { p: i64, frac: f64, out: f64, head: i64 }

/// `compat` : la suite exacte des positions de Tracktion sous une courbe de vitesse. Il donne à libsamplerate la vitesse moyenne de
/// chaque bloc ; elle y glisse depuis la précédente, par paquets de 256, et repart à chaque remplissage de son tampon.
#[allow(clippy::too_many_arguments)]
fn replay(w: &Warp, t: Table, src: &Source, start: f64, offset: f64, first: i64, end: f64, n: usize, sr: f64) -> Vec<Spot> {
    let ch = 1 + src.stereo() as i64;
    let half_len = t.c.len() as f64 - 2.0;
    let round = |x: f64| x.round_ties_even() as i64;
    let blen = (3 * round((half_len + 2.0) / t.inc as f64 * 256.0 + 1.0)).max(4096) * ch + 1;
    let (mut out, mut read) = (vec![], 0.0f64);
    let (mut p, mut frac, mut head, mut last, mut cur, mut fill, mut saved) = (0i64, 0.0f64, 0i64, 0.0f64, 0i64, 0i64, 0i64);
    let mut b = first;
    while (b * n as i64) as f64 / sr < end {
        let at = |b: i64| offset + w.at((b * n as i64) as f64 / sr - start).0;
        let (a, z) = (at(b), at(b + 1));
        let speed = (z - a) / (n as f64 / sr);
        let to = to_samples(a, sr);
        if (to - (read + 0.5) as i64).abs() > 1 {
            read = to as f64;
            head = to_samples(to as f64 / sr, src.sr);
            (p, frac, last, cur, fill, saved) = (head, 0.0, 0.0, 0, 0, 0);
        }
        let want = 1.0 / (src.sr / sr * speed);
        let mut left = n as i64;
        while left > 0 {
            let m = left.min(256);
            let mut done = 0;
            while done < m {
                if saved == 0 { saved = 256 * ch; }
                if last < 1.0 / 256.0 { last = want; }
                let mut used = 0;
                let low = last.min(want);
                let mut count = (half_len + 2.0) / t.inc as f64;
                if low < 1.0 { count /= low; }
                let half = ch * (round(count) + 1);
                let (todo, mut gen, mut r) = (m - done, 0, last);
                while gen < todo {
                    if (fill - cur + blen) % blen <= half {
                        let mut len;
                        if cur == 0 {
                            len = blen - 2 * half;
                            cur = half;
                            fill = half;
                        } else {
                            if fill + half + ch >= blen { fill = half + fill - cur; cur = half; }
                            len = (blen - cur - half).max(0);
                        }
                        len = len.min(saved - used);
                        len -= len % ch;
                        fill += len;
                        used += len;
                        if (fill - cur + blen) % blen <= half { break; }
                    }
                    if (last - want).abs() > 1e-10 { r = last + (gen * ch) as f64 * (want - last) / (todo * ch) as f64; }
                    out.push(Spot { p, frac, out: r, head });
                    gen += 1;
                    let x = frac + 1.0 / r;
                    let f = x - x.round_ties_even();
                    let f = if f < 0.0 { f + 1.0 } else { f };
                    let step = round(x - f);
                    p += step;
                    cur += ch * step;
                    frac = f;
                }
                last = r;
                saved -= used;
                done += gen;
            }
            left -= m;
            read += m as f64 * speed;
        }
        b += 1;
    }
    out
}

pub struct Clip {
    warp: Option<Warp>,
    /// La source est lue à rebours : tout le reste compte depuis sa fin.
    rev: bool,
    /// `compat` : les positions de Tracktion, à partir de l'échantillon de timeline `.0`.
    spots: (i64, Vec<Spot>),
    src: Source,
    block: i64,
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
    /// Où lire au bord gauche, et l'échantillon de timeline où il tombe. À vitesse quelconque chaque position en est
    /// recalculée : cumulées, elles dépendraient du découpage en blocs.
    base: (f64, i64),
    /// Lecture en cours : centre du filtre, et premier échantillon existant depuis la dernière
    /// pose (libsamplerate part d'un historique à zéro).
    p: i64,
    frac: f64,
    head: i64,
    win: [Vec<f32>; 2],
    coef: Vec<f32>,
    /// Jusqu'à quand attendre une page qui manque (ticks) : 0 = pas du tout.
    pub patience: u64,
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
    /// Ce que libsamplerate accepte, dans Tracktion aussi : au-delà le clip se tait. Sans cette borne la table de coefficients
    /// déborde, et les tampons grandissent avec la vitesse.
    pub fn playable(ratio: f64) -> bool { (1.0 / 256.0..=256.0).contains(&ratio) }
    #[allow(clippy::too_many_arguments)]
    pub fn new(src: Source, start: f64, opens: f64, offset: f64, speed: f64, looped: Option<(f64, f64)>, warp: Option<Warp>, rev: bool, compat: Option<f64>, sr: f64, block: usize,
               table: Table, phases: Option<Arc<Phases>>) -> Self {
        let ratio = src.sr / sr * warp.as_ref().map_or(speed, |w| w.fastest());
        let spots = match (&warp, compat) {
            (Some(w), Some(end)) => {
                let at = |b: i64| (b * block as i64) as f64 / sr;
                let mut b = (opens * sr / block as f64).floor() as i64;
                if at(b) > opens { b -= 1 } else if at(b + 1) <= opens { b += 1 }
                (b * block as i64, replay(w, table, &src, start, offset, b, end + at(2), block, sr))
            }
            _ => (0, vec![]),
        };
        let taps = max_taps(table, 1.0 / ratio) + 8;
        let win = taps + (block as f64 * ratio) as usize + 8;
        Clip {
            warp, rev, spots, src, block: block as i64, start, opens, offset, speed, ratio, table, phases,
            looped: looped.map(|(a, b)| (to_samples(a, src.sr), to_samples(b, src.sr))).filter(|(a, b)| b > a),
            base: (0.0, 0), read_pos: -1e15, p: 0, // jamais posé
            frac: 0.0, head: 0,
            win: [vec![0.0; win], vec![0.0; win]],
            coef: vec![0.0; taps],
            patience: FOREVER,
        }
    }

    /// De quoi demander d'avance ce qu'il lira. Rien si le son est en mémoire.
    pub fn look(&self, warp: Option<Warp>, edges: (i64, i64), lead: i64, folds: &[Fold]) -> Option<Look> {
        if self.src.stream.is_null() { return None; }
        let around = self.coef.len() as i64 + (self.block as f64 * self.ratio) as i64 + 8;
        Some(Look { s: self.src.stream, sr: self.src.sr, start: self.start, offset: self.offset, speed: self.speed, warp, looped: self.looped, rev: self.rev, edges, lead, folds: folds.to_vec(), around })
    }

    /// `m` échantillons à partir de `j`, à la place `at` ; `j` compte dans le sens de lecture. Silence hors du fichier.
    unsafe fn page(&mut self, at: usize, j: i64, m: usize, chans: usize) {
        let frames = self.src.frames;
        let lo = (-j).clamp(0, m as i64) as usize;
        let hi = (frames - j).clamp(lo as i64, m as i64) as usize;
        for w in &mut self.win[..chans] { w[at..at + lo].fill(0.0); w[at + hi..at + m].fill(0.0); }
        if hi == lo { return; }
        let a = j + lo as i64;
        let a = if self.rev { frames - a - (hi - lo) as i64 } else { a };
        (*self.src.stream).copy(a, &mut self.win[..chans], at + lo, hi - lo, self.patience);
        if self.rev { for w in &mut self.win[..chans] { w[at + lo..at + hi].reverse(); } }
    }

    unsafe fn gather_stream(&mut self, from: i64, n: usize, chans: usize) {
        let quiet = self.head.saturating_sub(from).clamp(0, n as i64) as usize;
        for w in &mut self.win[..chans] { w[..quiet].fill(0.0); }
        let Some((a, b)) = self.looped else { return self.page(quiet, from + quiet as i64, n - quiet, chans) };
        let mut i = quiet;
        while i < n {
            let j = a + (from + i as i64).rem_euclid(b - a);
            let m = (n - i).min((b - j) as usize);
            self.page(i, j, m, chans);
            i += m;
        }
    }

    /// Copie `[from, from + n)` de la source, silence hors du fichier et avant `head`.
    unsafe fn gather(&mut self, from: i64, n: usize, chans: usize) {
        if !self.src.stream.is_null() { return self.gather_stream(from, n, chans); }
        for c in 0..chans {
            let w = &mut self.win[c][..n];
            let s = std::slice::from_raw_parts(self.src.ch[c], self.src.frames as usize);
            if let Some((a, b)) = self.looped {
                for (i, w) in w.iter_mut().enumerate() {
                    let k = from + i as i64;
                    let j = if k < self.head { -1 } else { a + k.rem_euclid(b - a) };
                    let j = if self.rev { self.src.frames - 1 - j } else { j };
                    *w = if j >= 0 && j < self.src.frames { s[j as usize] } else { 0.0 };
                }
                continue;
            }
            let lo = (self.head.max(0) - from).clamp(0, n as i64) as usize;
            let hi = (self.src.frames - from).clamp(lo as i64, n as i64) as usize;
            w[..lo].fill(0.0);
            if hi > lo && self.rev {
                let z = self.src.frames - (from + lo as i64);
                for (w, x) in w[lo..hi].iter_mut().zip(s[..z as usize].iter().rev()) { *w = *x; }
            } else if hi > lo {
                w[lo..hi].copy_from_slice(&s[(from + lo as i64) as usize..(from + hi as i64) as usize]);
            }
            w[hi..].fill(0.0);
        }
    }

    /// Rend un bloc commençant à `pos` (échantillons, temps local du parent).
    pub unsafe fn render(&mut self, u: &Run, sr: f64, l: &mut [f32], r: &mut [f32], compat: bool) {
        let pos = u.t;
        let n = l.len();
        if self.warp.is_some() { return self.render_warped(pos, sr, l, r); }
        let t = to_samples((pos as f64 / sr - self.start) * self.speed + self.offset, sr);
        if (t - (self.read_pos + 0.5) as i64).abs() > 1 || compat && u.floor == pos {
            let x = if compat {
                // Tracktion arrondit la tête de lecture à un échantillon de source au début du bloc (de SA grille)
                // où le clip s'ouvre : la phase, à ±½ échantillon près, dépend du bloc. Notre avance décale la
                // pose, on retrouve la sienne. Le bloc se cherche en secondes, comme chez lui.
                // Sous une boucle de groupe, chaque tour ouvre un bloc à lui.
                let (n, floor) = (self.block, u.floor as f64 / sr);
                let at = |b: i64| (b * n - u.skew) as f64 / sr;
                let o = if pos <= to_samples(self.opens, sr) { self.opens } else { pos as f64 / sr };
                let mut b = ((o * sr + u.skew as f64) / n as f64).floor() as i64;
                if at(b) > o { b -= 1 } else if at(b + 1) <= o { b += 1 }
                let from = at(b).max(floor);
                let mut t = to_samples((from - self.start) * self.speed + self.offset, sr);
                if t.abs() <= 1 { t = 0 } // sa tête neuve se croit déjà posée en 0
                let d = (pos - (b * n - u.skew).max(u.floor)) as f64;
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
                self.base = (first, s_in);
                first + (pos - s_in) as f64 * self.ratio
            };
            self.p = x.floor() as i64;
            self.frac = x - x.floor();
        }
        self.read_pos += n as f64 * self.speed;
        let exact = !compat && self.phases.is_none();
        // Refaite à chaque morceau, même à rapport simple : un tour de boucle qui répète son dernier échantillon recule d'un seul, trop peu
        // pour être vu comme un saut, et la suite de la lecture ferait entendre ce qui est après OUT.
        if !compat { let x = self.base.0 + (pos - self.base.1) as f64 * self.ratio; self.p = x.floor() as i64; self.frac = x - x.floor(); }

        let stereo = self.src.stereo();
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
            if exact {
                let x = self.base.0 + (pos + i as i64 + 1 - self.base.1) as f64 * self.ratio;
                self.p = x.floor() as i64;
                self.frac = x - x.floor();
                continue;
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

    /// Où lire la source pour l'échantillon `pos` de la timeline : calculé, jamais cumulé.
    fn spot(&self, w: &Warp, pos: i64, sr: f64) -> Spot {
        if !self.spots.1.is_empty() {
            let i = (pos - self.spots.0).clamp(0, self.spots.1.len() as i64 - 1);
            return self.spots.1[i as usize];
        }
        let (s, v) = w.at(pos as f64 / sr - self.start);
        let x = (self.offset + s) * self.src.sr;
        Spot { p: x.floor() as i64, frac: x - x.floor(), out: sr / (self.src.sr * v), head: i64::MIN }
    }

    unsafe fn render_warped(&mut self, pos: i64, sr: f64, l: &mut [f32], r: &mut [f32]) {
        let n = l.len();
        let w = self.warp.take().unwrap();
        let stereo = self.src.stereo();
        let left = self.coef.len() / 2;
        let a = self.spot(&w, pos, sr);
        let z = self.spot(&w, pos + n as i64 - 1, sr);
        self.head = a.head;
        let from = a.p + 1 - left as i64;
        let len = ((z.p - a.p) as usize + self.coef.len()).min(self.win[0].len());
        self.gather(from, len, 1 + stereo as usize);
        for i in 0..n {
            let s = self.spot(&w, pos + i as i64, sr);
            let (nl, m) = fill(self.table, s.out, s.frac, &mut self.coef);
            let o = (s.p + 1 - nl as i64 - from) as usize;
            l[i] = dot(&self.coef[..m], &self.win[0][o..o + m]);
            if stereo { r[i] = dot(&self.coef[..m], &self.win[1][o..o + m]); }
        }
        if !stereo { r.copy_from_slice(l); }
        self.warp = Some(w);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::map::local;
    #[test]
    fn nothing_after_out() {
        let (sr, per) = (48000.0, 0.0205001);      // 984,0048 échantillons : un tour sur deux cents en compte 985
        let mut x = vec![0f32; 48000];
        x[984] = 0.5;
        let mut len = 0; let mut inc = 0;
        // Un filtre réduit à une impulsion : la copie est exacte.
        let table = Table { c: Box::leak(vec![1.0f32, 0.0, 0.0].into_boxed_slice()), inc: 1 };
        let ph = Phases::new(table, 1.0).map(Arc::new);
        assert!(ph.is_some());
        let src = Source { ch: [x.as_ptr(), std::ptr::null()], frames: 48000, sr, stream: std::ptr::null() };
        let mut c = Clip::new(src, 0.0, 0.0, 0.0, 1.0, None, None, false, None, sr, 512, table, ph);
        let f = [Fold { start: 0, end: 480000, open: 0, close: 480000, inn: 0, len: 984, from: 0.0, per, sr }];
        let (mut l, mut r) = (vec![0f32; 512], vec![0f32; 512]);
        for b in 0..900i64 {
            for u in local(std::ptr::null(), b * 512, 512, &f).iter() {
                let w = u.off..u.off + u.len;
                unsafe { c.render(u, sr, &mut l[w.clone()], &mut r[w], false) };
                len += u.len; inc += u.turn as usize;
            }
            assert!(l.iter().all(|x| *x == 0.0), "bloc {b}");
        }
        assert!(len == 900 * 512 && inc > 400);
    }
}
