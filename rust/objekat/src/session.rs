use crate::language::untitled;
use objekat_api::{Host, Jobs};
use serde_json::{Value, json};
use std::fs::{self, File};
use std::io::{self, Write};
use std::path::{Path, PathBuf};

/// Le format écrit ; celui de `SessionSchema.swift`.
const FORMAT: u32 = 60;

/// Ce que les commandes pilotent. Dans ce lot, un seul onglet et un projet toujours vide ; le document arrive avec `objekat-modele`.
pub struct Session {
    pub language: &'static str,
    pub records_recent: bool,
    pub address: String,
    pub dialog_policy: &'static str,
    pub jobs: Jobs,
    pub tab: String,
    pub project: Project,
}

pub struct Project {
    pub name: String,
    pub path: Option<PathBuf>,
    /// L'identifiant du stem Main.
    main: String,
}

impl Host for Session {
    fn in_flight(&self) -> Vec<String> {
        let jobs = self.jobs.running();
        if jobs.is_empty() { vec![] } else { vec![format!("jobs running: {}", jobs.join(", "))] }
    }
}

impl Session {
    pub fn new(language: &'static str, records_recent: bool, address: &Path) -> Self {
        Self {
            language,
            records_recent,
            address: address.display().to_string(),
            dialog_policy: "ask",
            jobs: Jobs::default(),
            tab: uuid(),
            project: Project::empty(language),
        }
    }
}

impl Project {
    pub fn empty(language: &str) -> Self {
        Self { name: untitled(language).into(), path: None, main: uuid() }
    }

    /// Enregistre sous un nouveau nom : le dossier, `samples/`, `waveforms/`, puis le fichier, jamais à moitié écrit (M-PRJ-10).
    pub fn save_as(&mut self, path: &Path) -> io::Result<()> {
        let folder = path.parent().ok_or(io::ErrorKind::IsADirectory)?;
        for sub in ["waveforms", "samples"] {
            fs::create_dir_all(folder.join(sub))?;
        }
        write_atomically(path, serde_json::to_string_pretty(&self.document())?.as_bytes())?;
        self.name = display_name(path);
        self.path = Some(path.into());
        Ok(())
    }

    fn document(&self) -> Value {
        json!({
            "version": FORMAT, "items": [], "tempo": 120, "timeSigNumerator": 4, "timeSigDenominator": 4,
            "gridMode": "Time", "snapEnabled": true,
            "stems": [{"id": self.main, "name": "Main", "colorIndex": 0, "format": "stereo", "plugins": [], "routeToMain": true, "muted": false}],
        })
    }
}

fn write_atomically(path: &Path, bytes: &[u8]) -> io::Result<()> {
    let mut name = std::ffi::OsString::from(".");
    name.push(path.file_name().ok_or(io::ErrorKind::IsADirectory)?);
    name.push(format!(".{}.tmp", std::process::id()));
    let draft = path.with_file_name(name);
    let written = File::create(&draft).and_then(|mut f| {
        f.write_all(bytes)?;
        f.sync_all()
    });
    written.and_then(|()| fs::rename(&draft, path)).inspect_err(|_| drop(fs::remove_file(&draft)))
}

/// Le nom montré : sans `.objekat` ni l'ancien `.json`, un seul des deux, et rien d'autre (« Mix 1.2 » est un nom).
fn display_name(path: &Path) -> String {
    let name = path.file_name().unwrap_or_default().to_string_lossy();
    let base = [".objekat", ".json"].into_iter().find_map(|end| {
        let at = name.len().checked_sub(end.len()).filter(|at| *at > 0)?;
        name.get(at..).filter(|tail| tail.eq_ignore_ascii_case(end)).map(|_| name[..at].to_owned())
    });
    base.unwrap_or_else(|| name.into_owned())
}

/// Version 4, en majuscules comme `UUID().uuidString`.
fn uuid() -> String {
    let mut b = objekat_systeme::random().expect("the system's random generator");
    b[6] = b[6] & 0x0f | 0x40;
    b[8] = b[8] & 0x3f | 0x80;
    let hex: String = b.iter().map(|b| format!("{b:02X}")).collect();
    [&hex[..8], &hex[8..12], &hex[12..16], &hex[16..20], &hex[20..]].join("-")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn names_lose_one_extension_at_most() {
        let name = |p: &str| display_name(Path::new(p));
        assert_eq!(name("/a/Mix 1.2"), "Mix 1.2");
        assert_eq!(name("/a/Mix.OBJEKAT"), "Mix");
        assert_eq!(name("/a/p.objekat.json"), "p.objekat");
        assert_eq!(name("/a/.json"), ".json");
        assert_eq!(name("/a/été"), "été");
    }

    #[test]
    fn ids_are_version_4() {
        let id = uuid();
        assert_eq!((id.len(), &id[14..15], id.matches('-').count()), (36, "4", 4));
        assert_ne!(id, uuid());
    }

    #[test]
    fn saving_makes_the_folder_and_leaves_no_draft() {
        let root = std::env::temp_dir().join(format!("objekat-{}", uuid()));
        let path = root.join("new/One.objekat");
        let mut p = Project::empty("fr");
        assert_eq!(p.name, "Sans titre");
        p.save_as(&path).unwrap();
        p.save_as(&path).unwrap(); // par-dessus lui-même
        let doc: Value = serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
        assert_eq!((&doc["version"], &doc["stems"][0]["name"], p.name.as_str()), (&json!(60), &json!("Main"), "One"));
        let mut names: Vec<_> = fs::read_dir(root.join("new")).unwrap().map(|e| e.unwrap().file_name()).collect();
        names.sort();
        assert_eq!(names, ["One.objekat", "samples", "waveforms"]);

        // Un échec ne change ni le nom, ni le disque.
        assert!(p.save_as(&root.join("new/samples")).is_err());
        assert_eq!((p.name.as_str(), fs::read_dir(root.join("new")).unwrap().count()), ("One", 3));
        fs::remove_dir_all(root).unwrap();
    }
}
