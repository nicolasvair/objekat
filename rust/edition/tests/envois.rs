//! Les stems et les envois (tests de l'app Swift : test_send_position, test_send_chain).

use objekat_edition::bus::{self, Sortie};
use objekat_edition::envois::{self, Place};
use objekat_edition::historique::Historique;
use objekat_edition::routes;
use objekat_edition::{Refus, arbre};
use objekat_modele::document::Largeur;
use objekat_modele::objet::Plugin;
use objekat_modele::{Document, Id, Objet};
use serde_json::{Value, json};

fn id(n: u8) -> Id {
    Id::parse(&format!("000000{n:02X}-0000-4000-8000-000000000000")).unwrap()
}

fn neuf() -> impl FnMut() -> Id {
    let mut n = 0xa0u8;
    move || {
        n += 1;
        id(n)
    }
}

const AUX: u8 = 10;
const AUTRE: u8 = 11;
const MAIN: u8 = 1;
const VOIX: u8 = 2;

fn plugin(n: u8) -> Value {
    json!({"id": id(n).to_string(), "name": format!("p{n}"), "manufacturer": "", "identifier": "x", "formatName": "AudioUnit", "isEnabled": true})
}

fn envoi(aux: u8) -> Value {
    json!({"auxID": id(aux).to_string(), "levelDb": -4, "enabled": true, "followsMix": true})
}

fn objet(n: u8, lane: i64, stem: u8, genre: &str, sends: Value) -> Value {
    let kind = match genre {
        "clip" => json!({"type": "clip", "filePath": "/nulle/part.wav"}),
        _ => json!({"type": genre}),
    };
    json!({"id": id(n).to_string(), "startTime": 0, "duration": 4, "lane": lane, "volume": 0, "pan": 0, "stemID": id(stem).to_string(), "sends": sends, "kind": kind})
}

/// Un son de trois plugins qui envoie à deux aux, et deux stems.
fn projet() -> Document {
    let mut son = objet(20, 0, MAIN, "clip", json!([envoi(AUX), envoi(AUTRE)]));
    son["plugins"] = json!([plugin(30), plugin(31), plugin(32)]);
    let stem = |n: u8, nom: &str| json!({"id": id(n).to_string(), "name": nom, "colorIndex": 0, "format": "stereo", "muted": false, "volume": 0, "plugins": [], "routeToMain": true});
    let items = json!([son, objet(AUX, 1, MAIN, "aux", json!([])), objet(AUTRE, 2, MAIN, "aux", json!([]))]);
    let p = json!({"version": 61, "tempo": 120, "gridMode": "BPM", "stems": [stem(MAIN, "Main"), stem(VOIX, "Voix")], "items": items});
    Document::lire(p.to_string().as_bytes()).unwrap()
}

fn son(d: &Document) -> Objet {
    d.trouver(id(20)).unwrap().clone()
}

fn chaine(o: &Objet) -> Vec<String> {
    let nom = |p: &Plugin| p.send_marker.as_ref().map_or(p.name.to_string(), |_| "m".into());
    o.plugins.iter().map(nom).collect()
}

