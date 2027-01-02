//! Les gestes sur de petits projets écrits ici ; les mêmes, comparés à l'app Swift : tools/portage/memes_gestes.py.

use objekat_edition::cadre::{self, Poignee};
use objekat_edition::copie::Choix;
use objekat_edition::courbes::{self, Passage, Pris};
use objekat_edition::croises::{self, Blocage, Demande};
use objekat_edition::eclate::Rangement;
use objekat_edition::historique::{Historique, PAS, meme};
use objekat_edition::notes::{self, Voulu};
use objekat_edition::objets::{self, Place};
use objekat_edition::reperes::{self, Marque};
use objekat_edition::zone::Zone;
use objekat_edition::{
    Atelier, Refus, Selection, allure, arbre, bus, coupe, eclate, envois, groupes, lacher, midi, place, presse, recouvre,
    reglages, reunir, routes, tempo, temps, zone,
};
use objekat_modele::courbes::{Cible, Parametre};
use objekat_modele::document::Grille;
use objekat_modele::montre::{self, Mots};
use objekat_modele::objet::{GenreGroupe, Plugin};
use objekat_modele::tempo::{Carte, Point};
use objekat_modele::{Document, Id, Objet};
use serde_json::{Value, json};
use std::collections::HashSet;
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
    assert!(!h.annuler(&mut d, &mut Default::default()) && !h.refaire(&mut d, &mut Default::default()));

    let plus = bouger(&d, 1.0);
    assert!(h.faire(&mut d, plus));
    for x in [1.0, 2.0, 5.0] {
        h.suivre("bouger", &mut d, |d| Ok::<_, ()>(bouger(d, x))).unwrap(); // toujours depuis le départ
    }
    assert_eq!((voir(&d, 1).0, h.profondeur()), (6.0, 2));
    assert!(h.annuler(&mut d, &mut Default::default()));
    assert_eq!(voir(&d, 1).0, 1.0);

    // Un glisser revenu à son départ ne laisse aucun pas, et rend ce qui pouvait être refait.
    h.suivre("bouger", &mut d, |d| Ok::<_, ()>(bouger(d, 1.0))).unwrap();
    assert!(!h.peut_refaire());
    h.suivre("bouger", &mut d, |d| Ok::<_, ()>(d.clone())).unwrap();
    assert_eq!((h.profondeur(), h.peut_refaire()), (1, true));
    assert!(h.refaire(&mut d, &mut Default::default()));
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
    h.annuler(&mut d, &mut Default::default());
    assert_eq!((d.carte(), d.grid_mode, d.snap_enabled), (a(120.0), Grille::Temps, false));

    h.ouvrir(&d);
    for x in [1.0, 2.0] {
        let plus = bouger(&d, x);
        h.faire(&mut d, plus);
    }
    h.fermer(&d);
    assert_eq!(h.profondeur(), 1);
    h.annuler(&mut d, &mut Default::default());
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
        while h.annuler(&mut d, &mut Default::default()) {}
        assert_eq!(d.texte(), depart);
        while h.refaire(&mut d, &mut Default::default()) {}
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

/// M-MID-07, 46, 47 : le genre d'un groupe à sa naissance, ce qu'il prend, et ce qui l'empêche de changer.
#[test]
fn a_group_is_audio_or_midi() {
    let prise = json!({"recordMidiInput": {"id": "m", "name": "Clavier"}});
    let porteur = avec(groupe(3, 1, 0.0, 8.0, json!([notes(5, 0, 0.0, 1.0, 2.0), groupe(4, 1, 0.0, 8.0, json!([]))])), prise);
    let mut d = projet(json!([porteur, groupe(6, 2, 0.0, 8.0, json!([son(7, 0, 0.0, 1.0)])), notes(8, 3, 0.0, 1.0, 2.0)]));
    objekat_modele::anciens::convertir(&mut d, &mut || id(250));
    let genre = |d: &Document, n| groupes::genre(d, id(n)).map(|g| g.mot());
    assert_eq!([3, 4, 6, 8].map(|n| genre(&d, n)), [Some("midi"), Some("midi"), Some("audio"), None]);

    let change = |d: &Document, n, g| groupes::changer_de_genre(d, id(n), g);
    assert_eq!(change(&d, 6, GenreGroupe::Midi).unwrap_err(), Refus::GroupeInstrument("audioChild"));
    assert_eq!(change(&d, 4, GenreGroupe::Audio).unwrap_err(), Refus::GroupeInstrument("insideMIDIGroup"));
    let audio = change(&d, 3, GenreGroupe::Audio).unwrap();
    assert_eq!((genre(&audio, 3), audio.trouver(id(3)).unwrap().record_midi_input.is_none()), (Some("audio"), true));
    assert_eq!(genre(&change(&audio, 3, GenreGroupe::Midi).unwrap(), 4), Some("midi"));

    let clip = |n| d.trouver(id(n)).unwrap().clone();
    let pose = |d: &Document| objets::poser(d, Objet { id: id(9), ..clip(7) }, Place::Groupe(id(3), None));
    assert_eq!(pose(&d).unwrap_err(), Refus::GroupeInstrument("audioChild"));
    assert!(pose(&audio).is_ok());
    let ne =
        |enfants: Vec<Objet>| Objet::groupe(id(9), 0.0, 1.0, enfants.into_iter().map(Arc::new).collect()).group_type.unwrap();
    assert_eq!([ne(vec![clip(8)]), ne(vec![clip(8), clip(7)])], [GenreGroupe::Midi, GenreGroupe::Audio]);
    assert_eq!([ne(vec![]), ne(vec![clip(3)])], [GenreGroupe::Audio, GenreGroupe::Midi]);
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
    s.tout_prendre(&d, None);
    assert_eq!(s.objets(&d), [id(3), id(4)]);
    s.prendre(&[id(1), id(3)]);
    s.tout_prendre(&d, None);
    assert_eq!(s.objets(&d), [id(1), id(9)]);
    s.prendre(&[id(9), id(3)]);
    assert_eq!((s.objets(&d).len(), s.effectifs(&d)), (2, vec![id(9)]));
    // Ce qui n'est plus là n'est plus sélectionné.
    assert!(s.objets(&objets::enlever(&d, &[id(9)])).is_empty());
}

// Déplacer, rogner, couper, recouvrir, croiser

