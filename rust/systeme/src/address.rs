//! L'adresse de l'API : un fichier par Objekat ouvert, `objekat.<ext>` pour le premier, `objekat-<pid>.<ext>` pour les suivants.
//!
//! macOS et Linux : un socket UNIX (`.sock`). Windows : un fichier `.port` de deux lignes, le port sur 127.0.0.1 et un jeton. Tout
//! compte de la machine peut joindre un port : la première ligne envoyée doit être le jeton, l'app répond `{"ok":true}`.
//! Une adresse donnée qui finit par `.port` prend cette forme partout : c'est ce qui permet de l'essayer hors de Windows.

use crate::os;
use std::fs::{self, File};
use std::io::{self, Read, Write};
use std::net::{Ipv4Addr, TcpListener, TcpStream};
#[cfg(unix)]
use std::os::unix::{
    fs::{FileTypeExt, MetadataExt, OpenOptionsExt, PermissionsExt},
    net::{UnixListener, UnixStream},
};
use std::path::{Path, PathBuf};
use std::time::Duration;

const EXTENSION: &str = if cfg!(windows) { "port" } else { "sock" };
/// `sockaddr_un.sun_path`, sans le zéro final.
#[cfg(unix)]
const MAX_SOCKET_PATH: usize = if cfg!(target_os = "macos") { 103 } else { 107 };
const GREETING: &str = "{\"ok\":true}\n";
const REFUSAL: &str = "{\"error\":{\"code\":\"invalid_state\",\"message\":\"the first line must be the token of the address file\"},\"id\":null,\"ok\":false}\n";

/// L'adresse ouverte par cette app.
pub struct Endpoint {
    path: PathBuf,
    listener: Listener,
}

enum Listener {
    /// Le socket, et de quoi reconnaître SON fichier : une autre app a pu poser le sien au même endroit.
    #[cfg(unix)]
    Socket(UnixListener, (u64, u64)),
    Port(TcpListener, String),
}

pub enum Stream {
    #[cfg(unix)]
    Socket(UnixStream),
    Port(TcpStream),
}

enum Refusal {
    InUse,
    Other(String),
}

impl From<io::Error> for Refusal {
    fn from(e: io::Error) -> Self {
        Refusal::Other(e.to_string())
    }
}

impl Endpoint {
    /// `wanted` : l'adresse demandée, refusée si quelqu'un y répond. Sinon l'adresse habituelle dans `folder`, ou celle au numéro
    /// du processus si l'habituelle est prise.
    pub fn open(folder: &Path, wanted: Option<&Path>) -> Result<Self, String> {
        sweep(folder);
        if let Some(path) = wanted {
            if let Some(parent) = path.parent() {
                let _ = fs::create_dir_all(parent);
            }
            return Self::bind(path).map_err(|r| explain(r, path));
        }
        fs::create_dir_all(folder).map_err(|e| format!("could not create {}: {e}", folder.display()))?;
        // Deux Objekat lancés ensemble ne choisissent pas la même. Un disque sans verrou ne doit pas empêcher d'ouvrir.
        let lock = File::create(folder.join("objekat.lock"));
        let _ = lock.as_ref().map(File::lock);
        let usual = folder.join(format!("objekat.{EXTENSION}"));
        match Self::bind(&usual) {
            Err(Refusal::InUse) => {
                let own = folder.join(format!("objekat-{}.{EXTENSION}", std::process::id()));
                Self::bind(&own).map_err(|r| explain(r, &own))
            }
            other => other.map_err(|r| explain(r, &usual)),
        }
    }

    fn bind(path: &Path) -> Result<Self, Refusal> {
        #[cfg(unix)]
        if !is_port_file(path) {
            return Self::bind_socket(path);
        }
        Self::bind_port(path)
    }

