//! Réunir et éclater ; les mêmes, comparés à l'app Swift : tools/portage/memes_gestes.py.

use objekat_edition::eclate::{self, Rangement};
use objekat_edition::{Atelier, Refus, coupe, croises, midi, reunir};
use objekat_modele::courbes::Commentaire;
use objekat_modele::json::Liste;
use objekat_modele::midi::{Expression, Note};
use objekat_modele::montre::Mots;
use objekat_modele::{Document, Id, Objet};
use serde_json::{Value, json};

fn neuf() -> impl FnMut() -> Id {
    let mut n = 0u8;
    move || {
        n += 1;
        Id::v4([0xee, n, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, n])
    }
}

fn id(n: u8) -> Id {
    Id::parse(&format!("000000{n:02X}-0000-4000-8000-000000000000")).unwrap()
}

/// Un son de la matière `offset..offset + duree` d'un fichier de 60 s.
fn son(n: u8, debut: f64, duree: f64, offset: f64) -> Value {
    json!({"id": id(n).to_string(), "startTime": debut, "duration": duree, "lane": 0, "volume": 0, "pan": 0, "fadeIn": 0, "fadeOut": 0,
        "fileDuration": 60, "kind": {"type": "clip", "filePath": "/a.wav", "isReversed": false, "sourceOffset": offset, "speedRatio": 1}})
}

fn projet(items: Value) -> Document {
    let d = json!({"version": 61, "tempo": 120, "gridMode": "BPM", "items": items});
    Document::lire(d.to_string().as_bytes()).unwrap()
}

fn faire<R>(doc: &Document, geste: impl FnOnce(&mut Atelier) -> R) -> (Document, R) {
    let (mots, mut ids) = (Mots::de("en"), neuf());
    let mut a = Atelier::new(doc, &mut ids, &mots);
    let r = geste(&mut a);
    (a.finir(), r)
}

fn notes(l: &[(i64, f64, f64)]) -> Liste<Note> {
    let l: Vec<Value> = l.iter().map(|(p, s, d)| json!({"pitch": p, "startBeat": s, "lengthBeats": d})).collect();
    l.iter().map(|v| objekat_modele::json::lire::<Note>(&v.to_string()).unwrap()).collect::<Vec<_>>().into()
}

fn places(l: &Liste<Note>) -> Vec<(i64, f64, f64)> {
    let mut r: Vec<_> = l.iter().map(|n| (n.pitch, n.start_beat, n.length_beats)).collect();
    r.sort_by(|a, b| a.partial_cmp(b).unwrap());
    r
}

fn decalees(l: &[(i64, f64, f64)], de: f64) -> Vec<(i64, f64, f64)> {
    l.iter().map(|(p, s, d)| (*p, s - de, *d)).collect()
}

#[test]
fn notes_cut_then_joined_are_the_original() {
    let huit: Vec<_> = (0..8).map(|i| (60 + i, i as f64, 0.5)).collect();
    for c in [4.0, 3.25, 0.5, 7.9] {
        let r = midi::enchainer_les_notes(&notes(&huit), c, &notes(&decalees(&huit, c)), c);
        assert_eq!(places(&r), huit, "coupe à {c}");
    }
    let tenue = [(60, 1.0, 5.0)];
    assert_eq!(places(&midi::enchainer_les_notes(&notes(&tenue), 3.0, &notes(&decalees(&tenue, 3.0)), 3.0)), tenue);
}

#[test]
fn notes_of_two_strangers_are_joined_as_they_are_heard() {
    let (a, b) = ([(60, 0.0, 9.0), (61, 5.0, 0.5)], [(70, -1.0, 0.5), (71, 0.0, 0.5), (72, 9.0, 0.5)]);
    let blanc = midi::enchainer_les_notes(&notes(&a), 4.0, &notes(&b), 6.0);
    assert_eq!(places(&blanc), [(60, 0.0, 4.0), (71, 6.0, 0.5), (72, 15.0, 0.5)]);
    let (a, b) = ([(60, 0.0, 0.5), (61, 3.0, 0.5)], [(70, 0.0, 0.5), (71, 1.0, 0.5)]);
    let dessus = midi::enchainer_les_notes(&notes(&a), 4.0, &notes(&b), 2.0);
    assert_eq!(places(&dessus), [(60, 0.0, 0.5), (61, 3.0, 0.5), (70, 2.0, 0.5), (71, 3.0, 0.5)]);
    let bord = midi::enchainer_les_notes(&notes(&[(60, -2.0, 0.5), (61, 0.0, 0.5)]), 4.0, &notes(&[(70, 0.0, 0.5)]), 4.0);
    assert!(bord.iter().any(|n| n.start_beat == -2.0));
}

