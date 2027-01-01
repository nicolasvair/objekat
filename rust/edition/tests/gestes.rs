//! Les gestes sur de petits projets écrits ici ; les mêmes, comparés à l'app Swift : tools/portage/memes_gestes.py.

use objekat_edition::historique::{Historique, PAS, meme};
use objekat_edition::objets::{self, Place};
use objekat_edition::{Refus, Selection, arbre, reglages, tempo};
use objekat_modele::document::Grille;
use objekat_modele::montre::Mots;
use objekat_modele::tempo::{Carte, Point};
use objekat_modele::{Document, Id, Objet};
use serde_json::{Value, json};
use std::sync::Arc;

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

fn objet(n: u8, lane: i64, debut: f64, duree: f64, kind: Value) -> Value {
    json!({"id": id(n).to_string(), "startTime": debut, "duration": duree, "lane": lane, "volume": 0, "pan": 0, "kind": kind})
}

fn son(n: u8, lane: i64, debut: f64, duree: f64) -> Value {
    objet(n, lane, debut, duree, json!({"type": "clip", "filePath": "/nulle/part.wav"}))
}

fn notes(n: u8, lane: i64, debut: f64, duree: f64, noires: f64) -> Value {
    let note = json!({"id": id(200).to_string(), "pitch": 60, "startBeat": 1, "lengthBeats": 1, "velocity": 100});
    objet(n, lane, debut, duree, json!({"type": "midiClip", "notes": [note], "lengthBeats": noires}))
}

/// À 120, grille en mesures.
fn projet(items: Value) -> Document {
    Document::lire(json!({"version": 61, "tempo": 120, "gridMode": "BPM", "items": items}).to_string().as_bytes()).unwrap()
}

fn a(bpm: f64) -> Carte {
    Carte::simple(bpm, 4, 4)
}

fn voir(d: &Document, n: u8) -> (f64, f64) {
    let o = d.trouver(id(n)).unwrap();
    (o.start_time, o.duration)
}

fn premiere_note(o: &Objet) -> (f64, f64) {
    let objekat_modele::Genre::Midi(m) = &o.kind else { panic!() };
    (m.notes[0].start_beat, m.notes[0].length_beats)
}

#[test]
fn in_bars_everything_keeps_its_musical_place() {
    let d = projet(json!([son(1, 0, 2.0, 3.0), notes(2, 1, 2.0, 2.0, 4.0), son(3, 0, 5.0, 1.0)]));
    let r = tempo::changer_la_carte(&d, a(240.0), &mut neuf());
    // M-TMP-06, et M-TMP-21 : le premier son est rogné au début du suivant.
    assert_eq!([voir(&r, 1), voir(&r, 2), voir(&r, 3)], [(1.0, 1.5), (1.0, 1.0), (2.5, 1.0)]);
    assert_eq!(premiere_note(r.trouver(id(2)).unwrap()), (1.0, 1.0));
    let r = tempo::changer_la_carte(&d, a(60.0), &mut neuf());
    assert_eq!([voir(&r, 1), voir(&r, 2)], [(4.0, 3.0), (4.0, 4.0)]);
}

#[test]
fn in_seconds_nothing_moves_and_the_notes_are_counted_again() {
    let mut d = projet(json!([son(1, 0, 2.0, 3.0), notes(2, 1, 2.0, 2.0, 4.0)]));
    d.regler_grille(Grille::Temps);
    let r = tempo::changer_la_carte(&d, a(60.0), &mut neuf());
    assert_eq!([voir(&r, 1), voir(&r, 2)], [(2.0, 3.0), (2.0, 2.0)]);
    assert_eq!(premiere_note(r.trouver(id(2)).unwrap()), (0.5, 0.5));
    assert!(Arc::ptr_eq(&d.items[0], &r.items[0])); // ce qui n'a pas changé reste partagé
    let r = tempo::changer_la_carte(&d, Carte::simple(120.0, 6, 8), &mut neuf()); // M-TMP-05
    assert!(d.items.iter().zip(r.items.iter()).all(|(a, b)| Arc::ptr_eq(a, b)));
}