    #[cfg(unix)]
    fn bind_socket(path: &Path) -> Result<Self, Refusal> {
        let length = path.as_os_str().len();
        if length > MAX_SOCKET_PATH {
            return Err(Refusal::Other(format!("socket path too long ({length} bytes, maximum {MAX_SOCKET_PATH})")));
        }
        let listener = match UnixListener::bind(path) {
            Err(e) if e.kind() == io::ErrorKind::AddrInUse => {
                // Le système accepte à la place d'une app occupée ou figée : elle compte encore. Le fichier d'une app morte refuse.
                if UnixStream::connect(path).is_ok() {
                    return Err(Refusal::InUse);
                }
                if !fs::symlink_metadata(path)?.file_type().is_socket() {
                    return Err(Refusal::Other("a file that is not a socket is already there".into()));
                }
                fs::remove_file(path)?;
                UnixListener::bind(path)?
            }
            other => other?,
        };
        fs::set_permissions(path, fs::Permissions::from_mode(0o600))?; // les programmes du compte, eux seuls (M-APP-05)
        let m = fs::symlink_metadata(path)?;
        Ok(Self { path: path.into(), listener: Listener::Socket(listener, (m.dev(), m.ino())) })
    }

    fn bind_port(path: &Path) -> Result<Self, Refusal> {
        match fs::read_to_string(path) {
            Ok(text) => match parse(&text) {
                None => return Err(Refusal::Other("a file that is not an address is already there".into())),
                // Le port d'une app morte a pu passer à un autre programme : seul le jeton fait foi.
                Some((port, token)) if knock(port, token).is_ok() => return Err(Refusal::InUse),
                Some(_) => {}
            },
            Err(e) if e.kind() == io::ErrorKind::NotFound => {}
            Err(e) => return Err(e.into()),
        }
        let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0))?;
        let token: String = os::random()?.iter().map(|b| format!("{b:02x}")).collect();
        // Renommé une fois écrit : un client ne lit jamais une moitié d'adresse.
        let draft = path.with_extension(format!("{}.tmp", std::process::id()));
        let _ = fs::remove_file(&draft);
        let mut options = File::options();
        options.write(true).create_new(true);
        #[cfg(unix)]
        options.mode(0o600);
        options.open(&draft)?.write_all(format!("{}\n{token}\n", listener.local_addr()?.port()).as_bytes())?;
        fs::rename(&draft, path)?;
        Ok(Self { path: path.into(), listener: Listener::Port(listener, token) })
    }

    pub fn path(&self) -> &Path {
        &self.path
    }

    pub fn accept(&self) -> io::Result<Stream> {
        Ok(match &self.listener {
            #[cfg(unix)]
            Listener::Socket(l, _) => Stream::Socket(l.accept()?.0),
            Listener::Port(l, _) => Stream::Port(l.accept()?.0),
        })
    }

    /// À appeler sur le fil du client, avant sa première requête : vérifie le jeton quand l'adresse est un port.
    pub fn greet(&self, stream: &mut Stream) -> io::Result<()> {
        #[allow(irrefutable_let_patterns)] // sous Windows, il n'y a que le port
        let (Listener::Port(_, token), Stream::Port(s)) = (&self.listener, stream) else { return Ok(()) };
        s.set_nodelay(true)?;
        s.set_read_timeout(Some(Duration::from_secs(10)))?;
        let given = read_short_line(s)?;
        // Comparé en entier, sans s'arrêter à la première différence.
        let same = given.len() == token.len() && given.iter().zip(token.as_bytes()).fold(0, |d, (a, b)| d | (a ^ b)) == 0;
        s.write_all(if same { GREETING } else { REFUSAL }.as_bytes())?;
        s.set_read_timeout(None)?;
        if same { Ok(()) } else { Err(io::ErrorKind::PermissionDenied.into()) }
    }

    /// Retire le fichier de l'adresse, si c'est encore le sien : le laisser ferait croire qu'une app écoute.
    pub fn remove_file(&self) {
        let own = match &self.listener {
            #[cfg(unix)]
            Listener::Socket(_, id) => fs::symlink_metadata(&self.path).is_ok_and(|m| (m.dev(), m.ino()) == *id),
            Listener::Port(_, token) => fs::read_to_string(&self.path).is_ok_and(|t| parse(&t).is_some_and(|p| p.1 == token)),
        };
        if own {
            let _ = fs::remove_file(&self.path);
        }
    }
}