#[test]
fn expressions_joined_say_what_was_there() {
    let bend = |p: &[f64]| -> Liste<Expression> {
        let v = json!({"kind": "bend", "points": p}).to_string();
        vec![objekat_modele::json::lire::<Expression>(&v).unwrap()].into()
    };
    let entier = [0.0, 8192.0, 2.0, 9000.0, 5.0, 8192.0];
    let (gauche, droite) = (bend(&[0.0, 8192.0, 2.0, 9000.0]), bend(&[0.0, 9000.0, 2.0, 8192.0]));
    let joints = |a: &Liste<Expression>, l: f64, b: &Liste<Expression>, e: f64| {
        midi::enchainer_les_expressions(a, l, b, e)[0].points.clone()
    };
    assert_eq!(joints(&gauche, 3.0, &droite, 3.0), entier);
    assert_eq!(joints(&gauche, 3.0, &Liste::VIDE, 3.0), [0.0, 8192.0, 2.0, 9000.0, 3.0, 8192.0]);
    assert_eq!(joints(&bend(&entier), 3.0, &bend(&[-3.0, 8192.0, -1.0, 9000.0, 2.0, 8192.0]), 3.0), entier);
    let silence = joints(&bend(&entier), 3.0, &droite, 4.0);
    assert_eq!(silence, [0.0, 8192.0, 2.0, 9000.0, 3.0, 8192.0, 4.0, 9000.0, 6.0, 8192.0]);
}

#[test]
fn comments_of_the_two_halves_are_one_again() {
    let note = |n: u8, texte: &str, debut: f64, ligne: i64| {
        let v = json!({"id": id(n).to_string(), "startTime": debut, "duration": 1, "lane": ligne, "text": texte});
        objekat_modele::json::lire::<Commentaire>(&v.to_string()).unwrap()
    };
    let joints = |g: Vec<Commentaire>, d: Vec<Commentaire>, t: f64| -> Vec<(Option<Id>, String)> {
        reunir::commentaires(&g.into(), &d.into(), t).iter().map(|c| (c.id, c.text.clone())).collect()
    };
    let dit = |n: u8, t: &str| (Some(id(n)), t.to_owned());
    assert_eq!(joints(vec![note(1, "A", 5.0, 0)], vec![note(2, "A", 5.0, 0)], 3.0), [dit(1, "A")]);
    // Le texte de la moitié qui le montrait, sous l'identifiant d'origine.
    assert_eq!(joints(vec![note(1, "A", 5.0, 0)], vec![note(2, "droite", 5.0, 0)], 3.0), [dit(1, "droite")]);
    assert_eq!(joints(vec![note(1, "gauche", 5.0, 0)], vec![note(2, "A", 5.0, 0)], 8.0), [dit(1, "gauche")]);
    assert_eq!(joints(vec![note(1, "L", 1.0, 0)], vec![note(2, "R", 6.0, 0)], 4.0), [dit(1, "L"), dit(2, "R")]);
    assert_eq!(joints(vec![note(1, "A", 5.0, 0)], vec![note(2, "A", 5.0, 2)], 3.0).len(), 2);
    assert_eq!(joints(vec![note(1, "x", 5.0, 0), note(2, "x", 5.0, 0)], vec![note(3, "x", 5.0, 0)], 3.0).len(), 2);
}

/// Sur le projet d'essai, chaque objet coupé puis réuni redevient lui-même.
#[test]
fn every_object_cut_then_joined_is_itself_again() {
    let f = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../tools/fixtures/projets/complet.objekat");
    let depart = Document::lire(&std::fs::read(f).unwrap()).unwrap();
    let mut essayes = 0;
    for o in depart.items.iter().filter(|o| !o.est_groupe() && !o.est_bus_infini() && !o.loop_enabled) {
        let t = o.start_time + o.duration * 0.4;
        let (apres, r) = faire(&depart, |a| {
            let morceaux = coupe::couper(a, &[o.id], t, None, true).morceaux;
            (morceaux.len() == 2).then(|| {
                let suites = reunir::suites(&a.doc, &morceaux, None)?;
                reunir::reunir(a, &suites)
            })
        });
        let Some(Ok(r)) = r else { continue };
        essayes += 1;
        let neuf = apres.trouver(o.id).unwrap();
        assert_eq!(r.restent, [o.id]);
        assert!((neuf.start_time - o.start_time).abs() < 1e-9 && (neuf.duration - o.duration).abs() < 1e-9);
        assert_eq!((neuf.fade_in, neuf.fade_out, neuf.volume, neuf.pan), (o.fade_in, o.fade_out, o.volume, o.pan));
        assert_eq!(
            (neuf.plugins.len(), neuf.markers.len(), neuf.automation.len()),
            (o.plugins.len(), o.markers.len(), o.automation.len())
        );
        assert_eq!(apres.items.len(), depart.items.len());
    }
    assert!(essayes >= 3, "{essayes} seulement");
}

