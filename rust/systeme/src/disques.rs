//! Les disques et ce qu'ils contiennent : lister un dossier comme le Finder le montre, savoir quand un disque part ou revient, et ne
//! plus rien ouvrir dessous (M-PRJ-13).

use std::io;
use std::path::{Path, PathBuf};
use std::sync::RwLock;

/// Ce qu'un dossier montre : ni caché, ni paquet (une app…), ni lien vers un dossier, qui pourrait tourner en rond.
pub struct Entree {
    pub nom: String,
    pub chemin: PathBuf,
    pub dossier: bool,
    pub taille: u64,
}

pub fn lister(dossier: &Path) -> io::Result<Vec<Entree>> {
    let mut out = vec![];
    for e in std::fs::read_dir(dossier)?.flatten() {
        let Ok(mut m) = e.metadata() else { continue };
        let (nom, chemin) = (e.file_name().to_string_lossy().into_owned(), e.path());
        if nom.starts_with('.') || plateforme::cache(&m) {
            continue;
        }
        if m.is_symlink() {
            match std::fs::metadata(&chemin) {
                Ok(vrai) if !vrai.is_dir() => m = vrai,
                _ => continue,
            }
        }
        if m.is_dir() && chemin.extension().is_some() && plateforme::paquet(&chemin) {
            continue;
        }
        out.push(Entree { nom, chemin, dossier: m.is_dir(), taille: m.len() });
    }
    Ok(out)
}

// Ne plus rien ouvrir

static FERMES: RwLock<Vec<PathBuf>> = RwLock::new(vec![]);

/// Plus personne n'ouvre ce qui est sous l'un de ces chemins. Remplace la liste d'avant.
pub fn fermer(chemins: Vec<PathBuf>) {
    *FERMES.write().unwrap() = chemins;
}

pub fn est_ferme(fichier: &Path) -> bool {
    FERMES.read().unwrap().iter().any(|f| fichier.starts_with(f))
}

/// Un disque est monté là, et pas un simple dossier resté vide.
pub fn est_monte(volume: &Path) -> bool {
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        let disque = |p: &Path| std::fs::metadata(p).ok().map(|m| m.dev());
        let ici = disque(volume);
        ici.is_some() && ici != volume.parent().and_then(disque)
    }
    #[cfg(not(unix))]
    volume.exists()
}

/// Combien de fichiers ce programme tient ouverts sous ce chemin. Un dossier seulement suivi ne compte pas : il n'empêche rien.
pub fn ouverts_sous(volume: &Path) -> usize {
    plateforme::ouverts().iter().filter(|p| p.starts_with(volume)).count()
}

// Suivre

/// Ce que dit le système. Il n'attend pas longtemps la réponse à une éjection.
pub trait Ecoute: Send + Sync {
    /// On demande d'éjecter ce disque : la raison d'un refus, ou rien.
    fn part(&self, volume: PathBuf) -> Option<String>;
    /// Un disque est arrivé ou parti.
    fn bouge(&self);
}

/// Jusqu'à la fin du programme. Sous Linux, on sait après coup : un disque dont un fichier est ouvert y refuse de lui-même de partir. Sous
/// Windows, rien n'est suivi encore.
pub fn suivre(ecoute: impl Ecoute + 'static) {
    plateforme::suivre(Box::leak(Box::new(ecoute)));
}

#[cfg(target_os = "macos")]
mod plateforme {
    use super::Ecoute;
    use std::ffi::{CStr, CString, OsStr, c_char, c_void};
    use std::os::macos::fs::MetadataExt;
    use std::os::unix::ffi::OsStrExt;
    use std::path::{Path, PathBuf};
    use std::ptr::null;

    type Objet = *const c_void;
    type Contexte = *mut c_void;

    #[link(name = "CoreFoundation", kind = "framework")]
    unsafe extern "C" {
        static kCFURLIsPackageKey: Objet;
        fn CFURLCreateFromFileSystemRepresentation(alloc: Objet, octets: *const u8, n: isize, dossier: u8) -> Objet;
        fn CFURLGetFileSystemRepresentation(url: Objet, resoudre: u8, vers: *mut u8, place: isize) -> u8;
        fn CFURLCopyResourcePropertyForKey(url: Objet, cle: Objet, vers: *mut Objet, erreur: *mut Objet) -> u8;
        fn CFBooleanGetValue(b: Objet) -> u8;
        fn CFDictionaryGetValue(d: Objet, cle: Objet) -> Objet;
        fn CFStringCreateWithCString(alloc: Objet, texte: *const c_char, codage: u32) -> Objet;
        fn CFRelease(o: Objet);
    }

