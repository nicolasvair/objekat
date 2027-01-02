//! Prototype du moteur Rust d'Objekat : le graphe et son ordonnancement. Aucune dépendance.
//!
//! L'idée centrale est l'AVANCE. Un objet lu connaît son futur : au lieu de retarder tout le monde
//! pour s'aligner sur la chaîne la plus lente, chaque nœud lit sa source en avance d'exactement la
//! latence qu'il y a après lui. La sortie n'a donc aucun retard. La même règle porte la sandbox :
//! une chaîne isolée est un traitement d'un bloc de latence de plus, sans attente pendant le bloc.
//!
//! `op_process` et les fils n'allouent pas, ne prennent aucun verrou.
use std::cell::UnsafeCell;
use std::ffi::c_void;
use std::sync::atomic::{AtomicBool, AtomicI32, AtomicI64, AtomicPtr, AtomicU32, AtomicU64, Ordering::*};
use std::sync::Arc;
use std::thread::JoinHandle;

mod auto;
mod clip;
mod disk;
mod dsp;
mod map;
mod meter;
mod midi;
mod morph;
mod rec;
#[cfg_attr(not(target_os = "macos"), path = "wait_ailleurs.rs")]
mod wait;
use auto::{ticks, ticks_in, Auto, OPCurve, OPTick, DB, PAN, PARAMS, TICKS};
use clip::{Clip, OPKnot, Phases, Source, Table, Warp};
use dsp::{pan_gains, Compressor, Envelope, Ramp};
use map::{local, Fold, Map, Runs};
use meter::Meter;
use midi::{Events, Follow, MidiClip, MidiIn, OPMidi, OPNote, OPPass, Player, Post};
use wait::{now_ticks, relax, Waiter};

/// Ce que prend l'app Rust, qui compile ce moteur comme une bibliothèque (rust/moteur). L'app Swift passe par les symboles C (objproto.h).
pub mod api {
    pub use crate::auto::{op_curve_value, OPCurve, OPPoint, OPTick};
    pub use crate::clip::{op_warp_source, OPKnot};
    pub use crate::disk::{op_stream_create, op_stream_failed, op_stream_release};
    pub use crate::disk::op_stream_stats;
    pub use crate::map::{op_map_create, op_map_destroy, op_map_push, op_map_time, Map, Seg};
    pub use crate::meter::{op_meter_create, op_meter_destroy, op_meter_on, op_meter_read, Meter};
    pub use crate::midi::{OPMidi, OPNote, OPPass};
    pub use crate::morph::{op_morph, op_morph_end, op_morph_prepare};
    pub use crate::{op_handoff, op_node_lead, op_output, op_ring_create, op_ring_destroy, op_ring_missed, op_ring_rewind, op_set_ring, Ring};
    pub use crate::{op_create, op_destroy, op_prefetch, op_preroll, op_process, op_set_map, Engine, OPConfig, OPFold, OPFx, OPNode, OPSend, OPSource};
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct OPSource { pub ch: [*const f32; 2], pub frames: i64, pub sr: f64, pub stream: *const disk::Stream }
#[repr(C)]
#[derive(Clone, Copy)]
pub struct OPFx { pub kind: i32, pub id: i32, pub latency: i32, pub host: i32, pub slot: i32, pub p: [f32; 6], pub voices: *const OPFx, pub counts: *const i32, pub num_voices: i32, pub num_curves: i32, pub curves: *const OPCurve, pub lags: *const i32, pub num_lags: i32, pub key: i32, pub print: u64,
    pub meter: *const Meter, pub ear_in: *mut c_void, pub ear_out: *mut c_void, pub ear_gain: f32, pub _pad: i32 }
const RACK: i32 = 5;
#[repr(C)]
#[derive(Clone, Copy)]
pub struct OPNode {
    pub kind: i32, pub parent: i32, pub start: f64, pub duration: f64, pub source: i32, pub muted: i32, pub offset: f64, pub speed: f64,
    pub loop_in: f64, pub loop_out: f64, pub fade_in: f64, pub fade_out: f64, pub curve_in: i32, pub curve_out: i32,
    pub bend_in: f32, pub bend_out: f32, pub gain_db: f32, pub pan: f32, pub fx: *const OPFx, pub num_fx: i32, pub lead: i32, pub channels: i32, pub key: i32, pub midi: *const OPNote, pub num_midi: i32, pub num_curves: i32, pub curves: *const OPCurve,
    pub warp: *const OPKnot, pub num_warp: i32, pub reversed: i32, pub folds: *const OPFold, pub num_folds: i32, pub meter_pre: i32, pub print: u64, pub meter: *const Meter,
    pub passes: *const OPPass, pub num_passes: i32, pub _pad: i32,
}
/// Un groupe borné vu par son contenu : ses bords sur sa timeline, et la boucle (vide = aucune) dans le temps du contenu.
#[repr(C)]
#[derive(Clone, Copy)]
pub struct OPFold { pub start: f64, pub end: f64, pub loop_in: f64, pub loop_out: f64 }
#[repr(C)]
#[derive(Clone, Copy)]
pub struct OPSend { pub from: i32, pub to: i32, pub tap: i32, pub level_db: f32, pub curve: *const OPCurve, pub mark: i32, pub bare: i32, pub key: i32, pub _pad: i32, pub print: u64 }
#[repr(C)]
#[derive(Clone, Copy)]
pub struct OPSlot { pub sreq: *const AtomicU32, pub sdone: *const AtomicU32, pub input: [*mut f32; 2], pub output: [*const f32; 2], pub side: [*mut f32; 2], pub ticks: *mut OPTick, pub num_ticks: *mut i32, pub midi: *mut OPMidi, pub num_midi: *mut i32 }
/// La place des messages d'un bloc dans l'emplacement partagé avec un hôte.
const POST: usize = 2048;
#[repr(C)]
#[derive(Clone, Copy)]
pub struct OPHost { pub req: *const AtomicU32, pub dead: *const AtomicI32, pub slots: *const OPSlot, pub num_slots: i32, pub _pad: i32 }
type ProcessFn = extern "C" fn(*mut c_void, i32, *const *mut f32, *const *const f32, i32, *const OPMidi, i32, *const OPTick, i32, i64, i32);
/// Une oreille autour d'un effet (la sonie de ce qui entre et de ce qui sort) : (oreille, après ?, gain à défaire, canaux, taille).
type EarFn = Option<unsafe extern "C" fn(*mut c_void, i32, f32, *const *const f32, i32)>;
type ThreadFn = extern "C" fn(*mut c_void, i32);
#[repr(C)]
#[derive(Clone, Copy)]
pub struct OPConfig {
    pub sr: f64, pub block: i32, pub workers: i32, pub spin: i32, pub offline: i32, pub compat: i32,
    pub nodes: *const OPNode, pub sends: *const OPSend, pub sources: *const OPSource, pub hosts: *const OPHost,
    pub num_nodes: i32, pub num_sends: i32, pub num_sources: i32, pub num_hosts: i32,
    pub sinc: *const f32, pub sinc_len: i32, pub sinc_inc: i32,
    pub ctx: *mut c_void, pub process: ProcessFn, pub thread_start: ThreadFn, pub thread_stop: ThreadFn, pub ear: EarFn,
}

const CLIP: i32 = 0;
const GROUP: i32 = 1;
const STEM: i32 = 3;
const FEED: i32 = 5;
const INPUT: i32 = 6;
/// Un clip MIDI, et le clavier en direct : ils ne sortent pas de son, mais des messages pour l'instrument au-dessus.
const MIDI: i32 = 7;
const KEYS: i32 = 8;
const SEND: i32 = 9;
const MARK: i32 = 6;
const TAP_INPUT: i32 = 0;
const TAP_POST: i32 = 2;
const TAP_MARK: i32 = 3;
const GAIN_RAMP: f64 = 0.05;

type Stereo = [Vec<f32>; 2];

/// Passage du gros bloc au petit : un anneau indexé par l'horloge, qui ne recule jamais (la timeline, elle, boucle). La session écrit en avance,
/// le trajet en direct lit et n'attend JAMAIS : ce qui manque est du silence, compté.
pub struct Ring { c: [Vec<UnsafeCell<f32>>; 2], end: Pad<AtomicI64>, floor: AtomicI64, missed: AtomicU32 }
unsafe impl Sync for Ring {}
impl Ring {
    unsafe fn write(&self, pos: i64, b: Option<&Stereo>, n: usize) {
        let m = self.c[0].len() - 1;
        let from = (self.floor.load(Relaxed) - pos).clamp(0, n as i64) as usize;
        for c in 0..2 { for i in from..n { *self.c[c][(pos + i as i64) as usize & m].get() = b.map_or(0.0, |b| b[c][i]); } }
        self.end.0.store((pos + n as i64).max(self.floor.load(Relaxed)), Release);
    }
    unsafe fn read(&self, pos: i64, l: &mut [f32], r: &mut [f32]) -> bool {
        let (m, end) = (self.c[0].len() - 1, self.end.0.load(Acquire));
        // Pas encore écrit, ou déjà recouvert.
        if pos + l.len() as i64 > end || pos < end - self.c[0].len() as i64 { self.missed.fetch_add(1, Relaxed); return false; }
        for (c, d) in [l, r].into_iter().enumerate() { for (i, d) in d.iter_mut().enumerate() { *d = *self.c[c][(pos + i as i64) as usize & m].get(); } }
        true
    }
    /// Un anneau neuf prend la suite d'un autre : ce que celui-ci tient déjà à partir de `pos`. Personne d'autre n'écrit, le neuf n'est pas encore lu.
    unsafe fn follow(&self, o: &Ring, pos: i64) {
        let end = o.end.0.load(Acquire).min(pos + self.c[0].len().min(o.c[0].len()) as i64);
        if end <= pos { return; }
        for (x, y) in self.c.iter().zip(&o.c) { for p in pos..end { *x[p as usize & (x.len() - 1)].get() = *y[p as usize & (y.len() - 1)].get(); } }
        self.end.0.store(end, Release);
    }
}
#[no_mangle]
pub extern "C" fn op_ring_create(len: i32) -> *mut Ring {
    let v = || (0..(len as usize).next_power_of_two()).map(|_| UnsafeCell::new(0.0)).collect();
    Box::into_raw(Box::new(Ring { c: [v(), v()], end: Pad(AtomicI64::new(i64::MIN / 2)), floor: AtomicI64::new(i64::MIN / 2), missed: AtomicU32::new(0) }))
}
#[no_mangle]
pub unsafe extern "C" fn op_ring_missed(r: *const Ring) -> u32 { (*r).missed.load(Relaxed) }
/// Un geste de transport refait ce qui était prêt d'avance : l'anneau oublie tout à partir de `clock`, garde ce qui précède.
#[no_mangle]
pub unsafe extern "C" fn op_ring_rewind(r: *const Ring, clock: i64) {
    let r = &*r;
    let (end, len) = (r.end.0.load(Relaxed), r.c[0].len() as i64);
    // Un geste prévu plus loin que ce qui est prêt laisse un trou : ce qui le précède s'éteint, puis du silence. Sinon l'anneau y resservirait le son d'un tour plus tôt.
    if end < clock && end > i64::MIN / 4 {
        for c in &r.c {
            for k in 1..=256i64 { *c[((end - k) & (len - 1)) as usize].get() *= (k - 1) as f32 / 256.0; }
            for p in end.max(clock - len)..clock { *c[(p & (len - 1)) as usize].get() = 0.0; }
        }
    }
    r.floor.store(clock, Relaxed);
    r.end.0.store(clock, Release);
}
#[no_mangle]
pub unsafe extern "C" fn op_ring_destroy(r: *mut Ring) { drop(Box::from_raw(r)); }
/// Un FEED lit l'anneau, tout autre nœud y dépose sa sortie. À poser avant le premier bloc.
#[no_mangle]
pub unsafe extern "C" fn op_set_ring(e: *mut Engine, node: i32, r: *const Ring) { let s: &Shared = &(*e).s; (*s.nodes[node as usize].get()).ring = r; }
/// Le clavier que ce nœud écoute.
#[no_mangle]
pub unsafe extern "C" fn op_set_keys(e: *mut Engine, node: i32, m: *const MidiIn) { let s: &Shared = &(*e).s; (*s.nodes[node as usize].get()).keys = m; }
/// La table horloge → timeline, partagée entre moteurs. À poser avant le premier bloc.
#[no_mangle]
pub unsafe extern "C" fn op_set_map(e: *mut Engine, m: *const Map) { let s: &Shared = &(*e).s; s.map.store(m as *mut Map, Release); }
/// L'entrée en direct du bloc à venir : tous les canaux de la carte (le fil audio, juste avant `op_process`).
#[no_mangle]
pub unsafe extern "C" fn op_set_input(e: *mut Engine, ch: *const *const f32) { let s: &Shared = &(*e).s; s.input.store(ch as *mut *const f32, Relaxed); }
/// L'avance à laquelle un nœud lit ses sources : celle de l'anneau qui l'alimente.
#[no_mangle]
pub unsafe extern "C" fn op_node_lead(e: *mut Engine, node: i32) -> i32 { let s: &Shared = &(*e).s; let n = &*s.nodes[node as usize].get(); (n.lout + n.lat) as i32 }

/// Une sortie de nœud (la principale, puis une par envoi). `silent` : rien à additionner.
struct Out { buf: Stereo, silent: bool }

/// Retard d'une arête : quand un nœud alimente deux destinations qui n'ont pas la même avance.
struct Delay { n: usize, ring: Stereo, at: usize, next_pos: i64, quiet: usize }

/// `rise` : elle est neuve, et monte le temps du raccord (morph.rs).
struct Edge { from: usize, out: usize, delay: Option<Delay>, key: i32, side: Option<usize>, ahead: i64, rise: bool,
    /// Elle est neuve parce que sa source n'est plus muette : elle rouvre en 5 ms, pas le temps du raccord.
    quick: bool,
    /// La même arête, dans l'ancien graphe, avec un autre retard (nul : aucun).
    was: Option<*mut Delay> }

/// Ce qui, dans un nœud, ne peut pas changer sans raccord.
#[derive(Clone, Copy, PartialEq)]
struct Shape { print: u64, lout: i64, lat: i64 }
const NORMAL: i32 = 0;
/// Un bloc de plus de l'ancien graphe. Amorçage du neuf : ni clavier, ni notes, ni anneau lu.
const EXTRA: i32 = 1;
const PRIME: i32 = 2;

enum Fx {
    Plugin(i32),
    /// Rend dans un tampon à part, ajouté au contenu : un instrument écrase ce qu'on lui tend.
    Instrument(i32, Stereo),
    Comp(Compressor),
    /// Chaîne isolée. `asked` : le bloc confié à l'hôte, dont on lira la réponse au bloc suivant.
    Remote { host: usize, slot: OPSlot, asked: Option<i64>, muted: bool, post: Option<Post> },
    Gain([Ramp; 2]),
    /// Un seul canal sur les deux côtés : 1 gauche, 2 droite, 3 somme.
    Pick(i32),
    /// Des chaînes en parallèle, additionnées. La plus lente ne retarde pas la sortie du rack : les autres l'attendent.
    Rack { voices: Vec<Voice>, sum: Stereo },
    /// Un envoi part d'ici.
    Mark,
}

/// Un effet dans sa chaîne : sa latence, ce qui le pilote, et (plugins) le retard de lecture de chaque plugin automatisé.
struct Slot { fx: Fx, print: u64, lat: i64, auto: Option<Auto>, lags: Vec<i32>,
    /// Son entrée latérale, dans `Node::sides`.
    side: Option<usize>,
    /// `compat` : Tracktion coupe ses tranches sur le bloc de SORTIE, donc décalées de la latence déjà traversée.
    phase: Option<i64>,
    meter: *const Meter, ears: [*mut c_void; 2], ear_gain: f32 }

struct Voice { fx: Vec<Slot>, delay: Option<Delay>, buf: Stereo }

fn voices_of(f: &OPFx) -> Vec<&'static [OPFx]> {
    if f.kind != RACK || f.num_voices == 0 { return vec![]; }
    let mut at = f.voices;
    unsafe { std::slice::from_raw_parts(f.counts, f.num_voices as usize) }.iter().map(|&n| {
        let v = if n == 0 { &[][..] } else { unsafe { std::slice::from_raw_parts(at, n as usize) } };
        at = at.wrapping_add(n as usize);
        v
    }).collect()
}