#[test]
fn only_one_read_through_matter_is_joined() {
    let plan = |b: Value| reunir::suites(&projet(json!([son(1, 0.0, 2.0, 5.0), b])), &[id(1), id(2)], None);
    assert_eq!(plan(son(2, 2.0, 1.0, 7.0)).unwrap(), [vec![id(1), id(2)]]);
    assert!(matches!(plan(son(2, 2.0, 1.0, 8.0)), Err(Refus::ReunirSons)));
    assert!(plan(son(2, 3.0, 1.0, 7.0)).is_err());
    assert!(matches!(reunir::suites(&projet(json!([son(1, 0.0, 2.0, 5.0)])), &[id(1)], None), Err(Refus::ReunirDeux)));
}

#[test]
fn a_clip_explodes_into_a_group() {
    let depart = projet(json!([son(1, 10.0, 3.0, 5.0)]));
    let r = Rangement { lignes: vec![0, 1, 0], nom: Some("tout".into()), fondu: 0.1, ..Default::default() };
    let (d, e) = faire(&depart, |a| eclate::eclater(a, id(1), &[11.0, 12.0], &r, Some(44100.0)).unwrap());
    let g = d.trouver(e.groupe).unwrap();
    assert_eq!((g.start_time, g.duration, g.label.as_deref(), g.enfants().len()), (10.0, 3.0, Some("tout"), 3));
    assert_eq!(e.morceaux.iter().map(|m| m.ligne).collect::<Vec<_>>(), [0, 1, 0]);
    // Chaque morceau lit toujours sa place dans le fichier, et déborde de la moitié du fondu.
    for o in g.enfants() {
        assert!((o.clip().unwrap().source_offset - (o.start_time - 5.0)).abs() < 1e-9);
    }
    assert!((e.morceaux[1].debut - 10.95).abs() < 1e-9 && (e.morceaux[1].duree - 1.1).abs() < 1e-9);
    assert_eq!((e.morceaux[0].entree, e.morceaux[0].sortie, e.morceaux[1].entree), (0.0, 0.1, 0.1));
    let par_ligne =
        Rangement { lignes: vec![0, 1, 0], par_ligne: true, noms: Some(vec!["a".into(), "b".into()]), ..Default::default() };
    let (d, e) = faire(&depart, |a| eclate::eclater(a, id(1), &[11.0, 12.0], &par_ligne, None).unwrap());
    let noms: Vec<_> =
        e.lignes.iter().map(|g| d.trouver(*g).unwrap()).map(|g| (g.lane, g.label.clone().unwrap(), g.enfants().len())).collect();
    assert_eq!(noms, [(0, "a".into(), 2), (1, "b".into(), 1)]);
}

#[test]
fn what_cannot_explode_says_why() {
    let d = projet(json!([son(1, 10.0, 3.0, 5.0)]));
    let plan = |coupes: &[f64], lignes: &[i64]| {
        eclate::verifier(&d, id(1), coupes, &Rangement { lignes: lignes.into(), ..Default::default() })
    };
    assert!(plan(&[11.0], &[0, 1]).is_ok());
    assert!(matches!(plan(&[11.0], &[0]), Err(Refus::EclaterLignes)));
    for coupes in [&[10.0][..], &[13.0], &[10.003]] {
        assert!(matches!(plan(coupes, &[0, 1]), Err(Refus::EclaterCoupes)), "{coupes:?}");
    }
    assert!(matches!(plan(&[12.0, 11.0], &[0, 1, 0]), Err(Refus::EclaterCoupes)));
    assert!(matches!(plan(&[12.997], &[0, 1]), Err(Refus::EclaterCourt)));
}

/// Ouvert au plus large, un crossfade survit au geste suivant : un arrondi le faisait tomber en recouvrement.
#[test]
fn the_widest_crossfade_stays_one() {
    for n in 0..200 {
        let (t, duree) = (0.1 + f64::from(n) * 0.137, 0.3 + f64::from(n) * 0.0071);
        let mut d = projet(json!([son(1, t, duree, 5.0), son(2, t + duree, 3.0, 9.0)]));
        d = faire(&d, |a| croises::ouvrir(a, id(1), id(2), croises::Demande { largeur: 60.0, ..Default::default() }).unwrap()).0;
        let croise = |d: &Document| croises::se_croisent(voir(d, 1), voir(d, 2));
        assert!(croise(&d));
        croises::refaire(&mut d, id(1), id(2));
        assert!(croise(&d), "à {t}");
    }
}

fn voir(d: &Document, n: u8) -> &Objet {
    d.trouver(id(n)).unwrap()
}
