//! L'enregistrement. Le fil audio copie l'entrée BRUTE dans un anneau par fichier, un fil ordinaire l'écrit.
//! Côté audio : ni verrou, ni allocation, ni appel système.
//!
//! Tout est compté depuis `c0`, l'horloge du premier échantillon de la prise. Ce qui arrive de la carte à l'horloge c a
//! été joué sur ce qu'on ENTENDAIT à c - `delay` (latences d'entrée et de sortie) : c'est là que ça va. L'image f du
//! fichier est donc toujours à l'horloge c0 + f. Un trou est du silence compté, à sa place ; rien ne se décale jamais.
use std::cell::UnsafeCell;
use std::ffi::{c_char, CStr};
use std::fs::File;
use std::sync::atomic::{AtomicBool, AtomicI32, AtomicI64, AtomicU32, Ordering::*};
use std::sync::Arc;
use std::thread::JoinHandle;
use std::time::{Duration, Instant};

const GAPS: usize = 64;
const HEADER: u64 = 80 + 8 + BEXT as u64;
/// Le morceau `bext` (BWAV) : 602 octets fixes, plus une fin vide pour que le son commence à un multiple de 4.
const BEXT: usize = 604;

const ENOSPC: i32 = 28;
/// En dessous de cette place libre, on n'arme pas, et une prise en cours s'arrête proprement.
static MIN_FREE: AtomicI64 = AtomicI64::new(50 << 20);
/// Une place illisible (volume réseau) ne bloque pas : l'écriture dira elle-même si elle échoue.
fn enough_space(f: &File) -> bool { os::free(f).is_none_or(|n| n >= MIN_FREE.load(Relaxed)) }

#[cfg(unix)]
mod os {
    use std::{fs::File, os::fd::AsRawFd, os::unix::fs::FileExt};
    /// Le début de `struct statvfs` : seule la taille des compteurs change d'un système à l'autre.
    #[cfg(target_os = "macos")]
    type Count = u32;
    #[cfg(not(target_os = "macos"))]
    type Count = u64;
    #[repr(C)]
    struct StatVfs { bsize: u64, frsize: u64, blocks: Count, bfree: Count, bavail: Count, rest: [u64; 24] }
    extern "C" { fn fstatvfs(fd: i32, s: *mut StatVfs) -> i32; }
    pub fn free(f: &File) -> Option<i64> {
        let mut s: StatVfs = unsafe { std::mem::zeroed() };
        (unsafe { fstatvfs(f.as_raw_fd(), &mut s) } == 0).then(|| (s.bavail as u64 * s.frsize) as i64)
    }
    pub fn write_all_at(f: &File, b: &[u8], at: u64) -> std::io::Result<()> { f.write_all_at(b, at) }
}
#[cfg(windows)]
mod os {
    use std::{fs::File, os::windows::fs::FileExt, os::windows::io::AsRawHandle};
    #[link(name = "kernel32", kind = "raw-dylib")]
    extern "system" {
        fn GetFinalPathNameByHandleW(f: *mut std::ffi::c_void, path: *mut u16, n: u32, flags: u32) -> u32;
        fn GetDiskFreeSpaceExW(dir: *const u16, free: *mut u64, total: *mut u64, all: *mut u64) -> i32;
    }
    pub fn free(f: &File) -> Option<i64> {
        let mut p = vec![0u16; 32768];
        let n = unsafe { GetFinalPathNameByHandleW(f.as_raw_handle().cast(), p.as_mut_ptr(), p.len() as u32, 0) } as usize;
        // Le dossier du fichier, barre comprise.
        let end = p[..n.min(p.len())].iter().rposition(|&c| c == b'\\' as u16)? + 1;
        p[end] = 0;
        let mut free = 0;
        (unsafe { GetDiskFreeSpaceExW(p.as_ptr(), &mut free, std::ptr::null_mut(), std::ptr::null_mut()) } != 0).then(|| free.min(i64::MAX as u64) as i64)
    }
    pub fn write_all_at(f: &File, mut b: &[u8], mut at: u64) -> std::io::Result<()> {
        while !b.is_empty() { match f.seek_write(b, at)? { 0 => return Err(std::io::ErrorKind::WriteZero.into()), n => { b = &b[n..]; at += n as u64; } } }
        Ok(())
    }
}
/// Test : change le seuil, en Mo.
#[no_mangle]
pub extern "C" fn op_rec_min_free(mb: i64) { MIN_FREE.store(mb << 20, Relaxed); }

