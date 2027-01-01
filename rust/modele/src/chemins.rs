//! Les chemins écrits dans le projet (M-PRJ-04) : relatifs et avec `/` dans le dossier du projet, tels quels ailleurs.
//!
//! Un chemin d'un autre système (`D:\sons\a.wav` sur Mac, `/Users/…` sous Windows) est gardé à la lettre : son fichier est absent,
//! rien de plus (L1-5). `existe` répond pour le disque, que ce module ne lit pas.

use crate::Document;
use crate::image::EffetImage;
use crate::objet::{Genre, Objet};
use std::path::{Component, MAIN_SEPARATOR, Path, PathBuf};
use std::sync::Arc;

/// Les sous-dossiers de `samples/` où vont les sons. `objects` est l'ancien nom de `consolidate`, encore lu.
const SONS: [&str; 5] = ["consolidate", "objects", "sources", "rec", "video"];

/// Absolu sous l'un des systèmes, celui-ci ou un autre.
pub fn est_absolu(chemin: &str) -> bool {
    let b = chemin.as_bytes();
    matches!(b, [b'/' | b'\\', ..]) || matches!(b, [lettre, b':', b'/' | b'\\', ..] if lettre.is_ascii_alphabetic())
}

/// Sans `.` ni `..`, sans rien demander au disque.
pub fn nettoyer(chemin: &Path) -> PathBuf {
    let mut out = PathBuf::new();
    for c in chemin.components() {
        match c {
            Component::CurDir => {}
            Component::ParentDir if matches!(out.components().next_back(), Some(Component::Normal(_))) => drop(out.pop()),
            Component::ParentDir if out.has_root() => {}
            c => out.push(c),
        }
    }
    out
}

/// Ce qui s'écrit dans un projet rangé dans `dossier`.
pub fn portable(chemin: &str, dossier: &Path) -> String {
    let (complet, base) = (nettoyer(Path::new(chemin)), nettoyer(dossier));
    match complet.strip_prefix(&base) {
        Ok(dedans) if base.parent().is_some() && !dedans.as_os_str().is_empty() => {
            dedans.to_string_lossy().replace(MAIN_SEPARATOR, "/")
        }
        _ => chemin.to_owned(),
    }
}

/// Ce que désigne un chemin lu dans un projet rangé dans `dossier`.
pub fn resolu(chemin: &str, dossier: &Path, existe: &dyn Fn(&Path) -> bool) -> String {
    if chemin.is_empty() {
        return String::new();
    }
    let dans = |relatif: &str| nettoyer(&dossier.join(relatif.replace('/', std::path::MAIN_SEPARATOR_STR)));
    let ici = |relatif: &str| {
        let direct = dans(relatif);
        if existe(&direct) {
            return Some(direct);
        }
        relatif.strip_prefix("samples/objects/").map(|nom| dans(&format!("samples/consolidate/{nom}"))).filter(|p| existe(p))
    };
    let trouve = if est_absolu(chemin) {
        fin_dans_samples(chemin).and_then(|fin| ici(&fin))
    } else {
        Some(ici(chemin).unwrap_or_else(|| dans(chemin)))
    };
    trouve.map_or_else(|| chemin.to_owned(), |p| p.to_string_lossy().into_owned())
}

/// `/ailleurs/Projet/samples/rec/a.wav` → `samples/rec/a.wav` : un projet copié retrouve ses propres sons.
fn fin_dans_samples(chemin: &str) -> Option<String> {
    let morceaux: Vec<&str> = chemin.split(['/', '\\']).filter(|m| !m.is_empty() && *m != ".").collect();
    let i = (0..morceaux.len().checked_sub(2)?).rev().find(|i| morceaux[*i] == "samples" && SONS.contains(&morceaux[i + 1]))?;
    (!morceaux[i..].contains(&"..")).then(|| morceaux[i..].join("/"))
}

/// Chaque chemin d'un objet et de son contenu : le fichier d'un clip, la table de couleur d'un effet.
pub fn changer(objet: &mut Arc<Objet>, f: &dyn Fn(&str) -> String) {
    let concerne = |o: &Objet| o.clip().is_some() || !o.video_effects.is_empty();
    Objet::changer(objet, &concerne, &mut |o| {
        if let Genre::Clip(c) = &mut o.kind {
            c.file_path = f(&c.file_path);
        }
        EffetImage::changer_tables(&mut o.video_effects, f);
    });
}

fn changer_tout(doc: &mut Document, f: &dyn Fn(&str) -> String, dossier_export: &dyn Fn(&str) -> String) {
    doc.items.iter_mut().for_each(|o| changer(o, f));
    if let Some(d) = doc.export_prefs.as_mut().and_then(|p| p.folder.as_mut()) {
        *d = dossier_export(d);
    }
}

