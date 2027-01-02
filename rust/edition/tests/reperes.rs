//! Marqueurs, régions et commentaires ; les mêmes gestes, comparés à l'app Swift : tools/portage/memes_gestes.py.

use objekat_edition::notes::{self, Voulu};
use objekat_edition::reperes::{self, Marque};
use objekat_edition::selection::{Clic, Selection};
use objekat_modele::{Document, Id};
use serde_json::{Value, json};

fn id(n: u8) -> Id {
    Id::parse(&format!("000000{n:02X}-0000-4000-8000-000000000000")).unwrap()
}

fn t(n: u8) -> String {
    id(n).to_string()
}

fn projet(champs: Value) -> Document {
    let mut d = json!({"version": 61, "tempo": 120, "gridMode": "time", "items": []});
    d.as_object_mut().unwrap().extend(champs.as_object().unwrap().clone());
    Document::lire(d.to_string().as_bytes()).unwrap()
}

fn rangee(n: u8, visible: bool, marqueurs: &[(u8, f64, f64)]) -> Value {
    let marqueurs: Vec<Value> =
        marqueurs.iter().map(|(n, debut, duree)| json!({"id": t(*n), "time": debut, "duration": duree})).collect();
    json!({"id": t(n), "name": "", "colorIndex": 0, "isVisible": visible, "markers": marqueurs})
}

fn note(n: u8, ligne: i64, debut: f64, duree: f64) -> Value {
    json!({"id": t(n), "startTime": debut, "duration": duree, "lane": ligne, "text": ""})
}

fn objet(n: u8, ligne: i64, debut: f64, duree: f64, kind: Value) -> Value {
    json!({"id": t(n), "startTime": debut, "duration": duree, "lane": ligne, "volume": 0, "pan": 0, "kind": kind})
}

fn son(n: u8, ligne: i64, debut: f64, duree: f64) -> Value {
    objet(n, ligne, debut, duree, json!({"type": "clip", "filePath": "/a.wav"}))
}

fn bande(rangee: u8, n: u8) -> Marque {
    Marque::Bande { rangee: id(rangee), id: id(n) }
}

fn com(n: u8) -> Marque {
    Marque::Commentaire(id(n))
}

fn neuf() -> impl FnMut() -> Id {
    let mut n = 199;
    move || {
        n += 1;
        id(n)
    }
}

/// Ligne, début, fin.
fn places(l: &[objekat_modele::courbes::Commentaire]) -> Vec<(i64, f64, f64)> {
    l.iter().map(|c| (c.lane, c.start_time, c.start_time + c.duration)).collect()
}

#[test]
fn a_region_lives_in_the_band_and_lasts_a_second_at_least() {
    let d = projet(json!({"markerLanes": [rangee(1, false, &[]), rangee(2, true, &[])], "items": [son(9, 0, 5.0, 2.0)]}));
    assert_eq!(reperes::rangee_par_defaut(&d), Some(id(2)));
    assert_eq!([0.0, -1.0, 0.2, 3.0].map(reperes::duree), [0.0, 0.0, 1.0, 3.0]); // M-EXP-09

    let d = reperes::poser(&d, bande(2, 10), -3.0, 2.0, "a".into()).unwrap();
    let m = reperes::marqueur(&d, bande(2, 10)).unwrap();
    assert_eq!((m.time, m.duration, m.color_index), (0.0, 2.0, None));
    // Sur un objet, le temps part de son début et peut être derrière lui.
    let sur = Marque::Objet { objet: id(9), id: id(11) };
    let d = reperes::poser(&d, sur, -3.0, 0.0, String::new()).unwrap();
    assert_eq!(reperes::marqueur(&d, sur).unwrap().time, -3.0);
    assert!(reperes::poser(&d, bande(7, 12), 0.0, 0.0, String::new()).is_none());
}

#[test]
fn a_marker_changes_row_and_stays_itself() {
    let d = projet(json!({"markerLanes": [rangee(1, true, &[(10, 1.0, 0.0), (11, 2.0, 0.0)]), rangee(2, true, &[])]}));
    let mut s = Selection::default();
    s.cliquer(&d, bande(1, 10), false, false);
    let d = reperes::changer_de_rangee(&d, id(1), id(10), id(2)).unwrap();
    s.suivre_la_marque(bande(1, 10), bande(2, 10));
    assert_eq!((s.marques(&d), s.ancre(&d)), (vec![bande(2, 10)], Some(bande(2, 10))));
    assert_eq!(reperes::marqueur(&d, bande(2, 10)).unwrap().time, 1.0);
    assert!(reperes::changer_de_rangee(&d, id(1), id(10), id(2)).is_none());
}