struct Track {
    first: usize,
    count: usize,
    cap: i64,
    ring: Vec<UnsafeCell<f32>>,
    /// Images publiées, images écrites.
    end: AtomicI64,
    read: AtomicI64,
    gaps: [UnsafeCell<(i64, i64)>; GAPS],
    gap_w: AtomicU32,
    gap_r: AtomicU32,
    /// Au fil audio seul : l'image attendue, et le début du trou en cours.
    next: UnsafeCell<i64>,
    hole: UnsafeCell<Option<i64>>,
    lost: AtomicI64,
    file: File,
}

struct Shared {
    tracks: Vec<Track>,
    /// `i64::MAX` tant que la prise est armée sans être partie.
    c0: AtomicI64,
    delay: i64,
    stop: AtomicI64,
    sr: u32,
    /// Le fil audio a livré la dernière image demandée.
    done: AtomicBool,
    quit: AtomicBool,
    failed: AtomicI32,
    stall_ms: AtomicI64,
    /// Où la prise commence sur la timeline, en images : la référence BWAV.
    place: AtomicI64,
}
unsafe impl Sync for Shared {}
unsafe impl Send for Shared {}

pub struct Rec { s: Arc<Shared>, thread: Option<JoinHandle<()>> }

impl Track {
    /// Une tranche contiguë de l'entrée, à l'image `at`. `last` : la prise s'arrête au bout.
    unsafe fn push(&self, at: i64, src: *const *const f32, from: usize, n: usize, last: bool) {
        let (next, hole) = (&mut *self.next.get(), &mut *self.hole.get());
        if at > *next && hole.is_none() { *hole = Some(*next); }           // le fil audio lui-même a sauté
        let (end, read) = (self.end.load(Relaxed), self.read.load(Acquire));
        // Un trou ouvert ne se referme qu'une fois l'anneau vidé : ses images n'y sont pas, les cases ne se suivent plus.
        let gap_free = self.gap_w.load(Relaxed).wrapping_sub(self.gap_r.load(Acquire)) < GAPS as u32;
        let room = if hole.is_some() { read == end && gap_free } else { at + n as i64 - read <= self.cap };
        *next = at + n as i64;
        if !room {
            hole.get_or_insert(at);
            if last && gap_free { self.close(hole, at + n as i64); self.end.store(at + n as i64, Release); }
            return;
        }
        self.close(hole, at);
        for c in 0..self.count {
            let s = std::slice::from_raw_parts((*src.add(self.first + c)).add(from), n);
            for (i, x) in s.iter().enumerate() { *self.ring[((at + i as i64) % self.cap) as usize * self.count + c].get() = *x; }
        }
        self.end.store(at + n as i64, Release);
    }

    unsafe fn close(&self, hole: &mut Option<i64>, to: i64) {
        if let Some(a) = hole.take() {
            let w = self.gap_w.load(Relaxed);
            *self.gaps[w as usize % GAPS].get() = (a, to);
            self.gap_w.store(w.wrapping_add(1), Release);
            self.lost.fetch_add(to - a, Relaxed);
        }
    }

    /// Le fil d'écriture : tout ce qui est publié, trous compris.
    fn drain(&self) -> std::io::Result<()> {
        let end = self.end.load(Acquire);
        let mut r = self.read.load(Relaxed);
        let size = 4 * self.count as u64;
        while r < end {
            let k = self.gap_r.load(Relaxed);
            let gap = (k != self.gap_w.load(Acquire)).then(|| unsafe { *self.gaps[k as usize % GAPS].get() });
            if let Some((a, b)) = gap.filter(|g| g.0 <= r) {
                let zeros = [0u8; 65536];
                let (mut p, e) = (HEADER + a as u64 * size, HEADER + b as u64 * size);
                while p < e { let n = (e - p).min(65536); os::write_all_at(&self.file, &zeros[..n as usize], p)?; p += n; }
                r = b;
                self.read.store(r, Release);
                self.gap_r.store(k.wrapping_add(1), Release);
                continue;
            }
            let to = gap.map_or(end, |g| g.0.min(end)).min(r + self.cap - r % self.cap).min(r + 65536);
            let i = (r % self.cap) as usize * self.count;
            let b = unsafe { std::slice::from_raw_parts(self.ring[i].get() as *const u8, ((to - r) as u64 * size) as usize) };
            os::write_all_at(&self.file, b, HEADER + r as u64 * size)?;
            r = to;
            self.read.store(r, Release);
        }
        Ok(())
    }

