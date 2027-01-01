//! Copier et coller ; les mêmes, comparés à l'app Swift : tools/portage/memes_gestes.py. Les cas viennent de `test_cross_project_import`.

use objekat_edition::copie::Choix;
use objekat_edition::presse::{Colle, Point, Presse, coller};
use objekat_edition::zone::Zone;
use objekat_edition::{Atelier, Refus};
use objekat_modele::montre::{self, Mots};
use objekat_modele::{Document, Id, Objet, doublons};
use serde_json::{Value, json};
use std::collections::HashSet;

fn id(n: u8) -> Id {
    Id::parse(&format!("000000{n:02X}-0000-4000-8000-000000000000")).unwrap()
}

fn t(n: u8) -> String {
    id(n).to_string()
}

fn neuf(depart: u8) -> impl FnMut() -> Id {
    let mut n = 0u16;
    move || {
        n += 1;
        let [a, b] = n.to_be_bytes();
        Id::v4([0xee, depart, a, b, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14])
    }
}

fn projet(champs: Value) -> Document {
    let mut d = json!({"version": 61, "tempo": 120, "gridMode": "time", "items": []});
    d.as_object_mut().unwrap().extend(champs.as_object().unwrap().clone());
    Document::lire(d.to_string().as_bytes()).unwrap()
}

/// Un objet d'une seconde : `plus` s'ajoute à ses champs.
fn objet(n: u8, ligne: i64, debut: f64, kind: Value, plus: Value) -> Value {
    let mut o = json!({"id": t(n), "startTime": debut, "duration": 1, "lane": ligne, "volume": 0, "pan": 0, "kind": kind});
    o.as_object_mut().unwrap().extend(plus.as_object().unwrap().clone());
    o
}

fn son(n: u8, ligne: i64, debut: f64, plus: Value) -> Value {
    objet(n, ligne, debut, json!({"type": "clip", "filePath": "/a.wav"}), plus)
}

fn groupe(n: u8, ligne: i64, debut: f64, ouvert: bool, contenu: Value) -> Value {
    objet(n, ligne, debut, json!({"type": "group", "isExpanded": ouvert, "children": contenu}), json!({"duration": 4}))
}

fn plugin(n: u8, plus: Value) -> Value {
    let mut p = json!({"id": t(n), "name": "P", "manufacturer": "", "identifier": "p", "formatName": "VST3", "isEnabled": true});
    p.as_object_mut().unwrap().extend(plus.as_object().unwrap().clone());
    p
}

fn copier(d: &Document, ids: &[u8]) -> Presse {
    Presse::copier(d, &ids.iter().map(|n| id(*n)).collect::<Vec<_>>(), &[]).unwrap()
}

fn poser(d: &Document, p: &Presse, ou: Point) -> Result<(Document, Colle), Refus> {
    let (mots, mut ids) = (Mots::de("en"), neuf(d.items.len() as u8));
    let mut a = Atelier::new(d, &mut ids, &mots);
    a.choix = Choix::Copier;
    let r = coller(&mut a, p, ou)?;
    Ok((a.finir(), r))
}

fn ici(temps: f64, ligne: i64) -> Point {
    Point { temps, ligne: Some(ligne), d_ailleurs: false }
}

fn ailleurs(temps: f64) -> Point {
    Point { temps, ligne: None, d_ailleurs: true }
}

fn places(d: &Document, ids: &[Id]) -> Vec<(i64, f64)> {
    ids.iter().filter_map(|i| d.trouver(*i)).map(|o| (o.lane, o.start_time)).collect()
}

#[test]
fn a_paste_keeps_the_distances_and_starts_at_the_cursor() {
    let d = projet(json!({"items": [son(1, 0, 2.0, json!({})), son(2, 2, 5.0, json!({}))]}));
    let p = copier(&d, &[1, 2]);
    let (r, c) = poser(&d, &p, ici(10.0, 3)).unwrap();
    assert_eq!((places(&r, &c.objets), c.fin), (vec![(3, 10.0), (5, 13.0)], 14.0));
    // Sans ligne donnée : celles d'origine. L'original peut ne plus être là.
    let (r, c) = poser(&projet(json!({})), &p, Point { temps: 1.0, ..Point::default() }).unwrap();
    assert_eq!(places(&r, &c.objets), [(0, 1.0), (2, 4.0)]);
}

