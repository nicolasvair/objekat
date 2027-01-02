//! Suivre un dossier qu'on déplace ou renomme pendant qu'il sert (M-PRJ-01) : par son identité, pas par son nom.

use std::io;
use std::path::{Component, Path, PathBuf};

#[derive(Debug, PartialEq)]
pub enum Ou {
    Ici,
    Deplace(PathBuf),
    /// Supprimé, à la corbeille, ou sur un disque parti.
    Disparu,
}

/// Un dossier retenu par son identité.
pub struct Ancre {
    dossier: plateforme::Dossier,
    /// Son chemin, comme le système l'écrivait quand on l'a retenu.
    pub origine: PathBuf,
}

impl Ancre {
    pub fn nouvelle(dossier: &Path) -> io::Result<Self> {
        let d = plateforme::Dossier::ouvrir(dossier)?;
        let origine = d.chemin()?;
        Ok(Self { dossier: d, origine })
    }

    /// `suppose` : là où on le croit.
    pub fn ou(&self, suppose: &Path) -> Ou {
        if self.dossier.est_a(suppose) {
            return Ou::Ici;
        }
        match self.dossier.chemin() {
            Ok(p) if self.dossier.est_a(&p) && !a_la_corbeille(&p) => Ou::Deplace(p),
            _ => Ou::Disparu,
        }
    }
}

/// Le même fichier, quels que soient les liens et la casse.
pub fn meme_fichier(a: &Path, b: &Path) -> bool {
    matches!((plateforme::identite(a), plateforme::identite(b)), (Ok(a), Ok(b)) if a == b)
}

fn a_la_corbeille(p: &Path) -> bool {
    let noms: Vec<String> = p.components().map(|c| c.as_os_str().to_string_lossy().to_lowercase()).collect();
    noms.iter().any(|n| n == ".trashes" || n == "$recycle.bin" || n.starts_with(".trash"))
        || noms.windows(2).any(|n| n == ["trash", "files"])
}

/// Le disque qui devrait porter ce fichier n'est pas là ; sinon c'est le fichier seul qui manque.
pub fn disque_absent(fichier: &Path) -> bool {
    disque_de(fichier).is_some_and(|d| !d.is_dir())
}

/// Où se monte le disque amovible qui porte ce fichier, présent ou non. Aucun : celui du système.
pub fn disque_de(fichier: &Path) -> Option<PathBuf> {
    let morceaux: Vec<Component> = fichier.components().collect();
    let debut = |n: usize| morceaux[..n].iter().collect::<PathBuf>();
    let nom = |i: usize| morceaux.get(i).map_or("", |c| c.as_os_str().to_str().unwrap_or(""));
    if cfg!(windows) {
        return matches!(morceaux.first(), Some(Component::Prefix(_))).then(|| debut(morceaux.len().min(2)));
    }
    // ["/", "Volumes", "<disque>", …]
    let montages: &[&[&str]] =
        if cfg!(target_os = "macos") { &[&["Volumes"]] } else { &[&["run", "media"], &["media"], &["mnt"]] };
    let sous = montages.iter().find(|m| m.iter().enumerate().all(|(i, n)| nom(i + 1) == *n))?;
    let disque = sous.len() + 2;
    if morceaux.len() <= disque {
        return None;
    }
    // Linux range les disques par compte : /media/<compte>/<disque>.
    let par_compte = sous.last() == Some(&"media")
        && morceaux.len() > disque + 1
        && nom(disque - 1) == std::env::var("USER").unwrap_or_default();
    Some(debut(disque + par_compte as usize))
}

#[cfg(unix)]
mod plateforme {
    use std::fs::{File, Metadata, OpenOptions, metadata};
    use std::io;
    use std::os::unix::fs::{MetadataExt, OpenOptionsExt};
    use std::path::{Path, PathBuf};

    /// Un descripteur qui n'empêche ni de renommer, ni d'éjecter.
    pub struct Dossier(File);

    fn cle(m: &Metadata) -> (u64, u64) {
        (m.dev(), m.ino())
    }

    pub fn identite(p: &Path) -> io::Result<(u64, u64)> {
        metadata(p).map(|m| cle(&m))
    }