/// Un geste à l'atelier, sans passer par l'API.
fn atelier(d: &Document, geste: impl FnOnce(&mut Atelier)) -> Document {
    let (mots, mut ids) = (Mots::de("en"), neuf());
    let mut a = Atelier::new(d, &mut ids, &mots);
    geste(&mut a);
    a.finir()
}

/// Un son dont le fichier dure dix secondes, lu à partir de `de`.
fn lu(n: u8, debut: f64, duree: f64, de: f64) -> Value {
    let clip = json!({"type": "clip", "filePath": "/nulle/part.wav", "fileDuration": 10, "sourceOffset": de});
    objet(n, 0, debut, duree, clip)
}

fn source(o: &Objet) -> f64 {
    o.clip().unwrap().source_offset
}

#[test]
fn a_cut_leaves_no_fade_on_the_faces_it_opens_and_loses_nothing() {
    let courbe = json!([{"param": {"type": "volume"}, "points": [{"t": 0, "v": -12}, {"t": 4, "v": 0}]}]);
    let o = avec(
        lu(1, 2.0, 4.0, 1.0),
        json!({"fadeIn": 0.5, "fadeOut": 1, "automation": courbe, "markers": [{"time": 1, "duration": 2}]}),
    );
    let d = projet(json!([o]));
    let mut neuf = None;
    let r = atelier(&d, |a| neuf = coupe::couper_un(a, id(1), 5.0, false));
    let (g, o) = (r.trouver(id(1)).unwrap(), r.trouver(neuf.unwrap()).unwrap());
    assert_eq!(
        [(g.start_time, g.duration, source(g)), (o.start_time, o.duration, source(o))],
        [(2.0, 3.0, 1.0), (5.0, 1.0, 4.0)]
    );
    assert_eq!([(g.fade_in, g.fade_out), (o.fade_in, o.fade_out)], [(0.5, 0.0), (0.0, 1.0)]);
    let points = |o: &Objet| o.automation[0].points.iter().map(|p| (p.t, p.v)).collect::<Vec<_>>();
    assert_eq!((points(g), points(o)), (vec![(0.0, -12.0), (3.0, -3.0)], vec![(0.0, -3.0), (1.0, 0.0)]));
    assert_eq!((g.markers[0].duration, o.markers.len()), (2.0, 0));
    // À un bord, ou dehors, rien n'est coupé.
    for t in [2.0, 6.0, 7.0] {
        assert!(meme(&d, &atelier(&d, |a| assert!(coupe::couper_un(a, id(1), t, false).is_none()))));
    }
    // Ne garder que la gauche emporte ce que la matière retirée avait du fondu (M-EDI-13).
    let r = atelier(&d, |a| _ = coupe::couper(a, &[id(1)], 5.5, Some(coupe::Cote::Gauche), false));
    assert_eq!((r.items.len(), r.items[0].fade_out), (1, 0.5));
}

#[test]
fn what_is_laid_wins_over_what_it_covers() {
    let d = projet(json!([lu(1, 0.0, 6.0, 0.0), son(2, 0, 20.0, 1.0)]));
    let pose = |debut: f64, duree: f64| {
        atelier(&d, |a| {
            arbre::modifier(&mut a.doc, id(2), |o| (o.start_time, o.duration) = (debut, duree));
            recouvre::regler(a, id(2));
        })
    };
    let r = pose(4.0, 3.0);
    assert_eq!((voir(&r, 1), r.items.len()), ((0.0, 4.0), 2));
    let r = pose(-1.0, 3.0);
    assert_eq!((voir(&r, 1), source(r.trouver(id(1)).unwrap())), ((2.0, 4.0), 2.0));
    let r = pose(2.0, 1.0);
    assert_eq!((voir(&r, 1), r.items.len()), ((0.0, 2.0), 3));
    assert_eq!((r.items[2].start_time, r.items[2].duration, source(&r.items[2])), (3.0, 3.0, 3.0));
    // Un reste de moins d'un centième disparaît.
    assert!(pose(0.005, 9.0).trouver(id(1)).is_none());
    assert_eq!(pose(6.0, 1.0).items.len(), 2);
}

#[test]
fn a_crossfade_follows_its_two_objects() {
    let d = projet(json!([lu(1, 0.0, 4.0, 2.0), lu(2, 4.0, 4.0, 2.0)]));
    let largeur = |d: &Document| croises::zone(d, id(1), id(2)).map(|z| z.fin - z.debut);
    let ouvert = atelier(&d, |a| croises::ouvrir(a, id(2), id(1), Demande { largeur: 1.0, ..Demande::default() }).unwrap());
    assert_eq!((voir(&ouvert, 1), voir(&ouvert, 2), largeur(&ouvert)), ((0.0, 4.5), (3.5, 4.5), Some(1.0)));
    let r = atelier(&ouvert, |a| place::deplacer(a, id(2), None, Some(4.0), false).unwrap());
    assert_eq!(largeur(&r), Some(0.5));
    let r = atelier(&ouvert, |a| place::deplacer(a, id(2), None, Some(9.0), false).unwrap());
    assert_eq!((largeur(&r), r.trouver(id(1)).unwrap().fade_out), (None, 0.0));
    let r = atelier(&ouvert, |a| croises::fermer(a, id(1), id(2)).unwrap());
    assert!(meme(&d, &r));
    // Chacun ne donne que ce que son fichier a derrière le bord.
    let r = atelier(&d, |a| croises::ouvrir(a, id(1), id(2), Demande { largeur: 90.0, ..Demande::default() }).unwrap());
    assert!(largeur(&r).unwrap() < 8.0 && source(r.trouver(id(2)).unwrap()) >= 0.0);
    let plein = projet(json!([lu(1, 0.0, 10.0, 0.0), lu(2, 10.0, 10.0, 0.0)]));
    let refus = |d: &Document| {
        let mut b = None;
        atelier(d, |a| b = croises::ouvrir(a, id(1), id(2), Demande { largeur: 1.0, ..Demande::default() }).err());
        b
    };
    assert_eq!(refus(&plein), Some(Blocage::SansMatiere));
    assert_eq!(refus(&projet(json!([lu(1, 0.0, 1.0, 0.0), lu(2, 4.0, 1.0, 0.0)]))), Some(Blocage::Ecart));
}