fn explain(refusal: Refusal, path: &Path) -> String {
    match refusal {
        Refusal::InUse => format!("another process already listens on {}", path.display()),
        Refusal::Other(why) => format!("could not open {}: {why}", path.display()),
    }
}

#[cfg(unix)]
fn is_port_file(path: &Path) -> bool {
    path.extension().is_some_and(|e| e == "port")
}

fn parse(text: &str) -> Option<(u16, &str)> {
    let (port, token) = text.trim_end().split_once('\n')?;
    Some((port.trim_end().parse().ok()?, token))
}

/// Se présente comme un client. Une app occupée répond : ce n'est pas le fil du modèle qui le fait.
fn knock(port: u16, token: &str) -> io::Result<()> {
    let limit = Duration::from_secs(1);
    let mut s = TcpStream::connect_timeout(&(Ipv4Addr::LOCALHOST, port).into(), limit)?;
    s.set_read_timeout(Some(limit))?;
    s.write_all(format!("{token}\n").as_bytes())?;
    if read_short_line(&mut s)? == GREETING.trim_end().as_bytes() { Ok(()) } else { Err(io::ErrorKind::PermissionDenied.into()) }
}

/// Octet par octet : rien de la requête suivante n'est avalé.
fn read_short_line(s: &mut impl Read) -> io::Result<Vec<u8>> {
    let (mut line, mut byte) = (vec![], [0]);
    while line.len() < 256 {
        s.read_exact(&mut byte)?;
        if byte[0] == b'\n' {
            line.pop_if(|b| *b == b'\r');
            return Ok(line);
        }
        line.push(byte[0]);
    }
    Err(io::ErrorKind::InvalidData.into())
}

/// Les fichiers laissés par des apps mortes, sinon ils s'entassent, un par processus.
fn sweep(folder: &Path) {
    for entry in folder.read_dir().into_iter().flatten().flatten() {
        let name = entry.file_name();
        let pid =
            name.to_str().and_then(|n| n.strip_prefix("objekat-")?.strip_suffix(EXTENSION)?.strip_suffix('.')?.parse().ok());
        if pid.is_some_and(os::is_dead) {
            let _ = fs::remove_file(entry.path());
        }
    }
}

impl Read for Stream {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        match self {
            #[cfg(unix)]
            Stream::Socket(s) => s.read(buf),
            Stream::Port(s) => s.read(buf),
        }
    }
}

