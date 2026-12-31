//! Le MIDI minimal : des clips de notes et d'expressions, un instrument par nœud, un clavier en direct.
//! Les messages remontent d'enfant en parent jusqu'au premier nœud qui porte un instrument. C'est LUI qui sait quelles notes
//! sonnent, donc lui qui les éteint : à un saut, une boucle, un arrêt, une sortie de fenêtre, une coupure d'écoute.
use crate::dsp::{to_samples, Envelope};
use crate::map::Run;
use std::cell::UnsafeCell;
use std::sync::atomic::{AtomicBool, AtomicI64, AtomicU64, Ordering::*};

/// `src` : le clip MPE d'où il vient (0 = aucun) ; ses canaux 2 à 16 ne valent que chez lui, l'instrument les replace.
#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct OPMidi { pub at: i64, pub b: [u8; 3], pub live: u8, pub src: u32 }
/// Un message d'un clip : secondes depuis son bord gauche (bouclé : depuis IN).
#[repr(C)]
#[derive(Clone, Copy)]
pub struct OPNote { pub t: f64, pub b: [u8; 3], pub pad: [u8; 5] }
#[repr(C)]
#[derive(Clone, Copy)]
pub struct OPPass { pub at: f64, pub midi: *const OPNote, pub num: i32, pub pad: i32 }
/// Message interne : le clavier se retire, tout ce qu'il tient s'éteint.
pub const RELEASE: u8 = 1;

const LEN: usize = 1024;
/// Le clavier : un fil MIDI dépose (horloge d'arrivée, message), le trajet en direct relève. Sans verrou.
pub struct MidiIn { q: [UnsafeCell<OPMidi>; LEN], w: AtomicU64, r: AtomicU64, next: AtomicI64, off: AtomicBool }
unsafe impl Sync for MidiIn {}
#[no_mangle]
pub extern "C" fn op_midi_in_create() -> *mut MidiIn {
    Box::into_raw(Box::new(MidiIn { q: std::array::from_fn(|_| UnsafeCell::new(OPMidi::default())), w: AtomicU64::new(0), r: AtomicU64::new(0), next: AtomicI64::new(i64::MIN), off: AtomicBool::new(false) }))
}
#[no_mangle]
pub unsafe extern "C" fn op_midi_in_destroy(m: *mut MidiIn) { drop(Box::from_raw(m)); }
/// Un seul fil dépose. Rend 0 si la file est pleine.
#[no_mangle]
pub unsafe extern "C" fn op_midi_in_push(m: *const MidiIn, clock: i64, a: u8, b: u8, c: u8) -> i32 {
    let m = &*m;
    let w = m.w.load(Relaxed);
    if w - m.r.load(Acquire) >= LEN as u64 { return 0; }
    *m.q[w as usize % LEN].get() = OPMidi { at: clock, b: [a, b, c], live: 1, src: 0 };
    m.w.store(w + 1, Release);
    1
}
/// L'écoute se coupe (1) ou se rouvre (0).
#[no_mangle]
pub unsafe extern "C" fn op_midi_in_mute(m: *const MidiIn, off: i32) { (*m).off.store(off != 0, Release); }

/// Les messages d'un bloc, `at` = décalage dans le bloc. Réservé d'avance : au-delà, on compte au lieu d'allouer. La seconde moitié
/// ne sert qu'à relâcher : un bloc débordé perd des notes, jamais leur extinction.
pub struct Events { pub v: Vec<OPMidi>, pub lost: u32 }
impl Events {
    pub fn new(used: bool) -> Self { Events { v: Vec::with_capacity(if used { 2 * LEN } else { 0 }), lost: 0 } }
    pub fn add(&mut self, e: OPMidi) {
        let lets_go = is_off(e.b) || at_rest(e.b) || e.b[0] == RELEASE;
        if self.v.len() < if lets_go { self.v.capacity() } else { LEN.min(self.v.capacity()) } { self.v.push(e) } else { self.lost += 1 }
    }
    /// Tri stable et sans allocation (peu de messages, presque triés).
    pub fn sort(&mut self) {
        for i in 1..self.v.len() { let mut j = i; while j > 0 && self.v[j - 1].at > self.v[j].at { self.v.swap(j - 1, j); j -= 1; } }
    }
}

/// Où la timeline doit reprendre si rien n'a sauté.
#[derive(Clone, Copy, Default)]
pub struct Follow { t: i64, playing: bool, seg: u64 }
impl Follow {
    /// La lecture arrive-t-elle là où on l'attendait ?
    pub fn meets(&self, u: &Run) -> bool { u.t == self.t && u.playing == self.playing }
    pub fn at(u: &Run) -> Follow { Follow { t: u.t, playing: u.playing, seg: u.seg } }
    /// (la timeline a sauté, et ce n'est pas un simple tour de boucle)
    fn step(&mut self, u: &Run) -> (bool, bool) {
        let jump = u.t != self.t || u.playing != self.playing;
        let r = (jump, jump && u.seg != self.seg);
        *self = Follow { t: if u.playing { u.t + u.len as i64 } else { u.t }, playing: u.playing, seg: u.seg };
        r
    }
}

