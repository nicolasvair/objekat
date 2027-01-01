/// Appelle `stop` quand le système demande l'arrêt (SIGTERM, ou ctrl-C). Un second signal arrête d'office.
/// Windows n'a pas d'équivalent pour un programme sans fenêtre : l'app y est coupée net, et la suivante retire son adresse.
#[cfg(unix)]
pub fn on_stop(stop: impl FnOnce() + Send + 'static) -> std::io::Result<()> {
    use std::ffi::{c_int, c_void};
    use std::io::Read;
    use std::os::{fd::IntoRawFd, unix::net::UnixStream};
    use std::sync::atomic::{AtomicI32, Ordering};

    unsafe extern "C" {
        fn signal(signal: c_int, handler: usize) -> usize;
        fn write(fd: c_int, bytes: *const c_void, count: usize) -> isize;
    }
    const SIGINT: c_int = 2;
    const SIGTERM: c_int = 15;
    const DEFAULT: usize = 0;
    static WAKE: AtomicI32 = AtomicI32::new(-1);

    extern "C" fn handler(number: c_int) {
        // SAFETY: `signal` et `write` sont permis dans un gestionnaire ; le descripteur n'est jamais fermé.
        unsafe {
            signal(number, DEFAULT);
            write(WAKE.load(Ordering::Relaxed), b"x".as_ptr().cast(), 1);
        }
    }

    let (mut wait, wake) = UnixStream::pair()?;
    WAKE.store(wake.into_raw_fd(), Ordering::Relaxed);
    std::thread::Builder::new().name("signal".into()).spawn(move || {
        if wait.read_exact(&mut [0]).is_ok() {
            stop();
        }
    })?;
    for number in [SIGTERM, SIGINT] {
        // SAFETY: le gestionnaire a la signature attendue et ne fait que des appels permis.
        unsafe { signal(number, handler as extern "C" fn(c_int) as usize) };
    }
    Ok(())
}

#[cfg(not(unix))]
pub fn on_stop(_: impl FnOnce() + Send + 'static) -> std::io::Result<()> {
    Ok(())
}
