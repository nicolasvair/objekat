//! Le MIDI minimal : des clips de notes et d'expressions, un instrument par nœud, un clavier en direct.
//! Les messages remontent d'enfant en parent jusqu'au premier nœud qui porte un instrument. C'est LUI qui sait quelles notes
//! sonnent, donc lui qui les éteint : à un saut, une boucle, un arrêt, une sortie de fenêtre, une coupure d'écoute.
use crate::dsp::Envelope;
use crate::map::Run;
use std::cell::UnsafeCell;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering::*};

#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct OPMidi { pub at: i64, pub b: [u8; 3], pub live: u8 }
/// Message interne : le clavier se retire, tout ce qu'il tient s'éteint.
pub const RELEASE: u8 = 1;

const LEN: usize = 1024;
/// Le clavier : un fil MIDI dépose (horloge d'arrivée, message), le trajet en direct relève. Sans verrou.
pub struct MidiIn { q: [UnsafeCell<OPMidi>; LEN], w: AtomicU64, r: AtomicU64, off: AtomicBool }
unsafe impl Sync for MidiIn {}
#[no_mangle]
pub extern "C" fn op_midi_in_create() -> *mut MidiIn {
    Box::into_raw(Box::new(MidiIn { q: std::array::from_fn(|_| UnsafeCell::new(OPMidi::default())), w: AtomicU64::new(0), r: AtomicU64::new(0), off: AtomicBool::new(false) }))
}
#[no_mangle]
pub unsafe extern "C" fn op_midi_in_destroy(m: *mut MidiIn) { drop(Box::from_raw(m)); }
/// Un seul fil dépose. Rend 0 si la file est pleine.
#[no_mangle]
pub unsafe extern "C" fn op_midi_in_push(m: *const MidiIn, clock: i64, a: u8, b: u8, c: u8) -> i32 {
    let m = &*m;
    let w = m.w.load(Relaxed);
    if w - m.r.load(Acquire) >= LEN as u64 { return 0; }
    *m.q[w as usize % LEN].get() = OPMidi { at: clock, b: [a, b, c], live: 1 };
    m.w.store(w + 1, Release);
    1
}
/// L'écoute se coupe (1) ou se rouvre (0).
#[no_mangle]
pub unsafe extern "C" fn op_midi_in_mute(m: *const MidiIn, off: i32) { (*m).off.store(off != 0, Release); }

/// Les messages d'un bloc, `at` = décalage dans le bloc. Réservé d'avance : au-delà, on compte au lieu d'allouer.
pub struct Events { pub v: Vec<OPMidi>, pub lost: u32 }
impl Events {
    pub fn new(used: bool) -> Self { Events { v: Vec::with_capacity(if used { LEN } else { 0 }), lost: 0 } }
    pub fn add(&mut self, e: OPMidi) { if self.v.len() < self.v.capacity() { self.v.push(e) } else { self.lost += 1 } }
    /// Tri stable et sans allocation (peu de messages, presque triés).
    pub fn sort(&mut self) {
        for i in 1..self.v.len() { let mut j = i; while j > 0 && self.v[j - 1].at > self.v[j].at { self.v.swap(j - 1, j); j -= 1; } }
    }
}

/// Où la timeline doit reprendre si rien n'a sauté.
#[derive(Clone, Copy, Default)]
pub struct Follow { t: i64, playing: bool, seg: u64 }
impl Follow {
    /// (la timeline a sauté, et ce n'est pas un simple tour de boucle)
    fn step(&mut self, u: &Run) -> (bool, bool) {
        let jump = u.t != self.t || u.playing != self.playing;
        let r = (jump, jump && u.seg != self.seg);
        *self = Follow { t: if u.playing { u.t + u.len as i64 } else { u.t }, playing: u.playing, seg: u.seg };
        r
    }
}