/// Avant d'écrire : les chemins portables.
pub fn rendre_portable(doc: &mut Document, dossier: &Path) {
    let export = |d: &str| if nettoyer(Path::new(d)) == nettoyer(dossier) { ".".into() } else { portable(d, dossier) };
    changer_tout(doc, &|c| portable(c, dossier), &export);
}

/// Après avoir lu : les vrais chemins.
pub fn resoudre(doc: &mut Document, dossier: &Path, existe: &dyn Fn(&Path) -> bool) {
    let f = |c: &str| resolu(c, dossier, existe);
    changer_tout(doc, &f, &f);
}

/// Le dossier du projet a changé de place : `anciens` sont ses anciennes écritures.
pub fn demenager(doc: &mut Document, anciens: &[PathBuf], nouveau: &Path) {
    let f = |c: &str| demenage(Path::new(c), anciens, nouveau).map_or_else(|| c.to_owned(), |p| p.to_string_lossy().into_owned());
    changer_tout(doc, &f, &f);
}

pub fn demenage(chemin: &Path, anciens: &[PathBuf], nouveau: &Path) -> Option<PathBuf> {
    anciens.iter().find_map(|a| {
        let dedans = chemin.strip_prefix(a).ok()?;
        Some(if dedans.as_os_str().is_empty() { nouveau.into() } else { nouveau.join(dedans) })
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    const RACINE: &str = if cfg!(windows) { r"C:\p\Mon projet" } else { "/p/Mon projet" };

    fn la(relatif: &str) -> String {
        Path::new(RACINE).join(relatif.replace('/', std::path::MAIN_SEPARATOR_STR)).to_string_lossy().into_owned()
    }

    fn lire(chemin: &str, presents: &[&str]) -> String {
        let presents: Vec<String> = presents.iter().map(|p| la(p)).collect();
        resolu(chemin, Path::new(RACINE), &|p| presents.iter().any(|q| Path::new(q) == p))
    }

    #[test]
    fn inside_is_relative_with_slashes_outside_is_kept() {
        let d = Path::new(RACINE);
        assert_eq!(portable(&la("samples/rec/a.wav"), d), "samples/rec/a.wav");
        assert_eq!(portable(&la("samples/../a.wav"), d), "a.wav");
        for dehors in ["/p/Mon projet 2/a.wav", "/ailleurs/a.wav", r"D:\sons\a.wav", ""] {
            assert_eq!(portable(dehors, d), dehors);
        }
        assert_eq!(portable("/a.wav", Path::new("/")), "/a.wav");
    }

    #[test]
    fn a_path_of_another_system_is_kept_to_the_letter() {
        let autre = if cfg!(windows) { "/Users/x/a.wav" } else { r"D:\sons\a.wav" };
        assert_eq!(lire(autre, &[]), autre);
        assert!(
            est_absolu(r"D:\a")
                && est_absolu("/a")
                && est_absolu(r"\\serveur\a")
                && !est_absolu("samples/a")
                && !est_absolu("D:")
        );
    }

    #[test]
    fn a_copied_project_finds_its_own_sounds() {
        let r = ["samples/rec/a.wav"];
        assert_eq!(lire("/vieux/samples/rec/a.wav", &r), la("samples/rec/a.wav"));
        assert_eq!(lire(r"E:\vieux\samples\rec\a.wav", &r), la("samples/rec/a.wav"));
        assert_eq!(lire("/vieux/samples/rec/b.wav", &r), "/vieux/samples/rec/b.wav");
        assert_eq!(lire("/vieux/samples/autre/a.wav", &["samples/autre/a.wav"]), "/vieux/samples/autre/a.wav");
    }

    // test_consolidate_folders.swift
    #[test]
    fn the_old_folder_of_consolidated_sounds_is_still_read() {
        let (ancien, nouveau) = ("samples/objects/sub/x.wav", "samples/consolidate/sub/x.wav");
        assert_eq!(lire(ancien, &[ancien, nouveau]), la(ancien));
        assert_eq!(lire(ancien, &[nouveau]), la(nouveau));
        assert_eq!(lire(ancien, &[]), la(ancien));
        assert_eq!(lire("/v/samples/objects/x.wav", &["samples/consolidate/x.wav"]), la("samples/consolidate/x.wav"));
        assert_eq!(lire("samples/objectsArchive/x.wav", &["samples/consolidate/x.wav"]), la("samples/objectsArchive/x.wav"));
    }

    #[test]
    fn a_moved_folder_moves_what_it_holds() {
        let n = demenage(Path::new("/a/b/c.wav"), &["/x".into(), "/a/b".into()], Path::new("/n"));
        assert_eq!(n, Some(Path::new("/n").join("c.wav")));
        assert_eq!(demenage(Path::new("/a/bc"), &["/a/b".into()], Path::new("/n")), None);
    }
}
