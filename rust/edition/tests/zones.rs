//! Ce que le temps inséré ou retiré fait de ce qui y est posé, et les zones. Repris de `test_insert_time` et `test_comment_carve`.

use objekat_edition::coupe::Cote;
use objekat_edition::zone::{self, Zone};
use objekat_edition::{Atelier, Refus, notes, temps, trous};
use objekat_modele::montre::Mots;
use objekat_modele::{Document, Id, Objet};
use serde_json::{Value, json};
use std::collections::BTreeSet;
use std::sync::Arc;

fn id(n: u8) -> Id {
    Id::parse(&format!("000000{n:02X}-0000-4000-8000-000000000000")).unwrap()
}

fn neuf() -> impl FnMut() -> Id {
    let mut n = 0u8;
    move || {
        n += 1;
        Id::v4([0xee, n, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, n])
    }
}

fn son(n: u8, lane: i64, debut: f64, duree: f64) -> Value {
    json!({"id": id(n).to_string(), "startTime": debut, "duration": duree, "lane": lane, "volume": 0, "pan": 0, "kind": {"type": "clip", "filePath": "/nulle/part.wav"}})
}

fn groupe(n: u8, lane: i64, debut: f64, duree: f64, enfants: Value) -> Value {
    json!({"id": id(n).to_string(), "startTime": debut, "duration": duree, "lane": lane, "volume": 0, "pan": 0, "kind": {"type": "group", "children": enfants, "isExpanded": true}})
}

fn note(n: u8, debut: f64, duree: f64) -> Value {
    json!({"id": id(n).to_string(), "startTime": debut, "duration": duree, "lane": 0, "text": ""})
}

fn projet(items: Value, comments: Value) -> Document {
    let d = json!({"version": 61, "tempo": 120, "gridMode": "TIME", "items": items, "comments": comments});
    Document::lire(d.to_string().as_bytes()).unwrap()
}

fn zone(debut: f64, fin: f64, lignes: &[i64]) -> Zone {
    Zone { debut, fin, lignes: lignes.iter().copied().collect::<BTreeSet<_>>(), regle: false }
}

fn faire<R>(d: &mut Document, geste: impl FnOnce(&mut Atelier) -> R) -> R {
    let (mots, mut ids) = (Mots::de("en"), neuf());
    let mut a = Atelier::new(d, &mut ids, &mots);
    let r = geste(&mut a);
    *d = a.finir();
    r
}

/// Ligne, début, fin.
fn places(l: &[Arc<Objet>]) -> Vec<(i64, f64, f64)> {
    let mut out: Vec<_> = l.iter().map(|o| (o.lane, o.start_time, o.start_time + o.duration)).collect();
    out.sort_by(|a, b| a.partial_cmp(b).unwrap());
    out
}

fn avec_marqueurs(l: &[(f64, f64)]) -> Objet {
    let marqueurs: Vec<_> =
        l.iter().map(|(t, d)| json!({"id": id(9).to_string(), "time": t, "duration": d, "name": ""})).collect();
    let mut o = son(1, 0, 0.0, 20.0);
    o["markers"] = json!(marqueurs);
    (*projet(json!([o]), json!([])).items[0]).clone()
}

fn avec_courbe(l: &[(f64, f64)]) -> Objet {
    let points: Vec<_> = l.iter().map(|(t, v)| json!({"t": t, "v": v, "c": 0})).collect();
    let mut o = son(1, 0, 0.0, 20.0);
    o["automation"] = json!([{"param": {"type": "volume"}, "points": points}]);
    (*projet(json!([o]), json!([])).items[0]).clone()
}

fn marqueurs(o: &Objet) -> Vec<(f64, f64)> {
    o.markers.iter().map(|m| (m.time, m.duration)).collect()
}

fn points(o: &Objet) -> Vec<(f64, f32)> {
    o.automation.iter().flat_map(|c| c.points.iter().map(|p| (p.t, p.v))).collect()
}

