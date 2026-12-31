//! La table horloge → timeline. L'horloge ne recule jamais : elle compte les échantillons sortis de la carte. La
//! timeline, elle, s'arrête, saute et boucle. Tout le moteur avance sur l'horloge et ne lit la timeline qu'ici ; la
//! session (en avance), le trajet en direct et l'enregistrement regardent la même table, donc ne peuvent pas diverger.
//!
//! Un geste de transport = un segment. Une boucle est DANS le segment : ses tours se calculent, ils ne s'inscrivent pas.
//! Le dernier segment posé gagne sur ceux d'avant, à partir de son horloge : reculer pour rejouer ce qui était prêt
//! d'avance se fait en posant un segment plus tôt.
use crate::dsp::to_samples;
use std::cell::UnsafeCell;
use std::sync::atomic::{AtomicU64, Ordering::*};

#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct Seg { pub clock: i64, pub time: i64, pub loop_in: i64, pub loop_out: i64, pub playing: i32, pub pad: i32 }

/// Un morceau de bloc où la timeline avance d'un trait. À l'arrêt, `t` est la même pour tout le morceau.
#[derive(Clone, Copy, Default)]
pub struct Run {
    pub off: usize, pub len: usize, pub t: i64, pub playing: bool, pub seg: u64,
    /// Un groupe bouclé recommence ici ; ce morceau finit là où il recommence, ou au bord droit.
    pub turn: bool, pub end: bool,
    /// Avant le bord gauche d'un groupe : de quoi amorcer les latences, rien à faire entendre.
    pub pre: bool,
    /// `compat` : ce qu'il faut ajouter à `t` pour retrouver la timeline du projet, et le dernier recommencement, en temps local.
    pub skew: i64, pub floor: i64,
    /// `compat` : où, dans le bloc, un groupe bouclé a recommencé. Tracktion date les notes de la suite depuis là, donc trop tôt d'autant.
    pub split: usize,
}

pub struct Runs { a: [Run; 32], n: usize }
impl std::ops::Deref for Runs { type Target = [Run]; fn deref(&self) -> &[Run] { &self.a[..self.n] } }

/// Assez pour qu'une prise retrouve son départ après des centaines de gestes : le journal relit la table depuis là.
const LEN: usize = 4096;
pub struct Map { segs: Box<[UnsafeCell<Seg>]>, count: AtomicU64 }
unsafe impl Sync for Map {}

impl Seg {
    /// La timeline à l'horloge `c`, et combien d'échantillons avant qu'elle ne saute.
    fn at(&self, c: i64) -> (i64, i64) {
        if self.playing == 0 { return (self.time, i64::MAX); }
        let t = self.time + (c - self.clock);
        if self.loop_out <= self.loop_in || self.time >= self.loop_out { return (t, i64::MAX); }
        if t < self.loop_out { return (t, self.loop_out - t); }
        let t = self.loop_in + (t - self.loop_in) % (self.loop_out - self.loop_in);
        (t, self.loop_out - t)
    }
}

impl Map {
    fn new() -> Self { Map { segs: (0..LEN).map(|_| UnsafeCell::new(Seg::default())).collect(), count: AtomicU64::new(0) } }
    fn push(&self, s: Seg) {
        let n = self.count.load(Relaxed);
        unsafe { *self.segs[n as usize % LEN].get() = s };
        self.count.store(n + 1, Release);
    }
    /// Le segment en vigueur à `c`, et l'horloge où un autre prend la suite.
    fn seg(&self, c: i64) -> (Seg, i64, u64) {
        let n = self.count.load(Acquire);
        let mut end = i64::MAX;
        for k in (n.saturating_sub(LEN as u64 - 1)..n).rev() {
            let s = unsafe { *self.segs[k as usize % LEN].get() };
            if s.clock <= c { return (s, end, k + 1); }
            end = end.min(s.clock);
        }
        (Seg::default(), end, 0)
    }
    pub fn runs(&self, c: i64, n: i64) -> Runs {
        let (mut r, mut off) = (Runs { a: Default::default(), n: 0 }, 0);
        while off < n && r.n < r.a.len() {
            let (s, end, seg) = self.seg(c + off);
            let (t, left) = s.at(c + off);
            let len = (n - off).min(end.saturating_sub(c + off)).min(left);
            r.a[r.n] = Run { off: off as usize, len: len as usize, t, playing: s.playing != 0, seg, floor: i64::MIN / 2, ..Run::default() };
            r.n += 1;
            off += len;
        }
        r
    }
}

