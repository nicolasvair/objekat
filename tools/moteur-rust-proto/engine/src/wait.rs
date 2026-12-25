//! Attente et réveil sur un compteur 32 bits, dans le processus ou entre processus.
//! `os_sync_*` est public mais demande macOS 14.4 ; `__ulock_*` marche avant, mais est privé.
use std::ffi::{c_char, c_void};
use std::sync::atomic::{AtomicU32, Ordering::*};

type OsWait = unsafe extern "C" fn(*const c_void, u64, usize, u32) -> i32;
type OsWaitTo = unsafe extern "C" fn(*const c_void, u64, usize, u32, u32, u64) -> i32;
type OsWake = unsafe extern "C" fn(*const c_void, usize, u32) -> i32;

#[repr(C)]
#[derive(Clone, Copy)]
struct Timebase {
    numer: u32,
    denom: u32,
}

extern "C" {
    fn dlsym(h: *mut c_void, name: *const c_char) -> *mut c_void;
    fn mach_absolute_time() -> u64;
    fn mach_timebase_info(t: *mut Timebase) -> i32;
    fn __ulock_wait2(op: u32, addr: *const c_void, value: u64, timeout_ns: u64, value2: u64) -> i32;
    fn __ulock_wake(op: u32, addr: *const c_void, wake_value: u64) -> i32;
}

const RTLD_DEFAULT: *mut c_void = -2isize as *mut c_void;
const CLOCK_MACH: u32 = 32;
const UL_COMPARE_AND_WAIT: u32 = 1;
const UL_COMPARE_AND_WAIT_SHARED: u32 = 3;
const ULF_WAKE_ALL: u32 = 0x100;
const ULF_NO_ERRNO: u32 = 0x0100_0000;

pub fn now_ticks() -> u64 {
    unsafe { mach_absolute_time() }
}

fn timebase() -> Timebase {
    let mut t = Timebase { numer: 0, denom: 0 };
    unsafe { mach_timebase_info(&mut t) };
    t
}

/// La même instruction que `__builtin_arm_yield` côté C++ (`spin_loop` émettrait `isb`, bien plus
/// long : les deux moteurs n'attendraient pas le même temps avant de dormir).
#[inline(always)]
pub fn relax() {
    #[cfg(target_arch = "aarch64")]
    unsafe {
        std::arch::asm!("yield", options(nomem, nostack))
    }
    #[cfg(not(target_arch = "aarch64"))]
    std::hint::spin_loop()
}

#[derive(Clone, Copy)]
struct Os {
    wait: OsWait,
    wait_to: OsWaitTo,
    wake_any: OsWake,
    wake_all: OsWake,
}

/// Des millisecondes en ticks mach.
pub fn ticks_of_ms(ms: f64) -> u64 {
    static T: std::sync::OnceLock<f64> = std::sync::OnceLock::new();
    (ms * T.get_or_init(|| { let t = timebase(); 1e6 * t.denom as f64 / t.numer as f64 })) as u64
}

pub struct Waiter {
    os: Option<Os>,
    tb: Timebase,
}

impl Waiter {
    /// `kind` 0 : os_sync si le système l'a, sinon ulock. 1 : ulock.
    pub fn new(kind: i32) -> Self {
        let os = unsafe {
            let f = |n: &std::ffi::CStr| dlsym(RTLD_DEFAULT, n.as_ptr());
            let p = [
                f(c"os_sync_wait_on_address"),
                f(c"os_sync_wait_on_address_with_timeout"),
                f(c"os_sync_wake_by_address_any"),
                f(c"os_sync_wake_by_address_all"),
            ];
            if kind == 0 && p.iter().all(|x| !x.is_null()) {
                Some(Os {
                    wait: std::mem::transmute(p[0]),
                    wait_to: std::mem::transmute(p[1]),
                    wake_any: std::mem::transmute(p[2]),
                    wake_all: std::mem::transmute(p[3]),
                })
            } else {
                None
            }
        };
        Waiter { os, tb: timebase() }
    }

    /// Dort tant que `a` vaut `v` (réveils parasites permis). `ns` 0 = sans échéance.
    fn sleep(&self, a: &AtomicU32, v: u32, ns: u64, shared: bool) {
        let p = a as *const _ as *const c_void;
        unsafe {
            match &self.os {
                Some(o) if ns == 0 => (o.wait)(p, v as u64, 4, shared as u32),
                Some(o) => (o.wait_to)(p, v as u64, 4, shared as u32, CLOCK_MACH, ns),
                None => __ulock_wait2(Self::op(shared) | ULF_NO_ERRNO, p, v as u64, ns, 0),
            };
        }
    }

    /// Dort tant que `a` vaut `v`, au plus `ticks`.
    pub fn wait_ticks(&self, a: &AtomicU32, v: u32, ticks: u64) { self.sleep(a, v, (ticks * self.tb.numer as u64 / self.tb.denom as u64).max(1), false); }

    fn op(shared: bool) -> u32 {
        if shared { UL_COMPARE_AND_WAIT_SHARED } else { UL_COMPARE_AND_WAIT }
    }

    pub fn wake_one(&self, a: &AtomicU32, shared: bool) {
        let p = a as *const _ as *const c_void;
        unsafe {
            match &self.os {
                Some(o) => (o.wake_any)(p, 4, shared as u32),
                None => __ulock_wake(Self::op(shared) | ULF_NO_ERRNO, p, 0),
            };
        }
    }

    pub fn wake_all(&self, a: &AtomicU32, shared: bool) {
        let p = a as *const _ as *const c_void;
        unsafe {
            match &self.os {
                Some(o) => (o.wake_all)(p, 4, shared as u32),
                None => __ulock_wake(Self::op(shared) | ULF_WAKE_ALL | ULF_NO_ERRNO, p, 0),
            };
        }
    }

    /// Attend `a == target` : attente active, puis sommeil. `deadline` en ticks mach, 0 = aucune.
    pub fn wait_until(&self, a: &AtomicU32, target: u32, deadline: u64, spin: i32, shared: bool) -> bool {
        for _ in 0..spin {
            if a.load(Acquire) == target {
                return true;
            }
            relax();
        }
        loop {
            let v = a.load(Acquire);
            if v == target {
                return true;
            }
            let ns = if deadline == 0 {
                0
            } else {
                let now = now_ticks();
                if now >= deadline {
                    return false;
                }
                ((deadline - now) * self.tb.numer as u64 / self.tb.denom as u64).max(1)
            };
            self.sleep(a, v, ns, shared);
        }
    }

    /// Attend que `a` ne vaille plus `v` ; revient de toute façon au bout de 100 ms.
    pub fn wait_change(&self, a: &AtomicU32, v: u32, spin: i32, shared: bool) {
        for _ in 0..spin {
            if a.load(Acquire) != v {
                return;
            }
            relax();
        }
        self.sleep(a, v, 100_000_000, shared);
    }
}