#[test]
fn markers_slide_and_regions_are_lengthened() {
    let avant = [(1.0, 0.0), (2.0, 0.0), (5.0, 0.0), (0.0, 1.0), (0.0, 2.0), (1.0, 3.0), (2.0, 1.0), (4.0, 1.0)];
    let mut o = avec_marqueurs(&avant);
    trous::ouvrir_les_marqueurs(&mut o.markers, 2.0, 10.0);
    let apres = [(1.0, 0.0), (12.0, 0.0), (15.0, 0.0), (0.0, 1.0), (0.0, 2.0), (1.0, 13.0), (12.0, 1.0), (14.0, 1.0)];
    assert_eq!(marqueurs(&o), apres);
    trous::fermer_les_marqueurs(&mut o.markers, &(2.0..12.0));
    assert_eq!(marqueurs(&o), avant);
}

#[test]
fn a_span_follows_the_time_around_it() {
    for (p, attendu) in
        [((0., 1.), (0., 1.)), ((0., 2.), (0., 2.)), ((1., 4.), (1., 14.)), ((2., 4.), (12., 14.)), ((3., 4.), (13., 14.))]
    {
        assert_eq!(trous::ouvrir_un_passage(p, 2.0, 10.0), attendu);
    }
    let cas = [
        ((1., 2.), Some((1., 2.))),
        ((6., 8.), Some((3., 5.))),
        ((1., 8.), Some((1., 5.))),
        ((3., 8.), Some((2., 5.))),
        ((1., 4.), Some((1., 2.))),
        ((2., 5.), None),
    ];
    for (p, attendu) in cas {
        assert_eq!(trous::fermer_un_passage(p, &(2.0..5.0)), attendu);
    }
}

#[test]
fn a_curve_holds_its_value_across_the_blank() {
    let ouvrir = |l: &[(f64, f64)]| {
        let mut o = avec_courbe(l);
        trous::ouvrir_les_courbes(&mut o.automation, 2.0, 10.0);
        points(&o)
    };
    assert_eq!(ouvrir(&[(3.0, 1.0), (5.0, 2.0)]), [(13.0, 1.0), (15.0, 2.0)]);
    assert_eq!(ouvrir(&[(0.0, 1.0), (1.0, 2.0)]), [(0.0, 1.0), (1.0, 2.0)]);
    assert_eq!(ouvrir(&[(0.0, 0.0), (4.0, 4.0)]), [(0.0, 0.0), (2.0, 2.0), (12.0, 2.0), (14.0, 4.0)]);
    assert_eq!(ouvrir(&[(0.0, 0.0), (2.0, 1.0), (4.0, 0.0)]), [(0.0, 0.0), (2.0, 1.0), (12.0, 1.0), (14.0, 0.0)]);
}

#[test]
fn a_comment_follows_its_start() {
    let depart = [(1.0, 4.0), (2.0, 1.0), (6.0, 1.0)];
    let pose = || projet(json!([]), json!(depart.iter().enumerate().map(|(i, c)| note(i as u8, c.0, c.1)).collect::<Vec<_>>()));
    let vus = |d: &Document| d.comments.iter().map(|c| (c.start_time, c.duration)).collect::<Vec<_>>();
    let mut d = pose();
    trous::ouvrir_les_commentaires(&mut d.comments, 2.0, 10.0);
    assert_eq!(vus(&d), [(1.0, 4.0), (12.0, 1.0), (16.0, 1.0)]);
    trous::fermer_les_commentaires(&mut d.comments, &(2.0..12.0));
    assert_eq!(vus(&d), depart);
    trous::fermer_les_commentaires(&mut d.comments, &(1.5..3.0));
    assert_eq!(vus(&d), [(1.0, 4.0), (4.5, 1.0)]);
}