/// Un clip : ses messages, triés, en échantillons depuis son bord gauche. `looped` : bornes dans le contenu.
pub struct MidiClip { pub ev: Vec<OPMidi>, pub looped: Option<(i64, i64)>, pub follow: Follow, pub held: u128 }
fn bit(p: u8) -> u128 { 1u128 << (p & 127) }
fn track(held: &mut u128, b: [u8; 3]) {
    match b[0] & 0xf0 { 0x90 if b[2] > 0 => *held |= bit(b[1]), 0x90 | 0x80 => *held &= !bit(b[1]), _ => {} }
}
fn let_go(held: &mut u128, at: i64, live: u8, out: &mut Events) {
    while *held != 0 { let p = held.trailing_zeros() as u8; *held &= *held - 1; out.add(OPMidi { at, b: [0x80, p, 0], live }); }
}
impl MidiClip {
    pub fn render(&mut self, u: &Run, e: &Envelope, out: &mut Events) {
        // L'instrument a déjà tout éteint : ne rien éteindre deux fois.
        if self.follow.step(u).0 { self.held = 0; }
        if !u.playing { return; }
        let (mut t, end) = (u.t.max(e.s_in), (u.t + u.len as i64).min(e.s_out));
        while t < end {
            let at = |x: i64| u.off as i64 + x - u.t;
            // Position dans le contenu, et jusqu'où elle avance d'un trait.
            let k = t - e.s_in;
            let (c, left) = match self.looped { Some((a, b)) if k >= b => { let c = a + (k - a) % (b - a); (c, b - c) } Some((_, b)) => (k, b - k), None => (k, i64::MAX) };
            if self.looped.is_some_and(|(a, b)| k >= b && c == a) { let_go(&mut self.held, at(t), 0, out); }
            let n = (end - t).min(left);
            let i = self.ev.partition_point(|x| x.at < c);
            for x in self.ev[i..].iter().take_while(|x| x.at < c + n) {
                track(&mut self.held, x.b);
                out.add(OPMidi { at: at(t) + x.at - c, ..*x });
            }
            t += n;
        }
        if u.t < e.s_out && u.t + u.len as i64 >= e.s_out { let_go(&mut self.held, (u.off as i64 + e.s_out - u.t).min((u.off + u.len) as i64 - 1), 0, out); }
        // Une boucle de groupe ne se voit que d'ici, si l'instrument est plus haut.
        if u.end { let_go(&mut self.held, (u.off + u.len) as i64 - 1, 0, out); }
    }
}

/// Le nœud qui porte l'instrument : ce qui sonne, venu des clips et du clavier.
#[derive(Clone, Copy, Default)]
pub struct Player { pub follow: Follow, pub clips: u128, pub live: u128 }
impl Player {
    pub fn sounding(&self) -> bool { (self.clips | self.live) != 0 }
    /// Filtre les messages du bloc et ajoute les extinctions. `env` : la fenêtre du nœud, s'il en a une.
    pub fn run(&mut self, runs: &[Run], env: Option<&Envelope>, input: &mut Events, out: &mut Events) {
        input.sort();
        out.v.clear();
        let mut k = 0;
        for u in runs {
            let (jump, cut) = self.follow.step(u);
            let (a, b) = env.map_or((0, u.len), |e| e.inside(u));
            let (off, last) = (u.off as i64, (u.off + u.len) as i64);
            if jump { let_go(&mut self.clips, off, 0, out); }
            if cut || a == b { let_go(&mut self.live, off, 1, out); }
            while k < input.v.len() && input.v[k].at < last {
                let x = input.v[k];
                k += 1;
                if x.b[0] == RELEASE { let_go(&mut self.live, x.at, 1, out); continue; }
                let inside = x.at >= off + a as i64 && x.at < off + b as i64;
                let on = x.b[0] & 0xf0 == 0x90 && x.b[2] > 0;
                if on && !inside { continue; }
                track(if x.live != 0 { &mut self.live } else { &mut self.clips }, x.b);
                out.add(x);
            }
            if b < u.len && b > a { let_go(&mut self.clips, off + b as i64, 0, out); let_go(&mut self.live, off + b as i64, 1, out); }
        }
        input.v.clear();
        out.sort();
    }
}

impl MidiIn {
    /// Ce qui est arrivé avant `pos`, retardé d'un bloc tout juste : l'écart entre deux notes est gardé.
    pub unsafe fn pull(&self, pos: i64, n: usize, out: &mut Events) {
        let (mut r, w) = (self.r.load(Relaxed), self.w.load(Acquire));
        let off = self.off.load(Acquire);
        if off { out.add(OPMidi { at: 0, b: [RELEASE, 0, 0], live: 1 }); }
        while r < w {
            let e = *self.q[r as usize % LEN].get();
            let at = e.at + n as i64 - pos;
            if at >= n as i64 { break; }
            if !off { out.add(OPMidi { at: at.max(0), ..e }); }
            r += 1;
        }
        self.r.store(r, Release);
    }
}