#[test]
fn a_copy_shares_its_plugins_has_its_own_or_has_none() {
    let plugin = |n: u8| json!({"id": id(n).to_string(), "name": "p", "manufacturer": "m", "identifier": "i", "formatName": "AudioUnit", "isEnabled": true});
    let d = projet(json!([avec(lu(1, 0.0, 4.0, 0.0), json!({"plugins": [plugin(50), plugin(51)], "label": "Basse"}))]));
    let couper = |choix| {
        atelier(&d, |a| {
            a.choix = choix;
            coupe::couper_un(a, id(1), 2.0, false).unwrap();
        })
    };
    let r = couper(Choix::Lier);
    let bac = |i: usize| r.items[i].plugins[0].fx_block.clone().unwrap();
    assert_eq!((r.fx_links.len(), &*r.fx_links[0].name), (1, "Basse"));
    assert_eq!((bac(0).link_id, bac(1).link_id), (r.fx_links[0].id, r.fx_links[0].id));
    assert_eq!(bac(0).plugins.iter().map(|p| p.id).collect::<Vec<_>>(), [id(50), id(51)]); // l'original garde les siens
    assert_eq!(bac(0).plugins[1].link_group_id, bac(1).plugins[1].link_group_id);
    assert_eq!(bac(1).plugins[1].link_group_id, Some(r.fx_links[0].plugins[1].id));
    let r = couper(Choix::Copier);
    assert_eq!((r.fx_links.len(), r.items[1].plugins.len(), r.items[1].plugins[0].id == id(50)), (0, 2, false));
    assert!(couper(Choix::Rien).items[1].plugins.is_empty());
}

#[test]
fn the_magnet_takes_an_edge_then_a_mark_closer_than_the_grid() {
    let mut d = projet(json!([son(1, 0, 4.03, 1.0), son(2, 1, 20.0, 0.5)]));
    d.regler_grille(Grille::Temps);
    let portee = 5.0 / d.zoom();
    let sauf = [id(2)].into();
    let vers = |t| place::aimanter(&d, tempo::cadre_du_projet(&d), &place::Cibles::montrees(&d, &sauf), t, Some(0.5));
    let a = vers(4.03 + portee * 0.9);
    assert_eq!((a.debut, a.sur_une_cible, a.par_la_fin), (4.03, true, false));
    let a = vers(3.53 + portee * 0.5);
    assert!((a.debut - 3.53).abs() < 1e-9 && a.par_la_fin && a.guide == 4.03);
    assert!(!vers(9.0).sur_une_cible);
}

#[test]
fn nothing_goes_before_zero_nor_on_the_row_of_an_infinite_bus() {
    let bus = avec(objet(4, 5, 0.0, 1.0, json!({"type": "aux"})), json!({"isInfinite": true}));
    let mut d = projet(json!([son(1, 0, 1.0, 1.0), son(2, 1, -2.0, 1.0), bus]));
    let va = |d: &Document, n: u8, ligne: Option<i64>, debut: Option<f64>| {
        let mut refus = None;
        let r = atelier(d, |a| refus = place::deplacer(a, id(n), ligne, debut, false).err());
        refus.map_or_else(|| Ok((voir(&r, n).0, r.trouver(id(n)).unwrap().lane)), Err)
    };
    assert_eq!(va(&d, 1, None, Some(-3.0)), Ok((0.0, 0)));
    assert_eq!(va(&d, 2, None, Some(-3.0)), Ok((-3.0, 1))); // il y est déjà
    assert_eq!(va(&d, 1, Some(5), None), Err(Refus::LigneInfinie));
    assert_eq!(va(&d, 4, Some(0), None), Err(Refus::LigneOccupee(0)));
    assert_eq!(va(&d, 4, Some(7), None), Ok((0.0, 7)));
    d.regler_verrou_du_temps(true);
    assert_eq!((va(&d, 1, None, Some(3.0)), va(&d, 1, Some(3), None)), (Err(Refus::TempsVerrouille), Ok((1.0, 3))));
}

#[test]
fn one_open_group_per_row() {
    let g =
        |n: u8, debut: f64, ouvert: bool| objet(n, 0, debut, 1.0, json!({"type": "group", "children": [], "isExpanded": ouvert}));
    let (mut h, mut d) = (Historique::default(), projet(json!([g(1, 0.0, true), g(2, 2.0, false)])));
    let mut ouvre = d.clone();
    arbre::modifier(&mut ouvre, id(2), |o| {
        if let objekat_modele::Genre::Groupe(g) = &mut o.kind {
            g.is_expanded = true;
        }
    });
    h.faire(&mut d, ouvre);
    let ouverts: Vec<bool> = d.items.iter().map(|o| montre::est_deplie(o)).collect();
    assert_eq!(ouverts, [false, true]);
}

// Groupes, boucle, infini, vitesse

fn groupe(n: u8, lane: i64, debut: f64, duree: f64, enfants: Value) -> Value {
    objet(n, lane, debut, duree, json!({"type": "group", "children": enfants, "isExpanded": false}))
}

fn places(l: &[Arc<Objet>]) -> Vec<(i64, f64, f64)> {
    l.iter().map(|o| (o.lane, o.start_time, o.duration)).collect()
}

#[test]
fn grouping_then_ungrouping_gives_back_what_was_there() {
    let d = projet(json!([son(1, 1, 2.0, 1.0), son(2, 4, 3.0, 2.0), notes(3, 6, 4.0, 2.0, 4.0), son(4, 7, 0.0, 9.0)]));
    let mut neuf = id(0);
    let g = atelier(&d, |a| neuf = groupes::grouper(a, &[id(3), id(1), id(2)], &[], None).unwrap());
    let o = g.trouver(neuf).unwrap();
    assert_eq!((o.lane, o.start_time, o.duration), (1, 2.0, 4.0));
    // Les lignes vides entre eux ne comptent pas (I-GRP-01).
    assert_eq!(places(o.enfants()), [(0, 2.0, 1.0), (1, 3.0, 2.0), (2, 4.0, 2.0)]);
    let r = atelier(&g, |a| groupes::dissoudre(a, neuf).unwrap());
    assert_eq!(places(&r.items), [(9, 0.0, 9.0), (1, 2.0, 1.0), (2, 3.0, 2.0), (3, 4.0, 2.0)]);
    assert_eq!(premiere_note(r.trouver(id(3)).unwrap()), (1.0, 1.0));
    // Sa place est prise par un plus long : il va à la ligne libre la plus proche.
    let d = projet(json!([son(1, 0, 2.0, 1.0), son(2, 1, 8.0, 1.0), son(3, 0, 5.0, 1.0)]));
    let g = atelier(&d, |a| neuf = groupes::grouper(a, &[id(1), id(2)], &[], None).unwrap());
    assert_eq!(g.trouver(neuf).unwrap().lane, 1);
}