    #[link(name = "DiskArbitration", kind = "framework")]
    unsafe extern "C" {
        static kDADiskDescriptionVolumePathKey: Objet;
        static kDADiskDescriptionWatchVolumePath: Objet;
        fn DASessionCreate(alloc: Objet) -> Objet;
        fn DASessionSetDispatchQueue(seance: Objet, file: Objet);
        fn DARegisterDiskUnmountApprovalCallback(
            seance: Objet,
            lesquels: Objet,
            f: extern "C" fn(Objet, Contexte) -> Objet,
            c: Contexte,
        );
        fn DARegisterDiskDescriptionChangedCallback(
            seance: Objet,
            lesquels: Objet,
            quoi: Objet,
            f: extern "C" fn(Objet, Objet, Contexte),
            c: Contexte,
        );
        fn DARegisterDiskDisappearedCallback(seance: Objet, lesquels: Objet, f: extern "C" fn(Objet, Contexte), c: Contexte);
        fn DADiskCopyDescription(disque: Objet) -> Objet;
        fn DADissenterCreate(alloc: Objet, code: u32, pourquoi: Objet) -> Objet;
    }

    unsafe extern "C" {
        fn dispatch_queue_create(nom: *const c_char, genre: Objet) -> Objet;
        fn fcntl(fd: i32, commande: i32, ...) -> i32;
    }

    pub fn cache(m: &std::fs::Metadata) -> bool {
        m.st_flags() & 0x8000 != 0 // UF_HIDDEN
    }

    pub fn paquet(p: &Path) -> bool {
        let octets = p.as_os_str().as_bytes();
        // SAFETY: chaque objet créé ou copié ici est libéré ici.
        unsafe {
            let url = CFURLCreateFromFileSystemRepresentation(null(), octets.as_ptr(), octets.len() as isize, 1);
            if url.is_null() {
                return false;
            }
            let mut lu = null();
            let su = CFURLCopyResourcePropertyForKey(url, kCFURLIsPackageKey, &mut lu, std::ptr::null_mut()) != 0;
            CFRelease(url);
            if !su || lu.is_null() {
                return false;
            }
            let oui = CFBooleanGetValue(lu) != 0;
            CFRelease(lu);
            oui
        }
    }

    pub fn ouverts() -> Vec<PathBuf> {
        const F_GETFL: i32 = 3;
        const F_GETPATH: i32 = 50;
        const SUIVI: i32 = 0x8000; // O_EVTONLY
        let numeros = std::fs::read_dir("/dev/fd").into_iter().flatten().flatten();
        let numeros: Vec<i32> = numeros.filter_map(|e| e.file_name().to_str()?.parse().ok()).collect();
        let chemin = |fd: i32| {
            let mut texte = [0 as c_char; 1024];
            // SAFETY: le tampon a la taille que F_GETPATH demande ; un numéro fermé entre-temps rend une erreur.
            unsafe {
                if fcntl(fd, F_GETFL) & SUIVI != 0 || fcntl(fd, F_GETPATH, texte.as_mut_ptr()) == -1 {
                    return None;
                }
                Some(PathBuf::from(OsStr::from_bytes(CStr::from_ptr(texte.as_ptr()).to_bytes())))
            }
        };
        numeros.into_iter().filter_map(chemin).collect()
    }

    type Suivi = &'static dyn Ecoute;

    fn suivi(c: Contexte) -> Suivi {
        // SAFETY: le contexte donné à l'inscription, jamais libéré.
        unsafe { *c.cast::<Suivi>() }
    }

    extern "C" fn part(disque: Objet, c: Contexte) -> Objet {
        // SAFETY: la fiche est libérée après lecture ; le refus rendu appartient à l'appelant.
        unsafe {
            let fiche = DADiskCopyDescription(disque);
            if fiche.is_null() {
                return null();
            }
            let url = CFDictionaryGetValue(fiche, kDADiskDescriptionVolumePathKey);
            let mut octets = [0u8; 1024];
            let lu = !url.is_null() && CFURLGetFileSystemRepresentation(url, 1, octets.as_mut_ptr(), 1024) != 0;
            CFRelease(fiche);
            if !lu {
                return null();
            }
            let chemin = CStr::from_bytes_until_nul(&octets).unwrap_or_default();
            let Some(raison) = suivi(c).part(PathBuf::from(OsStr::from_bytes(chemin.to_bytes()))) else { return null() };
            let raison = CString::new(raison).unwrap_or_default();
            let texte = CFStringCreateWithCString(null(), raison.as_ptr(), 0x0800_0100);
            let refus = DADissenterCreate(null(), 0xf8da_0002, texte); // kDAReturnBusy
            if !texte.is_null() {
                CFRelease(texte);
            }
            refus
        }
    }

    extern "C" fn change(_: Objet, _: Objet, c: Contexte) {
        suivi(c).bouge();
    }

    extern "C" fn disparait(_: Objet, c: Contexte) {
        suivi(c).bouge();
    }