/// Un clip : ses messages, triés, en secondes : l'arrondi vient à la fin, sinon il se répéterait à chaque tour. `looped` : la période, et où
/// elle en est au bord gauche. `cut` : où ses notes s'éteignent. `late` : le retard avec lequel Tracktion reprend ce qui était en cours, `grid`, `edge` : la taille et le bord de ses blocs (`compat`).
pub struct MidiClip { pub ev: Vec<OPNote>, pub start: f64, pub sr: f64, pub looped: Option<(f64, f64)>, pub late: i64, pub grid: i64, pub edge: i64, pub cut: i64, pub follow: Follow, pub held: Held, pub src: u32,
    /// Après un raccord : jusqu'où les messages sont déjà partis. Une avance changée en laisse à rattraper, ou en ferait rejouer.
    pub sent: Option<i64>,
    /// Les tours qui ne sonnent pas pareil : depuis quel échantillon du projet, et leurs messages. Ceux du tour `now` sont dans `ev`.
    pub passes: Vec<(i64, Vec<OPNote>)>, pub now: usize }
fn bit(p: u8) -> u128 { 1u128 << (p & 127) }
fn bits(mut m: u128, mut f: impl FnMut(u8)) { while m != 0 { f(m.trailing_zeros() as u8); m &= m - 1; } }
fn is_on(b: [u8; 3]) -> bool { b[0] & 0xf0 == 0x90 && b[2] > 0 }
fn is_off(b: [u8; 3]) -> bool { b[0] & 0xf0 == 0x80 || b[0] & 0xf0 == 0x90 && b[2] == 0 }
fn track(held: &mut u128, b: [u8; 3]) { if is_on(b) { *held |= bit(b[1]) } else if is_off(b) { *held &= !bit(b[1]) } }
pub fn let_go(held: &mut Held, src: u32, at: i64, out: &mut Events) { held.let_go(|b| out.add(OPMidi { at, b, live: 0, src })); }

/// Les notes tenues, canal par canal : un clavier joue sur le sien, un contrôleur MPE sur plusieurs, et une note ne s'éteint que sur le canal
/// où elle a commencé. Un clip est sur le premier, sauf ses notes MPE, chacune sur le sien (2 à 16).
#[derive(Clone, Copy, Default, PartialEq, Eq, Debug)]
pub struct Held([u128; 16]);
impl Held {
    fn track(&mut self, b: [u8; 3]) { track(&mut self.0[(b[0] & 15) as usize], b) }
    pub fn or(&mut self, o: &Held) { for (a, b) in self.0.iter_mut().zip(&o.0) { *a |= b; } }
    fn has(&self, b: [u8; 3]) -> bool { self.0[(b[0] & 15) as usize] & bit(b[1]) != 0 }
    pub fn any(&self) -> bool { self.0.iter().any(|x| *x != 0) }
    fn let_go(&mut self, mut put: impl FnMut([u8; 3])) { for (c, m) in self.0.iter_mut().enumerate() { bits(std::mem::take(m), |p| put([0x80 | c as u8, p, 0])); } }
}

/// Ce que des messages ont laissé sur un canal : la dernière valeur de chaque expression, la vélocité de chaque note en cours.
#[derive(Clone, Copy)]
struct Past { vel: [u8; 128], cc: [u8; 128], poly: [u8; 128], on: u128, ccs: u128, polys: u128, wide: [Option<[u8; 3]>; 3] }
impl Past {
    fn of(ev: &[OPNote]) -> [Past; 16] {
        let mut all = [Past { vel: [0; 128], cc: [0; 128], poly: [0; 128], on: 0, ccs: 0, polys: 0, wide: [None; 3] }; 16];
        for x in ev {
            let p = &mut all[(x.b[0] & 15) as usize];
            let (k, v) = ((x.b[1] & 127) as usize, x.b[2]);
            track(&mut p.on, x.b);
            match x.b[0] & 0xf0 {
                0x90 => p.vel[k] = v,
                0xa0 => { p.poly[k] = v; p.polys |= bit(x.b[1]); }
                0xb0 => { p.cc[k] = v; p.ccs |= bit(x.b[1]); }
                0xc0 => p.wide[0] = Some(x.b),
                0xd0 => p.wide[1] = Some(x.b),
                0xe0 => p.wide[2] = Some(x.b),
                _ => {}
            }
        }
        all
    }
}