    impl Dossier {
        pub fn ouvrir(p: &Path) -> io::Result<Self> {
            #[cfg(target_os = "macos")]
            const ESSAI: i32 = 0x8000; // O_EVTONLY
            #[cfg(not(target_os = "macos"))]
            const ESSAI: i32 = 0o10000000; // O_PATH
            let f = OpenOptions::new().read(true).custom_flags(ESSAI).open(p)?;
            if f.metadata()?.is_dir() { Ok(Self(f)) } else { Err(io::ErrorKind::NotADirectory.into()) }
        }

        pub fn est_a(&self, p: &Path) -> bool {
            matches!((self.0.metadata(), identite(p)), (Ok(a), Ok(b)) if cle(&a) == b)
        }

        #[cfg(target_os = "macos")]
        pub fn chemin(&self) -> io::Result<PathBuf> {
            use std::ffi::{CStr, OsStr, c_char};
            use std::os::{fd::AsRawFd, unix::ffi::OsStrExt};
            unsafe extern "C" {
                fn fcntl(fd: i32, commande: i32, ...) -> i32;
            }
            const F_GETPATH: i32 = 50;
            let mut texte = [0 as c_char; 1024]; // MAXPATHLEN
            // SAFETY: le tampon a la taille que F_GETPATH demande ; il finit par un zéro en cas de succès.
            unsafe {
                if fcntl(self.0.as_raw_fd(), F_GETPATH, texte.as_mut_ptr()) == -1 {
                    return Err(io::Error::last_os_error());
                }
                Ok(PathBuf::from(OsStr::from_bytes(CStr::from_ptr(texte.as_ptr()).to_bytes())))
            }
        }

        #[cfg(not(target_os = "macos"))]
        pub fn chemin(&self) -> io::Result<PathBuf> {
            use std::os::fd::AsRawFd;
            std::fs::read_link(format!("/proc/self/fd/{}", self.0.as_raw_fd()))
        }
    }
}

#[cfg(windows)]
mod plateforme {
    use std::ffi::{OsString, c_void};
    use std::fs::{File, OpenOptions};
    use std::io;
    use std::os::windows::ffi::OsStringExt;
    use std::os::windows::fs::OpenOptionsExt;
    use std::os::windows::io::{AsRawHandle, FromRawHandle, RawHandle};
    use std::path::{Component, Path, PathBuf};

    const LIRE_ATTRIBUTS: u32 = 0x80;
    const TOUT_PARTAGER: u32 = 7;
    const DOSSIERS_AUSSI: u32 = 0x0200_0000; // FILE_FLAG_BACKUP_SEMANTICS

    /// Une poignée gardée ouverte empêcherait de renommer le dossier qui contient celui-ci : on ne garde que son numéro.
    pub struct Dossier {
        identite: (u32, u64),
        volume: PathBuf,
    }

    #[repr(C)]
    #[derive(Default)]
    struct Information {
        attributs: u32,
        dates: [u32; 6],
        volume: u32,
        taille: [u32; 2],
        liens: u32,
        haut: u32,
        bas: u32,
    }

    #[repr(C)]
    struct Descripteur {
        taille: u32,
        genre: u32,
        numero: u64,
        suite: u64,
    }

    #[link(name = "kernel32")]
    unsafe extern "system" {
        fn GetFileInformationByHandle(f: RawHandle, info: *mut Information) -> i32;
        fn GetFinalPathNameByHandleW(f: RawHandle, texte: *mut u16, taille: u32, drapeaux: u32) -> u32;
        fn OpenFileById(
            volume: RawHandle,
            id: *const Descripteur,
            acces: u32,
            partage: u32,
            securite: *const c_void,
            drapeaux: u32,
        ) -> RawHandle;
    }

    fn ouvrir(p: &Path) -> io::Result<File> {
        OpenOptions::new().access_mode(LIRE_ATTRIBUTS).share_mode(TOUT_PARTAGER).custom_flags(DOSSIERS_AUSSI).open(p)
    }

    fn numero(f: &File) -> io::Result<(u32, u64)> {
        let mut i = Information::default();
        // SAFETY: la poignée est ouverte, la structure est celle de l'appel.
        if unsafe { GetFileInformationByHandle(f.as_raw_handle(), &mut i) } == 0 {
            return Err(io::Error::last_os_error());
        }
        Ok((i.volume, (i.haut as u64) << 32 | i.bas as u64))
    }

    pub fn identite(p: &Path) -> io::Result<(u32, u64)> {
        numero(&ouvrir(p)?)
    }