/// Un instrument dans la chaîne, ou en tête d'une de ses branches.
fn plays(fx: &[OPFx]) -> bool { fx.iter().any(|f| f.kind == 2 || voices_of(f).into_iter().any(plays)) }

fn latency_of(fx: &[OPFx], n: usize) -> i64 {
    fx.iter().map(|f| if f.kind == RACK { voices_of(f).into_iter().map(|v| latency_of(v, n)).max().unwrap_or(0) }
                      else { f.latency as i64 + if f.host >= 0 { n as i64 } else { 0 } }).sum()
}

/// La latence traversée avant l'effet qui porte cette clé (`mark` faux), ou avant ce marqueur.
fn before(fx: &[OPFx], id: i32, mark: bool, n: usize) -> Option<i64> {
    let mut at = 0;
    for f in fx {
        if if mark { f.kind == MARK && f.id == id } else { f.key == id } { return Some(at); }
        for v in voices_of(f) { if let Some(x) = before(v, id, mark, n) { return Some(at + x); } }
        at += latency_of(std::slice::from_ref(f), n);
    }
    None
}

fn behind(f: &[OPFx], s: &OPSend, n: usize) -> i64 { match s.tap { TAP_INPUT => 0, TAP_MARK => before(f, s.mark, true, n).expect("marqueur"), _ => latency_of(f, n) } }
fn ahead(f: &[OPFx], s: &OPSend, n: usize) -> i64 { if s.key > 0 { before(f, s.key, false, n).expect("clé") } else { 0 } }

/// Le retard que prend, jusqu'à la sortie, ce qui entre dans `node` : les plugins traversés, par le plus long de ses chemins. Le même calcul que l'avance de
/// `op_create`, sans rien créer. `worst` reçoit l'effet qui en ajoute le plus (son `id`, -1 s'il n'y en a pas) et combien.
#[no_mangle]
pub unsafe extern "C" fn op_reach(nodes: *const OPNode, num_nodes: i32, sends: *const OPSend, num_sends: i32, node: i32, worst: *mut i32) -> i32 {
    fn sl<'a, T>(p: *const T, n: i32) -> &'a [T] { if n == 0 { &[] } else { unsafe { std::slice::from_raw_parts(p, n as usize) } } }
    let (nodes, sends) = (sl(nodes, num_nodes), sl(sends, num_sends));
    let fx = |i: usize| sl(nodes[i].fx, nodes[i].num_fx);
    struct Way { lout: i64, next: Option<usize> }
    fn way(i: usize, nodes: &[OPNode], sends: &[OPSend], fx: &dyn Fn(usize) -> &'static [OPFx], seen: &mut Vec<Option<Way>>) -> i64 {
        if let Some(w) = &seen[i] { return w.lout; }
        let mut w = Way { lout: 0, next: None };
        if nodes[i].parent >= 0 { let p = nodes[i].parent as usize; w = Way { lout: way(p, nodes, sends, fx, seen) + latency_of(fx(p), 0), next: Some(p) }; }
        for s in sends.iter().filter(|s| s.from as usize == i) {
            let t = s.to as usize;
            let x = way(t, nodes, sends, fx, seen) + latency_of(fx(t), 0) - ahead(fx(t), s, 0) - (latency_of(fx(i), 0) - behind(fx(i), s, 0));
            if x > w.lout { w = Way { lout: x, next: Some(t) }; }
        }
        let l = w.lout;
        seen[i] = Some(w);
        l
    }
    fn heaviest(fx: &[OPFx], best: &mut (i32, i32)) {
        for f in fx {
            if f.kind == RACK { if let Some(v) = voices_of(f).into_iter().max_by_key(|v| latency_of(v, 0)) { heaviest(v, best); } }
            else if f.latency > best.1 { *best = (f.id, f.latency); }
        }
    }
    let mut seen: Vec<Option<Way>> = (0..nodes.len()).map(|_| None).collect();
    let total = way(node as usize, nodes, sends, &fx, &mut seen) + latency_of(fx(node as usize), 0);
    let (mut best, mut at) = ((-1, 0), Some(node as usize));
    while let Some(i) = at { heaviest(fx(i), &mut best); at = seen[i].as_ref().and_then(|w| w.next); }
    (*worst, *worst.add(1)) = best;
    total as i32
}

unsafe fn build_fx(fx: &[OPFx], sides: &[i32], hosts: &[OPHost], sr: f64, n: usize, opens: i64, mut phase: Option<i64>) -> Vec<Slot> {
    fx.iter().map(|f| {
        let entry = phase;
        phase = phase.map(|p| p - latency_of(std::slice::from_ref(f), 0)); let fx = match (f.host, f.kind) {
        (h, _) if h >= 0 => Fx::Remote { host: h as usize, slot: *hosts[h as usize].slots.add(f.slot as usize), asked: None, muted: false, post: (f.kind == 2).then(Post::new) },
        (_, 1) => Fx::Comp(Compressor::new(f.p, sr)),
        (_, 2) => Fx::Instrument(f.id, stereo(n)),
        (_, 3) => { let g = if f.p[2] != 0.0 { (0.0, 0.0) } else { pan_gains(f.p[0], f.p[1]) }; Fx::Gain([Ramp::new(g.0), Ramp::new(g.1)]) }
        (_, 4) => Fx::Pick(f.id),
        (_, MARK) => Fx::Mark,
        (_, RACK) => {
            let worst = latency_of(std::slice::from_ref(f), n);
            Fx::Rack { sum: stereo(n), voices: voices_of(f).into_iter().map(|v| {
                let d = (worst - latency_of(v, n)) as usize;
                Voice { fx: build_fx(v, sides, hosts, sr, n, opens, entry), delay: (d > 0).then(|| Delay::new(d, n)), buf: stereo(n) }
            }).collect() }
        }
        _ => Fx::Plugin(f.id),
        };
        let mut auto = if f.num_curves > 0 { Auto::new(std::slice::from_raw_parts(f.curves, f.num_curves as usize), f.p, false, sr, auto::grid(sr), opens) } else { None };
        let lags = if f.num_lags > 0 { std::slice::from_raw_parts(f.lags, f.num_lags as usize).to_vec() } else { vec![] };
        if let (Some(a), Some(p)) = (&mut auto, phase) { a.phase = p; a.snap = n as i64; }
        Slot { fx, print: f.print, lat: latency_of(std::slice::from_ref(f), n), auto, lags, phase: entry, meter: f.meter, ears: [f.ear_in, f.ear_out], ear_gain: f.ear_gain, side: sides.iter().position(|&k| k == f.key && k > 0) }
    }).collect()
}