impl Write for Stream {
    fn write(&mut self, buf: &[u8]) -> io::Result<usize> {
        match self {
            #[cfg(unix)]
            Stream::Socket(s) => s.write(buf),
            Stream::Port(s) => s.write(buf),
        }
    }
    fn flush(&mut self) -> io::Result<()> {
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Arc;
    use std::thread;

    /// Un dossier court (un socket a 103 octets au plus), vidé à la fin.
    struct Dir(PathBuf);
    impl Dir {
        fn new() -> Self {
            let base = if cfg!(unix) { "/tmp".into() } else { std::env::temp_dir() };
            let d = base.join(format!("obj-{:02x?}", &os::random().unwrap()[..4]).replace(['[', ']', ',', ' '], ""));
            fs::create_dir_all(&d).unwrap();
            Self(d)
        }
    }
    impl Drop for Dir {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    /// Accueille `n` clients, comme l'app.
    fn serve(e: &Arc<Endpoint>, n: usize) -> thread::JoinHandle<Vec<bool>> {
        let e = e.clone();
        thread::spawn(move || (0..n).map(|_| e.greet(&mut e.accept().unwrap()).is_ok()).collect())
    }

    #[test]
    fn first_takes_the_usual_address_second_its_own() {
        let d = Dir::new();
        let a = Arc::new(Endpoint::open(&d.0, None).ok().unwrap());
        assert_eq!(a.path(), d.0.join(format!("objekat.{EXTENSION}")));
        let served = serve(&a, 1);
        let b = Endpoint::open(&d.0, None).ok().unwrap();
        assert_eq!(b.path(), d.0.join(format!("objekat-{}.{EXTENSION}", std::process::id())));
        assert!(served.join().unwrap()[0]);
        b.remove_file();
        assert!(a.path().exists() && !b.path().exists());
    }

    #[test]
    fn an_address_in_use_is_refused_a_dead_one_taken_over() {
        let d = Dir::new();
        for name in ["x.port", "x.sock"] {
            let path = d.0.join(name);
            let a = Arc::new(Endpoint::open(&d.0, Some(&path)).ok().unwrap());
            let served = serve(&a, 1);
            let error = Endpoint::open(&d.0, Some(&path)).err().unwrap();
            assert!(error.starts_with("another process already listens on "), "{error}");
            served.join().unwrap();
            drop(a); // le fichier reste, comme après un plantage
            assert!(path.exists());
            let b = Endpoint::open(&d.0, Some(&path)).ok().unwrap();
            b.remove_file();
            assert!(!path.exists());
        }
    }

    #[test]
    fn a_file_that_is_not_ours_is_left_alone() {
        let d = Dir::new();
        for name in ["x.port", "x.sock"] {
            let path = d.0.join(name);
            fs::write(&path, "precious").unwrap();
            assert!(Endpoint::open(&d.0, Some(&path)).is_err());
            assert_eq!(fs::read_to_string(&path).unwrap(), "precious");
        }
    }

    #[test]
    fn closing_leaves_the_file_another_app_put_there() {
        let d = Dir::new();
        for name in ["x.port", "x.sock"] {
            let path = d.0.join(name);
            let a = Endpoint::open(&d.0, Some(&path)).ok().unwrap();
            fs::rename(&path, d.0.join("moved")).unwrap();
            let _b = Endpoint::open(&d.0, Some(&path)).ok().unwrap();
            a.remove_file();
            assert!(path.exists());
            let _ = fs::remove_file(d.0.join("moved"));
        }
    }

    #[test]
    fn a_port_wants_its_token() {
        let d = Dir::new();
        let path = d.0.join("x.port");
        let a = Arc::new(Endpoint::open(&d.0, Some(&path)).ok().unwrap());
        let text = fs::read_to_string(&path).unwrap();
        let (port, token) = parse(&text).unwrap();
        assert_eq!(token.len(), 32);
        let served = serve(&a, 3);
        assert!(knock(port, token).is_ok());
        assert!(knock(port, "{\"cmd\":\"app.info\"}").is_err());
        assert!(knock(port, &"0".repeat(32)).is_err());
        assert_eq!(served.join().unwrap(), [true, false, false]);
    }

    #[test]
    fn dead_files_are_swept_live_ones_kept() {
        let d = Dir::new();
        let (dead, live) = (
            d.0.join(format!("objekat-2147483646.{EXTENSION}")),
            d.0.join(format!("objekat-{}.{EXTENSION}", std::process::id())),
        );
        let other = d.0.join(format!("objekat-notes.{EXTENSION}"));
        for p in [&dead, &live, &other] {
            fs::write(p, "").unwrap();
        }
        sweep(&d.0);
        assert!(!dead.exists() && live.exists() && other.exists());
    }

    #[cfg(unix)]
    #[test]
    fn only_the_account_can_reach_it() {
        let d = Dir::new();
        for name in ["x.port", "x.sock"] {
            let a = Endpoint::open(&d.0, Some(&d.0.join(name))).ok().unwrap();
            assert_eq!(fs::metadata(a.path()).unwrap().permissions().mode() & 0o777, 0o600);
        }
        let error = Endpoint::open(&d.0, Some(&d.0.join("x".repeat(110)))).err().unwrap();
        assert!(error.contains("socket path too long"), "{error}");
    }
}