impl MidiClip {
    /// Les messages du tour en cours à `t` du projet. Les tours ne diffèrent que par la hauteur : à un échantillon près, rien ne se perd.
    fn tune(&mut self, t: i64) {
        if self.passes.is_empty() { return; }
        let k = self.passes.partition_point(|p| p.0 <= t + 1).saturating_sub(1);
        if k != self.now { std::mem::swap(&mut self.ev, &mut self.passes[self.now].1); std::mem::swap(&mut self.ev, &mut self.passes[k].1); self.now = k; }
    }
    fn at(&self, base: f64, x: &OPNote) -> i64 {
        let k = to_samples(base + x.t, self.sr);
        // Tracktion choisit le bloc avant d'arrondir : à moins d'un demi-échantillon de sa fin, un message y reste.
        if self.grid > 0 && (k - self.edge).rem_euclid(self.grid) == 0 && (base + x.t) * self.sr < k as f64 - 1e-6 { k - 1 } else { k }
    }
    /// Le premier message qui n'est pas encore passé quand la lecture arrive à `t` d'un saut. Tracktion compare des secondes : une note
    /// posée entre deux échantillons, arrondie sur `t`, est pour lui déjà commencée (donc reprise, donc en retard).
    fn next(&self, base: f64, t: i64, landed: bool) -> usize {
        self.ev.partition_point(|x| if self.late > 0 && landed { (base + x.t) * self.sr < t as f64 - 1e-6 } else { self.at(base, x) < t })
    }
    /// Le tour en cours à l'échantillon `t` : son début (secondes, échantillons), et le début du suivant.
    fn turn(&self, t: i64) -> (f64, i64, i64) {
        let Some((per, phase)) = self.looped else { return (self.start, i64::MIN, i64::MAX) };
        let base = |k: i64| self.start - phase + k as f64 * per;
        let edge = |k: i64| to_samples(base(k), self.sr);
        let mut k = ((t as f64 / self.sr - self.start + phase) / per).floor() as i64;
        while edge(k + 1) <= t { k += 1; }
        while edge(k) > t { k -= 1; }
        (base(k), edge(k), edge(k + 1))
    }
    /// L'état des expressions puis les notes déjà commencées à `t`, sauf celles qui finissent là.
    fn resume(&mut self, t: i64, last: i64, at: i64, late: i64, out: &mut Events) {
        let (base, ..) = self.turn(t);
        let i = self.next(base, t, late > 0);
        let mut p = Past::of(&self.ev[..i]);
        for x in self.ev[i..].iter().take_while(|x| self.at(base, x) <= t + late) { if is_off(x.b) { p[(x.b[0] & 15) as usize].on &= !bit(x.b[1]); } }
        let at = (at + late).min(last);
        let mut add = |b| out.add(OPMidi { at, b, live: 0, src: self.src });
        for (c, p) in p.iter().enumerate() {
            // Un canal MPE dont la note est finie n'a rien à reprendre : la suivante apporte ses valeurs.
            if self.src != 0 && c > 0 && p.on == 0 { continue; }
            let c = c as u8;
            for b in p.wide.into_iter().flatten() { add(b); }
            bits(p.ccs, |k| add([0xb0 | c, k, p.cc[k as usize]]));
            bits(p.polys, |k| add([0xa0 | c, k, p.poly[k as usize]]));
            bits(p.on, |k| add([0x90 | c, k, p.vel[k as usize]]));
            self.held.0[c as usize] |= p.on;
        }
    }
    pub fn render(&mut self, u: &Run, e: &Envelope, out: &mut Events) {
        // Avant le bord d'un groupe, rien ne joue : à l'ouverture, ce qui est en cours sera repris.
        if u.pre { self.follow = Follow::default(); self.held = Held::default(); return; }
        // L'instrument a déjà tout éteint : ne rien éteindre deux fois.
        // `compat` : l'entrée dans un groupe bouclé est un saut, comme chacun de ses tours.
        let jump = self.follow.step(u).0 || self.late > 0 && u.split > 0 && u.split == u.off;
        if jump { self.held = Held::default(); }
        if !u.playing { return; }
        self.edge = u.t - u.off as i64;
        let split = if self.late > 0 { u.split as i64 } else { 0 };
        let last = (u.off + u.len) as i64 - 1 - split;
        let mut landed = jump;
        let (mut t, end) = (u.t.max(e.s_in), (u.t + u.len as i64).min(e.s_out));
        let at = |x: i64| u.off as i64 - split + x - u.t;
        self.tune(t + u.skew);
        // Le bord gauche d'un clip bouclé peut tomber au milieu d'un tour.
        if t < end && (jump && (u.t > e.s_in || self.late > 0 && u.t == e.s_in) || self.looped.is_some() && t == e.s_in) { self.resume(t, last, at(t), if jump && u.t == t { self.late } else { 0 }, out); }
        let mut low = i64::MIN;
        match self.sent.take() {
            Some(s) if !jump && s < u.t => {
                let (base, ..) = self.turn(u.t);
                for x in &self.ev { let k = self.at(base, x); if k >= s.max(e.s_in) && k < u.t && k < e.s_out { self.held.track(x.b); out.add(OPMidi { at: at(u.t), b: x.b, live: 0, src: self.src }); } }
            }
            Some(s) if !jump && s > u.t => { low = s; if s > u.t + u.len as i64 { self.sent = Some(s); } }
            _ => {}
        }
        while t < end {
            let (base, from, next) = self.turn(t);
            self.tune(t + u.skew);
            let mut turn = t == from && t > e.s_in;
            // Tracktion pose les expressions du nouveau tour avant d'éteindre l'ancien ; ici non : une pédale reprise le retiendrait.
            if turn && self.late == 0 { let_go(&mut self.held, self.src, at(t), out); }
            let stop = end.min(next);
            let i = self.next(base, t, std::mem::take(&mut landed) && t == u.t);
            for x in &self.ev[i..] {
                let k = self.at(base, x);
                if turn && (k > t || is_on(x.b)) { let_go(&mut self.held, self.src, at(t), out); turn = false; }
                if k >= stop { break; }
                if k < low { continue; }
                self.held.track(x.b);
                out.add(OPMidi { at: at(k), b: x.b, live: 0, src: self.src });
            }
            if turn { let_go(&mut self.held, self.src, at(t), out); }
            t = stop;
        }
        let cut = self.cut.min(e.s_out);
        if u.t < cut && u.t + u.len as i64 >= cut { let_go(&mut self.held, self.src, at(cut).min(last), out); }
        // Une boucle de groupe ne se voit que d'ici, si l'instrument est plus haut.
        if u.end { let_go(&mut self.held, self.src, last, out); }
    }
}