#[test]
fn grouping_one_side_of_a_crossfade_leaves_no_orphan_fade() {
    let d = projet(json!(croises(0)));
    let g = atelier(&d, |a| _ = groupes::grouper(a, &[id(1)], &[], None).unwrap());
    assert_eq!((g.trouver(id(1)).unwrap().fade_out, g.trouver(id(2)).unwrap().fade_in), (0.0, 0.0));
    let g = atelier(&d, |a| _ = groupes::grouper(a, &[id(1), id(2)], &[], None).unwrap());
    assert!(croises::se_croisent(g.trouver(id(1)).unwrap(), g.trouver(id(2)).unwrap()));
}

#[test]
fn ungrouping_keeps_what_the_window_showed() {
    let dedans = json!([son(1, 0, 0.0, 1.0), avec(son(2, 0, 1.5, 3.0), json!({"fadeIn": 1, "fadeOut": 1})), son(3, 1, 6.0, 1.0)]);
    let d = projet(json!([groupe(9, 0, 2.0, 2.0, dedans), son(4, 1, 0.0, 1.0)]));
    let r = atelier(&d, |a| groupes::dissoudre(a, id(9)).unwrap());
    assert_eq!(places(&r.items), [(1, 0.0, 1.0), (0, 2.0, 2.0)]);
    let o = r.trouver(id(2)).unwrap();
    assert_eq!((o.fade_in, o.fade_out), (0.5, 0.5));
}

#[test]
fn several_objects_enter_and_leave_a_group_side_by_side() {
    let d = projet(json!([
        son(1, 2, 1.0, 1.0),
        son(2, 3, 2.0, 1.0),
        groupe(9, 0, 4.0, 2.0, json!([groupe(8, 0, 4.0, 1.0, json!([]))])),
        avec(groupe(7, 5, 0.0, 1.0, json!([])), json!({"isInfinite": true}))
    ]));
    let g = atelier(&d, |a| groupes::faire_entrer(a, &[id(2), id(1)], id(9), 1).unwrap());
    assert_eq!((g.trouver(id(2)).unwrap().lane, g.trouver(id(1)).unwrap().lane), (1, 0));
    assert_eq!(g.trouver(id(9)).unwrap().enfants().len(), 3);
    // Un groupe n'entre ni dans lui-même, ni dans ce qu'il contient.
    assert_eq!(atelier(&g, |a| groupes::faire_entrer(a, &[id(9)], id(8), 0).unwrap()).texte(), g.texte());
    let s = atelier(&g, |a| groupes::faire_sortir(a, &[id(1), id(2)], 2).unwrap());
    assert_eq!((voir(&s, 1), voir(&s, 2)), (voir(&d, 1), voir(&d, 2)));
    assert_eq!((s.trouver(id(1)).unwrap().lane, s.trouver(id(2)).unwrap().lane), (2, 3));
    // La ligne d'un infini n'accueille rien d'autre (M-GRP-14).
    _ = atelier(&g, |a| assert_eq!(groupes::faire_sortir(a, &[id(1)], 5), Err(Refus::LigneInfinie)));
}

#[test]
fn a_loop_turns_on_over_the_whole_object_and_off_back_to_its_file() {
    let d = projet(json!([lu(1, 0.0, 2.0, 7.0)]));
    let b = allure::boucler(&d, id(1), true).unwrap();
    assert_eq!(b.trouver(id(1)).unwrap().boucle(), Some((0.0, 2.0)));
    let b = atelier(&b, |a| a.finir_a(id(1), 8.0));
    assert_eq!(voir(&allure::boucler(&b, id(1), false).unwrap(), 1), (0.0, 3.0)); // il reste 3 s de fichier
}

/// Où le fichier est lu à l'instant `t` d'un son en boucle.
fn entendu(o: &Objet, t: f64) -> f64 {
    let ((a, b), v) = (o.boucle().unwrap(), o.clip().unwrap().speed_ratio);
    source(o) + a * v + (t - o.start_time - a.min(0.0)).rem_euclid(b - a) * v
}

/// `tools/test_loop_retrim.swift` : rogner à gauche ne déplace pas le motif.
#[test]
fn trimming_a_loop_keeps_what_is_heard_in_place() {
    for (v, a, b) in [(1.0, 0.0, 1.0), (1.0, 0.25, 0.75), (2.0, 0.0, 0.5), (0.5, -0.25, 0.75)] {
        let boucle = json!({"loopEnabled": true, "loopRangeStart": a, "loopRangeEnd": b});
        let mut o = avec(lu(1, 2.0, 4.0, 0.5), boucle);
        o["kind"]["speedRatio"] = v.into();
        let d = projet(json!([o]));
        for debut in [2.1, 2.25, 3.5, 4.7, 1.75, 1.0] {
            let r = atelier(&d, |a| a.rogner(id(1), debut, 6.0 - debut));
            let (x, y) = (d.trouver(id(1)).unwrap(), r.trouver(id(1)).unwrap());
            for i in 0..400 {
                let t = f64::max(debut, 2.0) + 0.0005 + i as f64 * 0.003;
                let ecart = (entendu(x, t) - entendu(y, t)).abs();
                assert!(ecart < 1e-6, "vitesse {v}, motif {a}..{b}, bord à {debut}, instant {t} : {ecart}");
            }
            let r = atelier(&r, |a| a.rogner(id(1), 2.0, 4.0));
            let t = 2.0005;
            assert!((entendu(x, t) - entendu(r.trouver(id(1)).unwrap(), t)).abs() < 1e-6, "aller et retour par {debut}");
        }
    }
}

#[test]
fn an_infinite_bus_gets_a_row_of_its_own_and_keeps_its_points_in_place() {
    let points = json!([{"param": {"type": "volume"}, "points": [{"t": 1, "v": -6, "c": 0}]}]);
    let d = projet(json!([
        avec(groupe(9, 1, 3.0, 2.0, json!([])), json!({"automation": points})),
        son(1, 1, 8.0, 1.0),
        son(2, 2, 0.0, 1.0)
    ]));
    let i = atelier(&d, |a| groupes::regler_l_infini(a, &[id(9)], true).unwrap());
    let lignes: Vec<i64> = [9, 1, 2].iter().map(|n| i.trouver(id(*n)).unwrap().lane).collect();
    assert_eq!((lignes, i.trouver(id(9)).unwrap().automation[0].points[0].t), (vec![2, 1, 3], 4.0));
    let f = atelier(&i, |a| groupes::regler_l_infini(a, &[id(9)], false).unwrap());
    assert_eq!((voir(&f, 9), f.trouver(id(9)).unwrap().automation[0].points[0].t), ((3.0, 2.0), 1.0));
}

