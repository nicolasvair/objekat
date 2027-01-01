//! Les fonctions du système que `std` n'offre pas.

#[cfg(unix)]
use std::io;

/// 128 bits au hasard, pris au système : un jeton, un identifiant.
#[cfg(unix)]
pub fn random() -> io::Result<[u8; 16]> {
    let mut bytes = [0; 16];
    io::Read::read_exact(&mut std::fs::File::open("/dev/urandom")?, &mut bytes)?;
    Ok(bytes)
}

/// Ce processus n'existe plus, à coup sûr.
#[cfg(unix)]
pub(crate) fn is_dead(pid: i32) -> bool {
    unsafe extern "C" {
        fn kill(pid: i32, signal: i32) -> i32;
    }
    const ESRCH: i32 = 3;
    // SAFETY: le signal 0 n'envoie rien. Un pid négatif ou nul viserait un groupe : écarté.
    pid > 0 && unsafe { kill(pid, 0) } != 0 && io::Error::last_os_error().raw_os_error() == Some(ESRCH)
}

/// Les langues voulues par le compte, la préférée d'abord (`fr-FR`, `es`…).
#[cfg(all(unix, not(target_os = "macos")))]
pub fn ui_languages() -> Vec<String> {
    let get = |name| std::env::var(name).ok().filter(|v: &String| !v.is_empty());
    let locale = ["LC_ALL", "LC_MESSAGES", "LANG"].into_iter().find_map(get).unwrap_or_default();
    // Comme gettext : LANGUAGE ne compte pas sous la locale C.
    let list = get("LANGUAGE").filter(|_| !locale.is_empty() && !locale.starts_with('C') && locale != "POSIX").unwrap_or(locale);
    list.split(':').map(str::to_owned).collect()
}

#[cfg(target_os = "macos")]
pub fn ui_languages() -> Vec<String> {
    use std::ffi::{CStr, c_char, c_void};
    #[link(name = "CoreFoundation", kind = "framework")]
    unsafe extern "C" {
        fn CFLocaleCopyPreferredLanguages() -> *const c_void;
        fn CFArrayGetCount(array: *const c_void) -> isize;
        fn CFArrayGetValueAtIndex(array: *const c_void, index: isize) -> *const c_void;
        fn CFStringGetCString(string: *const c_void, buffer: *mut c_char, size: isize, encoding: u32) -> u8;
        fn CFRelease(object: *const c_void);
    }
    const UTF8: u32 = 0x0800_0100;
    // SAFETY: un tableau de chaînes, qu'on libère après lecture ; `CFStringGetCString` termine par un zéro ou rend faux.
    unsafe {
        let list = CFLocaleCopyPreferredLanguages();
        if list.is_null() {
            return vec![];
        }
        let mut out = vec![];
        for i in 0..CFArrayGetCount(list) {
            let mut text = [0 as c_char; 64];
            if CFStringGetCString(CFArrayGetValueAtIndex(list, i), text.as_mut_ptr(), 64, UTF8) != 0 {
                out.push(CStr::from_ptr(text.as_ptr()).to_string_lossy().into_owned());
            }
        }
        CFRelease(list);
        out
    }
}

#[cfg(windows)]
mod windows {
    use std::ffi::c_void;
    use std::io;

    #[link(name = "bcrypt")]
    unsafe extern "system" {
        fn BCryptGenRandom(algorithm: *mut c_void, buffer: *mut u8, size: u32, flags: u32) -> i32;
    }
    #[link(name = "kernel32")]
    unsafe extern "system" {
        fn OpenProcess(access: u32, inherit: i32, pid: u32) -> *mut c_void;
        fn WaitForSingleObject(handle: *mut c_void, millis: u32) -> u32;
        fn CloseHandle(handle: *mut c_void) -> i32;
        fn GetUserDefaultUILanguage() -> u16;
    }

    pub fn random() -> io::Result<[u8; 16]> {
        const SYSTEM_PREFERRED: u32 = 2;
        let mut bytes = [0; 16];
        // SAFETY: le tampon fait bien 16 octets ; sans algorithme, c'est le générateur du système.
        match unsafe { BCryptGenRandom(std::ptr::null_mut(), bytes.as_mut_ptr(), 16, SYSTEM_PREFERRED) } {
            0 => Ok(bytes),
            status => Err(io::Error::other(format!("BCryptGenRandom: {status:#x}"))),
        }
    }

    pub(crate) fn is_dead(pid: i32) -> bool {
        const SYNCHRONIZE: u32 = 0x0010_0000;
        const INVALID_PARAMETER: i32 = 87;
        // SAFETY: la poignée est vérifiée, puis refermée.
        unsafe {
            let handle = OpenProcess(SYNCHRONIZE, 0, pid as u32);
            if handle.is_null() {
                return pid > 0 && io::Error::last_os_error().raw_os_error() == Some(INVALID_PARAMETER);
            }
            let ended = WaitForSingleObject(handle, 0) == 0;
            CloseHandle(handle);
            ended
        }
    }

    pub fn ui_languages() -> Vec<String> {
        // SAFETY: sans argument. Les dix bits du bas sont la langue, sans le pays.
        let code = match unsafe { GetUserDefaultUILanguage() } & 0x3ff {
            0x0c => "fr",
            0x0a => "es",
            _ => "en",
        };
        vec![code.into()]
    }
}
#[cfg(windows)]
pub(crate) use windows::is_dead;
#[cfg(windows)]
pub use windows::{random, ui_languages};