/// Le nœud qui porte l'instrument : ce qui sonne, venu des clips et du clavier, et ce que les clips ont bougé (`ccs`, `polys`,
/// `wide` : pression, bend) sans l'avoir remis au repos.
#[derive(Clone, Copy, Default)]
pub struct Player { pub follow: Follow, pub clips: Held, pub live: Held, down: Down, ccs: Held, polys: Held, wide: [u16; 2], seats: [Seat; 15], turn: u64 }
/// Un canal MPE de l'instrument (2 à 16) : le clip et le canal du clip qui l'occupent, quand il a servi, et si son étendue de bend est dite.
#[derive(Clone, Copy, Default)]
struct Seat { src: u32, ch: u8, used: u64, told: bool }
/// L'étendue du bend d'une note MPE, en demi-tons : celle de la norme.
const REACH: u8 = 48;
/// Les contrôleurs qui ont un repos : la molette et les pédales. Les autres (volume, filtre…) restent où ils sont, comme dans l'app.
const RESTS: u128 = 1 << 1 | 0x3f << 64;
fn at_rest(b: [u8; 3]) -> bool { match b[0] & 0xf0 { 0xb0 => RESTS & bit(b[1]) != 0 && b[2] == 0, 0xd0 => b[1] == 0, 0xe0 => b[1] == 0 && b[2] == 64, _ => false } }
/// Ce que le clavier tient sans être une note, canal par canal : pédales et molette, pression, bend.
#[derive(Clone, Copy, Default)]
pub struct Down { ccs: Held, wide: [u16; 2] }
impl Down {
    fn any(&self) -> bool { self.ccs.any() || self.wide != [0; 2] }
    fn moved(&mut self, b: [u8; 3]) {
        let (c, on) = ((b[0] & 15) as usize, !at_rest(b));
        match b[0] & 0xf0 {
            0xb0 if RESTS & bit(b[1]) != 0 => { let m = &mut self.ccs.0[c]; if on { *m |= bit(b[1]) } else { *m &= !bit(b[1]) } }
            k @ (0xd0 | 0xe0) => { let m = &mut self.wide[(k == 0xe0) as usize]; if on { *m |= 1 << c } else { *m &= !(1 << c) } }
            _ => {}
        }
    }
    fn let_go(&mut self, mut put: impl FnMut([u8; 3])) {
        for c in 0..16u8 {
            bits(std::mem::take(&mut self.ccs.0[c as usize]), |k| put([0xb0 | c, k, 0]));
            if self.wide[0] >> c & 1 != 0 { put([0xd0 | c, 0, 0]); }
            if self.wide[1] >> c & 1 != 0 { put([0xe0 | c, 0, 64]); }
        }
        self.wide = [0; 2];
    }
}
impl Player {
    pub fn sounding(&self) -> bool { self.clips.any() || self.ccs.any() || self.polys.any() || self.live.any() || self.down.any() || self.wide != [0; 2] }
    fn moved(&mut self, b: [u8; 3]) {
        let c = (b[0] & 15) as usize;
        let set = |m: &mut u128, on: bool| if on { *m |= bit(b[1]) } else { *m &= !bit(b[1]) };
        let wide = |m: &mut u16, on: bool| if on { *m |= 1 << c } else { *m &= !(1 << c) };
        match b[0] & 0xf0 {
            0xa0 => set(&mut self.polys.0[c], b[2] > 0),
            0xb0 if RESTS & bit(b[1]) != 0 => set(&mut self.ccs.0[c], b[2] > 0),
            0xd0 => wide(&mut self.wide[0], b[1] > 0),
            0xe0 => wide(&mut self.wide[1], b[1] != 0 || b[2] != 64),
            _ => {}
        }
    }
    /// Les notes de clip s'éteignent, l'instrument est rendu neutre.
    fn clear(&mut self, at: i64, out: &mut Events) {
        let_go(&mut self.clips, 0, at, out);
        let mut add = |b| out.add(OPMidi { at, b, live: 0, src: 0 });
        for c in 0..16u8 {
            bits(std::mem::take(&mut self.ccs.0[c as usize]), |k| add([0xb0 | c, k, 0]));
            bits(std::mem::take(&mut self.polys.0[c as usize]), |k| add([0xa0 | c, k, 0]));
            if self.wide[0] >> c & 1 != 0 { add([0xd0 | c, 0, 0]); }
            if self.wide[1] >> c & 1 != 0 { add([0xe0 | c, 0, 64]); }
        }
        self.wide = [0; 2];
    }
    /// Un message d'une note MPE, porté sur le canal que l'instrument donne à cette note : le sien s'il l'a déjà, sinon celui qui se tait depuis le
    /// plus longtemps ; à quinze notes, la plus ancienne s'arrête. `rest` : la suite du bloc. Les valeurs d'une note arrivent juste avant elle, donc
    /// seules celles qu'une note suit ouvrent un canal : une note qui a perdu le sien ne le reprend pas.
    fn seat(&mut self, x: OPMidi, rest: &[OPMidi], out: &mut Events) -> Option<OPMidi> {
        let ch = x.b[0] & 15;
        let i = match self.seats.iter().position(|s| s.src == x.src && s.ch == ch) {
            Some(i) => i,
            None => {
                let opens = |y: &OPMidi| y.src == x.src && y.b[0] == 0x90 | ch && is_on(y.b);
                if !opens(&x) && !rest.iter().take_while(|y| y.at == x.at).any(opens) { return None; }
                let i = (0..15).min_by_key(|i| (self.clips.0[i + 1] | self.live.0[i + 1] != 0, self.seats[*i].used)).unwrap();
                bits(std::mem::take(&mut self.clips.0[i + 1]), |p| out.add(OPMidi { b: [0x81 + i as u8, p, 0], ..x }));
                self.seats[i] = Seat { src: x.src, ch, ..self.seats[i] };
                i
            }
        };
        let (s, c) = (&mut self.seats[i], i as u8 + 1);
        if !s.told { s.told = true; for (k, v) in [(101, 0), (100, 0), (6, REACH), (38, 0), (101, 127), (100, 127)] { out.add(OPMidi { b: [0xb0 | c, k, v], ..x }); } }
        if is_on(x.b) || is_off(x.b) { self.turn += 1; s.used = self.turn; }
        Some(OPMidi { b: [x.b[0] & 0xf0 | c, x.b[1], x.b[2]], ..x })
    }
    /// Filtre les messages du bloc et ajoute les extinctions. `env` : la fenêtre du nœud, s'il en a une.
    pub fn run(&mut self, runs: &[Run], env: Option<&Envelope>, input: &mut Events, out: &mut Events) {
        input.sort();
        out.v.clear();
        let mut k = 0;
        for u in runs {
            let (jump, cut) = self.follow.step(u);
            let (a, b) = env.map_or((0, u.len), |e| e.inside(u));
            let (off, last) = (u.off as i64, (u.off + u.len) as i64);
            if jump || a == b { self.clear(off, out); }
            if cut { for s in &mut self.seats { s.told = false; } }
            if cut || a == b { self.live.let_go(|b| out.add(OPMidi { at: off, b, live: 1, src: 0 })); }
            while k < input.v.len() && input.v[k].at < last {
                let mut x = input.v[k];
                k += 1;
                // Le clavier se retire : personne ne lui relâchera sa pédale. À un saut ou un arrêt, le pied y est encore.
                if x.b[0] == RELEASE { let mut put = |b| out.add(OPMidi { at: x.at, b, live: 1, src: 0 }); self.live.let_go(&mut put); self.down.let_go(&mut put); continue; }
                let inside = x.at >= off + a as i64 && x.at < off + b as i64;
                if !inside && !is_off(x.b) && !(x.live != 0 && at_rest(x.b)) { continue; }
                // Rejouer une note qui sonne : elle s'éteint d'abord, comme dans Tracktion.
                let voice = x.live == 0 && x.src != 0 && x.b[0] & 15 != 0;
                if voice { let Some(y) = self.seat(x, &input.v[k..], out) else { continue }; x = y; }
                if is_on(x.b) && x.live == 0 && self.clips.has(x.b) { out.add(OPMidi { b: [0x80 | x.b[0] & 15, x.b[1], 0], ..x }); }
                // Une note MPE garde son bend en s'éteignant : le remettre au repos ferait glisser sa fin.
                if x.live != 0 { self.live.track(x.b); self.down.moved(x.b); } else { self.clips.track(x.b); if !voice { self.moved(x.b); } }
                out.add(x);
            }
            if b < u.len && b > a { self.clear(off + b as i64, out); let at = off + b as i64; self.live.let_go(|b| out.add(OPMidi { at, b, live: 1, src: 0 })); }
        }
        input.v.clear();
        out.sort();
    }
}