#[test]
fn a_group_with_its_own_tempo() {
    let enfants = json!([son(2, 0, 4.0, 1.0), notes(3, 1, 4.0, 2.0, 4.0)]);
    let d = projet(json!([objet(1, 0, 4.0, 2.0, json!({"type": "group", "children": enfants})), son(4, 1, 0.0, 1.0)]));
    let propre = tempo::donner_son_tempo(&d, id(1)).unwrap();
    assert_eq!([voir(&propre, 1), voir(&propre, 3)], [(4.0, 2.0), (4.0, 2.0)]);
    assert_eq!(tempo::cadre_dans(&propre, id(1)).origin, 4.0);
    assert!(meme(&propre, &tempo::donner_son_tempo(&propre, id(1)).unwrap()));

    // Le tempo du projet le déplace d'un bloc (M-TMP-09) ; le sien ne touche que son contenu.
    let r = tempo::changer_la_carte(&propre, a(240.0), &mut neuf());
    assert_eq!([voir(&r, 1), voir(&r, 2), voir(&r, 3)], [(2.0, 2.0), (2.0, 1.0), (2.0, 2.0)]);
    let r = tempo::changer_la_carte_du_groupe(&propre, id(1), a(60.0), &mut neuf()).unwrap();
    assert_eq!([voir(&r, 1), voir(&r, 2), voir(&r, 3)], [(4.0, 4.0), (4.0, 1.0), (4.0, 4.0)]);
    assert!(Arc::ptr_eq(&propre.items[1], &r.items[1]));

    // Le lui retirer le remet sur la carte du dessus (M-TMP-14).
    let r = tempo::retirer_son_tempo(&r, id(1), &mut neuf()).unwrap();
    assert!(r.trouver(id(1)).unwrap().own_tempo.is_none());
    assert_eq!([voir(&r, 1), voir(&r, 3)], [(4.0, 2.0), (4.0, 2.0)]);

    assert_eq!(tempo::donner_son_tempo(&d, id(2)).unwrap_err(), Refus::GroupeInconnu(id(2)));
    assert_eq!(tempo::changer_la_carte_du_groupe(&d, id(1), a(60.0), &mut neuf()).unwrap_err(), Refus::PasDeTempoPropre);
}

fn bouger(d: &Document, de: f64) -> Document {
    let mut d = d.clone();
    arbre::modifier(&mut d, id(1), |o| o.start_time += de).unwrap();
    d
}

#[test]
fn one_gesture_is_one_step() {
    let (mut h, mut d) = (Historique::default(), projet(json!([son(1, 0, 0.0, 1.0)])));
    let rien = d.clone();
    assert!(!h.faire(&mut d, rien) && !h.peut_annuler()); // un geste qui ne change rien
    assert!(!h.annuler(&mut d) && !h.refaire(&mut d));

    let plus = bouger(&d, 1.0);
    assert!(h.faire(&mut d, plus));
    for x in [1.0, 2.0, 5.0] {
        h.suivre("bouger", &mut d, |d| Ok::<_, ()>(bouger(d, x))).unwrap(); // toujours depuis le départ
    }
    assert_eq!((voir(&d, 1).0, h.profondeur()), (6.0, 2));
    assert!(h.annuler(&mut d));
    assert_eq!(voir(&d, 1).0, 1.0);

    // Un glisser revenu à son départ ne laisse aucun pas, et rend ce qui pouvait être refait.
    h.suivre("bouger", &mut d, |d| Ok::<_, ()>(bouger(d, 1.0))).unwrap();
    assert!(!h.peut_refaire());
    h.suivre("bouger", &mut d, |d| Ok::<_, ()>(d.clone())).unwrap();
    assert_eq!((h.profondeur(), h.peut_refaire()), (1, true));
    assert!(h.refaire(&mut d));
    assert_eq!(voir(&d, 1).0, 6.0);

    for _ in 0..PAS + 10 {
        let plus = bouger(&d, 1.0);
        h.faire(&mut d, plus);
    }
    assert_eq!(h.profondeur(), PAS);
}

#[test]
fn settings_are_not_undone_and_a_batch_is_one_step() {
    let (mut h, mut d) = (Historique::default(), projet(json!([son(1, 0, 0.0, 1.0)])));
    let lent = tempo::changer_la_carte(&d, a(60.0), &mut neuf());
    h.faire(&mut d, lent);
    d.regler_grille(Grille::Temps);
    d.regler_aimant(false);
    h.annuler(&mut d);
    assert_eq!((d.carte(), d.grid_mode, d.snap_enabled), (a(120.0), Grille::Temps, false));

    h.ouvrir(&d);
    for x in [1.0, 2.0] {
        let plus = bouger(&d, x);
        h.faire(&mut d, plus);
    }
    h.fermer(&d);
    assert_eq!(h.profondeur(), 1);
    h.annuler(&mut d);
    assert_eq!((voir(&d, 1).0, h.peut_annuler()), (0.0, false));

    // Un lot dont le résultat est le départ n'a rien fait.
    h.ouvrir(&d);
    for x in [1.0, -1.0] {
        let plus = bouger(&d, x);
        h.faire(&mut d, plus);
    }
    h.fermer(&d);
    assert_eq!((h.peut_annuler(), h.peut_refaire()), (false, true));
}