#[test]
fn a_send_moves_along_its_chain() {
    let (base, mut ids) = (son(&projet()), neuf());
    assert_eq!(envois::place(&base, id(AUX)), Some(Place::Fin));
    assert_eq!(envois::place(&base, id(99)), None);
    let mut poser = |o: &Objet, aux: u8, place| {
        let mut o = o.clone();
        envois::placer(&mut o, id(aux), place, &mut ids);
        o
    };
    for i in 0..=3 {
        let mut voulu = vec!["p30", "p31", "p32"];
        voulu.insert(i, "m");
        assert_eq!(chaine(&poser(&base, AUX, Place::Chaine(i))), voulu);
    }
    let bout = poser(&base, AUX, Place::Chaine(99));
    assert_eq!(envois::place(&bout, id(AUX)), Some(Place::Chaine(3)));
    assert_eq!(chaine(&poser(&base, 99, Place::Chaine(1))), chaine(&base));
    // Deux envois au même endroit : le dernier posé est le plus près du plugin.
    let un = poser(&base, AUX, Place::Chaine(1));
    let deux = poser(&un, AUTRE, Place::Chaine(1));
    let vers: Vec<_> = deux.plugins.iter().filter_map(|p| Some(p.send_marker.as_ref()?.aux_id)).collect();
    assert_eq!((chaine(&deux), vers), (["p30", "m", "m", "p31", "p32"].map(String::from).to_vec(), vec![id(AUX), id(AUTRE)]));
    assert_eq!(envois::voisins(&deux, id(AUX)), (Some(id(30)), Some(id(31))));
    // D'une place à toute autre : un repère seulement dans la chaîne, et l'autre envoi ne bouge pas.
    let places = [Place::Entree, Place::Chaine(0), Place::Chaine(2), Place::Fin];
    for de in places {
        for a in places {
            let un = poser(&base, AUX, de);
            let depart = poser(&un, AUTRE, Place::Chaine(1));
            let o = poser(&depart, AUX, a);
            let reperes = o.plugins.iter().filter(|p| p.send_marker.as_ref().is_some_and(|m| m.aux_id == id(AUX))).count();
            assert_eq!(envois::place(&o, id(AUX)), Some(a), "{de:?} {a:?}");
            assert_eq!(reperes, usize::from(matches!(a, Place::Chaine(_))), "{de:?} {a:?}");
            assert_eq!(envois::place(&o, id(AUTRE)), Some(Place::Chaine(1)), "{de:?} {a:?}");
        }
    }
}

#[test]
fn a_level_switches_its_send_on_and_off() {
    let mut o = son(&projet());
    envois::enlever(&mut o, &[id(AUX)]);
    envois::niveau(&mut o, id(AUX), -80.0);
    assert!(envois::envoi(&o, id(AUX)).is_none(), "rien à créer pour du silence");
    envois::niveau(&mut o, id(AUX), 20.0);
    assert_eq!(envois::niveau_de(&o, id(AUX)), *envois::NIVEAU.end());
    envois::niveau(&mut o, id(AUX), -60.0);
    assert!(!envois::envoi(&o, id(AUX)).unwrap().enabled);
    envois::allumer(&mut o, id(AUX), true);
    assert!(!envois::vivant(&o, id(AUX)), "allumé au plus bas : rien ne passe");
}

#[test]
fn the_name_of_a_send_chain_is_its_couple() {
    let h = |a: u8, b: u8| envois::hote(id(a), id(b)).to_string();
    assert_eq!(h(1, 2), h(1, 2));
    let tous: std::collections::HashSet<_> = (0..40).flat_map(|a| (0..40).map(move |b| (a, b))).map(|(a, b)| h(a, b)).collect();
    assert_eq!(tous.len(), 1600);
    let h = h(1, 2);
    assert!(h.as_bytes()[14] == b'5' && b"89AB".contains(&h.as_bytes()[19]), "{h}");
}

#[test]
fn a_pasted_send_replaces_the_one_that_was_there() {
    let (d, mut ids) = (projet(), neuf());
    let mut de = son(&d);
    de.sends.iter_mut().for_each(|e| e.plugins = de.plugins.clone());
    envois::placer(&mut de, id(AUX), Place::Chaine(1), &mut ids);
    let copies = envois::copier(&de, &[id(AUX)]);
    let mut vers = son(&d);
    envois::niveau(&mut vers, id(AUX), 3.0);
    copies.iter().for_each(|c| c.coller(&mut vers, false, &mut ids));
    let e = envois::envoi(&vers, id(AUX)).unwrap();
    assert_eq!((e.level_db, e.plugins.len(), vers.sends.len()), (-4.0, 3, 2));
    assert!(e.plugins.iter().all(|p| de.plugins.iter().all(|q| q.id != p.id)), "ses plugins ont des identifiants neufs");
    assert_eq!(envois::place(&vers, id(AUX)), Some(Place::Chaine(1)));
    assert_eq!(vers.sends[0].aux_id, id(AUX), "au même rang");
}