fn adopt_fx(a: &mut [Slot], b: &[Slot], clock: i64) {
    for (x, y) in a.iter_mut().zip(b) {
        if let (Some(x), Some(y)) = (&mut x.auto, &y.auto) { x.resume(y); }
        match (&mut x.fx, &y.fx) {
            (Fx::Comp(x), Fx::Comp(y)) => x.resume(y),
            (Fx::Gain(x), Fx::Gain(y)) => for (x, y) in x.iter_mut().zip(y) { let want = x.target(); *x = *y; x.set(want, 960); },
            (Fx::Rack { voices: x, .. }, Fx::Rack { voices: y, .. }) => for (x, y) in x.iter_mut().zip(y) {
                adopt_fx(&mut x.fx, &y.fx, clock);
                if let (Some(x), Some(y)) = (&mut x.delay, &y.delay) { x.adopt(y, clock); }
            },
            _ => {}
        }
    }
}

/// `at` : combien d'effets l'envoi a derrière lui. `bare` : ni fenêtre ni niveau, un nœud SEND s'en charge.
struct Tap { print: u64, kind: i32, at: usize, bare: bool, level: Ramp, auto: Option<Auto> }

struct Node {
    kind: i32,
    lout: i64,
    lat: i64,
    slack: i64,
    muted: bool,
    /// Entendu par ses seuls envois : sa sortie directe est coupée, après toutes ses prises (le solo d'un aux).
    dry_off: bool,
    /// Tourne aussi transport arrêté : en aval d'une entrée, ou bus sans fin.
    always: bool,
    env: Option<Envelope>,
    folds: Vec<Fold>,
    clip: Option<Clip>,
    edges: Vec<Edge>,
    /// Ce que reçoivent les entrées latérales de ses effets : une clé chacune.
    sides: Vec<Stereo>,
    fx: Vec<Slot>,
    gain: [Ramp; 2],
    auto: Option<Auto>,
    taps: Vec<Tap>,
    outs: Vec<Out>,
    lost: bool,
    ring: *const Ring,
    /// Une entrée : son premier canal sur la carte, et combien.
    input: (usize, usize),
    notes: Option<MidiClip>,
    keys: *const MidiIn,
    /// Messages reçus ou produits ce bloc-ci, et ceux donnés à l'instrument.
    events: Events,
    played: Events,
    player: Option<Player>,
    /// `compat` : la fenêtre des notes, ouverte dès le bloc de Tracktion.
    gate: Option<Envelope>,
    fade: Option<Box<morph::Fade>>,
    /// Notes à éteindre au prochain bloc : leur clip n'est plus là.
    release: Vec<(u32, midi::Held)>,
    /// Le bloc de cette horloge est déjà dans ses sorties.
    replay: i64,
    /// Un plugin qu'on cesse d'appeler garde sa traîne et la rejouerait au retour : le nœud tourne encore jusqu'à ce qu'elle se taise.
    /// `loud` : la dernière horloge où il s'entendait, `until` : au plus tard (un plugin qui souffle ne se tait jamais).
    tail: Option<Tail>,
    /// Jusqu'où il a tourné. Un volume changé pendant qu'il dormait est à sa valeur au réveil, il n'y glisse pas. Pas en aval d'une entrée : une écoute s'ouvre en fondu.
    ran: i64,
    /// La crête de ce qui sort de lui ; après son gain, ou avant si `meter_pre`.
    meter: *const Meter,
    meter_pre: bool,
}
#[derive(Clone, Copy)]
struct Tail { loud: i64, until: i64 }
const TAIL_QUIET: f64 = 2.0;
const TAIL_MOST: f64 = 30.0;
const TAIL_FLOOR: f32 = 1e-5;
impl Tail { fn rings(&self, pos: i64, sr: f64) -> bool { pos < self.until && pos < self.loud + (TAIL_QUIET * sr) as i64 } }
fn land(fx: &mut [Slot]) {
    for s in fx { match &mut s.fx { Fx::Gain(g) if s.auto.is_none() => for x in g { x.land(); }, Fx::Rack { voices, .. } => for v in voices { land(&mut v.fx); }, _ => {} } }
}
fn has_plugin(fx: &[Slot]) -> bool {
    fx.iter().any(|s| match &s.fx { Fx::Plugin(_) | Fx::Instrument(..) | Fx::Remote { .. } => true, Fx::Rack { voices, .. } => voices.iter().any(|v| has_plugin(&v.fx)), _ => false })
}

#[repr(align(64))]
struct Pad<T>(T);

struct Shared {
    sr: f64,
    n: usize,
    spin: i32,
    offline: bool,
    compat: bool,
    ctx: *mut c_void,
    process: ProcessFn,
    thread_start: ThreadFn,
    thread_stop: ThreadFn,
    ear: EarFn,
    waiter: Waiter,
    /// Un nœud n'est touché que par le fil qui a pris sa tâche ; ses lecteurs passent après lui.
    nodes: Vec<UnsafeCell<Node>>,
    order: Vec<usize>,
    consumers: Vec<Vec<usize>>,
    parent: Vec<usize>,
    pending: Vec<AtomicI32>,
    active: Vec<AtomicBool>,
    gains: Vec<[AtomicU32; 2]>,
    hosts: Vec<OPHost>,
    dirty: Vec<AtomicBool>,
    /// File des tâches prêtes : indices croissants, jamais remis à zéro, donc pas d'ABA.
    ready: Vec<AtomicU64>,
    head: Pad<AtomicU64>,
    tail: Pad<AtomicU64>,
    signal: Pad<AtomicU32>,
    idle: Pad<AtomicI32>,
    remaining: Pad<AtomicI32>,
    misses: Pad<AtomicI32>,
    pos: AtomicU64,
    deadline: AtomicU64,
    quit: AtomicBool,
    root: usize,
    input: AtomicPtr<*const f32>,
    /// (clé / 2, nœud), triés : retrouver le même nœud dans un autre moteur.
    keys: Vec<(i32, usize)>,
    key: Vec<i32>,
    map: AtomicPtr<Map>,
    shape: Vec<Shape>,
    /// Les arêtes de chaque nœud : source, sortie, entrée latérale, retard.
    ins: Vec<Vec<(usize, usize, Option<usize>, i64)>>,
    morph: UnsafeCell<Option<Box<morph::Morph>>>,
    mode: AtomicI32,
    /// Les clips dont le son vient du disque, et jusqu'à quand attendre une page, pour le bloc en cours.
    looks: Vec<disk::Look>,
    patience: AtomicU64,
    waits: bool,
}
unsafe impl Sync for Shared {}
unsafe impl Send for Shared {}

pub struct Engine { s: Arc<Shared>, threads: Vec<JoinHandle<()>>, preroll: i32 }

fn stereo(n: usize) -> Stereo { [vec![0.0; n], vec![0.0; n]] }

fn add(d: &mut [f32], s: &[f32]) {
    for (d, s) in d.iter_mut().zip(s) { *d += *s; }
}

impl Delay {
    fn new(n: usize, block: usize) -> Self {
        Delay { n, ring: stereo(n + block), at: 0, next_pos: i64::MIN, quiet: usize::MAX / 2 }
    }
    /// Reprend ce qu'une autre ligne, au moins aussi longue mais peut-être d'un autre bloc, contient à cette horloge.
    fn adopt(&mut self, y: &Delay, clock: i64) {
        if self.n > y.n || y.next_pos != clock { return; }
        let (lx, ly) = (self.ring[0].len(), y.ring[0].len());
        for c in 0..2 { for q in 1..=self.n { self.ring[c][(self.at + lx - q) % lx] = y.ring[c][(y.at + ly - q) % ly]; } }
        self.next_pos = clock;
        self.quiet = y.quiet.saturating_sub(y.n - self.n);
    }
    /// Ajoute à `d` la source retardée. `src` None = silence. Rend faux si rien n'a été ajouté.
    fn run(&mut self, pos: i64, src: Option<&Stereo>, d: [&mut [f32]; 2]) -> bool {
        let (len, n) = (self.ring[0].len(), d[0].len());
        if self.next_pos != pos {
            for r in &mut self.ring { r.fill(0.0); }
            self.quiet = usize::MAX / 2;
        }
        self.next_pos = pos + n as i64;
        self.quiet = if src.is_some() { 0 } else { self.quiet.saturating_add(n) };
        let audible = self.quiet <= self.n + n;
        for (c, d) in d.into_iter().enumerate() {
            let r = &mut self.ring[c];
            for i in 0..n {
                let w = (self.at + i) % len;
                r[w] = src.map_or(0.0, |s| s[c][i]);
                if audible { d[i] += r[(self.at + i + len - self.n) % len]; }
            }
        }
        self.at = (self.at + n) % len;
        audible
    }
}