/// Des gestes au hasard, graine fixe : tout annuler rend le départ au signe près, tout refaire rend l'arrivée.
#[test]
fn undoing_everything_gives_the_start_back() {
    let f = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../tools/fixtures/projets/complet.objekat");
    let mut d = Document::lire(&std::fs::read(f).unwrap()).unwrap();
    let groupe = d.items.iter().find(|o| o.own_tempo.is_some()).unwrap().id;
    let (mut graine, mut ids) = (7u64, neuf());
    let mut hasard = |n: u64| {
        graine = graine.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
        (graine >> 33) % n
    };
    for grille in [Grille::Bpm, Grille::Temps] {
        d.regler_grille(grille);
        let (mut h, depart) = (Historique::default(), d.texte());
        for _ in 0..40 {
            let mut points = vec![Point::new(0.0, 60.0 + hasard(120) as f64)];
            points.extend((0..hasard(3)).map(|i| Point::new(3.5 * (i + 1) as f64, 60.0 + hasard(120) as f64)));
            let carte = Carte::new(points, vec![]);
            let neuf = match hasard(4) {
                0 => tempo::retirer_son_tempo(&d, groupe, &mut ids),
                1 => tempo::donner_son_tempo(&d, groupe),
                2 => tempo::changer_la_carte_du_groupe(&d, groupe, carte, &mut ids),
                _ => Ok(tempo::changer_la_carte(&d, carte, &mut ids)),
            };
            if let Ok(neuf) = neuf {
                h.faire(&mut d, neuf);
            }
        }
        let (arrivee, pas) = (d.texte(), h.profondeur());
        assert!(pas > 10);
        while h.annuler(&mut d) {}
        assert_eq!(d.texte(), depart);
        while h.refaire(&mut d) {}
        assert_eq!((d.texte(), h.profondeur()), (arrivee, pas));
    }
}

// Objets : poser, enlever, régler

fn avec(mut o: Value, plus: Value) -> Value {
    for (cle, v) in plus.as_object().unwrap() {
        o[cle] = v.clone();
    }
    o
}

/// Deux sons qui se croisent entre 3 et 4, l'un après l'autre.
fn croises(lane: i64) -> [Value; 2] {
    let courbe = json!({"shape": "convex", "amount": 0.5});
    [
        avec(son(1, lane, 0.0, 4.0), json!({"fadeOut": 1, "fadeIn": 0.5, "fadeOutCurve": courbe})),
        avec(son(2, lane, 3.0, 4.0), json!({"fadeIn": 1, "fadeOut": 0.5, "fadeInCurve": courbe})),
    ]
}

#[test]
fn what_was_crossfaded_with_a_removed_object_loses_that_fade_alone() {
    let dans = objet(9, 0, 0.0, 8.0, json!({"type": "group", "children": croises(0)}));
    for d in [projet(json!(croises(0))), projet(json!([dans]))] {
        let r = objets::enlever(&d, &[id(1)]);
        let o = r.trouver(id(2)).unwrap();
        assert!(r.trouver(id(1)).is_none());
        assert_eq!((o.fade_in, o.fade_out, o.fade_in_curve.est_droite()), (0.0, 0.5, true));
        let r = objets::enlever(&d, &[id(2)]);
        let o = r.trouver(id(1)).unwrap();
        assert_eq!((o.fade_in, o.fade_out, o.fade_out_curve.est_droite()), (0.5, 0.0, true));
    }
    // Côte à côte sans se croiser : rien ne change.
    let d = projet(json!([avec(son(1, 0, 0.0, 3.0), json!({"fadeOut": 1})), avec(son(2, 0, 3.0, 3.0), json!({"fadeIn": 1}))]));
    assert_eq!(objets::enlever(&d, &[id(1)]).trouver(id(2)), d.trouver(id(2)));
}

#[test]
fn a_gesture_copies_only_the_way_to_what_it_changes() {
    let g = |n: u8, e: u8| objet(n, n as i64, 0.0, 8.0, json!({"type": "group", "children": [son(e, 0, 0.0, 1.0)]}));
    let d = projet(json!([son(1, 0, 0.0, 1.0), g(2, 3), g(4, 5)]));
    for r in
        [reglages::gain(&d, &[id(3)], -6.0, false), objets::enlever(&d, &[id(3)]), reglages::muet(&d, &[id(3), id(200)], None)]
    {
        assert!(Arc::ptr_eq(&d.items[0], &r.items[0]) && Arc::ptr_eq(&d.items[2], &r.items[2]));
        assert!(!Arc::ptr_eq(&d.items[1], &r.items[1]));
    }
}