    /// WAV flottant 32 bits ; au-delà de 4 Go, la place réservée devient l'en-tête RF64.
    fn header(&self, sr: u32, place: i64) -> std::io::Result<()> {
        os::write_all_at(&self.file, &self.header_bytes(sr, self.read.load(Relaxed) as u64, place), 0)
    }
    fn header_bytes(&self, sr: u32, frames: u64, place: i64) -> Vec<u8> {
        let (size, data) = (4 * self.count as u32, frames * 4 * self.count as u64);
        let big = data + HEADER - 8 > u32::MAX as u64;
        let mut h: Vec<u8> = Vec::with_capacity(HEADER as usize);
        let len = |x: u64| if big { u32::MAX } else { x as u32 }.to_le_bytes();
        h.extend(if big { b"RF64" } else { b"RIFF" });
        h.extend(len(data + HEADER - 8));
        h.extend(b"WAVE");
        h.extend(if big { b"ds64" } else { b"JUNK" });
        h.extend(28u32.to_le_bytes());
        for x in [data + HEADER - 8, data, frames] { h.extend((if big { x } else { 0 }).to_le_bytes()); }
        h.extend(0u32.to_le_bytes());
        h.extend(b"bext");
        h.extend((BEXT as u32).to_le_bytes());
        let mut b = [0u8; BEXT];
        b[256..263].copy_from_slice(b"objekat");
        b[338..346].copy_from_slice(&(place.max(0) as u64).to_le_bytes());
        b[346] = 1;
        h.extend(b);
        h.extend(b"fmt ");
        h.extend(16u32.to_le_bytes());
        h.extend(3u16.to_le_bytes());
        h.extend((self.count as u16).to_le_bytes());
        h.extend(sr.to_le_bytes());
        h.extend((sr * size).to_le_bytes());
        h.extend((size as u16).to_le_bytes());
        h.extend(32u16.to_le_bytes());
        h.extend(b"data");
        h.extend(len(data));
        h
    }
}

impl Shared {
    fn writer(&self) {
        let mut stamp = Instant::now();
        loop {
            let quit = self.quit.load(Acquire);
            let place = self.place.load(Relaxed);
            let stall = self.stall_ms.swap(0, Relaxed);
            if stall > 0 { std::thread::sleep(Duration::from_millis(stall as u64)); }
            let head = quit || stamp.elapsed() >= Duration::from_millis(500);
            if head { stamp = Instant::now(); }
            for t in &self.tracks {
                let e = t.drain().and_then(|_| if head { t.header(self.sr, place) } else { Ok(()) });
                // La prise s'arrête là : ce qui est écrit reste lisible.
                if let Err(e) = e { self.failed.store(e.raw_os_error().unwrap_or(-1), Release); let _ = t.header(self.sr, place); }
            }
            if head && !quit && !self.tracks.iter().all(|t| enough_space(&t.file)) { self.failed.store(ENOSPC, Release); }
            if quit { for t in &self.tracks { let _ = t.header(self.sr, place); } return; }
            std::thread::park_timeout(Duration::from_millis(50));
        }
    }
}

/// Arme : un fichier par entrée (`first`, `count` : ses canaux sur la carte). Ouvre les fichiers et réserve `seconds` d'anneau.
/// Nul si un fichier ne s'ouvre pas, ou s'il reste trop peu de place.
#[no_mangle]
pub unsafe extern "C" fn op_rec_open(paths: *const *const c_char, first: *const i32, count: *const i32, n: i32, sr: f64, seconds: f64, delay: i64) -> *mut Rec {
    // Un refus ne laisse pas de fichier vide derrière lui.
    fn refuse(made: &[String]) -> *mut Rec { for p in made { let _ = std::fs::remove_file(p); } std::ptr::null_mut() }
    let (mut tracks, mut made) = (vec![], Vec::<String>::new());
    for i in 0..n as usize {
        let path = CStr::from_ptr(*paths.add(i)).to_string_lossy().into_owned();
        let Ok(file) = File::create(&path) else { return refuse(&made) };
        made.push(path);
        let (cap, ch) = ((sr * seconds) as i64, *count.add(i) as usize);
        // Écrit d'avance : sinon la première copie toucherait des pages neuves dans le fil audio.
        let ring = (0..cap as usize * ch).map(|k| UnsafeCell::new(k as f32)).collect();
        let t = Track { first: *first.add(i) as usize, count: ch, cap, ring, end: AtomicI64::new(0), read: AtomicI64::new(0),
                        gaps: std::array::from_fn(|_| UnsafeCell::new((0, 0))), gap_w: AtomicU32::new(0), gap_r: AtomicU32::new(0),
                        next: UnsafeCell::new(0), hole: UnsafeCell::new(None), lost: AtomicI64::new(0), file };
        if !enough_space(&t.file) || t.header(sr as u32, 0).is_err() { return refuse(&made); }
        tracks.push(t);
    }
    let s = Arc::new(Shared { tracks, c0: AtomicI64::new(i64::MAX), delay, stop: AtomicI64::new(i64::MAX), sr: sr as u32, done: AtomicBool::new(false), quit: AtomicBool::new(false),
                              failed: AtomicI32::new(0), stall_ms: AtomicI64::new(0), place: AtomicI64::new(0) });
    let w = s.clone();
    let thread = std::thread::Builder::new().name("rec".into()).spawn(move || w.writer()).ok();
    Box::into_raw(Box::new(Rec { s, thread }))
}

