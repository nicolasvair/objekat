//! Ce qu'un fil audio demande au système : passer devant les autres, et compter les nombres minuscules pour zéro.

use std::ffi::c_void;

/// Ce qu'est un fil : sa période, en millisecondes, s'il doit tenir le temps réel.
#[derive(Default)]
#[repr(C)]
pub struct Fil {
    pub periode: Option<f64>,
}

/// Combien de fils donner à un moteur en plus de celui qui l'appelle : il en reste deux à l'ordinateur.
pub fn aides() -> usize {
    std::thread::available_parallelism().map_or(1, |n| n.get().saturating_sub(2).clamp(1, 6))
}

/// En entrant dans un fil audio. `c` : nul, ou l'adresse d'un [`Fil`].
pub extern "C" fn entrer(c: *mut c_void, _: i32) {
    sans_minuscules();
    if let Some(ms) = unsafe { c.cast::<Fil>().as_ref() }.and_then(|f| f.periode) {
        temps_reel(ms);
    }
}

pub extern "C" fn sortir(_: *mut c_void, _: i32) {}

/// Un nombre trop petit pour s'entendre devient zéro : il coûterait cent fois plus cher.
pub fn sans_minuscules() {
    #[cfg(target_arch = "aarch64")]
    unsafe {
        let mut mots: u64;
        std::arch::asm!("mrs {}, fpcr", out(reg) mots);
        mots |= 1 << 24;
        std::arch::asm!("msr fpcr, {}", in(reg) mots);
    }
    #[cfg(target_arch = "x86_64")]
    unsafe {
        let mut mots = 0u32;
        std::arch::asm!("stmxcsr [{}]", in(reg) &mut mots);
        mots |= 0x8040;
        std::arch::asm!("ldmxcsr [{}]", in(reg) &mots);
    }
}

/// Le système sert ce fil avant les autres, pour un travail qui revient toutes les `ms`. S'il refuse, le fil reste comme il est.
#[cfg(target_os = "macos")]
pub fn temps_reel(ms: f64) {
    #[repr(C)]
    struct Base {
        numer: u32,
        denom: u32,
    }
    #[repr(C)]
    struct Contrainte {
        periode: u32,
        calcul: u32,
        limite: u32,
        interruptible: i32,
    }
    unsafe extern "C" {
        fn mach_timebase_info(b: *mut Base) -> i32;
        fn pthread_self() -> *mut c_void;
        fn pthread_mach_thread_np(t: *mut c_void) -> u32;
        fn thread_policy_set(fil: u32, sorte: u32, regle: *const Contrainte, n: u32) -> i32;
    }
    unsafe {
        let mut b = Base { numer: 1, denom: 1 };
        mach_timebase_info(&mut b);
        let tics = |ms: f64| (ms * 1e6 * f64::from(b.denom) / f64::from(b.numer)) as u32;
        let c = Contrainte { periode: tics(ms), calcul: tics(ms * 0.5), limite: tics(ms), interruptible: 1 };
        thread_policy_set(pthread_mach_thread_np(pthread_self()), 2, &c, 4);
    }
}

#[cfg(windows)]
pub fn temps_reel(_: f64) {
    #[link(name = "avrt", kind = "raw-dylib")]
    unsafe extern "system" {
        fn AvSetMmThreadCharacteristicsW(tache: *const u16, rang: *mut u32) -> *mut c_void;
    }
    let tache: Vec<u16> = "Pro Audio\0".encode_utf16().collect();
    let mut rang = 0;
    unsafe { AvSetMmThreadCharacteristicsW(tache.as_ptr(), &mut rang) };
}

/// Sous Linux, c'est permis ou non selon les limites de la session (`rtprio`).
#[cfg(target_os = "linux")]
pub fn temps_reel(_: f64) {
    unsafe extern "C" {
        fn pthread_self() -> usize;
        fn pthread_setschedparam(t: usize, regle: i32, p: *const i32) -> i32;
    }
    const A_TOUR_DE_ROLE: i32 = 2;
    unsafe { pthread_setschedparam(pthread_self(), A_TOUR_DE_ROLE, &10) };
}