#[test]
fn a_zone_comes_back_as_a_zone_and_leaves_the_project_alone() {
    let d = projet(json!({"items": [son(1, 0, 0.0, json!({"duration": 4})), son(2, 1, 9.0, json!({}))]}));
    let zone = Zone { debut: 1.0, fin: 3.0, lignes: [0, 1].into(), regle: false };
    let avant = d.texte();
    let p = Presse::copier_la_zone(&d, &zone, &mut neuf(9), &Mots::de("en")).unwrap();
    assert_eq!((p.objets(), d.texte()), (1, avant));
    let (r, c) = poser(&d, &p, ici(6.0, 4)).unwrap();
    let z = c.zone.unwrap();
    assert_eq!((places(&r, &c.objets), z.debut, z.fin, z.lignes), (vec![(4, 6.0)], 6.0, 8.0, [4, 5].into()));
    let vide = Zone { debut: 20.0, fin: 21.0, lignes: [0].into(), regle: false };
    assert!(Presse::copier_la_zone(&d, &vide, &mut neuf(9), &Mots::de("en")).is_none());
}

#[test]
fn everything_enters_the_open_group_clicked() {
    let dedans = json!([son(3, 0, 0.0, json!({}))]);
    let d = projet(json!({"items": [groupe(9, 0, 0.0, true, dedans), son(1, 1, 0.0, json!({})), son(2, 3, 0.0, json!({}))]}));
    let p = copier(&d, &[1, 2]);
    // La ligne 1 de l'écran est celle de 3, dans le groupe : même ce qui tombe plus bas y entre.
    let (r, c) = poser(&d, &p, ici(2.0, 1)).unwrap();
    assert!(c.objets.iter().all(|i| r.trouver(id(9)).unwrap().enfants().iter().any(|e| e.id == *i)));
    let (r, c) = poser(&d, &p, ici(2.0, 7)).unwrap();
    assert!(c.objets.iter().all(|i| r.items.iter().any(|e| e.id == *i)));
}

#[test]
fn a_refused_paste_lays_nothing() {
    let synthe = json!({"zoneInstruments": [plugin(20, json!({}))]});
    let mut g = groupe(9, 0, 0.0, true, json!([]));
    g.as_object_mut().unwrap().extend(synthe.as_object().unwrap().clone());
    let bus = objet(8, 6, 0.0, json!({"type": "aux"}), json!({"isInfinite": true}));
    let d = projet(json!({"items": [g, son(1, 3, 0.0, json!({})), bus]}));
    let p = copier(&d, &[1]);
    assert!(matches!(poser(&d, &p, ici(0.0, 1)), Err(Refus::GroupeInstrument(_))));
    let infinie = montre::lignes(&d).iter().find(|l| l.objet.id == id(8)).unwrap().affichee;
    assert_eq!(poser(&d, &p, ici(0.0, infinie)).unwrap_err(), Refus::LigneInfinie);
}

/// Un son qui envoie à l'aux 5, avec le repère de l'envoi entre deux plugins, sa courbe et son réglage touché.
fn envoyeur(n: u8) -> Value {
    son(
        n,
        0,
        0.0,
        json!({
            "stemID": t(7),
            "sends": [{"auxID": t(5), "level": 0.5, "plugins": [plugin(n + 3, json!({}))]}],
            "plugins": [
                plugin(n + 1, json!({"sidechain": {"sourceID": t(5)}})),
                plugin(n + 2, json!({"sendMarker": {"auxID": t(5)}})),
            ],
            "automation": [{"param": {"type": "send", "auxID": t(5)}, "points": [{"t": 0, "v": 0, "c": 0}]}],
        }),
    )
}

#[test]
fn a_send_follows_its_aux_or_goes_with_all_it_had() {
    let aux = objet(5, 2, 0.0, json!({"type": "aux"}), json!({}));
    let d = projet(json!({"items": [envoyeur(10), aux]}));
    for ou in [ici(5.0, 0), ailleurs(5.0)] {
        let (r, c) = poser(&d, &copier(&d, &[10, 5]), ou).unwrap();
        let (o, aux) = (r.trouver(c.objets[0]).unwrap(), c.objets[1]);
        assert_eq!((o.sends[0].aux_id, c.envois_perdus), (aux, 0));
        assert_eq!(o.plugins[1].send_marker.as_ref().unwrap().aux_id, aux);
        assert_eq!(o.plugins[0].sidechain.as_ref().unwrap().source_id, aux);
        assert_eq!(o.automation[0].param.aux_id, Some(aux));
    }
    let (r, c) = poser(&projet(json!({})), &copier(&d, &[10]), ailleurs(5.0)).unwrap();
    let o = r.trouver(c.objets[0]).unwrap();
    assert_eq!((c.envois_perdus, o.sends.len(), o.plugins.len(), o.automation.len()), (1, 0, 1, 0));
    assert!(o.plugins[0].sidechain.is_none() && o.stem_id.is_none());
}