/// Le fil audio, en tête du rappel : `input` = tous les canaux de la carte, arrivés à l'horloge `clock`.
#[no_mangle]
pub unsafe extern "C" fn op_rec_push(r: *const Rec, clock: i64, input: *const *const f32, n: i32) {
    let s: &Shared = &(*r).s;
    let c0 = s.c0.load(Acquire);
    if c0 == i64::MAX || s.done.load(Relaxed) { return; }
    let (f, stop) = (clock - s.delay - c0, s.stop.load(Acquire).saturating_sub(c0));
    let (a, b) = (f.max(0), (f + n as i64).min(stop));
    let last = f + n as i64 >= stop;
    if b > a { for t in &s.tracks { t.push(a, input, (a - f) as usize, (b - a) as usize, last); } }
    if last { s.done.store(true, Release); }
}

/// Le départ, à une horloge dont l'entrée n'est pas encore arrivée. Séparé de l'ouverture, qui peut durer.
#[no_mangle]
pub unsafe extern "C" fn op_rec_start(r: *const Rec, c0: i64) { let s: &Shared = &(*r).s; s.c0.store(c0, Release); }
/// La prise finit à l'horloge `c1` (exclue) ; l'enregistrement continue jusqu'à ce que ce qui y a été joué soit arrivé.
#[no_mangle]
pub unsafe extern "C" fn op_rec_stop(r: *const Rec, c1: i64) { let s: &Shared = &(*r).s; s.stop.store(c1, Release); }
/// 0 : en cours, 1 : tout est arrivé. Négatif : le disque a refusé (-errno).
#[no_mangle]
pub unsafe extern "C" fn op_rec_status(r: *const Rec) -> i32 {
    let s: &Shared = &(*r).s;
    match s.failed.load(Acquire) { 0 => s.done.load(Acquire) as i32, e => -e.abs() }
}
/// À dire avant de fermer.
#[no_mangle]
pub unsafe extern "C" fn op_rec_place(r: *const Rec, frames: i64) { let s: &Shared = &(*r).s; s.place.store(frames, Relaxed); }
/// Test : le fil d'écriture dort `ms`, comme un disque qui ne répond plus.
#[no_mangle]
pub unsafe extern "C" fn op_rec_stall(r: *const Rec, ms: i64) { let s: &Shared = &(*r).s; s.stall_ms.store(ms, Relaxed); }
/// Vide, ferme, libère. Le fil audio ne doit plus y toucher. `frames` et `lost` : un par fichier.
#[no_mangle]
pub unsafe extern "C" fn op_rec_close(r: *mut Rec, frames: *mut i64, lost: *mut i64) {
    let mut r = Box::from_raw(r);
    r.s.quit.store(true, Release);
    if let Some(t) = r.thread.take() { t.thread().unpark(); let _ = t.join(); }
    for (i, t) in r.s.tracks.iter().enumerate() {
        *frames.add(i) = t.read.load(Relaxed);
        *lost.add(i) = t.lost.load(Relaxed);
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn rf64() {
        use super::*;
        let p = std::env::temp_dir().join("op_rf64_test.wav");
        let (path, one, zero) = (std::ffi::CString::new(p.to_str().unwrap()).unwrap(), 2i32, 0i32);
        unsafe {
            let r = op_rec_open(&path.as_ptr(), &zero, &one, 1, 48000.0, 0.1, 0);
            let t = &(&(*r).s).tracks[0];
            let u = |h: &[u8], i: usize| u64::from_le_bytes(h[i..i + 8].try_into().unwrap());
            let last = (u32::MAX as u64 - (HEADER - 8)) / 8;
            assert_eq!(&t.header_bytes(48000, last, 0)[..4], b"RIFF");
            let h = t.header_bytes(48000, last + 1, 123);
            assert_eq!((&h[..4], &h[12..16], h.len() as u64), (&b"RF64"[..], &b"ds64"[..], HEADER));
            assert_eq!((u(&h, 20), u(&h, 28), u(&h, 36)), ((last + 1) * 8 + HEADER - 8, (last + 1) * 8, last + 1));
            assert_eq!((&h[48..52], u(&h, 56 + 338), HEADER % 4), (&b"bext"[..], 123, 0));
            let (mut a, mut b) = (0i64, 0i64);
            op_rec_close(r, &mut a, &mut b);
        }
        let _ = std::fs::remove_file(p);
    }
}
