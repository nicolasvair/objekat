//! Attente et réveil hors du Mac (`wait.rs`) : futex sous Linux, `WaitOnAddress` sous Windows. L'heure est en nanosecondes.
use std::ffi::c_void;
use std::sync::atomic::{AtomicU32, Ordering::*};

#[cfg(target_os = "linux")]
mod os {
    use super::*;
    use std::ffi::{c_int, c_long};
    #[repr(C)]
    struct Spec { s: i64, ns: i64 }
    extern "C" {
        fn syscall(n: c_long, ...) -> c_long;
        fn clock_gettime(clock: c_int, t: *mut Spec) -> c_int;
    }
    #[cfg(target_arch = "x86_64")]
    const FUTEX: c_long = 202;
    #[cfg(target_arch = "aarch64")]
    const FUTEX: c_long = 98;
    /// Entre processus, le noyau cherche l'adresse partagée ; dans le nôtre, il n'en a pas besoin.
    fn op(what: c_int, shared: bool) -> c_int { what | if shared { 0 } else { 128 } }
    pub fn now() -> u64 {
        let mut t = Spec { s: 0, ns: 0 };
        unsafe { clock_gettime(1, &mut t) };
        t.s as u64 * 1_000_000_000 + t.ns as u64
    }
    pub fn sleep(a: &AtomicU32, v: u32, ns: u64, shared: bool) {
        let t = Spec { s: (ns / 1_000_000_000) as i64, ns: (ns % 1_000_000_000) as i64 };
        let at: *const Spec = if ns == 0 { std::ptr::null() } else { &t };
        unsafe { syscall(FUTEX, a.as_ptr(), op(0, shared), v, at, std::ptr::null::<c_void>(), 0u32) };
    }
    pub fn wake(a: &AtomicU32, all: bool, shared: bool) {
        unsafe { syscall(FUTEX, a.as_ptr(), op(1, shared), if all { c_int::MAX } else { 1 }, std::ptr::null::<Spec>(), std::ptr::null::<c_void>(), 0u32) };
    }
}

#[cfg(windows)]
mod os {
    use super::*;
    #[link(name = "api-ms-win-core-synch-l1-2-0", kind = "raw-dylib")]
    extern "system" {
        fn WaitOnAddress(a: *const c_void, v: *const c_void, size: usize, ms: u32) -> i32;
        fn WakeByAddressSingle(a: *const c_void);
        fn WakeByAddressAll(a: *const c_void);
    }
    #[link(name = "kernel32", kind = "raw-dylib")]
    extern "system" {
        fn QueryPerformanceCounter(t: *mut i64) -> i32;
        fn QueryPerformanceFrequency(f: *mut i64) -> i32;
    }
    pub fn now() -> u64 {
        static HZ: std::sync::OnceLock<i64> = std::sync::OnceLock::new();
        let hz = *HZ.get_or_init(|| { let mut f = 1; unsafe { QueryPerformanceFrequency(&mut f) }; f.max(1) });
        let mut t = 0;
        unsafe { QueryPerformanceCounter(&mut t) };
        (t as u128 * 1_000_000_000 / hz as u128) as u64
    }
    /// `shared` : Windows ne réveille que dans un même processus. L'isolation des plugins (lot 4) aura besoin d'autre chose.
    pub fn sleep(a: &AtomicU32, v: u32, ns: u64, _shared: bool) {
        let ms = if ns == 0 { u32::MAX } else { ns.div_ceil(1_000_000).min(u32::MAX as u64 - 1) as u32 };
        unsafe { WaitOnAddress(a.as_ptr().cast(), (&v as *const u32).cast(), 4, ms) };
    }
    pub fn wake(a: &AtomicU32, all: bool, _shared: bool) {
        unsafe { if all { WakeByAddressAll(a.as_ptr().cast()) } else { WakeByAddressSingle(a.as_ptr().cast()) } }
    }
}

pub fn now_ticks() -> u64 { os::now() }
pub fn ticks_of_ms(ms: f64) -> u64 { (ms * 1e6) as u64 }
#[inline(always)]
pub fn relax() { std::hint::spin_loop() }

pub struct Waiter;
impl Waiter {
    pub fn new(_kind: i32) -> Self { Waiter }
    /// Dort tant que `a` vaut `v`, au plus `ticks`.
    pub fn wait_ticks(&self, a: &AtomicU32, v: u32, ticks: u64) { os::sleep(a, v, ticks.max(1), false); }
    pub fn wake_one(&self, a: &AtomicU32, shared: bool) { os::wake(a, false, shared); }
    pub fn wake_all(&self, a: &AtomicU32, shared: bool) { os::wake(a, true, shared); }

    /// Attend `a == target` : attente active, puis sommeil. `deadline` 0 = aucune.
    pub fn wait_until(&self, a: &AtomicU32, target: u32, deadline: u64, spin: i32, shared: bool) -> bool {
        for _ in 0..spin { if a.load(Acquire) == target { return true; } relax(); }
        loop {
            let v = a.load(Acquire);
            if v == target { return true; }
            let now = if deadline == 0 { 0 } else { now_ticks() };
            if deadline != 0 && now >= deadline { return false; }
            os::sleep(a, v, deadline - now, shared);
        }
    }

    /// Attend que `a` ne vaille plus `v` ; revient de toute façon au bout de 100 ms.
    pub fn wait_change(&self, a: &AtomicU32, v: u32, spin: i32, shared: bool) {
        for _ in 0..spin { if a.load(Acquire) != v { return; } relax(); }
        os::sleep(a, v, 100_000_000, shared);
    }
}