    /// Sans le `\\?\` de Windows.
    fn chemin_de(f: &File) -> io::Result<PathBuf> {
        let mut texte = vec![0u16; 32768];
        // SAFETY: la taille donnée est celle du tampon.
        let n = unsafe { GetFinalPathNameByHandleW(f.as_raw_handle(), texte.as_mut_ptr(), texte.len() as u32, 0) } as usize;
        if n == 0 || n > texte.len() {
            return Err(io::Error::last_os_error());
        }
        let p = OsString::from_wide(&texte[..n]);
        let t = p.to_string_lossy();
        Ok(match (t.strip_prefix(r"\\?\UNC\"), t.strip_prefix(r"\\?\")) {
            (Some(reseau), _) => format!(r"\\{reseau}").into(),
            (None, Some(court)) => court.into(),
            _ => p.clone().into(),
        })
    }

    impl Dossier {
        pub fn ouvrir(p: &Path) -> io::Result<Self> {
            let f = ouvrir(p)?;
            if !f.metadata()?.is_dir() {
                return Err(io::ErrorKind::NotADirectory.into());
            }
            let racine = |c: &Component| matches!(c, Component::Prefix(_) | Component::RootDir);
            Ok(Self { identite: numero(&f)?, volume: chemin_de(&f)?.components().take_while(racine).collect() })
        }

        pub fn est_a(&self, p: &Path) -> bool {
            identite(p).is_ok_and(|i| i == self.identite)
        }

        pub fn chemin(&self) -> io::Result<PathBuf> {
            let volume = ouvrir(&self.volume)?;
            let id = Descripteur { taille: size_of::<Descripteur>() as u32, genre: 0, numero: self.identite.1, suite: 0 };
            // SAFETY: le descripteur est celui d'un numéro de fichier ; la poignée rendue est vérifiée, puis fermée par `File`.
            let f = unsafe {
                let h =
                    OpenFileById(volume.as_raw_handle(), &id, LIRE_ATTRIBUTS, TOUT_PARTAGER, std::ptr::null(), DOSSIERS_AUSSI);
                if h.is_null() || h as isize == -1 {
                    return Err(io::Error::last_os_error());
                }
                File::from_raw_handle(h)
            };
            chemin_de(&f)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    #[test]
    fn a_folder_is_followed_where_it_goes() {
        let racine = std::env::temp_dir().join(format!("objekat-suivi-{}", std::process::id()));
        let (a, b) = (racine.join("un/a"), racine.join("b é"));
        fs::create_dir_all(&a).unwrap();
        let ancre = Ancre::nouvelle(&a).unwrap();
        assert_eq!(ancre.ou(&a), Ou::Ici);

        fs::rename(&a, &b).unwrap(); // l'ancre ne l'empêche pas
        let Ou::Deplace(la) = ancre.ou(&a) else { panic!("{:?}", ancre.ou(&a)) };
        assert!(meme_fichier(&la, &b) && la.file_name() == b.file_name(), "{la:?}");

        fs::create_dir(&a).unwrap(); // un autre dossier du même nom
        assert!(matches!(ancre.ou(&a), Ou::Deplace(_)));

        fs::rename(&b, racine.join("un/c")).unwrap();
        fs::rename(racine.join("un"), racine.join("deux")).unwrap(); // son parent non plus
        let Ou::Deplace(la) = ancre.ou(&b) else { panic!() };
        assert!(meme_fichier(&la, &racine.join("deux/c")));

        fs::create_dir(racine.join(".Trash")).unwrap();
        fs::rename(la, racine.join(".Trash/c")).unwrap();
        assert_eq!(ancre.ou(&b), Ou::Disparu);
        fs::remove_dir_all(&racine).unwrap();
        assert_eq!(ancre.ou(&b), Ou::Disparu);
        assert!(Ancre::nouvelle(&a).is_err());
    }

    #[test]
    fn a_missing_disk_is_not_a_missing_file() {
        let (parti, la) = if cfg!(windows) {
            (r"Q:\sons\a.wav", r"C:\nulle part\a.wav")
        } else if cfg!(target_os = "macos") {
            ("/Volumes/Disque parti/a.wav", "/Users/nulle part/a.wav")
        } else {
            ("/mnt/disque-parti/a.wav", "/home/nulle-part/a.wav")
        };
        assert!(disque_absent(Path::new(parti)));
        assert!(!disque_absent(Path::new(la)));
    }
}