#[test]
fn slowed_down_an_object_stops_at_the_next_one_and_comes_back_whole() {
    let d = projet(json!([avec(lu(1, 0.0, 2.0, 1.0), json!({"fadeIn": 0.5, "fadeOut": 0.5})), son(2, 0, 3.0, 1.0)]));
    let vite = |d: &Document, v: f64| atelier(d, |a| allure::regler_la_vitesse(a, id(1), v).unwrap());
    let lent = vite(&d, 0.5);
    assert_eq!(voir(&lent, 1), (0.0, 3.0));
    assert!(lent.trouver(id(1)).unwrap().held_length.is_some());
    let (r, o) = (vite(&lent, 1.0), d.trouver(id(1)).unwrap());
    let r = r.trouver(id(1)).unwrap();
    assert_eq!((r.duration, r.fade_in, r.fade_out, r.held_length.is_none()), (o.duration, o.fade_in, o.fade_out, true));
    // Plus vite, il lit la même matière en moins de temps ; son zéro et son entrée ne bougent pas.
    let (r, o) = (vite(&d, 2.0), 1.0);
    assert_eq!((voir(&r, 1), source(r.trouver(id(1)).unwrap())), ((0.0, o), 1.0));
}

#[test]
fn an_added_note_is_brought_back_within_bounds() {
    let d = projet(json!([notes(1, 0, 0.0, 2.0, 4.0)]));
    let r = atelier(&d, |a| _ = midi::ajouter_une_note(a, id(1), 200, -1.0, 0.0, 300).unwrap());
    let objekat_modele::Genre::Midi(m) = &r.trouver(id(1)).unwrap().kind else { panic!() };
    let n = &m.notes[1];
    assert_eq!((n.pitch, n.start_beat, n.length_beats, n.velocity), (127, 0.0, 0.01, 127));
}

/// Deux voisins l'un sur l'autre, sans crossfade.
fn chevauche(l: &[Arc<Objet>]) -> Option<String> {
    for (i, o) in l.iter().enumerate().filter(|(_, o)| !o.est_bus_infini()) {
        for p in l[i + 1..].iter().filter(|p| p.lane == o.lane && !p.est_bus_infini()) {
            let commun = (o.start_time + o.duration).min(p.start_time + p.duration) - o.start_time.max(p.start_time);
            if commun >= 1e-6 && !croises::se_croisent(o, p) && !croises::se_croisent(p, o) {
                return Some(format!("{} et {} ont {commun} s en commun", o.id, p.id));
            }
        }
    }
    l.iter().find_map(|o| chevauche(o.enfants()))
}

/// Ce qui est vrai après tout geste qui règle ce qu'il recouvre.
fn verifier(d: &Document, geste: &str) {
    fn liste(l: &[Arc<Objet>], geste: &str) {
        for o in l.iter().filter(|o| !o.est_bus_infini()) {
            assert!(o.duration > 1e-6, "{geste} : {} dure {}", o.id, o.duration);
            assert!(o.fade_in + o.fade_out <= o.duration + 1e-9, "{geste} : les fondus de {}", o.id);
            liste(o.enfants(), geste);
        }
    }
    liste(&d.items, geste);
    assert_eq!(chevauche(&d.items), None, "{geste}");
    let (mut objets, mut plugins, mut aux) = (HashSet::new(), HashSet::new(), HashSet::new());
    d.parcourir(&mut |o| {
        assert!(objets.insert(o.id), "{geste} : {} deux fois", o.id);
        aux.extend(o.est_aux().then_some(o.id));
        for c in [&o.plugins, o.instruments()].into_iter().chain(o.sends.iter().map(|s| &s.plugins)) {
            Plugin::parcourir(c, &mut |p| assert!(plugins.insert(p.id), "{geste} : plugin {} deux fois", p.id));
        }
    });
    d.parcourir(&mut |o| assert!(o.sends.iter().all(|s| aux.contains(&s.aux_id)), "{geste} : un envoi dans le vide"));
    assert!(routes::juger(None, d).coupes.is_empty(), "{geste} : un envoi impossible");
    let mut notes = HashSet::new();
    for (_, c) in montre::commentaires(d) {
        assert!(notes.insert(c.id) && c.duration > 1e-6, "{geste} : le commentaire {:?}", c.id);
    }
    let bacs: HashSet<Id> = d.fx_links.iter().map(|l| l.id).collect();
    let connu = |p: &Plugin| p.fx_block.as_ref().is_none_or(|b| bacs.contains(&b.link_id));
    d.parcourir(&mut |o| Plugin::parcourir(&o.plugins, &mut |p| assert!(connu(p), "{geste} : un bac que le projet n'a pas")));
}

/// Mille gestes au hasard : toujours vrai après chacun, et tout annuler rend le départ. Les graines sont celles qui ont trouvé un défaut ;
/// `GRAINE=12` en essaie une autre.
#[test]
fn a_thousand_gestures_keep_the_project_sound() {
    let graines = std::env::var("GRAINE").map_or(vec![11, 19, 32, 69, 99, 132, 232, 431], |g| vec![g.parse().unwrap()]);
    std::thread::scope(|s| graines.into_iter().for_each(|g| _ = s.spawn(move || mille_gestes(g))));
}

