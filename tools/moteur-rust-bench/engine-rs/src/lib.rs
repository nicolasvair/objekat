//! Banc de latence : un petit graphe audio temps réel en Rust, appelé depuis C++ par une interface C
//! (`engine.h`). Aucune dépendance. Aucune allocation ni verrou dans `oers_process` ni dans les fils.
use std::cell::UnsafeCell;
use std::ffi::c_void;
use std::sync::atomic::{AtomicBool, AtomicI32, AtomicU32, AtomicU64, Ordering::*};
use std::sync::Arc;
use std::thread::JoinHandle;

mod wait;
use wait::{now_ticks, relax, ticks_to_ns, Waiter};

#[repr(C)]
#[derive(Clone, Copy)]
pub struct OESlot {
    sreq: *const AtomicU32,
    sdone: *const AtomicU32,
    input: [*mut f32; 2],
    output: [*mut f32; 2],
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct OEHost {
    req: *const AtomicU32,
    done: *const AtomicU32,
    ticket: *const AtomicU64,
    remaining: *const AtomicI32,
    dead: *const AtomicI32,
    num_slots: i32,
    slots: *const OESlot,
}

type ChainFn = extern "C" fn(*mut c_void, i32, *const *mut f32, i32);
type ThreadFn = extern "C" fn(*mut c_void, i32);

#[repr(C)]
#[derive(Clone, Copy)]
pub struct OEConfig {
    objects: i32,
    stems: i32,
    block: i32,
    workers: i32,
    spin: i32,
    mode: i32,
    live: i32,
    wait_kind: i32,
    source: *const f32,
    source_len: i64,
    num_hosts: i32,
    hosts: *const OEHost,
    ctx: *mut c_void,
    process_chain: ChainFn,
    thread_start: ThreadFn,
    thread_stop: ThreadFn,
}

const INPROC: i32 = 0;
const CHAIN: i32 = 1;
const BATCH: i32 = 2;
const HYBRID: i32 = 3;
const FADE: i64 = 480;
const WINDOW: i64 = 96_000;

/// Un hôte de plugins et ce que le moteur sait de lui. `issued`/`in_flight` : fil audio seulement.
struct Host {
    h: OEHost,
    slots: Vec<OESlot>,
    issued: UnsafeCell<u32>,
    in_flight: UnsafeCell<bool>,
    /// Position du bloc demandé : une réponse en retard ne doit jamais passer pour le bloc courant.
    issued_pos: UnsafeCell<i64>,
}

#[repr(align(64))]
struct Pad<T>(T);

struct Shared {
    c: OEConfig,
    waiter: Waiter,
    hosts: Vec<Host>,
    /// Une paire de canaux par objet. Écrit par le seul fil qui a pris le ticket de l'objet.
    bufs: Vec<UnsafeCell<[Vec<f32>; 2]>>,
    stems: Vec<UnsafeCell<[Vec<f32>; 2]>>,
    stem_left: Vec<Pad<AtomicI32>>,
    ticket: Pad<AtomicU64>,
    epoch: Pad<AtomicU32>,
    done: Pad<AtomicU32>,
    remaining: Pad<AtomicI32>,
    misses: Pad<AtomicI32>,
    /// Publiés avant `ticket` (Release), lus après une prise de ticket (Acquire).
    pos: UnsafeCell<i64>,
    input: UnsafeCell<*const f32>,
    deadline: UnsafeCell<u64>,
    tasks: AtomicI32,
    next_pos: UnsafeCell<i64>,
    quit: AtomicBool,
}
unsafe impl Sync for Shared {}
unsafe impl Send for Shared {}

pub struct Engine {
    s: Arc<Shared>,
    threads: Vec<JoinHandle<()>>,
}

#[inline]
fn gain_of(obj: i32) -> (f32, f32) {
    let g = 0.05 + 0.001 * (obj % 7) as f32;
    let pan = (obj % 5) as f32 * 0.2 - 0.4;
    (g * (1.0 - pan), g * (1.0 + pan))
}

impl Shared {
    /// La source d'un objet : l'entrée pour l'objet 0, sinon le clip (interpolation, fades).
    #[inline]
    unsafe fn render_source(&self, obj: i32, pos: i64, l: *mut f32, r: *mut f32) {
        let n = self.c.block as usize;
        let l = std::slice::from_raw_parts_mut(l, n);
        let r = std::slice::from_raw_parts_mut(r, n);
        if obj == 0 {
            let inp = std::slice::from_raw_parts(*self.input.get(), n);
            l.copy_from_slice(inp);
            r.copy_from_slice(inp);
            return;
        }
        let src = std::slice::from_raw_parts(self.c.source, self.c.source_len as usize);
        let frac = 0.25 * (obj % 4) as f32;
        let start = pos + obj as i64 * 977;
        for i in 0..n {
            let p = start + i as i64;
            let a = src[(p % self.c.source_len) as usize];
            let b = src[((p + 1) % self.c.source_len) as usize];
            let w = p % WINDOW;
            let edge = w.min(WINDOW - 1 - w);
            let fade = if edge < FADE { edge as f32 / FADE as f32 } else { 1.0 };
            let v = (a + frac * (b - a)) * fade;
            l[i] = v;
            r[i] = v;
        }
    }

