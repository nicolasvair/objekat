//! Les longs fichiers son, lus par pages. Un fil de rendu n'ouvre ni ne lit jamais un fichier : il copie une page déjà là, ou la demande. Des fils à
//! part, trois par disque, lisent en avance ce que la timeline va jouer (`Look`), et ce qu'on leur réclame passe devant.
//!
//! Une page qui manque : un rendu l'attend ; la session, qui a de l'avance sur la carte, l'attend un peu ; le fil de la carte, jamais. Sinon c'est
//! du silence, compté.
use crate::clip::Warp;
use crate::map::{local, Fold, Map};
use crate::wait::{now_ticks, ticks_of_ms, Waiter};
use std::cell::UnsafeCell;
use std::collections::VecDeque;
use std::ffi::c_void;
use std::sync::atomic::{AtomicBool, AtomicI64, AtomicU32, AtomicU64, Ordering::*};
use std::sync::{Arc, Condvar, Mutex, OnceLock, Weak};

/// 1,4 s à 48 kHz, un demi-Mo en stéréo : assez pour qu'un disque dur ne passe pas son temps à chercher.
const PAGE: i64 = 65536;
/// Au-delà, les pages les plus anciennes s'en vont, sauf celles qui viennent de servir ; quatre fois plus, même celles-là.
/// `OP_STREAM_KEEP_MB` : un autre compte, pour les essais (0 = tout repart aussitôt).
fn budget() -> i64 { static B: OnceLock<i64> = OnceLock::new(); *B.get_or_init(|| std::env::var("OP_STREAM_KEEP_MB").ok().and_then(|x| x.parse().ok()).unwrap_or(128i64) << 20) }
const KEEP_MS: f64 = 5000.0;
/// Un disque qui vient d'échouer n'est pas réessayé tout de suite.
const RETRY_MS: f64 = 1000.0;
const THREADS: usize = 3;
/// Une attente sans fin, et aucune : `Clip::patience`.
pub const FOREVER: u64 = u64::MAX;

type ReadFn = extern "C" fn(*mut c_void, i64, i32, *const *mut f32) -> i32;
type DropFn = extern "C" fn(*mut c_void);

const EMPTY: u32 = 0;
const QUEUED: u32 = 1;
const LOADING: u32 = 2;
/// Au-dessus, le nombre de lecteurs en cours.
const READY: u32 = 3;
struct Page { state: AtomicU32, used: AtomicU64, data: UnsafeCell<Vec<f32>> }

pub struct Stream {
    pub frames: i64,
    pub ch: usize,
    pages: Vec<Page>,
    volume: &'static Volume,
    read: ReadFn,
    drop: DropFn,
    ctx: *mut c_void,
    /// Une lecture a échoué : silence, sans rien redemander avant cette heure.
    bad: AtomicU64,
    /// Une attente n'a pas suffi : on n'attend plus ce fichier tant qu'il n'a rien rendu.
    slow: AtomicBool,
    failed: AtomicU32,
}
unsafe impl Send for Stream {}
unsafe impl Sync for Stream {}

#[derive(Default)]
struct Queue { urgent: VecDeque<(Arc<Stream>, u32)>, ahead: VecDeque<(Arc<Stream>, u32)> }
/// Un disque lent ou parti ne retient que ses propres fichiers.
struct Volume { q: Mutex<Queue>, more: Condvar }

static VOLUMES: Mutex<Vec<(i64, &'static Volume)>> = Mutex::new(Vec::new());
static LOADED: Mutex<Vec<(Weak<Stream>, u32)>> = Mutex::new(Vec::new());
static BYTES: AtomicI64 = AtomicI64::new(0);
static READS: AtomicI64 = AtomicI64::new(0);
static FAILED: AtomicI64 = AtomicI64::new(0);
static LATE: AtomicI64 = AtomicI64::new(0);
fn waiter() -> &'static Waiter { static W: OnceLock<Waiter> = OnceLock::new(); W.get_or_init(|| Waiter::new(0)) }

fn volume(dev: i64) -> &'static Volume {
    let mut all = VOLUMES.lock().unwrap();
    if let Some((_, v)) = all.iter().find(|v| v.0 == dev) { return v; }
    let v: &'static Volume = Box::leak(Box::new(Volume { q: Mutex::default(), more: Condvar::new() }));
    for _ in 0..THREADS { std::thread::spawn(move || v.run()); }
    all.push((dev, v));
    v
}

