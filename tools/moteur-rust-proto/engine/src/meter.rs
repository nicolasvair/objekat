//! Les vu-mètres : un niveau par bloc, daté à l'horloge où ce bloc s'ENTEND. Le graphe calcule en avance (la session, puis les latences) :
//! lire « le dernier niveau écrit » montrerait un son qui n'est pas encore sorti.
//!
//! Écrit par n'importe quel fil du graphe, lu par un seul (l'interface) ; ni verrou, ni allocation. Un vu-mètre vit plus longtemps que les moteurs.
use std::sync::atomic::{AtomicBool, AtomicI64, AtomicU32, AtomicU64, Ordering::*};

const LEN: u32 = 1024;      // une seconde de blocs de 48 échantillons ; de 32, deux tiers de seconde
pub struct Meter { on: AtomicBool, at: AtomicU32, n: AtomicU32, seen: AtomicI64, e: [AtomicU64; LEN as usize] }

fn peak_of(b: &[f32]) -> f32 {
    let mut m = [0.0f32; 8];
    let (a, z) = b.split_at(b.len() & !7);
    for c in a.chunks_exact(8) { for (m, x) in m.iter_mut().zip(c) { let x = x.abs(); if x > *m { *m = x; } } }
    z.iter().fold(m.iter().fold(0.0, |a, b| f32::max(a, *b)), |a, x| a.max(x.abs()))
}
fn rms_of(b: &[f32]) -> f32 {
    let mut s = [0.0f32; 8];
    let (a, z) = b.split_at(b.len() & !7);
    for c in a.chunks_exact(8) { for (s, x) in s.iter_mut().zip(c) { *s += x * x; } }
    ((s.iter().sum::<f32>() + z.iter().map(|x| x * x).sum::<f32>()) / b.len().max(1) as f32).sqrt()
}

impl Meter {
    pub fn wants(&self) -> bool { self.on.load(Relaxed) }
    /// `clock` : l'horloge du premier échantillon. L'horloge (32 bits du bas) et le niveau tiennent dans un seul mot : jamais l'un sans l'autre.
    fn put(&self, clock: i64, n: usize, v: f32) {
        self.n.store(n as u32, Relaxed);
        let k = self.at.fetch_add(1, AcqRel);
        self.e[(k % LEN) as usize].store((clock as u32 as u64) << 32 | v.to_bits() as u64, Release);
    }
    pub fn peak(&self, clock: i64, l: &[f32], r: &[f32]) { self.put(clock, l.len(), peak_of(l).max(peak_of(r))); }
    pub fn rms(&self, clock: i64, l: &[f32], r: &[f32]) { self.put(clock, l.len(), rms_of(l).max(rms_of(r))); }
    /// Le plus fort de ce qui s'est entendu depuis la dernière lecture (au plus `most` échantillons en arrière), jusqu'à `now`.
    fn read(&self, now: i64, most: i64) -> f32 {
        let since = (self.seen.swap(now, Relaxed) - now).clamp(-most, 0) as i32;
        let (at, n) = (self.at.load(Acquire), self.n.load(Relaxed) as i32);
        // Du plus récent au plus ancien : un geste de transport refait ce qui était prêt d'avance, ce qui a été refait ne compte plus.
        let (mut low, mut max) = (i32::MAX, 0.0f32);
        for k in 1..=at.min(LEN) {
            let e = self.e[(at.wrapping_sub(k) % LEN) as usize].load(Acquire);
            let d = ((e >> 32) as u32).wrapping_sub(now as u32) as i32;
            if d >= low { continue; }
            if d + n <= since.min(-1) { break; }
            low = d;
            if d <= 0 { max = max.max(f32::from_bits(e as u32)); }
        }
        max
    }
}

#[no_mangle]
pub extern "C" fn op_meter_create() -> *mut Meter {
    Box::into_raw(Box::new(Meter { on: AtomicBool::new(false), at: AtomicU32::new(0), n: AtomicU32::new(0), seen: AtomicI64::new(0), e: [const { AtomicU64::new(0) }; LEN as usize] }))
}
#[no_mangle]
pub unsafe extern "C" fn op_meter_destroy(m: *mut Meter) { drop(Box::from_raw(m)); }
#[no_mangle]
pub unsafe extern "C" fn op_meter_on(m: *const Meter, on: i32) { (*m).on.store(on != 0, Relaxed); }
/// Une autre horloge commence, plus personne n'écrit.
#[no_mangle]
pub unsafe extern "C" fn op_meter_clear(m: *const Meter) { (*m).at.store(0, Release); (*m).seen.store(0, Relaxed); }
#[no_mangle]
pub unsafe extern "C" fn op_meter_read(m: *const Meter, now: i64, most: i64) -> f32 { (*m).read(now, most) }

#[cfg(test)]
mod tests {
    use super::*;
    fn put(m: &Meter, c: i64, v: f32) { let b = vec![v; 100]; m.rms(c, &b, &b); }
    #[test]
    fn heard_not_computed() {
        let m = unsafe { &*op_meter_create() };
        for k in 0..10 { put(m, k * 100, 0.1 * (k + 1) as f32); }
        // À 250, les blocs 0, 1 et 2 sonnent ou ont sonné ; les suivants sont prêts mais pas sortis.
        assert!((m.read(250, 1000) - 0.3).abs() < 1e-6);
        assert!((m.read(260, 1000) - 0.3).abs() < 1e-6);      // le bloc en cours vaut toujours
        assert!((m.read(400, 1000) - 0.5).abs() < 1e-6);
        // Un geste refait tout à partir de 500, en silence.
        for k in 5..12 { put(m, k * 100, 0.0); }
        assert!((m.read(499, 1000) - 0.5).abs() < 1e-6);
        assert!((m.read(599, 90) - 0.0).abs() < 1e-6);
        // Rien de neuf : le niveau retombe à zéro, les vieux blocs ne reviennent pas.
        assert_eq!(m.read(5000, 1000), 0.0);
    }
    #[test]
    fn clock_wraps() {
        let m = unsafe { &*op_meter_create() };
        let c = (1i64 << 32) - 150;
        for k in 0..4 { put(m, c + k * 100, 0.5); }
        assert!(m.read(c + 250, 1000) > 0.4);
    }
}