impl Shared {
    unsafe fn run_node(&self, i: usize) {
        let nd = &mut *self.nodes[i].get();
        let (n, sr) = (self.n, self.sr);
        let pos = self.pos.load(Relaxed) as i64;
        let mode = self.mode.load(Relaxed);
        if nd.replay == pos && mode == NORMAL {
            nd.replay = i64::MIN;
            // Une arête neuve ne s'entend qu'au bloc suivant, mais son retard se remplit déjà.
            if let Some(f) = &mut nd.fade { for e in nd.edges.iter_mut().filter(|e| e.rise) { if let Some(x) = &mut e.delay {
                let from: &Node = &*self.nodes[e.from].get();
                let o = &from.outs[e.out];
                let [a, b] = &mut f.tmp;
                x.run(pos, (self.active[e.from].load(Relaxed) && !o.silent).then_some(&o.buf), [a, b]);
            } } }
            if nd.kind != FEED && !nd.ring.is_null() { (*nd.ring).write(pos + nd.lout, (!nd.outs[0].silent).then_some(&nd.outs[0].buf), n); }
            return;
        }
        let slept = mode == NORMAL && !nd.always && pos - nd.ran >= (GAIN_RAMP * sr) as i64;
        if mode == NORMAL { nd.ran = pos + n as i64; }
        if slept { land(&mut nd.fx); for t in nd.taps.iter_mut().filter(|t| t.auto.is_none()) { t.level.land(); } }
        let mut fade = nd.fade.take();
        let fading = mode == NORMAL && fade.as_mut().is_some_and(|f| f.step(pos, n));
        // Horloges de l'entrée et de la sortie du nœud, et ce que la timeline y fait.
        let t_out = pos + nd.lout;
        let t_in = t_out + nd.lat;
        let map = self.map.load(Acquire);
        let (r_in, r_out): (Runs, Runs) = (local(map, t_in, n, &nd.folds), local(map, t_out, n, &nd.folds));
        // Un nœud qui a changé : ce qu'il était, et ce que la timeline faisait pour lui.
        let first = fading && fade.as_ref().is_some_and(|f| f.done == 0);
        let (old, was): (*const Shared, *mut Node) = match &fade { Some(f) if fading => { let o: &Shared = &*f.old; (f.old, o.nodes[f.was].get()) }, _ => (std::ptr::null(), std::ptr::null_mut()) };
        let was_fx: *mut Vec<Slot> = if was.is_null() { std::ptr::null_mut() } else { std::ptr::addr_of_mut!((*was).fx) };
        let was_in = if was.is_null() { t_in } else { pos + (*was).lout + (*was).lat };
        let old_out: Option<(&Envelope, Runs)> = if first && fade.as_ref().unwrap().window { (*was).env.as_ref().map(|e| (e, local(map, pos + (*was).lout, n, &(*was).folds))) } else { None };
        let (main, sends) = nd.outs.split_first_mut().unwrap();
        let [bl, br] = &mut main.buf;
        let (l, r) = (&mut bl[..], &mut br[..]);
        // Sa fenêtre s'ouvre ou se ferme d'un coup : le fondu de sortie suffit, un second à l'entrée des plugins creuserait le son.
        // 0 : fondre l'entrée ; 1 : la neuve seule ; -1 : l'ancienne seule.
        let entry = match (&old_out, &nd.env) {
            (Some((e, u)), Some(x)) => { let open = |e: &Envelope, u: &Runs| u.iter().any(|u| { let (a, b) = e.inside(u); a < b }); open(x, &r_out) as i32 - open(e, u) as i32 }
            _ => 0,
        };

        // --- le contenu
        let mut any = false;
        l.fill(0.0);
        r.fill(0.0);
        if let Some(c) = &mut nd.clip {
            c.patience = self.patience.load(Relaxed);
            let e = nd.env.as_ref().unwrap();
            for u in r_in.iter().filter(|u| u.playing && u.t + u.len as i64 > e.s_in && u.t < e.s_out) {
                c.render(u, sr, &mut l[u.off..u.off + u.len], &mut r[u.off..u.off + u.len], self.compat);
                any = true;
            }
        }
        if let (true, Some(f)) = (first, &mut fade) { if f.source { if let (Some(c), Some(e)) = (&mut (*was).clip, &(*was).env) {
            let [a, b] = &mut f.tmp;
            a.fill(0.0);
            b.fill(0.0);
            c.patience = self.patience.load(Relaxed);
            for u in local(map, was_in, n, &(*was).folds).iter().filter(|u| u.playing && u.t + u.len as i64 > e.s_in && u.t < e.s_out) { c.render(u, sr, &mut a[u.off..u.off + u.len], &mut b[u.off..u.off + u.len], self.compat); any = true; }
            match entry { 0 => morph::mix(l, r, &f.tmp, 0, 0, n as i64), -1 => { l.copy_from_slice(&f.tmp[0]); r.copy_from_slice(&f.tmp[1]); } _ => {} }
        } } }
        if nd.kind == FEED && mode != PRIME { any = (*nd.ring).read(t_out, l, r); }
        if let Some(p) = &mut nd.notes { nd.events.v.clear(); if mode != PRIME { for u in r_in.iter() { p.render(u, nd.env.as_ref().unwrap(), &mut nd.events); } } }
        if nd.kind == KEYS { nd.events.v.clear(); if !nd.keys.is_null() && mode != PRIME { (*nd.keys).pull(pos, n, &mut nd.events); } }
        if nd.notes.is_none() && nd.kind != KEYS {
            nd.events.v.clear();
            if mode == NORMAL { for (src, mut held) in nd.release.drain(..) { midi::let_go(&mut held, src, 0, &mut nd.events); } }
            for e in nd.edges.iter().filter(|e| e.out == 0 && self.active[e.from].load(Relaxed)) {
                let from = &*self.nodes[e.from].get();
                if from.player.is_none() { for x in &from.events.v { nd.events.add(*x); } }
            }
        }
        if let (Some(p), true) = (&mut nd.player, mode != PRIME) { p.run(&r_in, nd.gate.as_ref().or(nd.env.as_ref()), &mut nd.events, &mut nd.played); }
        if nd.kind == INPUT && mode != PRIME {
            // Aucune avance possible : ce qui vient d'arriver, quel que soit `lout`.
            for (c, d) in [&mut *l, &mut *r].into_iter().enumerate() {
                let k = nd.input.0 + c.min(nd.input.1 - 1);
                d.copy_from_slice(std::slice::from_raw_parts(*self.input.load(Relaxed).add(k), n));
            }
            any = true;
        }
        let window = nd.env.as_ref().filter(|_| nd.kind == CLIP || nd.kind == GROUP);
        for e in &mut nd.edges {
            let from = &*self.nodes[e.from].get();
            let o = &from.outs[e.out];
            let on = self.active[e.from].load(Relaxed) && !o.silent;
            if let (true, Some(f)) = (fading, &mut fade) {
                // Une arête neuve monte ; ce que l'ancien envoyait s'ajoute, déjà éteint.
                if e.rise {
                    for b in &mut f.tmp { b.fill(0.0); }
                    let [a, b] = &mut f.tmp;
                    let some = match &mut e.delay { Some(d) => d.run(pos, on.then_some(&o.buf), [a, b]), None if on => { a.copy_from_slice(&o.buf[0]); b.copy_from_slice(&o.buf[1]); true } None => false };
                    if entry == 0 || e.side.is_some() || f.edge > 0 { morph::rise(&mut f.tmp, f.done, f.edge, if e.quick { f.cut } else { n as i64 }); }
                    else if entry < 0 { for b in &mut f.tmp { b.fill(0.0); } }
                    match e.side { Some(k) => for c in 0..2 { nd.sides[k][c].copy_from_slice(&f.tmp[c]); if first { add(&mut nd.sides[k][c], &f.sides[k][c]); } }, None => if some { add(l, &f.tmp[0]); add(r, &f.tmp[1]); any = true; } }
                    continue;
                }
                if let Some(w) = e.was {
                    let out = match e.side { Some(k) => &mut nd.sides[k], None => &mut f.tmp };
                    morph::cross(e.delay.as_mut(), w.as_mut(), pos, on.then_some(&o.buf), out, &mut f.env, f.done, f.edge, f.len);
                    if e.side.is_none() { add(l, &f.tmp[0]); add(r, &f.tmp[1]); any = true; }
                    continue;
                }
            }
            if let Some(k) = e.side {
                let [a, b] = &mut nd.sides[k];
                a.fill(0.0);
                b.fill(0.0);
                match &mut e.delay { Some(d) => { d.run(pos, on.then_some(&o.buf), [a, b]); } None if on => { a.copy_from_slice(&o.buf[0]); b.copy_from_slice(&o.buf[1]); } None => {} }
                // On n'écoute une clé que dans sa propre fenêtre, sinon l'état du compresseur dépendrait de la taille de bloc.
                if let (Some(w), false) = (window, self.compat) { for u in local(map, t_in - e.ahead, n, &nd.folds).iter() {
                    let (x, y) = w.inside(u);
                    for c in [&mut *a, &mut *b] { c[u.off..u.off + x].fill(0.0); c[u.off + y..u.off + u.len].fill(0.0); }
                } }
                continue;
            }
            match &mut e.delay {
                Some(d) => any |= d.run(pos, on.then_some(&o.buf), [&mut *l, &mut *r]),
                None if on => {
                    add(l, &o.buf[0]);
                    add(r, &o.buf[1]);
                    any = true;
                }
                None => {}
            }
        }
        if let (true, Some(f)) = (first, &mut fade) {
            if entry == 0 { morph::fall(&mut f.tail); } else if entry > 0 { for b in &mut f.tail { b.fill(0.0); } }
            add(l, &f.tail[0]);
            add(r, &f.tail[1]);
            any |= f.tail.iter().any(|b| b.iter().any(|x| *x != 0.0));
            if f.window { for c in 0..2 { f.env[c].copy_from_slice(if c == 0 { &*l } else { &*r }); } }
        }
        if any && (nd.kind == CLIP || nd.kind == GROUP) {
            let e = nd.env.as_ref().unwrap();
            for u in r_in.iter() {
                let (a, b) = e.inside(u);
                for c in [&mut *l, &mut *r] {
                    c[u.off..u.off + a].fill(0.0);
                    c[u.off + b..u.off + u.len].fill(0.0);
                }
            }
            if let (true, Some(f)) = (first && old_out.is_some(), &mut fade) {
                let e = (*was).env.as_ref().unwrap();
                for u in local(map, was_in, n, &(*was).folds).iter() { let (a, b) = e.inside(u); for c in &mut f.env { c[u.off..u.off + a].fill(0.0); c[u.off + b..u.off + u.len].fill(0.0); } }
                match entry { 0 => morph::mix(l, r, &f.env, 0, 0, n as i64), -1 => { l.copy_from_slice(&f.env[0]); r.copy_from_slice(&f.env[1]); } _ => {} }
            }
        }
        // Une fenêtre qui a changé : l'ancienne s'efface devant la neuve, sur le même son.
        let spare: *mut Stereo = fade.as_mut().map_or(std::ptr::null_mut(), |f| &mut f.env);
        let shut = |e: &Envelope, u: &Runs, old: Option<(&Envelope, &Runs)>, l: &mut [f32], r: &mut [f32]| {
            if let Some((_, _)) = old { (&mut *spare)[0].copy_from_slice(l); (&mut *spare)[1].copy_from_slice(r); }
            e.apply_runs(u, sr, l, r);
            if let Some((e, u)) = old { let [a, b] = &mut *spare; e.apply_runs(u, sr, a, b); morph::mix(l, r, &*spare, 0, 0, n as i64); }
        };

        let send = |tap: &mut Tap, o: &mut Out, l: &[f32], r: &[f32], env: Option<(&Envelope, &Runs)>, time: &Runs, silent: bool| {
            o.silent = silent || (tap.auto.is_none() && tap.level.silent());
            if tap.bare { o.silent = silent; }
            if o.silent { return; }
            let [ol, or] = &mut o.buf;
            ol.copy_from_slice(l);
            or.copy_from_slice(r);
            if tap.bare { return; }
            if let Some((e, u)) = env { let was_at = old_out.as_ref().map(|(e, _)| (*e, local(map, u.first().map_or(0, |_| was_in), n, &(*was).folds))); shut(e, u, was_at.as_ref().map(|(e, u)| (*e, u)), ol, or); }
            for u in time.iter().filter(|u| u.pre) { for c in [&mut *ol, &mut *or] { c[u.off..u.off + u.len].fill(0.0); } }
            if let Some(a) = &mut tap.auto {
                let mut two = [tap.level; 2];
                let mut k = [OPTick::default(); TICKS];
                let m = ticks(time, a.g, a.phase, &mut k);
                a.run(&mut two, pos, time, &k[..m], ol, or);
                tap.level = two[0];
                return;
            }
            let mut again = tap.level;
            tap.level.apply(ol);
            again.apply(or);
        };

        // --- la chaîne
        nd.lost = false;
        let (mut at, mut clock) = (0, t_in);
        let mut mid = fade.as_mut().filter(|f| fading && f.done < f.wait + f.len).and_then(|f| { let len = f.len; f.mid.as_mut().map(|m| (m, f.done, f.wait, len)) });
        let pass = mid.as_ref().map(|(_, done, wait, len)| morph::Pass { folds: &nd.folds, was: &(*was).folds, window: window.filter(|_| !self.compat), sides: &nd.sides, old_sides: if (*was).sides.len() == nd.sides.len() { &nd.sides } else { &(*was).sides }, pos, shift: was_in - t_in, notes: &nd.played.v, done: *done, wait: *wait, len: *len });
        let (mut opened, mut closed) = (false, false);
        loop {
            // Un envoi de l'entrée part avant tout ce qui change ; les autres, après.
            let mut tap = |early: bool, at: usize, clock: i64, l: &[f32], r: &[f32], any: bool| for (t, o) in nd.taps.iter_mut().zip(sends.iter_mut()).filter(|(t, _)| t.kind != TAP_POST && t.at == at && (t.kind == TAP_INPUT) == early) {
                let time = local(map, clock, n, &nd.folds);
                send(t, o, l, r, nd.env.as_ref().map(|e| (e, &time)), &time, !any);
            };
            if at == 0 && !opened { tap(true, 0, clock, l, r, any); }
            if let (Some((m, ..)), Some(c)) = (&mut mid, &pass) {
                if at == m.p && !opened {
                    opened = true;
                    if Shared::nested(m) { clock = self.run_voices(&*old, c, m, &mut nd.fx, &mut *was_fx, l, r, clock, &mut any, &mut nd.lost); at = m.np; closed = true; }
                    else { self.open_mid(&*old, c, m, &mut *was_fx, l, r, clock, &any); }
                }
                if at == m.np && !closed { closed = true; self.close_mid(c, m, l, r, &mut any); }
            }
            tap(false, at, clock, l, r, any);
            if at == nd.fx.len() { break; }
            let mut to = nd.taps.iter().filter(|t| t.kind != TAP_POST && t.at > at).map(|t| t.at).min().unwrap_or(nd.fx.len());
            if let Some((m, ..)) = &mid { for k in [m.p, m.np] { if k > at { to = to.min(k); } } }
            clock = self.run_series(&nd.folds, window.filter(|_| !self.compat), &mut nd.fx[at..to], &nd.sides, l, r, pos, clock, &nd.played.v, &mut any, &mut nd.lost);
            at = to;
        }

        if let (true, Some(t)) = (any, &mut nd.tail) { if l.iter().chain(r.iter()).any(|x| x.abs() > TAIL_FLOOR) { t.loud = pos; } }

        // --- fader, fenêtre, envois
        let level = |pre: bool, l: &[f32], r: &[f32]| if let (true, NORMAL, Some(m)) = (nd.meter_pre == pre, mode, unsafe { nd.meter.as_ref() }) { if m.wants() { m.peak(t_out, l, r); } };
        if any {
            level(true, l, r);
            let g = &self.gains[i];
            if let Some(a) = &mut nd.auto {
                let mut k = [OPTick::default(); TICKS];
                let m = ticks_in(&r_out, a.g, a.phase, if a.carry.is_some() { n as i64 } else { 0 }, &mut k);
                if a.carry.is_some() { for x in &mut k[..m] { let (a, b) = nd.env.as_ref().unwrap().inside(&r_out[x.run as usize]); x.turn = -((a == b) as i32); } }
                a.run(&mut nd.gain, pos, &r_out, &k[..m], l, r);
            } else {
                auto::gain_to(&mut nd.gain, f32::from_bits(g[0].load(Relaxed)), f32::from_bits(g[1].load(Relaxed)), sr);
                if slept { nd.gain[0].land(); nd.gain[1].land(); }
                nd.gain[0].apply(l);
                nd.gain[1].apply(r);
            }
            // Les plugins d'un envoi reçoivent le signal du fader, avant la fenêtre : elle vient après eux.
            for (t, o) in nd.taps.iter_mut().zip(sends.iter_mut()).filter(|(t, _)| t.kind == TAP_POST && t.bare) { send(t, o, l, r, None, &r_out, false); }
            if let Some(e) = &nd.env { shut(e, &r_out, old_out.as_ref().map(|(e, u)| (*e, u)), l, r); }
            if nd.kind == SEND { for u in r_out.iter().filter(|u| u.pre) { for c in [&mut *l, &mut *r] { c[u.off..u.off + u.len].fill(0.0); } } }
        }
        if !any && mode == NORMAL && nd.auto.is_none() {
            // Il tourne sans rien rendre encore : il ouvrira droit à son niveau (S-MIX-08), même si le volume a bougé pendant qu'il ne jouait pas.
            let g = &self.gains[i];
            auto::gain_to(&mut nd.gain, f32::from_bits(g[0].load(Relaxed)), f32::from_bits(g[1].load(Relaxed)), sr);
            nd.gain[0].land(); nd.gain[1].land();
        }
        if any { level(false, l, r); }
        for (t, o) in nd.taps.iter_mut().zip(sends.iter_mut()).filter(|(t, _)| t.kind == TAP_POST && !(t.bare && any)) {
            send(t, o, l, r, None, &r_out, !any);
        }
        if let (true, Some(f)) = (fading, &mut fade) { f.done += n as i64; }
        let hush = fading && fade.as_ref().is_some_and(|f| f.mute != 0 && f.done <= f.len);
        let shut_main = fading && fade.as_ref().is_some_and(|f| f.quiet != 0 && f.done <= f.len);
        main.silent = !any || (nd.muted || nd.dry_off) && !shut_main;
        if shut_main { let f = fade.as_ref().unwrap(); f.hush(f.quiet, &mut main.buf); }
        if hush { let f = fade.as_ref().unwrap(); for o in sends.iter_mut() { f.hush(f.mute, &mut o.buf); } }
        else if nd.muted { for o in sends.iter_mut() { o.silent = true; } }
        for o in nd.outs.iter_mut().filter(|o| !o.silent) { for b in &mut o.buf { dsp::tame(b); } }
        nd.fade = fade;
        let main = &nd.outs[0];
        if nd.kind != FEED && !nd.ring.is_null() { (*nd.ring).write(t_out, (!main.silent).then_some(&main.buf), n); }
    }