    #[inline]
    unsafe fn finish(&self, obj: i32, sl: *const f32, sr: *const f32) {
        let n = self.c.block as usize;
        let (gl, gr) = gain_of(obj);
        let b = &mut *self.bufs[obj as usize].get();
        let sl = std::slice::from_raw_parts(sl, n);
        let sr = std::slice::from_raw_parts(sr, n);
        for i in 0..n {
            b[0][i] = sl[i] * gl;
            b[1][i] = sr[i] * gr;
        }
    }

    unsafe fn silence(&self, obj: i32) {
        let b = &mut *self.bufs[obj as usize].get();
        b[0].fill(0.0);
        b[1].fill(0.0);
    }

    /// Toujours dans l'ordre des objets : la somme flottante ne dépend pas du fil qui la fait.
    unsafe fn sum_stem(&self, st: i32) {
        let n = self.c.block as usize;
        let out = &mut *self.stems[st as usize].get();
        out[0].fill(0.0);
        out[1].fill(0.0);
        let mut o = st;
        while o < self.c.objects {
            let b = &*self.bufs[o as usize].get();
            for ch in 0..2 {
                let (d, s) = (&mut out[ch][..n], &b[ch][..n]);
                for i in 0..n {
                    d[i] += s[i];
                }
            }
            o += self.c.stems;
        }
    }

    /// Objet sandboxé -> (hôte, slot).
    #[inline]
    fn place(&self, obj: i32) -> (usize, usize) {
        let k = obj - if self.c.mode == HYBRID { self.c.live } else { 0 };
        ((k % self.c.num_hosts) as usize, (k / self.c.num_hosts) as usize)
    }

    unsafe fn run_inproc(&self, obj: i32) {
        let b = &mut *self.bufs[obj as usize].get();
        let ch = [b[0].as_mut_ptr(), b[1].as_mut_ptr()];
        self.render_source(obj, *self.pos.get(), ch[0], ch[1]);
        (self.c.process_chain)(self.c.ctx, obj, ch.as_ptr(), self.c.block);
        self.finish(obj, ch[0], ch[1]);
    }

    /// Un aller-retour synchrone pour la chaîne entière de l'objet.
    unsafe fn run_chain(&self, obj: i32) {
        let (h, s) = self.place(obj);
        let host = &self.hosts[h];
        let slot = &host.slots[s];
        let (sreq, sdone) = (&*slot.sreq, &*slot.sdone);
        let cur = sreq.load(Relaxed);
        if (*host.h.dead).load(Acquire) != 0 || sdone.load(Acquire) != cur {
            self.silence(obj);
            self.misses.0.fetch_add(1, Relaxed);
            return;
        }
        self.render_source(obj, *self.pos.get(), slot.input[0], slot.input[1]);
        let t = cur.wrapping_add(1);
        sreq.store(t, Release);
        self.waiter.wake_one(sreq, true);
        if self.waiter.wait_until(sdone, t, *self.deadline.get(), self.c.spin, true) {
            self.finish(obj, slot.output[0], slot.output[1]);
        } else {
            self.silence(obj);
            self.misses.0.fetch_add(1, Relaxed);
        }
    }

    /// Prend et exécute les objets du bloc courant jusqu'à épuisement.
    fn drain(&self) {
        loop {
            let t = self.ticket.0.fetch_add(1, AcqRel);
            let (epoch, obj) = ((t >> 32) as u32, (t & 0xffff_ffff) as i32);
            // SAFETY : un ticket valide n'est rendu qu'une fois par époque, et l'époque suivante
            // n'est publiée qu'après `remaining == 0`.
            unsafe {
                if obj >= self.tasks.load(Relaxed) {
                    return;
                }
                if self.c.mode == CHAIN {
                    self.run_chain(obj)
                } else {
                    self.run_inproc(obj)
                }
                if self.c.mode != HYBRID {
                    let st = obj % self.c.stems;
                    if self.stem_left[st as usize].0.fetch_sub(1, AcqRel) == 1 {
                        self.sum_stem(st);
                    }
                }
            }
            if self.remaining.0.fetch_sub(1, AcqRel) == 1 {
                self.done.0.store(epoch, Release);
                self.waiter.wake_one(&self.done.0, false);
            }
        }
    }