impl Volume {
    fn run(&self) {
        #[cfg(target_os = "macos")]
        unsafe {
            extern "C" { fn pthread_set_qos_class_self_np(class: u32, rel: i32) -> i32; }
            pthread_set_qos_class_self_np(0x19, 0);      // USER_INITIATED
        }
        loop {
            let (s, k) = {
                let mut q = self.q.lock().unwrap();
                loop {
                    if let Some(x) = q.urgent.pop_front().or_else(|| q.ahead.pop_front()) { break x; }
                    q = self.more.wait(q).unwrap();
                }
            };
            s.load(k);
        }
    }
}

impl Stream {
    fn me(&self) -> Arc<Stream> { unsafe { Arc::increment_strong_count(self); Arc::from_raw(self) } }

    /// Demande une page. Jamais depuis le fil de la carte : la session demande pour lui.
    fn want(&self, k: usize, urgent: bool) {
        let p = &self.pages[k];
        let v = p.state.load(Acquire);
        if v >= LOADING || (v == QUEUED && !urgent) || self.bad.load(Relaxed) > now_ticks() { return; }
        let mut q = self.volume.q.lock().unwrap();
        if v == EMPTY && p.state.compare_exchange(EMPTY, QUEUED, AcqRel, Relaxed).is_err() { return; }
        // Déjà en file, mais loin : une seconde demande passe devant, la première ne trouvera plus rien à faire.
        if urgent { q.urgent.push_back((self.me(), k as u32)) } else { q.ahead.push_back((self.me(), k as u32)) }
        drop(q);
        self.volume.more.notify_one();
    }

    /// Fil de disque.
    fn load(self: Arc<Self>, k: u32) {
        let p = &self.pages[k as usize];
        if p.state.compare_exchange(QUEUED, LOADING, AcqRel, Relaxed).is_err() { return; }
        let from = k as i64 * PAGE;
        let n = PAGE.min(self.frames - from) as usize;
        let mut v = vec![0f32; n * self.ch];
        let at: Vec<*mut f32> = v.chunks_mut(n).map(|c| c.as_mut_ptr()).collect();
        let good = (self.read)(self.ctx, from, n as i32, at.as_ptr()) != 0;
        READS.fetch_add(1, Relaxed);
        if good {
            // Un NaN ou un infini dans le fichier passerait pour toujours dans l'état des effets.
            for x in &mut v { if !x.is_finite() { *x = 0.0; } }
            BYTES.fetch_add(4 * v.len() as i64, Relaxed);
            unsafe { *p.data.get() = v; }
            p.used.store(now_ticks(), Relaxed);
            self.slow.store(false, Relaxed);
            p.state.store(READY, Release);
        } else {
            FAILED.fetch_add(1, Relaxed);
            self.failed.fetch_add(1, Relaxed);
            self.bad.store(now_ticks() + ticks_of_ms(RETRY_MS), Relaxed);
            p.state.store(EMPTY, Release);
        }
        waiter().wake_all(&p.state, false);
        if good { trim((Arc::downgrade(&self), k)); }
    }

    fn pin(&self, k: usize, patience: u64) -> bool {
        let p = &self.pages[k];
        let mut asked = false;
        loop {
            let v = p.state.load(Acquire);
            if v >= READY {
                if p.state.compare_exchange_weak(v, v + 1, AcqRel, Relaxed).is_ok() { p.used.store(now_ticks(), Relaxed); return true; }
                continue;
            }
            if patience == 0 { LATE.fetch_add(1, Relaxed); return false; }
            if v == EMPTY || !asked { self.want(k, true); asked = true; }
            let now = now_ticks();
            let given_up = patience != FOREVER && (now >= patience || self.slow.load(Relaxed));
            if given_up || self.bad.load(Relaxed) > now {
                if given_up { self.slow.store(true, Relaxed); }
                LATE.fetch_add(1, Relaxed);
                return false;
            }
            let v = p.state.load(Acquire);
            if v < READY { waiter().wait_ticks(&p.state, v, if patience == FOREVER { ticks_of_ms(100.0) } else { patience - now }); }
        }
    }