/// M-MIX-21 : ce qu'un changement de stem rend impossible se demande ; coupé, l'envoi reste avec sa raison.
#[test]
fn moving_an_aux_to_another_stem_asks_before_cutting() {
    let d = projet();
    let apres = bus::affecter(&d, &[id(AUX)], id(VOIX)).unwrap();
    let bilan = routes::juger(Some(&d), &apres);
    assert!(bilan.question.is_some_and(|q| !q.boucle && q.coupes.len() == 1));
    let mut coupe = apres.clone();
    routes::couper(&mut coupe, &bilan.coupes);
    let o = son(&coupe);
    let e = envois::envoi(&o, id(AUX)).unwrap();
    assert_eq!((e.enabled, e.level_db, e.refusal.as_deref()), (false, -4.0, Some("outOfStem")));
    assert!(routes::juger(Some(&coupe), &coupe).question.is_none());
    // Supprimer l'aux ne demande rien : c'est voulu.
    let sans = objekat_edition::objets::enlever(&d, &[id(AUX)]);
    assert!(routes::juger(Some(&d), &sans).question.is_none());
}

/// Un geste refusé n'a jamais eu lieu, pas même pour « refaire ».
#[test]
fn a_refused_gesture_gives_back_what_could_be_redone() {
    let (mut d, mut h) = (projet(), Historique::default());
    let renommer = |d: &Document, nom: &str| bus::renommer(d, id(VOIX), nom);
    let un = renommer(&d, "un");
    h.faire(&mut d, un);
    let deux = renommer(&d, "deux");
    h.faire(&mut d, deux);
    h.annuler(&mut d, &mut Default::default());
    let avant = d.clone();
    h.commencer();
    for nom in ["trois", "quatre"] {
        let neuf = renommer(&d, nom);
        h.faire(&mut d, neuf);
    }
    h.reprendre(&mut d, &mut Default::default(), avant);
    assert_eq!((d.stems[1].name.as_str(), h.profondeur()), ("un", 1));
    assert!(h.refaire(&mut d, &mut Default::default()));
    assert_eq!(d.stems[1].name.as_str(), "deux");
}

#[test]
fn stems_keep_the_main_first() {
    let d = projet();
    let d = bus::ajouter(&d, id(3), "Or", 1, Largeur::Mono);
    let ordre = |d: &Document| d.stems.iter().map(|s| s.id).collect::<Vec<_>>();
    assert_eq!(ordre(&bus::deplacer(&d, id(3), 1)), [id(MAIN), id(3), id(VOIX)]);
    assert_eq!(ordre(&bus::deplacer(&d, id(MAIN), 2)), ordre(&d));
    assert_eq!(ordre(&bus::enlever(&d, id(MAIN))), ordre(&d));
    // Les objets d'un stem supprimé reviennent au Main.
    let d = bus::affecter(&d, &[id(20)], id(3)).unwrap();
    let sans = bus::enlever(&d, id(3));
    assert!(son(&sans).stem_id.is_none_or(|s| s == id(MAIN)));
    assert_eq!(bus::affecter(&d, &[id(99)], id(3)).err(), None::<Refus>);
}

#[test]
fn a_stem_leaves_by_the_main_by_a_pair_or_by_nothing() {
    for (mot, sortie) in [("main", Sortie::Main), ("none", Sortie::Aucune), ("3-4", Sortie::Paire(1))] {
        assert_eq!(Sortie::lire(mot), Some(sortie));
        let d = bus::sortir(&projet(), id(VOIX), sortie);
        assert_eq!(Sortie::de(&d.stems[1], false).mot(), mot);
    }
    assert!(["2-3", "0-1", "x", "1", ""].iter().all(|m| Sortie::lire(m).is_none()));
}

#[test]
fn only_senders_that_overlap_are_offered() {
    let mut d = projet();
    arbre::modifier(&mut d, id(AUTRE), |o| o.start_time = 4.0);
    let monde = routes::Monde::de(&d);
    let proposes: Vec<Id> = envois::proposes(&d, &monde, d.trouver(id(20)).unwrap()).iter().map(|o| o.id).collect();
    assert_eq!(proposes, [id(AUX)]);
    assert_eq!(envois::envoyeurs(&d, &monde, &[id(20), id(AUX)], id(AUX)).len(), 1);
}