fn mille_gestes(mut graine: u64) {
    let f = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../tools/fixtures/projets/complet.objekat");
    let depart = Document::lire(&std::fs::read(f).unwrap()).unwrap();
    let (mots, mut n) = (Mots::de("en"), 0u32);
    let mut ids = || {
        n += 1;
        let [a, b, c, d] = n.to_be_bytes();
        Id::v4([0xdd, a, b, c, d, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15])
    };
    let mut hasard = |n: u64| {
        graine = graine.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
        (graine >> 33) % n
    };
    let modele = lu(0, 0.0, 1.0, 1.0);
    // Le presse-papiers passe d'un tour à l'autre, donc d'un projet à l'autre.
    let mut copie: Option<presse::Presse> = None;
    for _ in 0..25 {
        let (mut d, mut h) = (depart.clone(), Historique::default());
        for _ in 0..40 {
            let mut tous = vec![];
            d.parcourir(&mut |o| tous.push(o.id));
            let Some(qui) = (!tous.is_empty()).then(|| tous[hasard(tous.len() as u64) as usize]) else { break };
            let (t, ligne, duree) = (hasard(14000) as f64 / 1000.0 - 1.0, hasard(5) as i64, 0.02 + hasard(5000) as f64 / 1000.0);
            let (geste, mut suite) = (hasard(42), vec![qui]);
            let (debut, mut lignes) = (t.max(0.0), std::collections::BTreeSet::from([ligne]));
            lignes.extend((0..hasard(4) as i64).map(|i| ligne + i));
            let zone = Zone { debut, fin: debut + duree, lignes, regle: hasard(4) == 0 };
            let mut a = Atelier::new(&d, &mut ids, &mots);
            a.choix = [Choix::Lier, Choix::Copier, Choix::Rien][hasard(3) as usize];
            match geste {
                0 | 1 => {
                    let garder = [None, None, Some(coupe::Cote::Gauche), Some(coupe::Cote::Droite)][hasard(4) as usize];
                    suite = coupe::couper(&mut a, &[qui], t, garder, hasard(3) == 0).morceaux;
                }
                2 => _ = place::deplacer(&mut a, qui, Some(ligne), Some(t), hasard(2) == 0),
                3 => croises::en_suivant(&mut a, &[qui], |a| a.rogner(qui, t.max(0.0), duree)),
                4 => croises::en_suivant(&mut a, &[qui], |a| a.finir_a(qui, duree)),
                5 => {
                    let zone = croises::jointure(&a.doc, t, ligne, None);
                    suite.clear();
                    if let Some((g, d)) = zone {
                        _ = croises::ouvrir(&mut a, g, d, Demande { largeur: duree / 5.0, ..Demande::default() });
                        suite = vec![g, d];
                    }
                }
                6 => suite = groupes::grouper(&mut a, &[qui], &[], None).into_iter().collect(),
                7 if a.doc.trouver(qui).is_some_and(Objet::est_groupe) => {
                    suite = a.doc.trouver(qui).unwrap().enfants().iter().map(|e| e.id).collect();
                    groupes::dissoudre(&mut a, qui).unwrap();
                }
                8 => {
                    let vers = tous[hasard(tous.len() as u64) as usize];
                    _ = groupes::faire_entrer(&mut a, &[qui], vers, ligne);
                }
                9 => _ = groupes::faire_sortir(&mut a, &[qui], ligne),
                10 => _ = groupes::regler_l_infini(&mut a, &[qui], hasard(2) == 0),
                11 => _ = allure::regler_la_vitesse(&mut a, qui, duree),
                12..=16 => {
                    let reunir = hasard(2) == 0;
                    match geste {
                        12 => _ = zone::effacer(&mut a, &zone),
                        13 => _ = temps::refermer(&mut a, &zone, reunir),
                        14 => _ = temps::inserer(&mut a, &zone, reunir),
                        15 => _ = temps::dupliquer_la_zone(&mut a, &zone, reunir),
                        _ => _ = zone::glisser(&mut a, &zone, t - 5.0, ligne - 2, reunir),
                    }
                    suite.clear();
                }
                17 | 18 => {
                    let zone = (geste == 17).then(|| zone.temps());
                    let ids: Vec<Id> = match &zone {
                        Some(z) => zone::Portee::des_lignes(&a.doc, &(0..9).collect()).touches(&a.doc, z),
                        None => vec![qui, tous[hasard(tous.len() as u64) as usize]],
                    };
                    suite.clear();
                    if let Ok(suites) = reunir::suites(&a.doc, &ids, zone.as_ref()) {
                        _ = reunir::reunir(&mut a, &suites);
                    }
                }
                19 => {
                    let rangement =
                        Rangement { lignes: vec![0, 1, 0], par_ligne: hasard(2) == 0, fondu: 0.05, ..Default::default() };
                    suite.clear();
                    if a.doc.trouver(qui).is_some_and(|o| o.clip().is_some()) {
                        _ = eclate::eclater(&mut a, qui, &[t, t + duree / 2.0], &rangement, Some(44100.0));
                    }
                }
                20..=22 => {
                    let notes: Vec<_> = objekat_edition::notes::montres(&a.doc).into_iter().filter(|_| hasard(3) == 0).collect();
                    let avant = (hasard(3) == 0).then(|| hasard(14) as i64);
                    let (dt, dl, copier) = (t - 5.0, ligne * 2 - 4, hasard(3) == 0);
                    let porte = lacher::Porte { objets: &[qui], notes: &notes, dt, dl, copier, avant };
                    suite.clear();
                    if a.doc.trouver(qui).is_some()
                        && arbre::chemin(&a.doc, qui).iter().all(|o| o.id == qui || montre::est_deplie(o))
                    {
                        suite = lacher::lacher(&mut a, &porte).map_or(vec![], |l| l.objets);
                    }
                }
                23 => {
                    let autre = tous[hasard(tous.len() as u64) as usize];
                    _ = lacher::lacher_un_bord(&mut a, &[qui], &[], hasard(2) == 0, t - 5.0);
                    _ = lacher::porter_un_bloc(&mut a, autre, &[qui], &[], ligne - 2, hasard(2) == 0);
                }
                24 => {
                    let prise = match hasard(3) {
                        0 => presse::Presse::copier_la_zone(&d, &zone, a.ids, &mots),
                        _ => presse::Presse::copier(&d, &[qui], &[]),
                    };
                    copie = prise.or(copie);
                    suite.clear();
                }
                25 | 26 => {
                    suite.clear();
                    let ou = presse::Point { temps: debut, ligne: Some(ligne * 2), d_ailleurs: hasard(3) == 0 };
                    if let Some(c) = &copie
                        && let Ok(colle) = presse::coller(&mut a, c, ou)
                    {
                        suite = colle.objets;
                    }
                }
                27..=30 => {
                    suite.clear();
                    let notes: Vec<Id> = montre::commentaires(&a.doc).iter().filter_map(|(_, c)| c.id).collect();
                    let note = (!notes.is_empty()).then(|| notes[hasard(notes.len() as u64) as usize]);
                    let (neuf, parent) = ((a.ids)(), (hasard(2) == 0).then_some(qui));
                    let fait = match (geste, note) {
                        (27, _) => reperes::poser(&a.doc, Marque::Objet { objet: qui, id: neuf }, t, 0.0, String::new()),
                        (28, _) => notes::ecrire(&a.doc, parent, (t, t + duree), ligne, String::new(), a.ids).map(|f| f.0),
                        (29, Some(n)) => {
                            let voulu = Voulu { debut: t, duree: Some(duree), ligne: Some(ligne), parent: Some(parent) };
                            notes::deplacer(&a.doc, n, voulu, a.ids)
                        }
                        (_, n) => notes::rogner(&a.doc, n.as_slice(), hasard(2) == 0, t - 5.0, a.ids).map(|f| f.0),
                    };
                    a.doc = fait.unwrap_or(a.doc);
                }
                31..=37 => {
                    suite.clear();
                    let aux: Vec<Id> = envois::les_aux(&a.doc).iter().map(|o| o.id).collect();
                    let stem = a.doc.stems[hasard(a.doc.stems.len() as u64) as usize].id;
                    let (neuf, vers) = ((a.ids)(), a.doc.stems.len() as u64);
                    match (geste, aux.get(hasard(1 + aux.len() as u64) as usize)) {
                        (31, _) => a.doc = bus::ajouter(&a.doc, neuf, "Or", ligne, objekat_modele::document::Largeur::Stereo),
                        (32, _) => a.doc = bus::deplacer(&a.doc, stem, hasard(vers) as usize),
                        (33, _) if hasard(3) == 0 => a.doc = bus::enlever(&a.doc, stem),
                        (33 | 34, _) => a.doc = bus::affecter(&a.doc, &[qui], stem).unwrap_or(a.doc),
                        (_, None) => {
                            let kind = json!({"type": "aux"});
                            let o = (*projet(json!([objet(0, 0, 0.0, 1.0, kind)])).items[0]).clone();
                            let o = Objet { id: neuf, start_time: t, duration: duree, ..o };
                            a.doc = objets::poser(&a.doc, o, Place::Montree(ligne)).unwrap_or(a.doc);
                            suite = vec![neuf];
                        }
                        (_, Some(aux)) => {
                            let (aux, autre) = (*aux, tous[hasard(tous.len() as u64) as usize]);
                            let place = [envois::Place::Entree, envois::Place::Fin, envois::Place::Chaine(ligne as usize)];
                            let place = place[hasard(3) as usize];
                            let copies = a.doc.trouver(autre).map_or(vec![], |o| envois::copier(o, &[aux]));
                            let ids = &mut *a.ids;
                            arbre::modifier(&mut a.doc, qui, |o| match geste {
                                35 if envois::envoi(o, aux).is_some() => envois::enlever(o, &[aux]),
                                36 if !o.est_image() => copies.iter().for_each(|c| c.coller(o, false, ids)),
                                _ => {
                                    envois::niveau(o, aux, t as f32 * -4.0);
                                    envois::placer(o, aux, place, ids);
                                }
                            });
                        }
                    }
                }
                39..=41 => {
                    let param = [Parametre::Volume, Parametre::Pan, Parametre::Vitesse][hasard(3) as usize];
                    let cible = Cible::nouvelle(param);
                    let (_, haut) = courbes::plage(param);
                    let mut point = || {
                        let (t, v, c) = (hasard(5000), hasard(200), hasard(200));
                        let un = |n: u64| n as f32 / 100.0 - 1.0;
                        let (t, v, c) = (t as f64 / 1000.0 - 1.0, un(v) * haut.min(24.0), un(c));
                        objekat_modele::courbes::Point { t, v, c, reste: Default::default() }
                    };
                    let (neufs, rang) = ([point(), point(), point()], ligne as usize % 3);
                    let pris = |d: &Document| -> Vec<Pris> {
                        d.trouver(qui).map(|o| Pris::nouveau(o, cible.clone(), [0, rang].into())).into_iter().collect()
                    };
                    match geste {
                        39 => _ = courbes::poser(&mut a, qui, &cible, neufs[rang..].to_vec()),
                        40 => courbes::tenir(&mut a, qui, &cible, rang, t, Some(neufs[0].v)),
                        _ if ligne == 0 => courbes::effacer(&mut a, &pris(&d)),
                        _ if ligne == 1 => {
                            arbre::modifier(&mut a.doc, qui, |o| o.automation_open = true);
                            let pris = pris(&d);
                            let (o, la) = (a.doc.trouver(qui).unwrap(), courbes::endroit(&a.doc, None, &pris));
                            let (vers, la) =
                                (vec![(qui, cible.clone(), courbes::origine(o))], la.map(|la| Passage::copier(&la, &pris)));
                            _ = la.and_then(|p| p.coller(&mut a, &vers, t));
                        }
                        _ => cadre::tirer(&mut a, &pris(&d), Poignee::Temps(cadre::Bord::Fin, t)),
                    }
                }
                _ => {
                    let son: Value =
                        avec(modele.clone(), json!({"id": (a.ids)().to_string(), "startTime": t, "duration": duree}));
                    let o = (*projet(json!([son])).items[0]).clone();
                    suite = vec![o.id];
                    if let Ok(pose) = objets::poser(&a.doc, o, Place::Montree(ligne)) {
                        a.doc = pose;
                    }
                }
            }
            for id in suite {
                recouvre::regler(&mut a, id);
            }
            let mut neuf = a.finir();
            let coupes = routes::juger(Some(&d), &neuf).coupes;
            routes::couper(&mut neuf, &coupes);
            h.faire(&mut d, neuf);
            verifier(&d, &format!("geste {geste} à {t}"));
        }
        let (arrivee, pas) = (d.texte(), h.profondeur());
        while h.annuler(&mut d, &mut Default::default()) {}
        assert_eq!(d.texte(), depart.texte());
        while h.refaire(&mut d, &mut Default::default()) {}
        assert_eq!((d.texte(), h.profondeur()), (arrivee, pas));
    }
}