    /// Copie `[from, from + n)`, entièrement dans le fichier, dans chaque canal de `out` à partir de `at`.
    pub unsafe fn copy(&self, from: i64, out: &mut [Vec<f32>], at: usize, n: usize, patience: u64) {
        let mut done = 0;
        while done < n {
            let x = from + done as i64;
            let (k, i) = ((x / PAGE) as usize, (x % PAGE) as usize);
            let m = (n - done).min(PAGE as usize - i);
            let good = self.pin(k, patience);
            for (c, o) in out.iter_mut().enumerate() {
                let o = &mut o[at + done..][..m];
                if good { let d = &*self.pages[k].data.get(); o.copy_from_slice(&d[c * (d.len() / self.ch) + i..][..m]); } else { o.fill(0.0); }
            }
            if good { self.pages[k].state.fetch_sub(1, Release); }
            done += m;
        }
    }

    /// Demande d'avance ce qui touche `[a, b)`. Rend combien de pages manquent encore.
    fn ask(&self, a: i64, b: i64) -> i32 {
        let (a, b) = (a.max(0), b.min(self.frames));
        if a >= b || self.bad.load(Relaxed) > now_ticks() { return 0; }
        let mut missing = 0;
        for k in a / PAGE..=(b - 1) / PAGE {
            let p = &self.pages[k as usize];
            if p.state.load(Acquire) >= READY { p.used.store(now_ticks(), Relaxed); } else { self.want(k as usize, false); missing += 1; }
        }
        missing
    }
}
impl Drop for Stream {
    fn drop(&mut self) {
        BYTES.fetch_sub(self.pages.iter_mut().map(|p| 4 * p.data.get_mut().len() as i64).sum(), Relaxed);
        (self.drop)(self.ctx);
    }
}

/// Une page de plus : les plus anciennes s'en vont si le compte est dépassé.
fn trim(new: (Weak<Stream>, u32)) {
    let most = budget();
    let mut all = LOADED.lock().unwrap();
    all.push(new);
    if BYTES.load(Relaxed) <= most { if all.len() % 256 == 0 { all.retain(|x| x.0.strong_count() > 0); } return; }
    let recent = now_ticks().saturating_sub(ticks_of_ms(KEEP_MS));
    // Celle qu'on vient de lire attend encore son lecteur : la jeter la ferait relire sans fin.
    let fresh = now_ticks().saturating_sub(ticks_of_ms(50.0));
    let mut old: Vec<(u64, Arc<Stream>, u32)> = vec![];
    all.retain(|(s, k)| { let Some(s) = s.upgrade() else { return false }; let t = s.pages[*k as usize].used.load(Relaxed); old.push((t, s, *k)); true });
    old.sort_by_key(|x| x.0);
    let mut gone = vec![];
    for (t, s, k) in &old {
        let bytes = BYTES.load(Relaxed);
        if bytes <= most || *t > fresh || (*t > recent && bytes <= 4 * most) { break; }
        let p = &s.pages[*k as usize];
        // Prise comme pour la charger : plus personne ne peut y entrer.
        if p.state.compare_exchange(READY, LOADING, AcqRel, Relaxed).is_err() { continue; }
        let v = std::mem::take(unsafe { &mut *p.data.get() });
        BYTES.fetch_sub(4 * v.len() as i64, Relaxed);
        p.state.store(EMPTY, Release);
        waiter().wake_all(&p.state, false);
        gone.push((Arc::as_ptr(s), *k));
    }
    if !gone.is_empty() { gone.sort(); all.retain(|(s, k)| gone.binary_search(&(s.as_ptr(), *k)).is_err()); }
    drop(all);      // `old` rend peut-être le dernier exemplaire d'un fichier : hors du verrou
}