#[test]
fn a_range_is_carved_out_of_a_comment() {
    type Passage = (f64, f64);
    let cas: [(Passage, &[Passage]); 9] = [
        ((0.0, 2.0), &[(2.0, 3.0)]),
        ((5.0, 6.0), &[(2.0, 3.0)]),
        ((1.0, 6.0), &[]),
        ((2.0, 5.0), &[]),
        ((4.0, 6.0), &[(2.0, 2.0)]),
        ((1.0, 3.0), &[(3.0, 2.0)]),
        ((3.0, 4.0), &[(2.0, 1.0), (4.0, 1.0)]),
        ((2.02, 6.0), &[]),
        ((2.02, 4.0), &[(4.0, 1.0)]),
    ];
    for ((de, a), attendu) in cas {
        let mut d = projet(json!([]), json!([note(1, 2.0, 3.0)]));
        notes::percer(&mut d.comments, id(1), de, a, &mut neuf());
        assert_eq!(d.comments.iter().map(|c| (c.start_time, c.duration)).collect::<Vec<_>>(), attendu, "{de}..{a}");
    }
}

#[test]
fn a_zone_empties_closes_and_opens_its_own_rows_only() {
    let depart = || projet(json!([son(1, 0, 0.0, 4.0), son(2, 0, 5.0, 1.0), son(3, 1, 0.0, 4.0)]), json!([]));
    let z = zone(1.0, 2.0, &[0]);
    let mut d = depart();
    assert!(faire(&mut d, |a| zone::effacer(a, &z)));
    assert_eq!(places(&d.items), [(0, 0.0, 1.0), (0, 2.0, 4.0), (0, 5.0, 6.0), (1, 0.0, 4.0)]);
    let mut d = depart();
    assert!(faire(&mut d, |a| temps::refermer(a, &z, false)).unwrap());
    assert_eq!(places(&d.items), [(0, 0.0, 1.0), (0, 1.0, 3.0), (0, 4.0, 5.0), (1, 0.0, 4.0)]);
    let mut d = depart();
    let bilan = faire(&mut d, |a| temps::inserer(a, &z, false)).unwrap().unwrap();
    assert_eq!((bilan.coupes, places(&d.items)), (1, vec![(0, 0.0, 1.0), (0, 2.0, 5.0), (0, 6.0, 7.0), (1, 0.0, 4.0)]));
    let mut d = depart();
    faire(&mut d, |a| temps::dupliquer_la_zone(a, &z, false)).unwrap().unwrap();
    assert_eq!(places(&d.items), [(0, 0.0, 2.0), (0, 2.0, 3.0), (0, 3.0, 5.0), (0, 6.0, 7.0), (1, 0.0, 4.0)]);
}

#[test]
fn a_joined_group_stays_whole_and_changes_length() {
    let depart = || projet(json!([groupe(1, 0, 0.0, 4.0, json!([son(2, 0, 0.0, 1.0), son(3, 0, 3.0, 1.0)]))]), json!([]));
    for (reunir, attendu) in [(true, vec![(0, 0.0, 5.0)]), (false, vec![(0, 0.0, 2.0), (0, 3.0, 5.0)])] {
        let mut d = depart();
        faire(&mut d, |a| temps::inserer(a, &zone(2.0, 3.0, &[0]), reunir)).unwrap();
        assert_eq!(places(&d.items), attendu);
        if reunir {
            assert_eq!(places(d.items[0].enfants()), [(0, 0.0, 1.0), (0, 4.0, 5.0)]);
            faire(&mut d, |a| temps::refermer(a, &zone(2.0, 3.0, &[0]), true)).unwrap();
            assert_eq!(d.texte(), depart().texte());
        }
    }
}