#[test]
fn a_speed_curve_takes_its_object_along() {
    let point = |t: f64, v: f32| objekat_modele::courbes::Point { t, v, c: 0.0, reste: Default::default() };
    let (vitesse, volume) = (Cible::nouvelle(Parametre::Vitesse), Cible::nouvelle(Parametre::Volume));
    let d = projet(json!([son(1, 0, 2.0, 4.0), son(2, 0, 8.0, 1.0), notes(3, 1, 0.0, 2.0, 4.0)]));
    let (mut ids, mots) = (neuf(), Mots::de("en"));
    let mut a = Atelier::new(&d, &mut ids, &mots);
    courbes::poser(&mut a, id(1), &volume, vec![point(1.0, 0.0), point(4.0, -6.0)]).unwrap();
    // Une octave plus haut : deux fois plus court, ses points avec.
    courbes::poser(&mut a, id(1), &vitesse, vec![point(0.0, 12.0)]).unwrap();
    assert_eq!(voir(&a.doc, 1), (2.0, 2.0));
    let temps =
        |d: &Document| courbes::points(d.trouver(id(1)).unwrap(), Parametre::Volume).iter().map(|p| p.t).collect::<Vec<_>>();
    assert_eq!(temps(&a.doc), [0.5, 2.0]);
    // Une octave plus bas : huit secondes, rognées au voisin.
    courbes::poser(&mut a, id(1), &vitesse, vec![point(0.0, -12.0)]).unwrap();
    assert_eq!((voir(&a.doc, 1), voir(&a.doc, 2)), ((2.0, 6.0), (8.0, 1.0)));
    // M-CRB-12.
    assert_eq!(courbes::poser(&mut a, id(3), &vitesse, vec![point(0.0, 1.0)]), Err(Refus::CourbeDeVitesse));

    // Le point tenu ne passe pas la fin du son, et rien n'en reste quand la main revient.
    let mut a = Atelier::new(&d, &mut ids, &mots);
    courbes::poser(&mut a, id(1), &vitesse, vec![point(0.0, 0.0), point(1.0, 0.0)]).unwrap();
    courbes::tenir(&mut a, id(1), &vitesse, 1, 50.0, Some(12.0));
    let o = a.doc.trouver(id(1)).unwrap();
    assert!((courbes::points(o, Parametre::Vitesse)[1].t - o.duration).abs() < 1e-6, "{}", o.duration);
}