/// Ce qu'il faut savoir d'un clip pour deviner ce qu'il va lire. Une copie : le nœud, lui, est à qui le joue.
pub struct Look {
    pub s: *const Stream, pub sr: f64, pub start: f64, pub offset: f64, pub speed: f64, pub warp: Option<Warp>, pub looped: Option<(i64, i64)>, pub rev: bool,
    pub edges: (i64, i64), pub lead: i64, pub folds: Vec<Fold>, pub around: i64,
}
impl Look {
    pub unsafe fn ask(&self, map: *const Map, clock: i64, span: usize, sr: f64) -> i32 {
        let (mut missing, mut done) = (0, 0);
        // Une boucle très courte remplit la table des morceaux : elle relit sans cesse les mêmes pages, quelques tours suffisent.
        for _ in 0..4 {
            let r = local(map, clock + self.lead + done as i64, span - done, &self.folds);
            for u in r.iter().filter(|u| u.playing) {
                let (a, b) = (u.t.max(self.edges.0), (u.t + u.len as i64).min(self.edges.1));
                if a < b { missing += self.range(self.place(a, sr) - self.around, self.place(b, sr) + self.around); }
            }
            done += r.covered().max(1);
            if done >= span { break; }
        }
        missing
    }
    fn place(&self, t: i64, sr: f64) -> i64 {
        let d = t as f64 / sr - self.start;
        ((self.offset + self.warp.as_ref().map_or(d * self.speed, |w| w.at(d).0)) * self.sr) as i64
    }
    unsafe fn range(&self, a: i64, b: i64) -> i32 {
        let s = &*self.s;
        let go = |a: i64, b: i64| if self.rev { s.ask(s.frames - b, s.frames - a) } else { s.ask(a, b) };
        let Some((i, o)) = self.looped else { return go(a, b) };
        let (len, n) = (o - i, b - a);
        if n >= len { return go(i, o); }
        let x = i + a.rem_euclid(len);
        if x + n <= o { go(x, x + n) } else { go(x, o) + go(i, i + x + n - o) }
    }
}

/// `ctx` est à nous dès maintenant : `drop` le rend, depuis n'importe quel fil, une fois la dernière lecture finie. `dev` : le disque.
#[no_mangle]
pub extern "C" fn op_stream_create(frames: i64, ch: i32, dev: i64, read: ReadFn, drop: DropFn, ctx: *mut c_void) -> *const Stream {
    let pages = (0..frames.div_ceil_page()).map(|_| Page { state: AtomicU32::new(EMPTY), used: AtomicU64::new(0), data: UnsafeCell::new(vec![]) }).collect();
    Arc::into_raw(Arc::new(Stream { frames, ch: ch as usize, pages, volume: volume(dev), read, drop, ctx, bad: AtomicU64::new(0), slow: AtomicBool::new(false), failed: AtomicU32::new(0) }))
}
trait Ceil { fn div_ceil_page(self) -> i64; }
impl Ceil for i64 { fn div_ceil_page(self) -> i64 { (self + PAGE - 1) / PAGE } }
#[no_mangle]
pub unsafe extern "C" fn op_stream_release(s: *const Stream) { drop(Arc::from_raw(s)); }
/// Combien de lectures ce fichier a refusées : un rendu qui en a vu une n'est pas bon.
#[no_mangle]
pub unsafe extern "C" fn op_stream_failed(s: *const Stream) -> u32 { (*s).failed.load(Relaxed) }
/// Octets en mémoire, pages lues, lectures refusées par le disque, pages remplacées par du silence.
#[no_mangle]
pub unsafe extern "C" fn op_stream_stats(out: *mut i64) { for (i, x) in [&BYTES, &READS, &FAILED, &LATE].into_iter().enumerate() { *out.add(i) = x.load(Relaxed); } }