/// Un groupe borné, vu par son contenu. Hors de ses bords, rien n'existe, envois compris (`open`, `close` : ces bords, ou le bloc
/// entier de Tracktion avec `compat`). Bouclé (`len` > 0), le contenu lit un temps replié : le bord gauche joue IN, puis [IN, OUT[ se répète. En échantillons ; `per`
/// (et `from`, secondes) garde la période exacte, sinon l'arrondi se répéterait à chaque tour.
#[derive(Clone, Copy)]
pub struct Fold { pub start: i64, pub end: i64, pub open: i64, pub close: i64, pub inn: i64, pub len: i64, pub from: f64, pub per: f64, pub sr: f64 }
/// Hors du groupe : aucun contenu n'est là.
const NOWHERE: i64 = i64::MIN / 4;
impl Fold {
    fn turn(&self, k: i64) -> i64 { to_samples(self.from + k as f64 * self.per, self.sr) }
    /// Le temps du contenu, combien d'échantillons il avance d'un trait, et s'il recommence ici.
    fn at(&self, t: i64) -> (i64, i64, bool) {
        if t >= self.close { return (NOWHERE, i64::MAX, false); }
        if self.len == 0 { return (t, if t < self.open { self.open } else if t < self.end { self.end } else { self.close } - t, false); }
        if t < self.open { return (self.inn + t - self.turn(0), self.open - t, false); }
        if t < self.start { return (self.inn + t - self.turn(0), self.start - t, false); }
        let mut k = ((t as f64 / self.sr - self.from) / self.per).floor() as i64;
        if self.turn(k + 1) <= t { k += 1; } else if self.turn(k) > t { k -= 1; }
        let d = t - self.turn(k);
        let left = (self.turn(k + 1) - t).min(if t < self.end { self.end } else { self.close } - t);
        // Un tour plus long d'un échantillon répète le dernier : ce qui suit OUT ne doit pas s'entendre.
        if d >= self.len { (self.inn + self.len - 1, 1, true) } else { (self.inn + d, left.min(self.len - d), d == 0 && t > self.start) }
    }
}
impl Runs {
    fn fold(&self, f: &Fold) -> Runs {
        let mut r = Runs { a: Default::default(), n: 0 };
        for u in self.iter() {
            let (mut done, mut split) = (0, u.split);
            while done < u.len && r.n < r.a.len() {
                let t = u.t + if u.playing { done as i64 } else { 0 };
                let (x, left, turn) = f.at(t);
                let len = if u.playing { left.min((u.len - done) as i64) as usize } else { u.len };
                let last = done + len == u.len;
                if f.len > 0 && u.playing && (turn || t == f.start) { split = u.off + done; }
                r.a[r.n] = Run { off: u.off + done, len, t: x, playing: u.playing && x != NOWHERE, seg: u.seg,
                                 turn: turn && u.playing || u.turn && done == 0, end: u.playing && t >= f.start && len as i64 == left || u.end && last, pre: u.pre || t < f.open, skew: u.skew + t - x, split,
                                 floor: x - t + if f.len > 0 && t >= f.start { u.floor.max(t - x + f.inn) } else { u.floor } };
                r.n += 1;
                done += len;
            }
        }
        r
    }
    pub fn covered(&self) -> usize { self.last().map_or(0, |u| u.off + u.len) }
}
/// La timeline telle que la lit un nœud, à travers les groupes bouclés qui le contiennent, du plus grand au plus petit.
pub fn local(m: *const Map, c: i64, n: usize, folds: &[Fold]) -> Runs { folds.iter().fold(runs(m, c, n), |r, f| r.fold(f)) }

/// Sans table (rendu d'une traite), la timeline EST l'horloge.
pub fn runs(m: *const Map, c: i64, n: usize) -> Runs {
    if let Some(m) = unsafe { m.as_ref() } { return m.runs(c, n as i64); }
    let mut r = Runs { a: Default::default(), n: 1 };
    r.a[0] = Run { len: n, t: c, playing: true, floor: i64::MIN / 2, ..Run::default() };
    r
}

