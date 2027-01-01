//! L'hôte JUCE, chargé comme une bibliothèque : ses symboles et ceux de Rust ne se mêlent pas.
use libloading::{Library, Symbol, library_filename};
use std::ffi::{CString, c_char, c_int, c_void};
use std::path::PathBuf;

pub fn output() -> PathBuf {
    PathBuf::from(env!("ESSAI_SORTIE"))
}

#[repr(C)]
struct Raw {
    _private: [u8; 0],
}

pub struct Host {
    lib: &'static Library,
}

/// Un plugin chargé. À fermer avant `Host::stop`.
pub struct Plugin {
    raw: *mut Raw,
    lib: &'static Library,
}

/// SAFETY pour tous les appels : mêmes signatures que `hote.cpp`, toujours depuis le fil principal.
fn f<T>(lib: &'static Library, name: &str) -> Symbol<'static, T> {
    unsafe { lib.get(name.as_bytes()) }.unwrap_or_else(|e| panic!("{name} : {e}"))
}

impl Host {
    pub fn start() -> Result<Self, String> {
        let name = library_filename("hote").to_string_lossy().trim_start_matches("lib").to_owned();
        let path = output().join(name);
        // Jamais déchargée : JUCE laisse des objets au système jusqu'à la fin du processus.
        let lib = unsafe { Library::new(&path) }.map_err(|e| format!("{} : {e}", path.display()))?;
        let lib: &'static Library = Box::leak(Box::new(lib));
        unsafe { f::<unsafe extern "C" fn()>(lib, "hote_start")() };
        Ok(Self { lib })
    }

    pub fn pump(&self) {
        unsafe { f::<unsafe extern "C" fn()>(self.lib, "hote_pump")() }
    }

    pub fn stop(&self) {
        unsafe { f::<unsafe extern "C" fn()>(self.lib, "hote_stop")() }
    }

    /// Rend aussi le nom du plugin, ou la raison du refus.
    pub fn open(&self, file: &str) -> Result<(Plugin, String), String> {
        let file = CString::new(file).map_err(|e| e.to_string())?;
        let mut text = [0u8; 512];
        type Open = unsafe extern "C" fn(*const c_char, *mut c_char, c_int) -> *mut Raw;
        let raw = unsafe { f::<Open>(self.lib, "hote_open")(file.as_ptr(), text.as_mut_ptr().cast(), 512) };
        let end = text.iter().position(|b| *b == 0).unwrap_or(0);
        let text = String::from_utf8_lossy(&text[..end]).into_owned();
        if raw.is_null() { Err(text) } else { Ok((Plugin { raw, lib: self.lib }, text)) }
    }
}

impl Plugin {
    /// `None` : une fenêtre à part. Sinon, la vue native où poser l'éditeur.
    pub fn show(&self, parent: Option<*mut c_void>) -> bool {
        type Show = unsafe extern "C" fn(*mut Raw, *mut c_void) -> c_int;
        unsafe { f::<Show>(self.lib, "hote_show")(self.raw, parent.unwrap_or(std::ptr::null_mut())) != 0 }
    }
    pub fn hide(&self) {
        unsafe { f::<unsafe extern "C" fn(*mut Raw)>(self.lib, "hote_hide")(self.raw) }
    }
    pub fn crossed(&self) -> bool {
        unsafe { f::<unsafe extern "C" fn(*mut Raw) -> c_int>(self.lib, "hote_crossed")(self.raw) != 0 }
    }
    pub fn state(&self) -> i32 {
        unsafe { f::<unsafe extern "C" fn(*mut Raw) -> c_int>(self.lib, "hote_state")(self.raw) }
    }
    pub fn place(&self, x: i32, y: i32) {
        unsafe { f::<unsafe extern "C" fn(*mut Raw, c_int, c_int)>(self.lib, "hote_place")(self.raw, x, y) }
    }
    pub fn resize(&self, w: i32, h: i32) {
        unsafe { f::<unsafe extern "C" fn(*mut Raw, c_int, c_int)>(self.lib, "hote_resize")(self.raw, w, h) }
    }
    pub fn size(&self) -> (i32, i32) {
        let (mut w, mut h) = (0, 0);
        type Size = unsafe extern "C" fn(*mut Raw, *mut c_int, *mut c_int);
        unsafe { f::<Size>(self.lib, "hote_size")(self.raw, &mut w, &mut h) };
        (w, h)
    }
    pub fn get(&self) -> f32 {
        unsafe { f::<unsafe extern "C" fn(*mut Raw) -> f32>(self.lib, "hote_get")(self.raw) }
    }
    pub fn set(&self, v: f32) {
        unsafe { f::<unsafe extern "C" fn(*mut Raw, f32)>(self.lib, "hote_set")(self.raw, v) }
    }
}

impl Drop for Plugin {
    fn drop(&mut self) {
        unsafe { f::<unsafe extern "C" fn(*mut Raw)>(self.lib, "hote_close")(self.raw) }
    }
}
