//! Le fil principal. Ce qui est à JUCE s'y fait : y passer, en attendant ou non.

use crate::hote;
use std::ffi::c_void;
use std::panic::{AssertUnwindSafe, catch_unwind, resume_unwind};

/// Fait tourner le fil principal pendant que `f` travaille sur un autre, et rend ce qu'il a rendu.
pub fn avec_le_fil_principal<T: Send>(f: impl FnOnce() -> T + Send) -> T {
    struct Fin;
    impl Drop for Fin {
        fn drop(&mut self) {
            unsafe { hote::hote_boucle_finir() }; // même si `f` panique : sinon l'app ne finirait jamais
        }
    }
    unsafe { hote::hote_boucle_preparer() };
    std::thread::scope(|s| {
        let modele = std::thread::Builder::new().name("modèle".into());
        let modele = modele.spawn_scoped(s, move || {
            let _fin = Fin;
            f()
        });
        unsafe { hote::hote_boucle() };
        modele.expect("le système donne un fil").join().unwrap_or_else(|e| std::panic::resume_unwind(e))
    })
}

/// Fait `f` sur le fil principal, et attend ce qu'il rend. Sans fil principal (un essai), sur place.
pub fn sur<T>(f: impl FnOnce() -> T) -> T {
    struct Appel<F, T>(Option<F>, Option<std::thread::Result<T>>);
    extern "C" fn faire<T, F: FnOnce() -> T>(a: *mut c_void) {
        let a = unsafe { &mut *a.cast::<Appel<F, T>>() };
        let f = a.0.take().expect("appelé une fois");
        a.1 = Some(catch_unwind(AssertUnwindSafe(f)));
    }
    fn de<T, F: FnOnce() -> T>(_: &Appel<F, T>) -> extern "C" fn(*mut c_void) {
        faire::<T, F>
    }
    let mut a = Appel(Some(f), None);
    let g = de(&a);
    unsafe { hote::hote_fil(g, (&raw mut a).cast(), 1) };
    a.1.expect("le fil principal répond").unwrap_or_else(|e| resume_unwind(e))
}

/// La même chose, sans attendre.
pub fn poster(f: impl FnOnce() + Send + 'static) {
    type Geste = Box<dyn FnOnce() + Send>;
    extern "C" fn faire(f: *mut c_void) {
        let f = unsafe { Box::from_raw(f.cast::<Geste>()) };
        f();
    }
    let f: Box<Geste> = Box::new(Box::new(f));
    unsafe { hote::hote_fil(faire, Box::into_raw(f).cast(), 0) };
}