#[no_mangle]
pub extern "C" fn op_map_create() -> *mut Map { Box::into_raw(Box::new(Map::new())) }
#[no_mangle]
pub unsafe extern "C" fn op_map_destroy(m: *mut Map) { drop(Box::from_raw(m)); }
/// Un seul fil pose les segments ; jamais avant une horloge que quelqu'un a déjà lue sans qu'on la lui fasse relire.
#[no_mangle]
pub unsafe extern "C" fn op_map_push(m: *const Map, s: *const Seg) { (*m).push(*s); }
#[no_mangle]
pub unsafe extern "C" fn op_map_time(m: *const Map, clock: i64, playing: *mut i32) -> i64 {
    let r = (*m).runs(clock, 1);
    if !playing.is_null() { *playing = r[0].playing as i32; }
    r[0].t
}
/// Le journal d'un enregistrement : un point (horloge, timeline) au départ, puis un par saut, sur [a, b). Rend leur nombre.
#[no_mangle]
pub unsafe extern "C" fn op_map_journal(m: *const Map, a: i64, b: i64, out: *mut i64, cap: i32) -> i32 {
    let (mut c, mut k, mut expect) = (a, 0, i64::MIN);
    while c < b {
        for r in (*m).runs(c, (b - c).min(1 << 40)).iter() {
            if r.t != expect {
                if k < cap { *out.add(2 * k as usize) = c; *out.add(2 * k as usize + 1) = r.t; }
                k += 1;
            }
            expect = if r.playing { r.t + r.len as i64 } else { r.t };
            c += r.len as i64;
        }
    }
    k
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::midi::{Events, MidiClip, OPNote};
    const SR: f64 = 48000.0;
    /// Une boucle de `per` secondes, de IN à l'échantillon `inn`, dans un groupe qui part à `from`.
    fn fold(from: f64, end: f64, inn: i64, per: f64) -> Fold {
        let (start, end) = (to_samples(from, SR), to_samples(end, SR));
        Fold { start, end, open: start, close: end, inn, len: to_samples(per, SR), from, per, sr: SR }
    }
    /// Lit la timeline par blocs, et rend le temps du contenu échantillon par échantillon.
    fn read(f: &[Fold], from: i64, len: usize, block: usize) -> Vec<(i64, bool, bool)> {
        let (mut v, mut c) = (vec![], from);
        while v.len() < len {
            for u in local(std::ptr::null(), c, block, f).iter() { for i in 0..u.len { v.push((u.t + if u.playing { i as i64 } else { 0 }, u.turn && i == 0, u.end && i + 1 == u.len)); } }
            c += block as i64;
        }
        v.truncate(len);
        v
    }
    #[test]
    fn period_stays_exact() {
        let (from, per) = (1.23457, 2.081345937039282);
        let f = [fold(from, 1e4, 1000, per)];
        for k in [1, 100, 1000] {
            let at = from + k as f64 * per;
            let v = read(&f, to_samples(at, SR) - 512, 1024, 512);
            let i = v.iter().position(|x| x.1 && x.0 == 1000).unwrap();
            assert!(((to_samples(at, SR) - 512 + i as i64) as f64 - at * SR).abs() <= 0.5 + 1e-6, "tour {k}");
        }
        // Jamais rien après OUT, ni avant IN une fois le groupe ouvert.
        for per in [0.0205001, 0.0204999, 0.020501] {
            let g = [fold(from, 3.0, 1000, per)];
            assert!(read(&g, g[0].start, 80000, 256).iter().all(|x| x.0 >= 1000 && x.0 < 1000 + g[0].len));
        }
    }
    #[test]
    fn same_time_at_any_block() {
        let f = [fold(-0.3, 4.0, -14400, 1.3000071), fold(0.1001, 0.9, 4900, 0.21337)];
        let a = read(&f, -20000, 230000, 512);
        for b in [32, 100, 4096] { assert!(a == read(&f, -20000, 230000, b), "bloc {b}"); }
    }
    #[test]
    fn held_note_ends_at_every_turn() {
        for per in [0.02, 0.0213337] {
            let f = [fold(0.0, 0.1, 0, per)];
            let e = crate::dsp::Envelope::new(0.0, 1.0, SR, 0.0, 0.0, 0, 0, 0.0, 0.0);
            let on = OPNote { t: 10.0 / SR, b: [0x90, 60, 100], pad: [0; 5] };
            let mut m = MidiClip { ev: vec![on, OPNote { t: 0.1875, b: [0x80, 60, 0], ..on }], start: 0.0, sr: SR, late: 0, grid: 0, edge: 0, cut: i64::MAX, looped: None, follow: Default::default(), held: Default::default(), src: 0, sent: None, passes: vec![], now: 0 };
            let (mut held, mut count) = (false, 0);
            for b in 0..100 {
                let mut out = Events::new(true);
                for u in local(std::ptr::null(), b * 64, 64, &f).iter() { m.render(u, &e, &mut out); }
                out.sort();
                for x in &out.v { let on = x.b[0] == 0x90; assert!(on != held, "bloc {b}"); held = on; count += on as i32; }
            }
            assert!(!held && count == 5, "{count}");
        }
    }
    /// Une longue prise : le journal part de là où elle a commencé, quel que soit le nombre de gestes posés depuis.
    #[test]
    fn journal_keeps_its_start() {
        let m = Map::new();
        for k in 0..1500 { m.push(Seg { clock: k * 10, time: 90000 + k * 10, playing: 1, ..Seg::default() }); }
        let mut at = [0i64; 8];
        assert_eq!((unsafe { op_map_journal(&m, 0, 15000, at.as_mut_ptr(), 4) }, at[0], at[1]), (1, 0, 90000));
    }
}