    #[allow(clippy::too_many_arguments)]
    unsafe fn run_series(&self, folds: &[Fold], window: Option<&Envelope>, fx: &mut [Slot], sides: &[Stereo], l: &mut [f32], r: &mut [f32], pos: i64, mut clock: i64, notes: &[OPMidi], any: &mut bool, lost: &mut bool) -> i64 {
        let n = self.n;
        for Slot { fx, lat, auto, lags, phase, side, meter, ears, ear_gain, .. } in fx {
            self.hear(ears[0], 0, 1.0, l, r);
            let side = side.map(|k| &sides[k]);
            // L'horloge de ce qui entre ; un plugin lit ses courbes à celle de ce qui sort de lui.
            let entry = clock;
            clock -= *lat;
            let mut k = [OPTick::default(); TICKS];
            let map = self.map.load(Acquire);
            // La tête de lecture que le plugin lira : celle de ce qui entre en lui, latences d'avant déduites.
            let at = map::runs(map, entry, 1)[0];
            let m = match (&*auto, lags.first()) {
                (Some(a), _) => ticks(&local(map, clock, n, folds), a.g, a.phase, &mut k),
                (None, Some(&d)) => ticks(&local(map, entry - d as i64, n, folds), auto::grid(self.sr), phase.map_or(0, |p| p - d as i64), &mut k),
                _ => 0,
            };
            match fx {
                Fx::Plugin(id) => {
                    let ch = [l.as_mut_ptr(), r.as_mut_ptr()];
                    let key = side.map(|s| [s[0].as_ptr(), s[1].as_ptr()]);
                    (self.process)(self.ctx, *id, ch.as_ptr(), key.as_ref().map_or(std::ptr::null(), |k| k.as_ptr()), n as i32, std::ptr::null(), 0, k.as_ptr(), m as i32, at.t, at.playing as i32);
                    dsp::tame(l);
                    dsp::tame(r);
                    *any = true;
                }
                Fx::Instrument(id, [a, b]) => {
                    a.fill(0.0);
                    b.fill(0.0);
                    let ch = [a.as_mut_ptr(), b.as_mut_ptr()];
                    let key = side.map(|s| [s[0].as_ptr(), s[1].as_ptr()]);
                    (self.process)(self.ctx, *id, ch.as_ptr(), key.as_ref().map_or(std::ptr::null(), |k| k.as_ptr()), n as i32, notes.as_ptr(), notes.len() as i32, k.as_ptr(), m as i32, at.t, at.playing as i32);
                    dsp::tame(a);
                    dsp::tame(b);
                    add(l, a);
                    add(r, b);
                    *any = true;
                }
                Fx::Comp(c) => {
                    // Hors de la fenêtre rien ne s'entend : l'état s'y fige, au lieu de courir jusqu'au bord du bloc.
                    let mut go = |c: &mut Compressor, a: usize, b: usize| if a < b { c.process(&mut l[a..b], &mut r[a..b], side.map(|s| [&s[0][a..b], &s[1][a..b]])) };
                    let runs = window.map(|w| (w, local(map, entry, n, folds))).filter(|(_, u)| u.covered() >= n);
                    let mut part = |c: &mut Compressor, a: usize, b: usize| match &runs {
                        Some((w, runs)) => for u in runs.iter() { let (x, y) = w.inside(u); go(c, a.max(u.off + x), b.min(u.off + y)); },
                        None => go(c, a, b),
                    };
                    match auto {
                        Some(a) => for k in &k[..m] { c.set(a.read(k.t)); part(c, k.off as usize, (k.off + k.len) as usize); },
                        None => part(c, 0, n),
                    }
                }
                Fx::Remote { host, slot, asked, muted, post } => {
                    *any = true;
                    self.run_remote(folds, side, *host, slot, asked, muted, post.as_mut().map(|p| (p, notes)), pos, entry, lags, *phase, l, r);
                    *lost |= *muted;
                    dsp::tame(l);
                    dsp::tame(r);
                }
                Fx::Gain(g) => match auto { Some(a) => a.run(g, pos, &local(map, clock, n, folds), &k[..m], l, r), None => { g[0].apply(l); g[1].apply(r); } },
                Fx::Mark => {}
                Fx::Pick(1) => r.copy_from_slice(l),
                Fx::Pick(2) => l.copy_from_slice(r),
                Fx::Pick(_) => for (a, b) in l.iter_mut().zip(r.iter_mut()) { *a = 0.5 * (*a + *b); *b = *a; },
                Fx::Rack { voices, .. } if voices.is_empty() => {}
                Fx::Rack { voices, sum: [sl, sr] } => {
                    sl.fill(0.0);
                    sr.fill(0.0);
                    let mut out = false;
                    for v in voices {
                        let [a, b] = &mut v.buf;
                        a.copy_from_slice(l);
                        b.copy_from_slice(r);
                        let mut some = *any;
                        self.run_series(folds, window, &mut v.fx, sides, a, b, pos, entry, notes, &mut some, lost);
                        match &mut v.delay {
                            Some(d) => out |= d.run(pos, some.then_some(&v.buf), [&mut *sl, &mut *sr]),
                            None if some => { add(sl, a); add(sr, b); out = true; }
                            None => {}
                        }
                    }
                    l.copy_from_slice(sl);
                    r.copy_from_slice(sr);
                    *any = out;
                }
            }
            self.hear(ears[1], 1, *ear_gain, l, r);
            if let Some(m) = meter.as_ref() { if m.wants() && self.mode.load(Relaxed) == NORMAL { m.rms(clock, l, r); } }
        }
        clock
    }

    unsafe fn hear(&self, ear: *mut c_void, after: i32, gain: f32, l: &[f32], r: &[f32]) {
        if let (false, Some(f), NORMAL) = (ear.is_null(), self.ear, self.mode.load(Relaxed)) { f(ear, after, gain, [l.as_ptr(), r.as_ptr()].as_ptr(), l.len() as i32); }
    }