#[test]
fn laid_inside_a_crossfade_an_object_leaves_nothing_on_top_of_anything() {
    let fondus = |o: Value, entree: f64, sortie: f64| avec(o, json!({"fadeIn": entree, "fadeOut": sortie}));
    let d = projet(json!([fondus(lu(1, 0.0, 3.0, 1.0), 0.0, 2.0), fondus(lu(2, 1.0, 4.0, 1.0), 2.0, 0.0), lu(3, 1.5, 0.5, 1.0)]));
    let r = atelier(&d, |a| recouvre::regler(a, id(3)));
    let mut la: Vec<_> = r.items.iter().map(|o| (o.start_time, o.start_time + o.duration)).collect();
    la.sort_by(|a, b| a.0.total_cmp(&b.0));
    assert_eq!(la, [(0.0, 1.0), (1.0, 1.5), (1.5, 2.0), (2.0, 5.0)]);
}

#[test]
fn a_comment_before_zero_is_not_written() {
    let (d, mut ids) = (projet(json!([])), neuf());
    let mut ecrire = |de, a| notes::ecrire(&d, None, (de, a), 0, String::new(), &mut ids).map(|(d, _)| d.comments[0].duration);
    assert_eq!([ecrire(-2.0, -1.0), ecrire(-1.0, 0.0), ecrire(-1.0, 1.0)], [None, None, Some(1.0)]);
}

#[test]
fn a_gesture_on_time_leaves_nothing_on_top_of_anything() {
    let zone = |debut: f64, fin: f64, ligne: i64| Zone { debut, fin, lignes: [ligne].into(), regle: false };
    let aux = |n: u8, debut: f64, duree: f64| objet(n, 0, debut, duree, json!({"type": "aux"}));

    // Le tempo tombe de moitié à huit secondes : le premier aux y joue deux fois plus longtemps, jusqu'au second.
    let carte = json!({"points": [{"at": 0, "bpm": 120}, {"at": 16, "bpm": 120}, {"at": 16, "bpm": 60}], "signatures": []});
    let items = json!([aux(1, 4.0, 2.0), aux(2, 6.0, 2.0)]);
    let d = json!({"version": 61, "tempo": 120, "tempoMap": carte, "gridMode": "BPM", "items": items});
    let d = Document::lire(d.to_string().as_bytes()).unwrap();
    let apres = atelier(&d, |a| _ = temps::inserer(a, &zone(0.0, 4.0, 0), false).unwrap());
    assert_eq!((voir(&apres, 1), voir(&apres, 2)), ((8.0, 2.0), (10.0, 4.0)));

    // Un groupe ramené par ses lignes sur son voisin : il gagne, comme tout ce qui bouge.
    let g = avec(groupe(2, 0, 4.0, 4.0, json!([son(3, 0, 5.0, 2.0)])), json!({}));
    let mut d = projet(json!([son(1, 0, 0.0, 3.5), g]));
    arbre::modifier(&mut d, id(2), |o| {
        if let objekat_modele::Genre::Groupe(g) = &mut o.kind {
            g.is_expanded = true;
        }
    });
    let apres = atelier(&d, |a| _ = temps::refermer(a, &zone(3.0, 4.5, 1), false).unwrap());
    assert_eq!((voir(&apres, 1), voir(&apres, 2), voir(&apres, 3)), ((0.0, 3.0), (3.0, 3.5), (3.5, 2.0)));

    // Une zone dont un bord tombe dans un crossfade.
    let d = projet(json!(croises(0)));
    for (de, a_) in [(3.5, 5.0), (1.0, 3.5)] {
        let apres = atelier(&d, |a| _ = zone::glisser(a, &zone(de, a_, 0), 10.0, 0, false).unwrap());
        verifier(&apres, "glisser");
    }

    // Éclater un côté d'un crossfade : il se referme.
    let rangement = Rangement { lignes: vec![0, 1], ..Default::default() };
    let d = projet(json!(croises(0)));
    for (qui, t, voisin) in [(1, 2.0, (4.0, 3.0)), (2, 5.0, (0.0, 3.0))] {
        let apres = atelier(&d, |a| _ = eclate::eclater(a, id(qui), &[t], &rangement, None).unwrap());
        verifier(&apres, "éclater");
        let v = apres.trouver(id(3 - qui)).unwrap();
        assert_eq!(((v.start_time, v.duration), if qui == 1 { v.fade_in } else { v.fade_out }), (voisin, 0.0));
    }
}