#[test]
fn touching_a_setting_without_changing_it_is_no_step() {
    let g = objet(9, 1, 0.0, 8.0, json!({"type": "group", "children": [son(3, 0, 0.0, 1.0)]}));
    let (mut d, mut h) = (projet(json!([son(1, 0, 0.0, 1.0), g])), Historique::default());
    for n in [1, 3] {
        let r = reglages::panoramique(&d, &[id(n)], 0.0);
        assert!(!h.faire(&mut d, r) && !h.peut_annuler());
        assert_eq!(d.trouver(id(n)).unwrap().automation_touch.len(), 1); // mais il est retenu
        let r = reglages::gain(&d, &[id(n)], 0.0, false);
        assert!(!h.faire(&mut d, r));
        assert_eq!(d.trouver(id(n)).unwrap().automation_touch[0].mot, "volume");
    }
    let r = reglages::panoramique(&d, &[id(3)], 0.5);
    assert!(h.faire(&mut d, r) && h.profondeur() == 1);
}

#[test]
fn an_instrument_group_and_the_row_of_an_infinite_bus_take_no_sound() {
    let instrument = json!({"id": id(50).to_string(), "name": "i", "manufacturer": "m", "identifier": "i", "formatName": "AudioUnit", "isEnabled": true});
    let sous = objet(3, 0, 0.0, 8.0, json!({"type": "group", "children": []}));
    let porteur =
        avec(objet(2, 1, 0.0, 8.0, json!({"type": "group", "children": [sous]})), json!({"zoneInstruments": [instrument]}));
    let bus = avec(objet(4, 5, 0.0, 1.0, json!({"type": "aux"})), json!({"isInfinite": true}));
    let d = projet(json!([porteur, bus]));
    let pose = |place| {
        let neuf = d.trouver(id(4)).unwrap().clone();
        let son = Document::lire(json!({"version": 61, "items": [son(60, 0, 1.0, 1.0)]}).to_string().as_bytes()).unwrap();
        objets::poser(&d, Objet { id: id(60), is_infinite: false, kind: son.items[0].kind.clone(), ..neuf }, place)
    };
    assert_eq!(pose(Place::Groupe(id(3), None)).unwrap_err(), Refus::GroupeInstrument("audioChild"));
    assert_eq!(pose(Place::Montree(5)).unwrap_err(), Refus::LigneInfinie);
    assert_eq!(pose(Place::Montree(4)).unwrap().trouver(id(60)).unwrap().lane, 4);
    assert_eq!(pose(Place::Groupe(id(4), None)).unwrap_err(), Refus::GroupeInconnu(id(4)));
}

#[test]
fn a_renamed_object_takes_its_copies_its_definition_and_its_fx_links_along() {
    let mut v = json!({"version": 61, "objectDefinitions": [], "fxLinks": [
        {"id": id(70).to_string(), "name": "Kick", "nameSourceID": id(1).to_string()},
        {"id": id(71).to_string(), "name": "Snare"},
        {"id": id(72).to_string(), "name": "Mine", "nameSourceID": id(1).to_string(), "userNamed": true}]});
    let bac = |n: u8, lien: u8| {
        json!({"id": id(n).to_string(), "name": "b", "manufacturer": "", "identifier": "", "formatName": "", "isEnabled": true,
            "fxBlock": {"linkID": id(lien).to_string(), "plugins": []}})
    };
    let copie = |n: u8| avec(son(n, n as i64, 0.0, 1.0), json!({"definitionID": id(80).to_string()}));
    v["items"] =
        json!([avec(copie(1), json!({"plugins": [bac(90, 70), bac(91, 71), bac(92, 72)]})), copie(2), son(3, 3, 0.0, 1.0)]);
    let d = Document::lire(v.to_string().as_bytes()).unwrap();
    let r = reglages::renommer(&d, id(1), "Snare", &Mots::de("en")).unwrap();
    let noms = |d: &Document| d.fx_links.iter().map(|l| l.name.clone()).collect::<Vec<_>>();
    assert_eq!(noms(&r), ["Snare 2", "Snare", "Mine"]);
    let label = |n| r.trouver(id(n)).unwrap().label.clone();
    assert_eq!((label(1), label(2), label(3)), (Some("Snare".into()), Some("Snare".into()), None));
}

#[test]
fn select_all_takes_the_group_one_is_in() {
    let g = objet(9, 1, 0.0, 8.0, json!({"type": "group", "children": [son(3, 0, 0.0, 1.0), son(4, 0, 2.0, 1.0)]}));
    let d = projet(json!([son(1, 0, 0.0, 1.0), g]));
    let mut s = Selection::default();
    s.prendre(&[id(3)]);
    s.tout_prendre(&d);
    assert_eq!(s.objets(&d), [id(3), id(4)]);
    s.prendre(&[id(1), id(3)]);
    s.tout_prendre(&d);
    assert_eq!(s.objets(&d), [id(1), id(9)]);
    s.prendre(&[id(9), id(3)]);
    assert_eq!((s.objets(&d).len(), s.effectifs(&d)), (2, vec![id(9)]));
    // Ce qui n'est plus là n'est plus sélectionné.
    assert!(s.objets(&objets::enlever(&d, &[id(9)])).is_empty());
}