    /// Une chaîne isolée : relève la réponse au bloc d'avant, confie le bloc courant. Un hôte mort
    /// ou en retard ne rend muette que cette chaîne-ci.
    #[allow(clippy::too_many_arguments)]
    unsafe fn run_remote(&self, folds: &[Fold], side: Option<&Stereo>, h: usize, s: &OPSlot, asked: &mut Option<i64>, muted: &mut bool, post: Option<(&mut Post, &[OPMidi])>, pos: i64, clock: i64, lags: &[i32], phase: Option<i64>, l: &mut [f32], r: &mut [f32]) {
        let (host, sreq, sdone) = (&self.hosts[h], &*s.sreq, &*s.sdone);
        let t = sreq.load(Relaxed);
        let dead = || (*host.dead).load(Acquire) != 0;
        let mut free = sdone.load(Acquire) == t;
        while !free && !dead() {
            let dl = self.deadline.load(Relaxed);
            if !self.offline && now_ticks() >= dl { break; }
            let ms = now_ticks() + if cfg!(target_os = "macos") { 24_000 } else { wait::ticks_of_ms(1.0) };
            free = self.waiter.wait_until(sdone, t, if self.offline { ms } else { dl.min(ms) }, self.spin, true);
        }
        free &= !dead();
        let good = free && *asked == Some(pos - self.n as i64);
        *muted = !good && asked.is_some();
        if *muted { self.misses.0.fetch_add(1, Relaxed); }
        let n = self.n;
        if let Some((p, notes)) = post { if free { *s.num_midi = p.send(notes, std::slice::from_raw_parts_mut(s.midi, POST)) as i32; } else { p.miss(notes); } }
        if free {
            // L'hôte ne touche à rien avant `sreq` : on dépose l'entrée, puis on relève la sortie.
            std::slice::from_raw_parts_mut(s.input[0], n).copy_from_slice(l);
            std::slice::from_raw_parts_mut(s.input[1], n).copy_from_slice(r);
            if let Some(k) = side { for (d, k) in s.side.iter().zip(k) { std::slice::from_raw_parts_mut(*d, n).copy_from_slice(k); } }
            for (j, d) in lags.iter().enumerate() {
                let k = std::slice::from_raw_parts_mut(s.ticks.add(j * TICKS), TICKS);
                *s.num_ticks.add(j) = ticks(&local(self.map.load(Acquire), clock - *d as i64, n, folds), auto::grid(self.sr), phase.map_or(0, |p| p - *d as i64), k) as i32;
            }
        }
        if good {
            l.copy_from_slice(std::slice::from_raw_parts(s.output[0], n));
            r.copy_from_slice(std::slice::from_raw_parts(s.output[1], n));
        } else {
            l.fill(0.0);
            r.fill(0.0);
        }
        if free {
            sreq.store(t.wrapping_add(1), Release);
            (*host.req).fetch_add(1, AcqRel);
            if !self.dirty[h].swap(true, Relaxed) { self.waiter.wake_one(&*host.req, true); }
        }
        // Un bloc refusé reste « demandé » : le suivant comptera une perte, pas un simple démarrage.
        *asked = Some(if free { pos } else { i64::MIN });
    }

    fn push(&self, task: usize) {
        let t = self.tail.0.fetch_add(1, SeqCst);
        let m = self.ready.len() as u64 - 1;
        self.ready[(t & m) as usize].store((t + 1) << 24 | task as u64, Release);
        if self.idle.0.load(SeqCst) > 0 {
            self.signal.0.fetch_add(1, SeqCst);
            self.waiter.wake_one(&self.signal.0, false);
        }
    }

    fn pop(&self) -> Option<usize> {
        let m = self.ready.len() as u64 - 1;
        let mut h = self.head.0.load(SeqCst);
        while h < self.tail.0.load(SeqCst) {
            match self.head.0.compare_exchange_weak(h, h + 1, SeqCst, SeqCst) {
                Ok(_) => loop {
                    let v = self.ready[(h & m) as usize].load(Acquire);
                    if v >> 24 == (h + 1) & 0xff_ffff_ffff { return Some((v & 0xff_ffff) as usize); }
                    relax();
                },
                Err(x) => h = x,
            }
        }
        None
    }

    /// Exécute une tâche puis, sans repasser par la file, celle qu'elle vient de libérer.
    fn run_from(&self, first: usize) {
        let mut next = Some(first);
        while let Some(i) = next.take() {
            // SAFETY : une tâche n'est prête qu'une fois par bloc, ses entrées sont finies.
            unsafe { self.run_node(i) };
            for &c in &self.consumers[i] {
                if self.active[c].load(Relaxed) && self.pending[c].fetch_sub(1, AcqRel) == 1 {
                    if next.is_none() { next = Some(c) } else { self.push(c) }
                }
            }
            if self.remaining.0.fetch_sub(1, SeqCst) == 1 {
                self.signal.0.fetch_add(1, SeqCst);
                self.waiter.wake_all(&self.signal.0, false);
            }
        }
    }

    fn worker(&self, w: i32) {
        (self.thread_start)(self.ctx, w);
        while !self.quit.load(Relaxed) {
            if let Some(t) = self.pop() {
                self.run_from(t);
                continue;
            }
            let s = self.signal.0.load(SeqCst);
            self.idle.0.fetch_add(1, SeqCst);
            if self.head.0.load(SeqCst) >= self.tail.0.load(SeqCst) && !self.quit.load(SeqCst) {
                // On ne guette que tant qu'un bloc est en cours : entre deux blocs, on dort.
                let spin = if self.remaining.0.load(Relaxed) > 0 { self.spin } else { 0 };
                self.waiter.wait_change(&self.signal.0, s, spin, false);
            }
            self.idle.0.fetch_sub(1, SeqCst);
        }
        (self.thread_stop)(self.ctx, w);
    }

    /// `only` : ces nœuds-là seulement, et rien en sortie (raccord).
    unsafe fn process(&self, pos: i64, out: [*mut f32; 2], deadline: u64, only: Option<&[bool]>) -> i32 {
        self.pos.store(pos as u64, Relaxed);
        self.deadline.store(deadline, Relaxed);
        self.misses.0.store(0, Relaxed);
        // La session a deux blocs d'avance sur la carte : elle peut en donner une part au disque. Sans fils à elle, c'est le fil de la carte.
        self.patience.store(if self.offline { disk::FOREVER } else if self.waits { now_ticks() + wait::ticks_of_ms(750.0 * self.n as f64 / self.sr) } else { 0 }, Relaxed);
        let map = self.map.load(Acquire);
        // Qui joue ? Du master vers les clips : un groupe hors fenêtre éteint son contenu.
        let mut count = 0;
        let halted = !map::runs(map, pos, 1)[0].playing;
        for &i in self.order.iter().rev() {
            let nd = &*self.nodes[i].get();
            let mut on = !nd.muted;
            if on && self.parent[i] != usize::MAX && nd.taps.is_empty() {
                on = self.active[self.parent[i]].load(Relaxed);
            }
            if let (true, Some(e)) = (on, &nd.env) {
                let span = (nd.lat + nd.slack) as usize + self.n;
                let r = local(map, pos + nd.lout, span, &nd.folds);
                // Trop de tours pour les compter tous : dans le doute, il joue.
                on = r.covered() < span || r.iter().any(|u| if u.pre && !nd.taps.is_empty() { false } else if u.playing { u.t + u.len as i64 > e.s_in && u.t < e.s_out } else { nd.always && u.t >= e.s_in && u.t < e.s_out });
            }
            // Une note qui sonne se fait éteindre avant que le nœud ne s'arrête.
            on |= nd.player.as_ref().is_some_and(|p| p.sounding()) || !nd.release.is_empty();
            // Un raccord : ce qui jouait s'éteint, ce qui est déjà calculé se rejoue.
            on |= self.mode.load(Relaxed) == NORMAL && nd.fade.as_ref().is_some_and(|f| f.holds(pos) || nd.replay == pos);
            if self.mode.load(Relaxed) == NORMAL { if let Some(t) = &mut (*self.nodes[i].get()).tail {
                if on { t.until = pos + (TAIL_MOST * self.sr) as i64; } else if t.rings(pos, self.sr) {
                    on = true;
                    // À l'arrêt la traîne s'entend : ce qui est au-dessus tourne aussi.
                    let mut p = self.parent[i];
                    while halted && !nd.muted && p != usize::MAX && !self.active[p].load(Relaxed) && !(*self.nodes[p].get()).muted { self.active[p].store(true, Relaxed); count += 1; p = self.parent[p]; }
                }
            } }
            self.active[i].store(on, Relaxed);
            count += on as i32;
            // Il ne joue pas (un stem muet sorti sur la carte) : son anneau reçoit du silence, sinon le trajet y compterait des blocs manqués.
            if !on && only.map_or(true, |m| m[i]) && nd.kind != FEED && !nd.ring.is_null() && self.mode.load(Relaxed) != PRIME { (*nd.ring).write(pos + nd.lout, None, self.n); }
        }
        if let Some(m) = only { count = 0; for (a, &m) in self.active.iter().zip(m) { if !m { a.store(false, Relaxed); } count += a.load(Relaxed) as i32; } }
        self.remaining.0.store(count, SeqCst);
        for &i in &self.order {
            if !self.active[i].load(Relaxed) { continue; }
            let nd = &*self.nodes[i].get();
            let p = nd.edges.iter().filter(|e| self.active[e.from].load(Relaxed)).count();
            // +1 : personne ne part avant que tous les compteurs soient posés.
            self.pending[i].store(p as i32 + 1, Release);
        }
        for &i in &self.order {
            if self.active[i].load(Relaxed) && self.pending[i].fetch_sub(1, AcqRel) == 1 { self.push(i); }
        }
        let mut spins = 0;
        while self.remaining.0.load(SeqCst) > 0 {
            if let Some(t) = self.pop() {
                self.run_from(t);
                spins = 0;
                continue;
            }
            let s = self.signal.0.load(SeqCst);
            spins += 1;
            if spins < self.spin { relax(); continue; }
            self.idle.0.fetch_add(1, SeqCst);
            if self.remaining.0.load(SeqCst) > 0 && self.head.0.load(SeqCst) >= self.tail.0.load(SeqCst) {
                self.waiter.wait_change(&self.signal.0, s, 0, false);
            }
            self.idle.0.fetch_sub(1, SeqCst);
        }
        for (h, d) in self.dirty.iter().enumerate() {
            if d.swap(false, Relaxed) { self.waiter.wake_all(&*self.hosts[h].req, true); }
        }
        if only.is_some() { return self.misses.0.load(Relaxed); }
        let root = &*self.nodes[self.root].get();
        for c in 0..2 {
            let o = std::slice::from_raw_parts_mut(out[c], self.n);
            if root.outs[0].silent || root.muted && !self.active[self.root].load(Relaxed) { o.fill(0.0) } else { o.copy_from_slice(&root.outs[0].buf[c]) }
        }
        self.misses.0.load(Relaxed)
    }
}

