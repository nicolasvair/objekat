//! La table horloge → timeline. L'horloge ne recule jamais : elle compte les échantillons sortis de la carte. La
//! timeline, elle, s'arrête, saute et boucle. Tout le moteur avance sur l'horloge et ne lit la timeline qu'ici ; la
//! session (en avance), le trajet en direct et l'enregistrement regardent la même table, donc ne peuvent pas diverger.
//!
//! Un geste de transport = un segment. Une boucle est DANS le segment : ses tours se calculent, ils ne s'inscrivent pas.
//! Le dernier segment posé gagne sur ceux d'avant, à partir de son horloge : reculer pour rejouer ce qui était prêt
//! d'avance se fait en posant un segment plus tôt.
use std::cell::UnsafeCell;
use std::sync::atomic::{AtomicU64, Ordering::*};

#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct Seg { pub clock: i64, pub time: i64, pub loop_in: i64, pub loop_out: i64, pub playing: i32, pub pad: i32 }

/// Un morceau de bloc où la timeline avance d'un trait. À l'arrêt, `t` est la même pour tout le morceau.
#[derive(Clone, Copy, Default)]
pub struct Run { pub off: usize, pub len: usize, pub t: i64, pub playing: bool, pub seg: u64 }

pub struct Runs { a: [Run; 16], n: usize }
impl std::ops::Deref for Runs { type Target = [Run]; fn deref(&self) -> &[Run] { &self.a[..self.n] } }

const LEN: usize = 256;
pub struct Map { segs: [UnsafeCell<Seg>; LEN], count: AtomicU64 }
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
    fn new() -> Self { Map { segs: std::array::from_fn(|_| UnsafeCell::new(Seg::default())), count: AtomicU64::new(0) } }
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
            r.a[r.n] = Run { off: off as usize, len: len as usize, t, playing: s.playing != 0, seg };
            r.n += 1;
            off += len;
        }
        r
    }
}

/// Sans table (rendu d'une traite), la timeline EST l'horloge.
pub fn runs(m: *const Map, c: i64, n: usize) -> Runs {
    if let Some(m) = unsafe { m.as_ref() } { return m.runs(c, n as i64); }
    let mut r = Runs { a: Default::default(), n: 1 };
    r.a[0] = Run { off: 0, len: n, t: c, playing: true, seg: 0 };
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