#[test]
fn a_looping_group_refuses_time_inside_it() {
    let mut g = groupe(1, 0, 0.0, 4.0, json!([son(2, 0, 0.0, 1.0)]));
    for (cle, v) in [("loopEnabled", json!(true)), ("loopRangeStart", json!(0)), ("loopRangeEnd", json!(2))] {
        g[cle] = v;
    }
    let mut d = projet(json!([g]), json!([]));
    let avant = d.texte();
    let refus = faire(&mut d, |a| temps::inserer(a, &zone(0.5, 1.0, &[1]), false).map(|_| ()));
    assert_eq!((refus, d.texte()), (Err(Refus::TempsDansUneBoucle), avant));
}

#[test]
fn a_cut_or_a_removal_closes_up_behind_it() {
    let mut d = projet(json!([son(1, 0, 0.0, 4.0), son(2, 0, 5.0, 1.0)]), json!([]));
    let trou = faire(&mut d, |a| temps::couper_et_refermer(a, id(1), 1.0, Cote::Gauche)).unwrap();
    assert_eq!((trou, places(&d.items)), (Some(1.0..4.0), vec![(0, 0.0, 1.0), (0, 2.0, 3.0)]));
    faire(&mut d, |a| temps::enlever_et_refermer(a, &[id(1)], &[])).unwrap();
    assert_eq!(places(&d.items), [(0, 1.0, 2.0)]);
}

#[test]
fn a_dragged_zone_moves_what_it_covers_unless_an_infinite_bus_is_there() {
    let mut d = projet(json!([son(1, 0, 0.0, 4.0), groupe(2, 1, 0.0, 4.0, json!([]))]), json!([]));
    d.items.iter_mut().filter(|o| o.id == id(2)).for_each(|o| Arc::make_mut(o).is_infinite = true);
    // Refusé, l'atelier est jeté : les coupes aux bornes n'ont pas eu lieu.
    let refus = faire(&mut d.clone(), |a| zone::glisser(a, &zone(1.0, 2.0, &[0]), 0.0, 1, false).map(|_| ()));
    assert_eq!(refus, Err(Refus::LigneInfinie));
    faire(&mut d, |a| zone::glisser(a, &zone(1.0, 2.0, &[0]), 5.0, 0, false)).unwrap().unwrap();
    assert_eq!(places(&d.items)[..3], [(0, 0.0, 1.0), (0, 2.0, 4.0), (0, 6.0, 7.0)]);
}

/// Une zone qui coupe le début d'une prise en boucle masque ses notes ; elle ne relit pas la séquence, comme le ferait un bord tiré.
#[test]
fn cutting_the_start_of_a_loop_take_keeps_what_it_holds() {
    let note =
        |n: u8, debut: f64| json!({"id": id(n).to_string(), "pitch": 60, "startBeat": debut, "lengthBeats": 0.2, "velocity": 9});
    let mut o = son(1, 0, 0.0, 4.0);
    o["kind"] = json!({"type": "midiClip", "lengthBeats": 8, "notes": [note(20, 0.0), note(21, 7.75)]});
    o["midiSequence"] = json!({"id": id(5).to_string(), "offsetBeats": 2});
    let suite = json!({"version": 61, "tempo": 120, "gridMode": "TIME", "items": [o],
        "midiSequences": [{"id": id(5).to_string(), "notes": [note(30, 2.0), note(31, 9.75)]}]});
    let mut d = Document::lire(suite.to_string().as_bytes()).unwrap();
    faire(&mut d, |a| zone::effacer(a, &zone(0.0, 3.8, &[0])));
    let o = d.trouver(id(1)).unwrap();
    let objekat_modele::Genre::Midi(m) = &o.kind else { panic!() };
    let notes: Vec<_> = m.notes.iter().map(|n| (n.id.unwrap(), (n.start_beat * 1e6).round() / 1e6)).collect();
    let longueur = (m.length_beats * 1e6).round() / 1e6;
    assert_eq!((longueur, notes, o.midi_sequence.as_ref().unwrap().offset_beats), (0.4, vec![(id(21), 0.15)], 9.6));
}
