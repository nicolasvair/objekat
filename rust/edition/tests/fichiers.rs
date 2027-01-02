//! Retrouver, relire et importer des fichiers : les règles de l'app Swift (`tools/test_path_relink.swift`, `test_folder_import.swift`).

use objekat_edition::Atelier;
use objekat_edition::fichiers::{
    Dossier, Entree, Faute, Mode, SONS, Source, Substitution, Trouve, clip, le_plus_sur, ordre, poser, relire, remplacer,
};
use objekat_modele::montre::Mots;
use objekat_modele::{Document, Genre, Id, Objet};
use std::sync::Arc;

fn neuf() -> impl FnMut() -> Id {
    let mut n = 0u128;
    move || {
        n += 1;
        Id::v4(n.to_le_bytes())
    }
}

fn son(chemin: &str, duree: f64) -> Source {
    Source { chemin: chemin.into(), duree: Some(duree), canaux: 2, taille: Some(10) }
}

fn va(de: &str, vers: &str, chemin: &str) -> Option<String> {
    Substitution::apprise(de, vers)?.appliquer(chemin)
}

#[test]
fn a_repaired_path_teaches_its_root() {
    let s = Substitution::apprise("/Volumes/A/Sons/kick.wav", "/Volumes/B/Sons/kick.wav").unwrap();
    assert_eq!((s.de.as_str(), s.vers.as_str()), ("/Volumes/A", "/Volumes/B"));
    assert_eq!(s.appliquer("/Volumes/A/x/y.wav").unwrap(), "/Volumes/B/x/y.wav");
    assert_eq!(s.appliquer("/Volumes/A").unwrap(), "/Volumes/B");
    assert_eq!(s.appliquer("/Volumes/A2/y.wav"), None);
    assert_eq!(s.appliquer("Volumes/A/y.wav"), None);
    assert_eq!(s.appliquer("/Volumes"), None);
    assert_eq!(va("/a/b/c/k.wav", "/z/k.wav", "/a/b/c/s/t.wav").unwrap(), "/z/s/t.wav");
    assert_eq!(va("C:\\Sons\\k.wav", "/Volumes/D/Sons/k.wav", "C:\\Sons\\t\\u.wav").unwrap(), "/Volumes/D/Sons/t/u.wav");
    for (de, vers) in
        [("/a/k.wav", "/a/k.wav"), ("/a/k.wav", "/b/t.wav"), ("", "/b/k.wav"), ("/a/k.wav", ""), ("k.wav", "/b/k.wav")]
    {
        assert_eq!(Substitution::apprise(de, vers), None, "{de} {vers}");
    }
}

#[test]
fn the_size_settles_homonyms() {
    let t = |c: &str, n| (c.to_owned(), n);
    let trouves = [t("/c", Some(1)), t("/b", None), t("/a", Some(2)), t("/d", Some(1))];
    assert_eq!(le_plus_sur(&trouves, Some(1)), Some("/c"));
    assert_eq!(le_plus_sur(&trouves, Some(3)), Some("/b"));
    assert_eq!(le_plus_sur(&trouves, None), Some("/a"));
    assert_eq!(le_plus_sur(&[], Some(1)), None);
}

#[test]
fn a_window_is_cut_only_when_the_file_is_too_short() {
    let fenetre = |offset: f64, duree: f64, fichier: f64| {
        let mut o = clip(&son("/a.wav", 10.0), neuf()(), 0.0);
        o.duration = duree;
        (o.fade_in, o.fade_out) = (0.5, 1.0);
        let Genre::Clip(c) = &mut o.kind else { unreachable!() };
        c.source_offset = offset;
        assert!(relire(&mut o, &son("/b.wav", fichier)));
        assert!(!relire(&mut o, &son("/b.wav", 1.0)));
        (o.clip().unwrap().source_offset, o.duration, o.fade_out)
    };
    assert_eq!(fenetre(3.0, 4.0, 20.0), (3.0, 4.0, 1.0));
    assert_eq!(fenetre(3.0, 4.0, 5.0), (1.0, 4.0, 1.0));
    assert_eq!(fenetre(3.0, 4.0, 3.5), (0.0, 3.5, 0.5));
    assert_eq!(fenetre(3.0, 4.0, 2.0), (0.0, 2.0, 0.0));
}

#[test]
fn every_object_on_the_path_is_mended() {
    let mut ids = neuf();
    let mut doc = Document::vide(neuf()());
    for c in ["/a.wav", "/b.wav", "/a.wav"] {
        doc.items.push(Arc::new(clip(&son(c, 2.0), ids(), 0.0)));
    }
    let (apres, n) = remplacer(&doc, "/a.wav", &son("/z.wav", 2.0));
    let lus: Vec<_> = apres.items.iter().map(|o| o.clip().unwrap().file_path.as_str()).collect();
    assert_eq!((n, lus), (2, vec!["/z.wav", "/b.wav", "/z.wav"]));
    assert_eq!(remplacer(&doc, "/c.wav", &son("/z.wav", 2.0)).1, 0);
}

// Un dossier

fn lire(arbre: &[&str]) -> Result<(Dossier, usize), Faute> {
    let lister = |d: &str| {
        let sous = |c: &&&str| c.rsplit_once('/').is_some_and(|(p, _)| p == d);
        let un = |c: &&str| Trouve { nom: c.rsplit('/').next().unwrap().into(), chemin: (*c).into(), dossier: !c.contains('.') };
        (d == "r" || arbre.contains(&d)).then(|| arbre.iter().filter(sous).map(un).collect())
    };
    Dossier::lire("r", "r", &lister, &|n| n.ends_with(".wav"))
}