/// Ce qui part vers un instrument isolé. Un bloc que l'hôte n'a pas pris ne perd rien : ce qu'il portait encore d'utile ouvre le suivant.
pub struct Post { sent: Held, want: Held, owed: Vec<OPMidi>, flood: bool }
impl Post {
    pub fn new() -> Post { Post { sent: Held::default(), want: Held::default(), owed: Vec::with_capacity(LEN), flood: false } }
    pub fn miss(&mut self, notes: &[OPMidi]) {
        for x in notes {
            self.want.track(x.b);
            if self.owed.len() < LEN { self.owed.push(*x) } else { self.flood = true }
        }
    }
    /// Écrit les messages du bloc dans `to` et rend leur nombre.
    pub fn send(&mut self, notes: &[OPMidi], to: &mut [OPMidi]) -> usize {
        let mut n = 0;
        let mut put = |x: OPMidi| if n < to.len() { to[n] = x; n += 1; };
        if self.flood { self.sent.let_go(|b| put(OPMidi { at: 0, b, live: 0, src: 0 })); self.owed.clear(); self.flood = false; self.want = Held::default(); }
        for x in self.owed.drain(..) {
            // Une note commencée et finie pendant la panne n'est pas jouée.
            if is_on(x.b) && !self.want.has(x.b) || is_off(x.b) && !self.sent.has(x.b) { continue; }
            self.sent.track(x.b);
            put(OPMidi { at: 0, ..x });
        }
        for x in notes { self.sent.track(x.b); put(*x); }
        self.want = self.sent;
        n
    }
}