#[no_mangle]
pub unsafe extern "C" fn op_create(cfg: *const OPConfig) -> *mut Engine {
    let c = *cfg;
    let (sr, n, count) = (c.sr, c.block as usize, c.num_nodes as usize);
    assert!(n <= 4096 && count < 1 << 24);
    let nodes = std::slice::from_raw_parts(c.nodes, count);
    fn sl<'a, T>(p: *const T, n: i32) -> &'a [T] { if n == 0 { &[] } else { unsafe { std::slice::from_raw_parts(p, n as usize) } } }
    let sends = sl(c.sends, c.num_sends);
    let hosts = sl(c.hosts, c.num_hosts).to_vec();
    let table = Table { c: std::slice::from_raw_parts(c.sinc, c.sinc_len as usize), inc: c.sinc_inc };
    let root = nodes.iter().position(|x| x.parent < 0 && x.kind == 4).expect("pas de master");

    // Ordre : sources d'abord. Une arête vers le parent, une par envoi.
    let mut consumers: Vec<Vec<usize>> = nodes.iter().map(|x| if x.parent >= 0 { vec![x.parent as usize] } else { vec![] }).collect();
    for s in sends { consumers[s.from as usize].push(s.to as usize); }
    let mut left = vec![0usize; count];
    for &t in consumers.iter().flatten() { left[t] += 1; }
    let mut order: Vec<usize> = (0..count).filter(|&i| left[i] == 0).collect();
    let mut k = 0;
    while k < order.len() {
        for &t in &consumers[order[k]] {
            left[t] -= 1;
            if left[t] == 0 { order.push(t); }
        }
        k += 1;
    }
    assert!(order.len() == count, "cycle d'envois");

    // La latence que le signal d'un envoi a déjà traversée, et ce qui attend celui qu'il va trouver.
    let fx_of = |i: usize| sl(nodes[i].fx, nodes[i].num_fx);
    let behind = |s: &OPSend, m: usize| behind(fx_of(s.from as usize), s, m);
    let ahead = |s: &OPSend| ahead(fx_of(s.to as usize), s, n);

    // L'avance de chacun, en partant du master.
    let lat: Vec<i64> = nodes.iter().map(|x| latency_of(sl(x.fx, x.num_fx), n)).collect();
    let mut lout = vec![0i64; count];
    for &i in order.iter().rev() {
        let lin = |j: usize| lout[j] + lat[j];
        let mut m = if nodes[i].parent >= 0 { lin(nodes[i].parent as usize) } else { nodes[i].lead as i64 };
        for s in sends.iter().filter(|s| s.from as usize == i) {
            m = m.max(lin(s.to as usize) - ahead(s) - (lat[i] - behind(s, n)));
        }
        lout[i] = m;
    }
    let mut live: Vec<bool> = nodes.iter().map(|x| x.kind == INPUT || x.kind == KEYS).collect();
    for &i in &order { if live[i] { for &t in &consumers[i] { live[t] = true; } } }
    // Où passent des messages : du clip ou du clavier jusqu'à l'instrument.
    let has = |x: &OPNode| plays(sl(x.fx, x.num_fx));
    let mut notey: Vec<bool> = nodes.iter().map(|x| x.kind == MIDI || x.kind == KEYS || has(x)).collect();
    for &i in &order { if notey[i] && !has(&nodes[i]) && nodes[i].parent >= 0 { notey[nodes[i].parent as usize] = true; } }
    // La latence déjà traversée à l'entrée de chaque nœud (pour `compat`).
    let mut above = vec![0i64; count];
    for &i in &order { if nodes[i].parent >= 0 && (nodes[i].kind != SEND || nodes[nodes[i].parent as usize].kind == SEND) { let t = nodes[i].parent as usize; above[t] = above[t].max(above[i] + latency_of(sl(nodes[i].fx, nodes[i].num_fx), 0)); }
        for s in sends.iter().filter(|s| s.from as usize == i && nodes[s.to as usize].kind == SEND) { above[s.to as usize] = above[i] + behind(s, 0); } }
    let mut phases: Vec<(u64, Option<Arc<Phases>>)> = vec![];
    let mut built: Vec<Node> = Vec::with_capacity(count);
    for (i, x) in nodes.iter().enumerate() {
        let clip = (x.kind == CLIP).then(|| {
            let s = *c.sources.add(x.source as usize);
            let ratio = s.sr / sr * x.speed;
            let warp = Warp::new(sl(x.warp, x.num_warp));
            if !Clip::playable(warp.as_ref().map_or(ratio, |w| s.sr / sr * w.fastest())) { return None; }
            let key = ratio.to_bits();
            if !phases.iter().any(|p| p.0 == key) { phases.push((key, Phases::new(table, ratio).map(Arc::new))); }
            let ph = phases.iter().find(|p| p.0 == key).unwrap().1.clone();
            let lp = (x.loop_out > x.loop_in).then_some((x.loop_in, x.loop_out));
            let (mut opens, mut up) = (x.start, x.parent);
            while up >= 0 && nodes[up as usize].kind < STEM {
                let g = &nodes[up as usize];
                if g.kind == GROUP && g.loop_out > g.loop_in { opens = opens.max(g.loop_in); break; }   // au-delà, un autre temps
                opens = opens.max(g.start);
                up = nodes[up as usize].parent;
            }
            Some(Clip::new(Source { ch: s.ch, frames: s.frames, sr: s.sr, stream: s.stream }, x.start, opens, x.offset, x.speed, lp, warp, x.reversed != 0, (c.compat != 0).then_some(x.start + x.duration), sr, n, table, ph))
        }).flatten();
        let env = (x.kind < STEM || x.kind == MIDI || x.kind == SEND).then(|| Envelope::new(x.start, x.start + x.duration, sr, x.fade_in, x.fade_out, x.curve_in, x.curve_out, x.bend_in, x.bend_out));
        let first = (c.compat != 0).then_some(-above[i]);
        let plain = |x: &OPNode| latency_of(sl(x.fx, x.num_fx), 0);
        let last = first.map_or(0, |p| p - plain(x));
        let side_keys: Vec<i32> = sends.iter().filter(|s| s.to as usize == i && s.key > 0).map(|s| s.key).collect();
        let fx = build_fx(sl(x.fx, x.num_fx), &side_keys, &hosts, sr, n, dsp::to_samples(x.start, sr), first);
        let opens = env.as_ref().map_or(i64::MIN / 4, |e| e.s_in);
        let mut base = [0.0; PARAMS];
        (base[DB], base[PAN]) = (x.gain_db, x.pan);
        let mut auto = Auto::new(sl(x.curves, x.num_curves), base, x.kind == SEND && x.source == 0, sr, if c.compat != 0 && x.kind == SEND && x.source == 0 { n as i64 } else { auto::grid(sr) }, opens);
        if let Some(a) = &mut auto { a.phase = last; if c.compat != 0 {
            a.snap = n as i64;
            if x.kind == SEND && x.source == 0 {} else if let Some(f) = sl(x.folds, x.num_folds).iter().rev().find(|f| f.loop_out > f.loop_in) { let s = dsp::to_samples(f.start, sr); a.carry = Some(dsp::to_samples(f.loop_out, sr) - s.rem_euclid(n as i64)); }
        } }
        let g = pan_gains(x.gain_db, x.pan);
        let mut outs = vec![Out { buf: stereo(n), silent: true }];
        let mut taps = vec![];
        for s in sends.iter().filter(|s| s.from as usize == i) {
            let f = sl(x.fx, x.num_fx);
            let at = match s.tap { TAP_INPUT => 0, TAP_MARK => f.iter().position(|f| f.kind == MARK && f.id == s.mark).expect("marqueur"), _ => f.len() };
            taps.push(Tap { print: s.print, kind: s.tap, at, bare: s.bare != 0, level: Ramp::new(if s.level_db <= -60.0 { 0.0 } else { dsp::db_gain(s.level_db) }),
                             auto: if s.curve.is_null() { None } else { Auto::new(std::slice::from_ref(&*s.curve), [0.0; PARAMS], true, sr, if c.compat != 0 { n as i64 } else { auto::grid(sr) }, opens) } });
            if let Some(a) = &mut taps.last_mut().unwrap().auto { a.phase = first.map_or(0, |p| p - behind(s, 0)); }
            outs.push(Out { buf: stereo(n), silent: true });
        }
        let notes = (x.kind == MIDI).then(|| MidiClip { ev: sl(x.midi, x.num_midi).to_vec(), start: x.start, sr, looped: (x.loop_out > x.loop_in).then_some(((x.loop_out - x.loop_in).max(1.0 / sr), x.offset)), late: if c.compat != 0 { dsp::to_samples(0.0001, sr) } else { 0 }, grid: if c.compat != 0 { n as i64 } else { 0 }, edge: 0, cut: if c.compat != 0 { dsp::to_samples(x.start + x.duration - 0.0001, sr) } else { i64::MAX }, follow: Default::default(), held: Default::default(), src: x.source as u32, sent: None, now: 0,
            passes: sl(x.passes, x.num_passes).iter().enumerate().map(|(k, p)| (dsp::to_samples(p.at, sr), if k == 0 { vec![] } else { sl(p.midi, p.num).to_vec() })).collect() });
        let player = plays(sl(x.fx, x.num_fx)).then(Player::default);
        let gate = (c.compat != 0 && player.is_some() && env.is_some()).then(|| { let mut e = Envelope::new(x.start, x.start + x.duration, sr, 0.0, 0.0, 0, 0, 0.0, 0.0); e.s_in = e.s_in.div_euclid(n as i64) * n as i64; e });
        let folds = sl(x.folds, x.num_folds).iter().map(|f| {
            let (inn, len, from) = (dsp::to_samples(f.loop_in, sr), dsp::to_samples(f.loop_out, sr) - dsp::to_samples(f.loop_in, sr), f.start.min(f.loop_in));
            let per = if c.compat != 0 { len as f64 / sr } else { f.loop_out - f.loop_in };
            let from = if c.compat != 0 { dsp::to_samples(from, sr) as f64 / sr } else { from };
            let (start, end, b) = (dsp::to_samples(f.start, sr), dsp::to_samples(f.end, sr), if c.compat != 0 { n as i64 } else { 1 });
            Fold { start, end, open: start.div_euclid(b) * b, close: (end + b - 1).div_euclid(b) * b, inn, len: if f.loop_out > f.loop_in { len.max(1) } else { 0 }, from, per: per.max(1.0 / sr), sr }
        }).collect();
        let tail = has_plugin(&fx).then_some(Tail { loud: i64::MIN / 2, until: i64::MIN / 2 });
        built.push(Node { meter: x.meter, meter_pre: x.meter_pre != 0, tail, ran: i64::MIN / 2, folds, notes, player, gate, keys: std::ptr::null(), events: Events::new(notey[i]), played: Events::new(notey[i]), kind: x.kind, lout: lout[i], lat: lat[i], slack: 0, fade: None, release: vec![], replay: i64::MIN, muted: x.muted == 1, dry_off: x.muted == 2, always: live[i] || x.duration >= 1e5, env, clip, edges: vec![], sides: side_keys.iter().map(|_| stereo(n)).collect(), fx,
                          gain: [Ramp::new(g.0), Ramp::new(g.1)], auto, taps, outs, lost: false, ring: std::ptr::null(),
                          input: (x.source.max(0) as usize, x.channels.max(1) as usize) });
    }
    for i in 0..count {
        let mut link = |to: usize, out: usize, lead: i64, ahead: i64, side: Option<usize>| {
            let d = lead - (lout[to] + lat[to] - ahead);
            assert!(d >= 0);
            let delay = (d > 0).then(|| Delay::new(d as usize, n));
            built[to].edges.push(Edge { from: i, out, delay, key: nodes[i].key / 2, side, ahead, rise: false, quick: false, was: None });
        };
        if nodes[i].parent >= 0 { link(nodes[i].parent as usize, 0, lout[i], 0, None); }
        for (k, s) in sends.iter().filter(|s| s.from as usize == i).enumerate() {
            let side = (s.key > 0).then(|| sends.iter().filter(|x| x.to == s.to && x.key > 0).position(|x| x.key == s.key).unwrap());
            link(s.to as usize, k + 1, lout[i] + lat[i] - behind(s, n), ahead(s), side);
        }
    }
    // Marge d'ouverture : un groupe tourne dès que l'un de ses descendants a une latence à amorcer, avant sa fenêtre
    // (qui le tient muet jusque-là). Sources d'abord, donc la marge d'un enfant est déjà complète.
    for &i in &order {
        let deep = lat[i] + built[i].slack;
        if nodes[i].parent >= 0 { let t = nodes[i].parent as usize; built[t].slack = built[t].slack.max(lout[i] + deep - lout[t] - lat[t]); }
        for s in sends.iter().filter(|s| s.from as usize == i && s.key <= 0) { let t = s.to as usize; built[t].slack = built[t].slack.max(lout[i] + deep - lout[t] - lat[t]); }
    }
    let lead = (0..count).map(|i| lout[i] + lat[i] + built[i].slack).max().unwrap_or(0);
    let mut keys: Vec<(i32, usize)> = nodes.iter().enumerate().filter(|(_, x)| x.key > 0).map(|(i, x)| (x.key / 2, i)).collect();
    keys.sort();
    let shape = nodes.iter().enumerate().map(|(i, x)| Shape { print: x.print, lout: lout[i], lat: lat[i] }).collect();
    let ins = built.iter().map(|x| x.edges.iter().map(|e| (e.from, e.out, e.side, e.delay.as_ref().map_or(0, |d| d.n as i64))).collect()).collect();
    let looks = built.iter().zip(nodes).filter_map(|(b, x)| { let e = b.env.as_ref()?; b.clip.as_ref()?.look(Warp::new(sl(x.warp, x.num_warp)), (e.s_in, e.s_out), b.lout + b.lat, &b.folds) }).collect();
    let s = Arc::new(Shared {
        looks, patience: AtomicU64::new(0), waits: c.workers > 0,
        shape, ins, morph: UnsafeCell::new(None), mode: AtomicI32::new(NORMAL),
        sr, n, spin: c.spin, offline: c.offline != 0, compat: c.compat != 0, ctx: c.ctx, process: c.process, thread_start: c.thread_start, thread_stop: c.thread_stop, ear: c.ear,
        waiter: Waiter::new(0),
        gains: nodes.iter().map(|x| { let g = pan_gains(x.gain_db, x.pan); [AtomicU32::new(g.0.to_bits()), AtomicU32::new(g.1.to_bits())] }).collect(),
        parent: nodes.iter().map(|x| if x.parent >= 0 { x.parent as usize } else { usize::MAX }).collect(),
        nodes: built.into_iter().map(UnsafeCell::new).collect(),
        order, consumers,
        pending: (0..count).map(|_| AtomicI32::new(0)).collect(),
        active: (0..count).map(|_| AtomicBool::new(false)).collect(),
        dirty: hosts.iter().map(|_| AtomicBool::new(false)).collect(),
        hosts,
        ready: (0..(count * 2).next_power_of_two()).map(|_| AtomicU64::new(0)).collect(),
        head: Pad(AtomicU64::new(0)), tail: Pad(AtomicU64::new(0)), signal: Pad(AtomicU32::new(0)), idle: Pad(AtomicI32::new(0)),
        remaining: Pad(AtomicI32::new(0)), misses: Pad(AtomicI32::new(0)),
        pos: AtomicU64::new(0), deadline: AtomicU64::new(0), quit: AtomicBool::new(false), root, input: Default::default(), keys, key: nodes.iter().map(|x| x.key).collect(), map: Default::default(),
    });
    let threads = (0..c.workers).map(|w| { let s = s.clone(); std::thread::spawn(move || s.worker(w)) }).collect();
    Box::into_raw(Box::new(Engine { s, threads, preroll: (lead as usize).div_ceil(n) as i32 }))
}