    fn worker(&self, w: i32) {
        (self.c.thread_start)(self.c.ctx, w);
        let mut seen = 0u32;
        while !self.quit.load(Relaxed) {
            let e = self.epoch.0.load(Acquire);
            if e == seen {
                self.waiter.wait_change(&self.epoch.0, seen, self.c.spin, false);
                continue;
            }
            seen = e;
            self.drain();
        }
        (self.c.thread_stop)(self.c.ctx, w);
    }

    /// Fait tourner `tasks` objets sur le pool, le fil appelant compris.
    unsafe fn run_pool(&self, tasks: i32) {
        if tasks == 0 {
            return;
        }
        self.tasks.store(tasks, Relaxed);
        if self.c.mode != HYBRID {
            for st in 0..self.c.stems {
                let n = (tasks - st + self.c.stems - 1) / self.c.stems;
                self.stem_left[st as usize].0.store(n, Relaxed);
                if n <= 0 {
                    self.sum_stem(st);
                }
            }
        }
        self.remaining.0.store(tasks, Relaxed);
        let e = self.epoch.0.load(Relaxed).wrapping_add(1);
        self.ticket.0.store((e as u64) << 32, Release);
        self.epoch.0.store(e, Release);
        if tasks > 1 {
            self.waiter.wake_all(&self.epoch.0, false);
        }
        self.drain();
        self.waiter.wait_until(&self.done.0, e, 0, self.c.spin, false);
    }

    /// Écrit les entrées des objets d'un hôte pour `pos` et le réveille, une seule fois.
    unsafe fn issue(&self, h: usize, first: i32, pos: i64) {
        let host = &self.hosts[h];
        let hh = &host.h;
        if (*hh.dead).load(Acquire) != 0 {
            *host.in_flight.get() = false;
            return;
        }
        if *host.in_flight.get() && (*hh.done).load(Acquire) != *host.issued.get() {
            return; // toujours en retard : on le saute
        }
        for (s, slot) in host.slots.iter().enumerate() {
            let obj = first + (s as i32) * self.c.num_hosts + h as i32;
            self.render_source(obj, pos, slot.input[0], slot.input[1]);
        }
        (*hh.remaining).store(hh.num_slots, Relaxed);
        let e = (*hh.req).load(Relaxed).wrapping_add(1);
        (*hh.ticket).store((e as u64) << 32, Release);
        (*hh.req).store(e, Release);
        self.waiter.wake_all(&*hh.req, true);
        *host.issued.get() = e;
        *host.issued_pos.get() = pos;
        *host.in_flight.get() = true;
    }

    /// Récupère un hôte avant l'échéance, ou met ses objets au silence.
    unsafe fn collect(&self, h: usize, first: i32, pos: i64, deadline: u64) {
        let host = &self.hosts[h];
        let ok = *host.in_flight.get()
            && *host.issued_pos.get() == pos
            && (*host.h.dead).load(Acquire) == 0
            && self.waiter.wait_until(&*host.h.done, *host.issued.get(), deadline, self.c.spin, true);
        if ok {
            *host.in_flight.get() = false;
        } else {
            self.misses.0.fetch_add(host.h.num_slots, Relaxed);
        }
        for (s, slot) in host.slots.iter().enumerate() {
            let obj = first + (s as i32) * self.c.num_hosts + h as i32;
            if ok {
                self.finish(obj, slot.output[0], slot.output[1]);
            } else {
                self.silence(obj);
            }
        }
    }