    pub fn suivre(ecoute: Suivi) {
        let c: Contexte = Box::into_raw(Box::new(ecoute)).cast();
        // SAFETY: la séance, sa file et le contexte vivent jusqu'à la fin du programme.
        unsafe {
            let seance = DASessionCreate(null());
            if seance.is_null() {
                return;
            }
            DARegisterDiskUnmountApprovalCallback(seance, null(), part, c);
            DARegisterDiskDescriptionChangedCallback(seance, null(), kDADiskDescriptionWatchVolumePath, change, c);
            DARegisterDiskDisappearedCallback(seance, null(), disparait, c);
            DASessionSetDispatchQueue(seance, dispatch_queue_create(c"objekat.disques".as_ptr(), null()));
        }
    }
}

#[cfg(all(unix, not(target_os = "macos")))]
mod plateforme {
    use super::Ecoute;
    use std::os::fd::AsRawFd;
    use std::os::unix::fs::MetadataExt;
    use std::path::{Path, PathBuf};

    pub fn cache(_: &std::fs::Metadata) -> bool {
        false
    }

    pub fn paquet(_: &Path) -> bool {
        false
    }

    pub fn ouverts() -> Vec<PathBuf> {
        // Un lien de /proc/self/fd dit dans ses droits si le fichier est lu ou écrit ; seulement suivi, ni l'un ni l'autre.
        let liens = std::fs::read_dir("/proc/self/fd").into_iter().flatten().flatten();
        let servis = liens.filter(|e| e.metadata().is_ok_and(|m| m.mode() & 0o600 != 0));
        servis.filter_map(|e| std::fs::read_link(e.path()).ok()).collect()
    }

    #[repr(C)]
    struct Attente {
        fd: i32,
        voulu: i16,
        venu: i16,
    }

    unsafe extern "C" {
        fn poll(lesquels: *mut Attente, n: std::ffi::c_ulong, ms: i32) -> i32;
    }

    pub fn suivre(ecoute: &'static dyn Ecoute) {
        let Ok(montages) = std::fs::File::open("/proc/self/mounts") else { return };
        let attendre = move || loop {
            let mut a = Attente { fd: montages.as_raw_fd(), voulu: 2, venu: 0 }; // POLLPRI ; POLLERR vient toujours
            // SAFETY: une seule attente, sur un fichier que ce fil garde ouvert.
            match unsafe { poll(&mut a, 1, -1) } {
                -1 if std::io::Error::last_os_error().kind() != std::io::ErrorKind::Interrupted => return,
                1 => ecoute.bouge(),
                _ => {}
            }
        };
        let _ = std::thread::Builder::new().name("disques".into()).spawn(attendre);
    }
}

#[cfg(windows)]
mod plateforme {
    use super::Ecoute;
    use std::os::windows::fs::MetadataExt;
    use std::path::{Path, PathBuf};

    pub fn cache(m: &std::fs::Metadata) -> bool {
        m.file_attributes() & 2 != 0
    }

    pub fn paquet(_: &Path) -> bool {
        false
    }

    pub fn ouverts() -> Vec<PathBuf> {
        vec![]
    }

    pub fn suivre(_: &'static dyn Ecoute) {}
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_folder_shows_what_the_file_browser_shows() {
        let d = std::env::temp_dir().join(format!("objekat-disques-{}", std::process::id()));
        std::fs::create_dir_all(d.join("sub")).unwrap();
        std::fs::create_dir_all(d.join("Some.app")).unwrap();
        std::fs::write(d.join("a.wav"), b"123").unwrap();
        std::fs::write(d.join("._a.wav"), b"1").unwrap();
        #[cfg(unix)]
        {
            std::os::unix::fs::symlink(&d, d.join("loop")).unwrap();
            std::os::unix::fs::symlink(d.join("a.wav"), d.join("b.wav")).unwrap();
        }
        let mut vus: Vec<(String, bool, u64)> =
            lister(&d).unwrap().into_iter().map(|e| (e.nom, e.dossier, if e.dossier { 0 } else { e.taille })).collect();
        vus.sort();
        let mut voulus = vec![("a.wav".to_owned(), false, 3), ("sub".to_owned(), true, 0)];
        if cfg!(unix) {
            voulus.insert(1, ("b.wav".into(), false, 3));
        }
        if !cfg!(target_os = "macos") {
            voulus.insert(0, ("Some.app".into(), true, 0));
        }
        assert_eq!(vus, voulus);
        #[cfg(unix)]
        {
            assert_eq!(ouverts_sous(&d.canonicalize().unwrap()), 0);
            let _f = std::fs::File::open(d.join("a.wav")).unwrap();
            assert_eq!(ouverts_sous(&d.canonicalize().unwrap()), 1);
        }
        std::fs::remove_dir_all(d).unwrap();
    }
}