#[no_mangle]
pub unsafe extern "C" fn op_preroll(e: *mut Engine) -> i32 { (*e).preroll }

/// Demande au disque ce que `[clock, clock + span)` va lire, d'après `map` (nulle : celle du moteur). Rend combien de pages manquent encore. Ne touche à
/// aucun nœud : se fait pendant que le moteur joue. Pas sur le fil de la carte.
#[no_mangle]
pub unsafe extern "C" fn op_prefetch(e: *const Engine, map: *const Map, clock: i64, span: i32) -> i32 {
    let s: &Shared = &(*e).s;
    let map = if map.is_null() { s.map.load(Acquire) } else { map };
    s.looks.iter().map(|l| l.ask(map, clock, span as usize, s.sr)).sum()
}

#[no_mangle]
pub unsafe extern "C" fn op_process(e: *mut Engine, pos: i64, l: *mut f32, r: *mut f32, deadline: u64) -> i32 {
    (*e).s.process(pos, [l, r], deadline, None)
}

/// Une autre sortie que celle que rend `op_process` : ce qu'un nœud a donné au dernier bloc (une paire de la carte). Sur le fil qui vient de le calculer.
#[no_mangle]
pub unsafe extern "C" fn op_output(e: *mut Engine, node: i32, l: *mut f32, r: *mut f32) {
    let s: &Shared = &(*e).s;
    let nd = &*s.nodes[node as usize].get();
    let on = s.active[node as usize].load(Relaxed) && !nd.outs[0].silent;
    for (c, d) in [l, r].into_iter().enumerate() {
        let o = std::slice::from_raw_parts_mut(d, s.n);
        if on { o.copy_from_slice(&nd.outs[0].buf[c]) } else { o.fill(0.0) }
    }
}

/// `dst` reprend à l'horloge `clock` ce que `src` a laissé là : rampes, compresseurs, lecteurs, lignes à retard. Les plugins,
/// eux, sont les mêmes instances. `edit` : les faders vont à leur nouvelle valeur au lieu de garder l'ancienne. Ni allocation ni verrou : le fil audio s'en sert. Ni l'un ni l'autre ne doit tourner.
/// Un nœud se reconnaît à sa clé (paire : lui-même, impaire : son double sans effet, qui n'a que ses arêtes). Rend le
/// nombre de nœuds repris.
#[no_mangle]
pub unsafe extern "C" fn op_adopt(dst: *mut Engine, src: *mut Engine, clock: i64, edit: i32) -> i32 {
    let (d, s): (&Shared, &Shared) = (&(*dst).s, &(*src).s);
    let mut count = 0;
    for &(key, i) in &d.keys {
        let Ok(k) = s.keys.binary_search_by_key(&key, |x| x.0) else { continue };
        let j = s.keys[k].1;
        let (a, b) = (&mut *d.nodes[i].get(), &mut *s.nodes[j].get());
        let class = (*d.morph.get()).as_ref().filter(|_| edit != 0).map_or(morph::PLAIN, |m| m.class[i]);
        if class == morph::NEW { continue; }
        let clock = if class == morph::REPLAY || class == morph::DEFER { clock + d.n as i64 } else { clock };
        if d.key[i] == s.key[j] && d.key[i] & 1 == 0 {
            a.gain = b.gain;
            for (k, x) in a.taps.iter_mut().enumerate() { let Some(y) = (if edit != 0 { b.taps.iter().find(|y| y.print == x.print) } else { b.taps.get(k) }) else { continue }; let want = x.level.target(); x.level = y.level; if edit != 0 { x.level.set(want, (GAIN_RAMP * d.sr) as i32); } if let (Some(x), Some(y)) = (&mut x.auto, &y.auto) { x.resume(y); } }
            if let (Some(x), Some(y)) = (&mut a.auto, &b.auto) { x.resume(y); }
            morph::adopt_chain(&mut a.fx, &b.fx, a.fade.as_ref().and_then(|f| f.mid.as_ref()), clock);
            let single = class == morph::SINGLE || class == morph::DEFER;
            if !single && a.clip.is_some() && b.clip.is_some() { std::mem::swap(&mut a.clip, &mut b.clip); }
            if !single { a.player = b.player; }
            if let (Some(x), Some(y)) = (&mut a.tail, &b.tail) { *x = *y; }
            a.ran = b.ran;
            if single {} else if let (Some(x), Some(y)) = (&mut a.notes, &b.notes) { x.follow = y.follow; x.held = y.held; }
            if edit == 0 { for g in 0..2 { d.gains[i][g].store(s.gains[j][g].load(Relaxed), Relaxed); } }
            count += 1;
        }
        for e in a.edges.iter_mut().filter(|e| !e.rise) {
            let Some(x) = &mut e.delay else { continue };
            // Le double d'un nœud peut en avoir un second, pour sa clé : la ligne est dans l'un des deux.
            for &(_, j) in s.keys[s.keys.partition_point(|x| x.0 < key)..].iter().take_while(|x| x.0 == key) {
                let y = (*s.nodes[j].get()).edges.iter().find(|f| f.key == e.key && f.out == e.out && e.key > 0).and_then(|f| f.delay.as_ref());
                if let Some(y) = y { x.adopt(y, clock); }
            }
        }
    }
    count
}

/// Repartir ailleurs, après un silence, avec un autre partage en moteurs : `dst` ne reprend de `src` que ce qui ne tient pas à l'horloge, les notes que tient
/// chaque instrument (reconnu par son instance) et l'état des effets internes. Ni l'un ni l'autre ne doit tourner.
#[no_mangle]
pub unsafe extern "C" fn op_handoff(dst: *mut Engine, src: *mut Engine) {
    let (d, s): (&Shared, &Shared) = (&(*dst).s, &(*src).s);
    fn instrument(fx: &[Slot]) -> Option<u64> {
        fx.iter().find_map(|x| match &x.fx { Fx::Instrument(..) | Fx::Remote { post: Some(_), .. } => Some(x.print), Fx::Rack { voices, .. } => voices.iter().find_map(|v| instrument(&v.fx)), _ => None })
    }
    for a in &d.nodes {
        let a = &mut *a.get();
        let Some(p) = instrument(&a.fx).filter(|_| a.player.is_some()) else { continue };
        if let Some(b) = s.nodes.iter().map(|b| &*b.get()).find(|b| b.player.is_some() && instrument(&b.fx) == Some(p)) { a.player = b.player; }
    }
    for &(key, i) in d.keys.iter().filter(|k| d.key[k.1] & 1 == 0) {
        let Ok(k) = s.keys.binary_search_by_key(&key, |x| x.0) else { continue };
        let j = s.keys[k].1;
        if s.key[j] != d.key[i] { continue; }
        let (a, b) = (&mut *d.nodes[i].get(), &*s.nodes[j].get());
        if let (Some(x), Some(y)) = (&mut a.tail, &b.tail) { *x = *y; }
        for x in &mut a.fx { if let Some(y) = b.fx.iter().find(|y| y.print == x.print) { adopt_fx(std::slice::from_mut(x), std::slice::from_ref(y), i64::MIN + 1); } }
    }
}

#[no_mangle]
pub unsafe extern "C" fn op_set_gain(e: *mut Engine, node: i32, db: f32, pan: f32) {
    let (g, s) = (pan_gains(db, pan), &(&(*e).s).gains[node as usize]);
    s[0].store(g.0.to_bits(), Relaxed);
    s[1].store(g.1.to_bits(), Relaxed);
}

#[no_mangle]
pub unsafe extern "C" fn op_node_silent(e: *mut Engine, node: i32) -> i32 { { let s: &Shared = &(*e).s; (*s.nodes[node as usize].get()).lost as i32 } }

#[no_mangle]
pub unsafe extern "C" fn op_destroy(e: *mut Engine) {
    let e = Box::from_raw(e);
    e.s.quit.store(true, SeqCst);
    e.s.signal.0.fetch_add(1, SeqCst);
    e.s.waiter.wake_all(&e.s.signal.0, false);
    for t in e.threads { let _ = t.join(); }
}

#[cfg(test)]
mod tests {
    use super::*;
    /// Un geste posé plus loin que ce qui est prêt : jusque-là, l'anneau rend du silence, pas le son d'un tour plus tôt.
    #[test]
    fn a_gap_in_the_ring_is_silent() {
        unsafe {
            let r = op_ring_create(1024);
            let one: Stereo = [vec![1.0; 256], vec![1.0; 256]];
            for k in 0..8 { (*r).write(k * 256, Some(&one), 256); }
            op_ring_rewind(r, 2048 + 300);
            (*r).write(2048 + 300, Some(&one), 256);
            let (mut a, mut b) = ([9.0f32; 300], [9.0f32; 300]);
            assert!((*r).read(2048, &mut a, &mut b) && a.iter().chain(&b).all(|x| *x == 0.0));
            assert!((*r).read(1600, &mut a[..100], &mut b[..100]) && a[..100].iter().all(|x| *x == 1.0), "ce qui était prêt reste");
            op_ring_destroy(r);
        }
    }
}