impl MidiIn {
    /// Ce qui est arrivé avant `pos`, retardé d'un bloc tout juste : l'écart entre deux notes est gardé.
    pub unsafe fn pull(&self, pos: i64, n: usize, out: &mut Events) {
        let (mut r, w) = (self.r.load(Relaxed), self.w.load(Acquire));
        let off = self.off.load(Acquire);
        if off { out.add(OPMidi { at: 0, b: [RELEASE, 0, 0], live: 1, src: 0 }); }
        // Son nœud n'a pas tourné (tête hors du groupe) : une note jouée pendant ce temps n'est pas rejouée en y entrant.
        let slept = self.next.swap(pos + n as i64, Relaxed) != pos;
        while r < w {
            let e = *self.q[r as usize % LEN].get();
            let at = e.at + n as i64 - pos;
            if at >= n as i64 { break; }
            if !off && !(slept && at < 0 && is_on(e.b)) { out.add(OPMidi { at: at.max(0), ..e }); }
            r += 1;
        }
        self.r.store(r, Release);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::map::local;
    const SR: f64 = 48000.0;
    fn n(t: f64, a: u8, b: u8, c: u8) -> OPNote { OPNote { t, b: [a, b, c], pad: [0; 5] } }
    fn clip(ev: Vec<OPNote>, start: f64, looped: Option<(f64, f64)>) -> MidiClip { MidiClip { ev, start, sr: SR, looped, late: 0, grid: 0, edge: 0, cut: i64::MAX, follow: Default::default(), held: Held::default(), src: 0, sent: None, passes: vec![], now: 0 } }
    /// Joue de `from` à `to`, et rend les messages à leur échantillon absolu.
    fn play(c: &mut MidiClip, e: &Envelope, from: i64, to: i64, block: usize) -> Vec<(i64, [u8; 3])> {
        let (mut v, mut t) = (vec![], from);
        while t < to {
            let mut out = Events::new(true);
            for u in local(std::ptr::null(), t, block, &[]).iter() { c.render(u, e, &mut out); }
            out.sort();
            v.extend(out.v.iter().map(|x| (t + x.at, x.b)).filter(|x| x.0 < to));
            t += block as i64;
        }
        v
    }
    /// Un clip bouclé dans un groupe bouclé : chaque tour a ses messages, à toute taille de bloc, et après un saut.
    #[test]
    fn each_turn_has_its_own() {
        let ev = |v: u8| vec![n(0.0, 0xe1, 0, v), n(0.0, 0x91, 60, 9), n(0.1, 0x81, 60, 0)];
        let at = |s: f64| crate::dsp::to_samples(s, SR);
        let e = Envelope::new(1.0, 2.0, SR, 0.0, 0.0, 0, 0, 0.0, 0.0);
        let f = [crate::map::Fold { start: at(1.0), end: at(5.0), open: at(1.0), close: at(5.0), inn: at(1.0), len: at(1.0), from: 1.0, per: 1.0, sr: SR }];
        let make = || { let mut c = clip(ev(0), 1.0, Some((0.25, 0.0))); c.src = 1; c.passes = vec![(at(1.0), vec![]), (at(1.5), ev(1)), (at(2.0), ev(2)), (at(3.25), ev(3))]; c };
        let run = |from: i64, block: usize| {
            let (mut c, mut v, mut t) = (make(), vec![], from);
            while t < at(5.0) {
                let mut out = Events::new(true);
                for u in local(std::ptr::null(), t, block, &f).iter() { c.render(u, &e, &mut out); }
                v.extend(out.v.iter().filter(|x| x.b[0] == 0xe1).map(|x| (t + x.at, x.b[2])));
                t += block as i64;
            }
            v
        };
        let a = run(0, 512);
        assert_eq!(a.iter().map(|x| x.1).collect::<Vec<_>>(), [0, 0, 1, 1, 2, 2, 2, 2, 2, 3, 3, 3, 3, 3, 3, 3]);
        for b in [32, 100, 4096] { assert!(run(0, b) == a, "bloc {b}"); }
        assert_eq!(run(at(3.3), 512).iter().map(|x| x.1).collect::<Vec<_>>(), [3; 7]);
    }
    #[test]
    fn same_messages_at_any_block() {
        let ev = vec![n(0.0, 0xb0, 1, 3), n(0.0, 0x90, 60, 9), n(0.05, 0x90, 64, 9), n(0.11, 0x80, 60, 0), n(0.2, 0x90, 67, 9)];
        let e = Envelope::new(0.10371, 7.0013, SR, 0.0, 0.0, 0, 0, 0.0, 0.0);
        let run = |b| play(&mut clip(ev.clone(), 0.10371, Some((0.2137, 0.07))), &e, 0, 400000, b);
        let a = run(512);
        assert!(a.len() > 100);
        for b in [32, 100, 128, 1024] { assert!(run(b) == a, "bloc {b}"); }
        // La période reste exacte au dernier tour.
        let k = a.iter().filter(|x| x.1 == [0x90, 60, 9]).last().unwrap();
        let turns = ((k.0 as f64 / SR - 0.10371 + 0.07) / 0.2137).round();
        assert!((k.0 as f64 - (0.10371 - 0.07 + turns * 0.2137) * SR).abs() <= 0.5 + 1e-6);
    }
    #[test]
    fn resumes_in_the_middle() {
        let ev = vec![n(0.0, 0xe0, 0, 80), n(0.0, 0x90, 60, 77), n(0.1, 0x90, 64, 50), n(0.2, 0x80, 64, 0), n(0.4, 0xe0, 0, 64), n(1.0, 0x80, 60, 0)];
        let e = Envelope::new(0.0, 2.0, SR, 0.0, 0.0, 0, 0, 0.0, 0.0);
        let v = play(&mut clip(ev, 0.0, None), &e, 14400, 60000, 256);
        assert_eq!(v, vec![(14400, [0xe0, 0, 80]), (14400, [0x90, 60, 77]), (19200, [0xe0, 0, 64]), (48000, [0x80, 60, 0])]);
    }
    #[test]
    fn a_refused_block_leaves_nothing_hanging() {
        let m = |b: [u8; 3]| OPMidi { at: 7, b, live: 0, src: 0 };
        let (mut p, mut to) = (Post::new(), [OPMidi::default(); 2048]);
        assert_eq!(p.send(&[m([0x90, 60, 1])], &mut to), 1);
        p.miss(&[m([0x80, 60, 0]), m([0x90, 62, 1]), m([0x80, 62, 0]), m([0x90, 64, 1])]);
        let k = p.send(&[], &mut to);
        assert_eq!(to[..k].iter().map(|x| (x.at, x.b)).collect::<Vec<_>>(), vec![(0, [0x80, 60, 0]), (0, [0x90, 64, 1])]);
        for i in 0..2000 { p.miss(&[m([0x90, (i % 128) as u8, 1])]); }
        let k = p.send(&[], &mut to);
        assert!(k == 1 && to[0].b == [0x80, 64, 0] && !p.sent.any());
    }
    #[test]
    fn a_live_note_ends_on_its_own_channel() {
        let run = |t: i64, playing| [Run { len: 64, t, playing, seg: t as u64, ..Run::default() }];
        for how in ["saut", "arrêt", "coupure"] {
            let (mut p, mut i, mut o) = (Player::default(), Events::new(true), Events::new(true));
            p.run(&run(0, true), None, &mut i, &mut o);
            for b in [[0x92, 60, 90], [0x95, 60, 90], [0x95, 62, 90]] { i.add(OPMidi { at: 3, b, live: 1, src: 0 }); }
            p.run(&run(64, true), None, &mut i, &mut o);
            i.add(OPMidi { at: 1, b: [0x85, 62, 0], live: 1, src: 0 });
            p.run(&run(128, true), None, &mut i, &mut o);
            if how == "coupure" { i.add(OPMidi { at: 0, b: [RELEASE, 0, 0], live: 1, src: 0 }); }
            p.run(&run(if how == "saut" { 9000 } else { 192 }, how != "arrêt"), None, &mut i, &mut o);
            assert_eq!(o.v.iter().map(|x| x.b).collect::<Vec<_>>(), [[0x82, 60, 0], [0x85, 60, 0]], "{how}");
            assert!(!p.sounding());
        }
        // Un hôte qui a manqué des blocs : même chose.
        let (mut p, mut to) = (Post::new(), [OPMidi::default(); 2048]);
        p.send(&[OPMidi { at: 0, b: [0x93, 60, 1], live: 1, src: 0 }], &mut to);
        for i in 0..2000 { p.miss(&[OPMidi { at: 0, b: [0x90, (i % 128) as u8, 1], live: 0, src: 0 }]); }
        assert!(p.send(&[], &mut to) == 1 && to[0].b == [0x83, 60, 0]);
    }
    #[test]
    fn a_pedal_does_not_stay_down() {
        let run = |t: i64| [Run { len: 64, t, playing: true, ..Run::default() }];
        let e = Envelope::new(0.0, 0.004, SR, 0.0, 0.0, 0, 0, 0.0, 0.0);      // la fenêtre se ferme à l'échantillon 192
        let press = |p: &mut Player, i: &mut Events, o: &mut Events| {
            p.run(&run(0), Some(&e), i, o);
            for b in [[0xb1, 64, 127], [0xe1, 0, 90]] { i.add(OPMidi { at: 3, b, live: 1, src: 0 }); }
            p.run(&run(64), Some(&e), i, o);
        };
        let (mut p, mut i, mut o) = (Player::default(), Events::new(true), Events::new(true));
        press(&mut p, &mut i, &mut o);
        i.add(OPMidi { at: 0, b: [RELEASE, 0, 0], live: 1, src: 0 });
        p.run(&run(128), Some(&e), &mut i, &mut o);
        assert_eq!(o.v.iter().map(|x| x.b).collect::<Vec<_>>(), [[0xb1, 64, 0], [0xe1, 0, 64]], "écoute coupée");
        let (mut p, mut i, mut o) = (Player::default(), Events::new(true), Events::new(true));
        press(&mut p, &mut i, &mut o);
        i.add(OPMidi { at: 5, b: [0xb1, 64, 0], live: 1, src: 0 });
        p.run(&run(256), Some(&e), &mut i, &mut o);
        assert_eq!(o.v.iter().map(|x| x.b).collect::<Vec<_>>(), [[0xb1, 64, 0]], "relâchée hors du groupe");
    }
    /// Un bloc débordé perd des notes, jamais une extinction : l'instrument croirait la touche encore enfoncée, sans que rien ne la lui relâche.
    #[test]
    fn a_flooded_block_still_lets_go() {
        let mut p = Player::default();
        let u = [Run { len: 512, playing: true, ..Run::default() }];
        let (mut i, mut o) = (Events::new(true), Events::new(true));
        i.add(OPMidi { at: 0, b: [0x90, 61, 90], live: 0, src: 0 });
        for k in 0..600 { i.add(OPMidi { at: k / 2, b: [0x90, 60, 90], live: 0, src: 0 }); }
        i.add(OPMidi { at: 400, b: [0x80, 60, 0], live: 0, src: 0 });
        p.run(&u, None, &mut i, &mut o);
        let mut held = 0; for x in &o.v { track(&mut held, x.b); }
        assert!(o.lost > 0 && held == bit(61), "la note reste enfoncée");
    }
    /// Deux clips MPE qui parlent tous deux du canal 2 : l'instrument leur donne un canal à chacun, et rien ne se mélange.
    #[test]
    fn mpe_clips_do_not_share_a_channel() {
        let run = |t: i64| [Run { len: 64, t, playing: true, ..Run::default() }];
        let (mut p, mut i, mut o) = (Player::default(), Events::new(true), Events::new(true));
        let mut step = |p: &mut Player, t: i64, m: &[(u32, [u8; 3])]| {
            for &(src, b) in m { i.add(OPMidi { at: 0, b, live: 0, src }); }
            p.run(&run(t), None, &mut i, &mut o);
            o.v.iter().map(|x| x.b).filter(|b| b[0] & 0xf0 != 0xb0).collect::<Vec<_>>()
        };
        assert_eq!(step(&mut p, 0, &[(7, [0xe1, 0, 80]), (7, [0x91, 60, 9]), (8, [0xe1, 0, 30]), (8, [0x91, 60, 9])]), [[0xe1, 0, 80], [0x91, 60, 9], [0xe2, 0, 30], [0x92, 60, 9]]);
        assert_eq!(step(&mut p, 64, &[(8, [0xe1, 0, 31]), (7, [0x81, 60, 0])]), [[0xe2, 0, 31], [0x81, 60, 0]]);
        // Treize de plus remplissent les canaux restants, celui du clip 7 en dernier ; la suivante prend la place de la plus ancienne, qui ne revient pas.
        for k in 0..14u8 { step(&mut p, 128 + k as i64 * 64, &[(9, [0x91 + k, 40 + k, 9])]); }
        assert_eq!(step(&mut p, 1024, &[(10, [0xe1, 0, 9]), (10, [0x91, 90, 9])]), [[0x82, 60, 0], [0xe2, 0, 9], [0x92, 90, 9]]);
        assert!(step(&mut p, 1088, &[(8, [0xe1, 0, 32]), (8, [0x81, 60, 0])]).is_empty());
        assert_eq!(step(&mut p, 9000, &[]).len(), 15);
        assert!(!p.sounding());
    }
    #[test]
    fn mpe_resumes_only_the_notes_that_sound() {
        let ev = vec![n(0.0, 0xe1, 0, 80), n(0.0, 0x91, 60, 77), n(0.0, 0xe2, 0, 20), n(0.0, 0x92, 60, 50), n(0.1, 0x82, 60, 0), n(0.2, 0xe1, 0, 90), n(1.0, 0x81, 60, 0)];
        let e = Envelope::new(0.0, 2.0, SR, 0.0, 0.0, 0, 0, 0.0, 0.0);
        let mut c = clip(ev, 0.0, None); c.src = 5;
        assert_eq!(play(&mut c, &e, 14400, 60000, 256), vec![(14400, [0xe1, 0, 90]), (14400, [0x91, 60, 77]), (48000, [0x81, 60, 0])]);
    }
}