fn noms(d: &Dossier) -> Vec<String> {
    let sons = d.sons.iter().map(|s| s.chemin.clone());
    sons.chain(d.dossiers.iter().flat_map(noms)).collect()
}

#[test]
fn a_folder_is_read_in_the_finder_s_order() {
    let (d, omis) =
        lire(&["r/take 10.wav", "r/b", "r/b/x.wav", "r/Take 2.wav", "r/n.txt", "r/vide", "r/a", "r/a/é.wav", "r/a/f.wav"])
            .unwrap();
    assert_eq!(noms(&d), ["r/Take 2.wav", "r/take 10.wav", "r/a/é.wav", "r/a/f.wav", "r/b/x.wav"]);
    assert_eq!((d.nombre(), d.dossiers.len(), omis), (5, 2, 0));
    assert_eq!(lire(&["r/vide", "r/n.txt"]).unwrap_err(), Faute::SansSon);
    assert!(ordre("a", "a b").is_lt() && ordre("prise 02", "prise 10").is_lt());
}

#[test]
fn a_folder_is_bounded() {
    let mut chemins = vec!["r".to_owned()];
    for _ in 0..9 {
        chemins.push(format!("{}/d", chemins.last().unwrap()));
    }
    let fond: Vec<String> = chemins[1..].iter().map(|d| format!("{d}/s.wav")).collect();
    let tout: Vec<&str> = chemins[1..].iter().chain(&fond).map(String::as_str).collect();
    let (d, omis) = lire(&tout).unwrap();
    assert_eq!((d.nombre(), omis), (8, 1));
    let trop: Vec<String> = (0..SONS + 5).map(|n| format!("r/{n}.wav")).collect();
    let trop: Vec<&str> = trop.iter().map(String::as_str).collect();
    assert_eq!(lire(&trop).unwrap_err(), Faute::TropDeSons(SONS + 1));
}

// Poser

fn dossier() -> Dossier {
    let sous = Dossier { nom: "sub".into(), sons: vec![son("c", 1.0), son("d", 6.0)], dossiers: vec![] };
    Dossier { nom: "kit".into(), sons: vec![son("a", 4.0)], dossiers: vec![sous] }
}

/// Les enfants : ligne, début, durée.
fn places(g: &Objet) -> Vec<(i64, f64, f64)> {
    g.enfants().iter().map(|o| (o.lane, o.start_time, o.duration)).collect()
}

fn a_poser<T>(doc: &mut Document, f: impl FnOnce(&mut Atelier) -> T) -> T {
    let mut ids = neuf();
    let mots = Mots::de("en");
    let mut a = Atelier::new(doc, &mut ids, &mots);
    let r = f(&mut a);
    *doc = a.doc;
    r
}

#[test]
fn a_folder_becomes_a_folded_group() {
    let mut doc = Document::vide(neuf()());
    let r = a_poser(&mut doc, |a| poser(a, &[Entree::Dossier(dossier())], (2, 10.0), Mode::Empile, None)).unwrap();
    let g = doc.trouver(r.0[0]).unwrap();
    assert_eq!((g.label.as_deref(), g.lane, g.start_time, g.duration), (Some("kit"), 2, 10.0, 6.0));
    assert_eq!(places(g), [(0, 10.0, 4.0), (1, 10.0, 6.0)]);
    assert_eq!(places(&g.enfants()[1]), [(0, 10.0, 1.0), (1, 10.0, 6.0)]);

    let mut doc = Document::vide(neuf()());
    let r = a_poser(&mut doc, |a| poser(a, &[Entree::Dossier(dossier())], (2, 100.0), Mode::ALaSuite, None)).unwrap();
    let g = doc.trouver(r.0[0]).unwrap();
    assert_eq!((g.start_time, g.duration), (100.0, 11.0));
    assert_eq!(places(g), [(0, 100.0, 4.0), (0, 104.0, 7.0)]);
    assert_eq!(places(&g.enfants()[1]), [(0, 104.0, 1.0), (0, 105.0, 6.0)]);
}

#[test]
fn files_dropped_between_lanes_push_the_rest_down() {
    let mut doc = Document::vide(neuf()());
    let sons = |n: &str| [Entree::Son(son(&format!("{n}1"), 1.0)), Entree::Son(son(&format!("{n}2"), 2.0))];
    let r = a_poser(&mut doc, |a| poser(a, &sons("a"), (0, 0.0), Mode::Empile, None)).unwrap();
    assert!(r.1.is_none());
    let mut ids = neuf();
    (0..10).for_each(|_| _ = ids());
    let mots = Mots::de("en");
    let mut a = Atelier::new(&doc, &mut ids, &mots);
    let (_, i) = poser(&mut a, &sons("b"), (0, 0.0), Mode::Empile, Some(1)).unwrap();
    assert_eq!(i.map(|i| (i.ligne, i.nombre)), Some((1, 2)));
    let mut lignes: Vec<_> = a.doc.items.iter().map(|o| (o.lane, o.clip().unwrap().file_path.as_str())).collect();
    lignes.sort_unstable();
    assert_eq!(lignes, [(0, "a1"), (1, "b1"), (2, "b2"), (3, "a2")]);
}