    unsafe fn process(&self, pos: i64, input: *const f32, out: [*mut f32; 2], deadline: u64) -> i32 {
        *self.pos.get() = pos;
        *self.input.get() = input;
        *self.deadline.get() = deadline;
        self.misses.0.store(0, Relaxed);
        let n = self.c.block as usize;
        let g = self.hosts.len();
        match self.c.mode {
            BATCH => {
                for h in 0..g {
                    self.issue(h, 0, pos);
                }
                for h in 0..g {
                    self.collect(h, 0, pos, deadline);
                }
            }
            HYBRID => {
                // Les objets lus sont calculés UN BLOC EN AVANCE : leur source est connue, donc
                // aucune latence ajoutée. Après un saut, le premier bloc se fait en synchrone.
                let first = self.c.live;
                if *self.next_pos.get() != pos {
                    for h in 0..g {
                        if *self.hosts[h].in_flight.get() {
                            self.waiter.wait_until(&*self.hosts[h].h.done, *self.hosts[h].issued.get(), deadline, self.c.spin, true);
                        }
                        self.issue(h, first, pos);
                    }
                }
                for h in 0..g {
                    self.collect(h, first, pos, deadline);
                }
                for h in 0..g {
                    self.issue(h, first, pos + n as i64);
                }
                *self.next_pos.get() = pos + n as i64;
                self.run_pool(self.c.live);
            }
            _ => self.run_pool(self.c.objects),
        }
        if self.c.mode == BATCH || self.c.mode == HYBRID {
            for st in 0..self.c.stems {
                self.sum_stem(st);
            }
        }
        for ch in 0..2 {
            let o = std::slice::from_raw_parts_mut(out[ch], n);
            o.fill(0.0);
            for st in &self.stems {
                let s = &(&*st.get())[ch][..n];
                for i in 0..n {
                    o[i] += s[i];
                }
            }
        }
        self.misses.0.load(Relaxed)
    }
}

#[no_mangle]
pub unsafe extern "C" fn oers_create(cfg: *const OEConfig) -> *mut Engine {
    let c = *cfg;
    debug_assert!(matches!(c.mode, INPROC | CHAIN | BATCH | HYBRID));
    let n = c.block as usize;
    let pair = || UnsafeCell::new([vec![0f32; n], vec![0f32; n]]);
    let hosts = (0..c.num_hosts as usize)
        .map(|i| {
            let h = *c.hosts.add(i);
            Host {
                h,
                slots: std::slice::from_raw_parts(h.slots, h.num_slots as usize).to_vec(),
                issued: UnsafeCell::new(0),
                in_flight: UnsafeCell::new(false),
                issued_pos: UnsafeCell::new(i64::MIN),
            }
        })
        .collect();
    let s = Arc::new(Shared {
        c,
        waiter: Waiter::new(c.wait_kind),
        hosts,
        bufs: (0..c.objects).map(|_| pair()).collect(),
        stems: (0..c.stems).map(|_| pair()).collect(),
        stem_left: (0..c.stems).map(|_| Pad(AtomicI32::new(0))).collect(),
        ticket: Pad(AtomicU64::new(0)),
        epoch: Pad(AtomicU32::new(0)),
        done: Pad(AtomicU32::new(0)),
        remaining: Pad(AtomicI32::new(0)),
        misses: Pad(AtomicI32::new(0)),
        pos: UnsafeCell::new(0),
        input: UnsafeCell::new(std::ptr::null()),
        deadline: UnsafeCell::new(0),
        tasks: AtomicI32::new(0),
        next_pos: UnsafeCell::new(i64::MIN),
        quit: AtomicBool::new(false),
    });
    let threads = (0..c.workers)
        .map(|w| {
            let s = s.clone();
            std::thread::spawn(move || s.worker(w))
        })
        .collect();
    Box::into_raw(Box::new(Engine { s, threads }))
}

#[no_mangle]
pub unsafe extern "C" fn oers_process(e: *mut Engine, pos: i64, input: *const f32, l: *mut f32, r: *mut f32, deadline: u64) -> i32 {
    (*e).s.process(pos, input, [l, r], deadline)
}

#[no_mangle]
pub unsafe extern "C" fn oers_destroy(e: *mut Engine) {
    let e = Box::from_raw(e);
    e.s.quit.store(true, Release);
    e.s.ticket.0.store(1 << 30, Release);
    e.s.epoch.0.fetch_add(1, Release);
    e.s.waiter.wake_all(&e.s.epoch.0, false);
    for t in e.threads {
        let _ = t.join();
    }
}

/// Coût d'un appel Rust -> C++ (fonction vide), en nanosecondes.
#[no_mangle]
pub extern "C" fn oers_ffi_ns(cb: ChainFn, ctx: *mut c_void, iters: i64) -> f64 {
    let ch = [std::ptr::null_mut::<f32>(); 2];
    let t0 = now_ticks();
    for i in 0..iters {
        cb(ctx, i as i32, ch.as_ptr(), 64);
    }
    relax();
    ticks_to_ns(now_ticks() - t0) as f64 / iters as f64
}