#[test]
fn clicks_take_one_mark_several_or_all_those_between() {
    let d = projet(json!({"markerLanes": [
        rangee(1, true, &[(10, 1.0, 0.0), (11, 5.0, 0.0)]),
        rangee(2, false, &[(12, 2.0, 0.0)]),
        rangee(3, true, &[(14, 4.0, 0.0), (13, 0.0, 1.5), (15, 9.0, 0.0)])]}));
    let mut s = Selection::default();
    let clic = s.cliquer(&d, bande(1, 10), false, false);
    assert_eq!(clic, Clic { sans_zone: true, sans_ligne: true, curseur: Some(1.0) });
    // ⇧ : en temps et en lignes visibles, une région qui dépasse comprise.
    s.cliquer(&d, bande(3, 14), false, true);
    assert_eq!(s.marques(&d), [bande(1, 10), bande(3, 13), bande(3, 14)]);
    // ⌘ : dehors, puis dedans, à la fin.
    s.cliquer(&d, bande(1, 10), true, false);
    s.cliquer(&d, bande(1, 10), true, false);
    assert_eq!(s.marques(&d), [bande(3, 13), bande(3, 14), bande(1, 10)]);
    let d = reperes::enlever(&d, &s.marques(&d));
    assert!(s.marques(&d).is_empty() && s.ancre(&d).is_none());
    assert_eq!(d.marker_lanes.iter().map(|r| r.markers.len()).collect::<Vec<_>>(), [1, 1, 1]);
}

#[test]
fn only_comments_are_held_with_objects() {
    let marques = json!([rangee(1, true, &[(10, 1.0, 0.0)])]);
    let objets = json!([son(20, 0, 0.0, 1.0), son(21, 1, 2.0, 1.0), son(22, 0, 8.0, 1.0)]);
    let d = projet(json!({"markerLanes": marques, "items": objets, "comments": [note(30, 2, 3.0, 2.0), note(31, 0, 4.0, 1.0)]}));
    let mut s = Selection::default();
    s.prendre(&[id(20)]);
    s.cliquer(&d, com(31), true, false);
    assert_eq!((s.objets(&d), s.commentaires(&d)), (vec![id(20)], vec![id(31)]));
    // ⇧ : tout ce que couvre le rectangle, de la sélection au commentaire.
    s.prendre(&[id(20)]);
    s.cliquer(&d, com(30), false, true);
    assert_eq!((s.objets(&d), s.commentaires(&d)), (vec![id(20), id(21)], vec![id(30), id(31)]));
    s.cliquer(&d, bande(1, 10), true, false);
    assert!(s.objets(&d).is_empty());
    s.prendre(&[id(20)]);
    assert!(s.marques(&d).is_empty());
    // Une ligne de la bande est seule.
    s.prendre_une_rangee(Some(id(1)));
    assert!(s.objets(&d).is_empty() && s.rangee(&d) == Some(id(1)));
    s.cliquer(&d, com(30), false, false);
    assert_eq!(s.rangee(&d), None);
}

#[test]
fn a_comment_laid_on_another_wins() {
    let d = projet(json!({"comments": [note(30, 1, 0.0, 10.0), note(31, 2, 0.0, 1.0)]}));
    let (d, ecrit) = notes::ecrire(&d, None, (6.0, 4.0), 1, "x".into(), &mut neuf()).unwrap();
    assert_eq!(places(&d.comments), [(1, 0.0, 4.0), (2, 0.0, 1.0), (1, 4.0, 6.0), (1, 6.0, 10.0)]);
    let d = notes::deplacer(&d, ecrit, Voulu { debut: -2.0, ..Voulu::default() }, &mut neuf()).unwrap();
    assert_eq!(places(&d.comments), [(1, 2.0, 4.0), (2, 0.0, 1.0), (1, 0.0, 2.0), (1, 6.0, 10.0)]); // le mur à zéro
    assert!(notes::ecrire(&d, None, (4.0, 4.0), 1, String::new(), &mut neuf()).is_none());
}

#[test]
fn a_comment_enters_and_leaves_a_group_as_itself() {
    let groupe = objet(20, 0, 2.0, 4.0, json!({"type": "group", "children": [son(21, 0, 2.0, 1.0)]}));
    let d = projet(json!({"items": [groupe, son(22, 3, 0.0, 1.0)], "comments": [note(30, 5, 1.0, 1.0)]}));
    let vers = |parent, ligne| Voulu { debut: 3.0, ligne: Some(ligne), parent: Some(parent), ..Voulu::default() };
    let d = notes::deplacer(&d, id(30), vers(Some(id(20)), 1), &mut neuf()).unwrap();
    assert!(d.comments.is_empty());
    assert_eq!(notes::trouver(&d, id(30)).map(|(p, c)| (p, c.lane, c.start_time)), Some((Some(id(20)), 1, 3.0)));
    // Un son n'en porte pas : il revient sur la timeline.
    let d = notes::deplacer(&d, id(30), vers(Some(id(22)), 0), &mut neuf()).unwrap();
    assert_eq!(places(&d.comments), [(0, 3.0, 4.0)]);
}

#[test]
fn several_comments_are_cropped_as_far_as_the_tightest_allows() {
    let d = projet(json!({"comments": [note(30, 0, 1.0, 3.0), note(31, 1, 2.0, 1.0)]}));
    let rogner = |debut, dt| notes::rogner(&d, &[id(30), id(31)], debut, dt, &mut neuf()).unwrap();
    let (r, dt) = rogner(false, -9.0);
    assert!((dt + 0.95).abs() < 1e-12 && (r.comments[1].duration - 0.05).abs() < 1e-12);
    let (r, dt) = rogner(true, -9.0);
    assert_eq!((dt, places(&r.comments)), (-1.0, vec![(0, 0.0, 4.0), (1, 1.0, 3.0)]));
    assert!(notes::rogner(&d, &[id(40)], true, 1.0, &mut neuf()).is_none());
}