#[test]
fn objects_that_shared_a_bin_share_a_new_one() {
    let membre = |n: u8| {
        let bloc = json!({"linkID": t(40), "plugins": [plugin(n + 2, json!({"linkGroupID": t(41)}))]});
        son(n, n as i64 / 10, 0.0, json!({"plugins": [plugin(n + 1, json!({"fxBlock": bloc}))]}))
    };
    let bac = json!([{"id": t(40), "name": "B", "plugins": [plugin(41, json!({}))], "nameSourceID": t(10)}]);
    let d = projet(json!({"items": [membre(10), membre(20)], "fxLinks": bac}));
    let (r, c) = poser(&d, &copier(&d, &[10, 20]), ailleurs(5.0)).unwrap();
    let bloc = |i: usize| r.trouver(c.objets[i]).unwrap().plugins[0].fx_block.clone().unwrap();
    assert_eq!(r.fx_links.len(), 2);
    let lien = &r.fx_links[1];
    assert!(lien.id != id(40) && bloc(0).link_id == lien.id && bloc(1).link_id == lien.id);
    assert_eq!((bloc(0).plugins[0].link_group_id, lien.name_source_id), (Some(lien.plugins[0].id), Some(c.objets[0])));
    // Dans le même projet, la copie rejoint le bac ; s'il a disparu depuis, il revient.
    for la in [d.clone(), projet(json!({}))] {
        let (r, c) = poser(&la, &copier(&d, &[10]), ici(5.0, 0)).unwrap();
        assert_eq!(r.trouver(c.objets[0]).unwrap().plugins[0].fx_block.as_ref().unwrap().link_id, id(40));
        assert_eq!(r.fx_links.len(), 1);
    }
}

#[test]
fn notes_keep_their_bars_in_another_project() {
    let notes = json!({"type": "midiClip", "lengthBeats": 4, "notes": [{"id": t(30), "pitch": 60, "startBeat": 1, "lengthBeats": 2, "velocity": 100}]});
    let d = projet(json!({"items": [objet(1, 0, 0.0, notes, json!({"duration": 2}))]})); // 4 temps à 120
    let (r, c) = poser(&projet(json!({"tempo": 60})), &copier(&d, &[1]), ailleurs(0.0)).unwrap();
    let o = r.trouver(c.objets[0]).unwrap();
    let objekat_modele::Genre::Midi(m) = &o.kind else { panic!() };
    assert_eq!((o.duration, m.notes[0].start_beat, m.notes[0].length_beats), (4.0, 1.0, 2.0));
}

/// Le projet d'essai entier, collé dans un vide : rien ne garde un identifiant de l'autre projet, et rien ne sert deux fois.
#[test]
fn nothing_keeps_an_id_of_the_other_project() {
    let f = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../tools/fixtures/projets/complet.objekat");
    let d = Document::lire(&std::fs::read(f).unwrap()).unwrap();
    let ids: Vec<Id> = d.items.iter().map(|o| o.id).collect();
    let notes: Vec<Id> = d.comments.iter().filter_map(|c| c.id).collect();
    let p = Presse::copier(&d, &ids, &notes).unwrap();
    let (r, c) = poser(&projet(json!({})), &p, ailleurs(0.0)).unwrap();
    assert_eq!((c.objets.len(), c.notes.len()), (ids.len(), p.notes()));
    let uuids = |t: &str| {
        let mots = t.split(|c: char| !(c.is_ascii_hexdigit() || c == '-'));
        mots.filter_map(Id::parse).collect::<HashSet<Id>>()
    };
    let mut siens: HashSet<Id> = r.stems.iter().map(|s| s.id).collect();
    // Les marqueurs et les effets d'image n'ont de nom que dans leur objet.
    siens.extend(
        [0x82, 0x83, 0x84, 0x85, 0x86, 0x8c]
            .map(|n| Id::parse(&format!("000000{n:02X}-0000-4000-8000-0000000000{n:02X}")).unwrap()),
    );
    let restent: Vec<_> = uuids(&d.texte()).intersection(&uuids(&r.texte())).filter(|i| !siens.contains(i)).copied().collect();
    assert!(restent.is_empty(), "{restent:?}");
    assert!(doublons::chercher(&r, &Mots::de("en")).is_empty());
    let compte = |d: &Document| {
        let mut n = 0;
        d.parcourir(&mut |_: &Objet| n += 1);
        n
    };
    assert_eq!(compte(&r), compte(&d));
}
