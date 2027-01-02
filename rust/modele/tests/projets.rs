//! L'aller-retour (docs/portage/lot-1.md, points 3 et 5) : rien ne se perd, et un vieux projet devient ce que l'app Swift en fait.

use objekat_modele::anciens::{Gain, Rapport, convertir};
use objekat_modele::document::{FORMAT, Refus, ReglagesExport};
use objekat_modele::image::{EffetImage, Lut, RackImage};
use objekat_modele::objet::*;
use objekat_modele::{Document, Id, Stem, courbes, midi, notice};
use serde_json::{Value, json};
use std::collections::BTreeSet;
use std::path::{Path, PathBuf};

fn racine() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../..")
}

fn projet(nom: &str) -> Value {
    let f = racine().join(format!("tools/fixtures/projets/{nom}.objekat"));
    serde_json::from_slice(&std::fs::read(&f).unwrap_or_else(|e| panic!("{}: {e}", f.display()))).unwrap()
}

/// Sans la limite de profondeur de `serde_json`.
fn relire(texte: &str) -> Value {
    let mut lecteur = serde_json::Deserializer::from_str(texte);
    lecteur.disable_recursion_limit();
    serde::Deserialize::deserialize(&mut lecteur).unwrap()
}

fn neuf() -> impl FnMut() -> Id {
    let mut n = 0u8;
    move || {
        n += 1;
        Id::v4([0xee, n, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, n])
    }
}

fn ouvrir(v: &Value) -> (Document, Rapport) {
    let mut doc = Document::lire(v.to_string().as_bytes()).unwrap();
    let rapport = convertir(&mut doc, &mut neuf());
    (doc, rapport)
}

/// Ce que devient un projet ouvert puis enregistré, sans sa notice.
fn aller_retour(v: &Value) -> Value {
    let mut v = relire(&ouvrir(v).0.texte());
    v.as_object_mut().unwrap().remove("_readme");
    v
}

fn comparer(ici: &str, a: &Value, b: &Value, out: &mut Vec<String>) {
    match (a, b) {
        (Value::Object(a), Value::Object(b)) => {
            for k in a.keys().chain(b.keys().filter(|k| !a.contains_key(*k))) {
                comparer(&format!("{ici}/{k}"), a.get(k).unwrap_or(&Value::Null), b.get(k).unwrap_or(&Value::Null), out);
            }
        }
        (Value::Array(a), Value::Array(b)) if a.len() == b.len() => {
            a.iter().zip(b).enumerate().for_each(|(i, (a, b))| comparer(&format!("{ici}/{i}"), a, b, out));
        }
        (Value::Number(x), Value::Number(y)) if x == y || (x.as_f64() == y.as_f64() && (x.is_f64() || y.is_f64())) => {}
        _ if a == b => {}
        _ => out.push(format!("{ici}: {a} -> {b}")),
    }
}

#[track_caller]
fn pareils(attendu: &Value, obtenu: &Value) {
    let mut out = vec![];
    comparer("", attendu, obtenu, &mut out);
    assert!(out.is_empty(), "{} différences\n{}", out.len(), out.join("\n"));
}

/// Un champ et une valeur d'une version future, dans chaque objet JSON, jusque dans les dictionnaires.
fn futur(v: &mut Value) {
    match v {
        Value::Object(o) => {
            o.values_mut().for_each(futur);
            o.insert("XX_futur".into(), json!({"grand": 9007199254740993u64, "petit": 0.1, "liste": [1, null, "é\"\\"]}));
        }
        Value::Array(l) => l.iter_mut().for_each(futur),
        _ => {}
    }
}

#[test]
fn a_complete_project_comes_back_whole() {
    let v = projet("complet");
    pareils(&v, &aller_retour(&v));
}

#[test]
fn an_unknown_field_survives_at_every_level() {
    let mut v = projet("complet");
    futur(&mut v);
    let r = aller_retour(&v);
    pareils(&v, &r);
    pareils(&r, &aller_retour(&r));
}

#[test]
fn an_unreadable_value_is_kept_and_the_default_plays() {
    let mut v = projet("complet");
    let mots = [
        "/items/0/channelMode",
        "/items/0/fadeInCurve",
        "/items/0/colorHex",
        "/items/0/stemID",
        "/items/0/plugins/0/inputTrimDb",
        "/items/1/tuningRole",
        "/items/1/kind/children/0/mpe",
        "/items/0/automation/0",
        "/items/0/plugins/1",
        "/items/0/sends/0",
        "/stems/1/latency",
        "/gridMode",
        "/items/0/kind/speedRatio",
        "/markerLanes/0/markers/0",
        "/comments/0",
        "/items/1/kind/children/0/kind/notes/1",
        "/recordInputs/names/1",
        "/inputChains/groups/0/inputs/0",
        "/objectDefinitions/0/closeMode",
        "/exportPrefs/folder",
        "/imageSynoptics/0",
    ];
    for m in mots {
        match v.pointer_mut(m) {
            Some(x) => *x = json!({"futur": [m]}),
            None if m.ends_with("tuningRole") || m.ends_with("latency") => {
                let (ou, cle) = m.rsplit_once('/').unwrap();
                v.pointer_mut(ou).unwrap()[cle] = json!({"futur": [m]});
            }
            None => panic!("{m}"),
        }
    }
    let (doc, _) = ouvrir(&v);
    assert_eq!(
        (doc.items[0].channel_mode, doc.items[0].stem_id, doc.items[0].clip().unwrap().speed_ratio),
        (Canaux::Stereo, None, 1.0)
    );
    assert_eq!(doc.items[0].plugins.len(), 5);
    pareils(&v, &aller_retour(&v));
}

#[test]
fn an_unknown_type_does_not_close_the_project() {
    let mut v = projet("complet");
    v["version"] = json!(FORMAT + 1);
    v["_readme"] = json!(["la notice de demain"]);
    v["items"][7]["kind"] = json!({"type": "futur", "x": 1});
    v["items"][1]["kind"]["children"][1]["kind"] = json!({"type": "clip", "sansFichier": true});
    v["items"][0]["automation"][1]["param"] = json!({"type": "futur", "auxID": "pas un id"});
    v["items"].as_array_mut().unwrap().insert(2, json!({"pas": "un objet"}));
    let (doc, _) = ouvrir(&v);
    assert!(matches!(doc.items[7].kind, Genre::Inconnu(_)));
    // Un format plus récent garde son numéro et sa notice (L1-3).
    let r: Value = serde_json::from_str(&doc.texte()).unwrap();
    pareils(&v, &r);
}

#[test]
fn what_nothing_names_goes_unless_something_unknown_names_it() {
    let mut v = projet("complet");
    let perdu =
        json!({"id": "000000AA-0000-4000-8000-0000000000AA", "name": "Perdu", "colorIndex": 1, "plugins": [], "isEnabled": true});
    v["fxLinks"].as_array_mut().unwrap().push(perdu);
    assert_eq!(aller_retour(&v)["fxLinks"].as_array().unwrap().len(), 1);
    v["items"][4]["futur"] = json!({"lien": "000000aa-0000-4000-8000-0000000000aa"});
    assert_eq!(aller_retour(&v)["fxLinks"].as_array().unwrap().len(), 2);
}

/// Un identifiant créé à l'ouverture, et la couleur tirée avec lui, ne se comparent pas.
fn anonymer(v: &mut Value, connus: &str) {
    if let Value::Object(o) = v {
        if o.get("id").and_then(Value::as_str).is_some_and(|id| !connus.contains(id)) {
            o["id"] = json!("neuf");
            o.remove("colorIndex");
        }
        if let Some(Value::String(s)) = o.get_mut("stateXML") {
            let corps = s.split_once("?>").map_or(s.as_str(), |(_, r)| r).trim().replace("&#233;", "é");
            *s = corps; // JUCE ajoute un en-tête XML ; l'app Rust rend le texte du fichier
        }
    }
    match v {
        Value::Object(o) => o.values_mut().for_each(|v| anonymer(v, connus)),
        Value::Array(l) => l.iter_mut().for_each(|v| anonymer(v, connus)),
        _ => {}
    }
}

#[test]
fn old_formats_become_what_the_swift_app_makes_of_them() {
    for n in [25, 31, 42, 56, 59, 61] {
        let v = projet(&format!("format-{n}"));
        let mut attendu = projet(&format!("format-{n}.attendu"));
        for ajout in ["viewport", "leftPanel"] {
            attendu.as_object_mut().unwrap().remove(ajout); // l'app Swift écrit sa vue, l'app Rust n'invente rien
        }
        let mut obtenu = aller_retour(&v);
        // Écrits par l'app Swift même quand le vieux fichier ne les avait pas ; l'absence veut dire la même chose.
        let connus = v.to_string();
        anonymer(&mut attendu, &connus);
        anonymer(&mut obtenu, &connus);
        let mut out = vec![];
        comparer("", &attendu, &obtenu, &mut out);
        assert!(out.is_empty(), "format {n}:\n{}", out.join("\n"));
        pareils(&obtenu, &{
            let mut r = aller_retour(&aller_retour(&v));
            anonymer(&mut r, &connus);
            r
        });
    }
}

#[test]
fn sends_that_may_sound_different_are_told() {
    let noms =
        |n: &str| ouvrir(&projet(n)).1.envois_changes.iter().map(|i| i.to_string()[..8].to_owned()).collect::<Vec<_>>().join(" ");
    assert_eq!(noms("format-42"), "00000068");
    assert_eq!(noms("format-56"), "00000064 00000069");
    assert_eq!(noms("format-59"), "");
    assert_eq!(ouvrir(&projet("format-25")).1.commentaires_orphelins, 1);
}

// test_session_format_gate.swift
#[test]
fn the_formats_we_open() {
    let lire = |t: &str| Document::lire(t.as_bytes()).map(|d| d.version);
    assert_eq!(lire(r#"{"version":24,"items":[]}"#), Err(Refus::TropAncien(24)));
    assert_eq!(lire(r#"{"version":1}"#), Err(Refus::TropAncien(1)));
    assert_eq!(lire(r#"{"version":25,"items":[]}"#), Ok(25));
    assert_eq!(lire(r#"{"version":99,"items":[]}"#), Ok(99));
    assert_eq!(lire(r#"{"version":99}"#), Err(Refus::PlusRecent(99)));
    for casse in ["", "{", "[]", "{}", r#"{"version":61}"#, r#"{"items":[]}"#, "\u{1}"] {
        assert!(matches!(lire(casse), Err(Refus::Illisible(_))), "{casse}");
    }
}

#[test]
fn an_empty_project_is_readable_and_explained() {
    let doc = Document::vide(Id::v4([7; 16]));
    let v: Value = serde_json::from_str(&doc.texte()).unwrap();
    assert_eq!(v["_readme"].as_array().unwrap().len(), notice::lignes().len());
    assert_eq!((&v["version"], &v["stems"][0]["name"], &v["items"]), (&json!(FORMAT), &json!("Main"), &json!([])));
}

/// Cent groupes l'un dans l'autre : ni la lecture ni l'écriture ne débordent de la pile d'un fil ordinaire (2 Mo).
#[test]
fn deep_groups_fit_in_the_stack() {
    let mut o = json!({"type": "aux"});
    let objet = |kind: Value| json!({"id": "00000001-0000-4000-8000-000000000001", "startTime": 0, "duration": 1, "lane": 0, "volume": 0, "pan": 0, "fadeIn": 0, "fadeOut": 0, "isMuted": false, "plugins": [], "kind": kind});
    let groupe = |kind: Value| {
        let mut g = objet(kind);
        g["groupType"] = json!("audio");
        g
    };
    o = json!({"type": "group", "children": [objet(o)], "isExpanded": true});
    for _ in 1..100 {
        o = json!({"type": "group", "children": [groupe(o)], "isExpanded": true});
    }
    let v = json!({"version": FORMAT, "items": [groupe(o)], "tempo": 120, "timeSigNumerator": 4, "timeSigDenominator": 4, "gridMode": "Time", "snapEnabled": true,
        "stems": [{"id": "00000002-0000-4000-8000-000000000001", "name": "Main", "colorIndex": 0, "format": "stereo", "plugins": [], "routeToMain": true, "muted": false}]});
    pareils(&v, &aller_retour(&v));
    let doc = ouvrir(&v).0;
    assert_eq!(objekat_modele::montre::lignes(&doc).len(), 101);
}

// test_legacy_gain_migration.swift : les fichiers des vieux consolidés
#[test]
fn old_trims_become_gain_stages() {
    use objekat_modele::anciens::trims_25_objet;
    use objekat_modele::json::{Json, lire, valider};
    let v = json!({"id": "00000001-0000-4000-8000-000000000001", "startTime": 0, "duration": 1, "lane": 0, "volume": 0, "pan": 0,
        "chainInGainDb": -3.5, "chainOutGainDb": 0, "plugins": [
          {"id": "00000002-0000-4000-8000-000000000001", "name": "Bac", "manufacturer": "", "identifier": "", "formatName": "",
           "fxBlock": {"linkID": "00000003-0000-4000-8000-000000000001", "plugins": [], "local": {"isEnabled": true, "gainDb": 30, "pan": 0.5, "muted": false}}}],
        "automation": [{"param": {"type": "chainInGain"}, "points": [{"t": 0, "v": 0, "c": 0}, {"t": 1, "v": 48, "c": 0}]},
                       {"param": {"type": "chainOutGain"}, "points": [{"t": 0, "v": -24, "c": 0}]},
                       {"param": {"type": "chainOutGain"}, "points": []}],
        "automationTouch": [{"type": "chainInGain"}],
        "kind": {"type": "aux"}});
    let mut o: Objet = lire(valider(v.to_string().as_bytes()).unwrap()).unwrap();
    let r = trims_25_objet(&mut o, &mut neuf());
    assert_eq!((r.trims, r.sorties, r.courbes, r.bornes), (2, 1, 2, 2));
    assert_eq!(o.plugins.iter().map(|p| p.name.as_str()).collect::<Vec<_>>(), ["Gain", "Bac", "Gain"]);
    assert_eq!(Gain::lu(&o.plugins[0]), Some(Gain { db: -3.5, pan: 0.0, muet: false }));
    let bac = o.plugins[1].fx_block.as_ref().unwrap();
    assert_eq!(Gain::lu(&bac.plugins[0]), Some(Gain { db: 24.0, pan: 0.5, muet: false }));
    assert!(bac.plugins[0].link_group_id.is_some());
    assert_eq!(o.automation.len(), 2);
    assert_eq!(o.automation[0].points.iter().map(|p| p.v).collect::<Vec<_>>(), [0.5, 1.0]);
    let entree = o.plugins[0].id;
    assert_eq!(o.automation_touch[0].parametre(), courbes::Parametre::Plugin(entree, "gain"));
    let mut texte = String::new();
    o.ecrire(&mut texte);
    assert!(!texte.contains("chainInGain") && !texte.contains("\"gainDb\":30"));
}

// test_manual_link_migration.swift
#[test]
fn a_link_outside_a_bin_goes_and_a_bin_keeps_its_own() {
    let mut n = 0;
    let mut plugin = |liens: Value| {
        n += 1;
        let mut p = json!({"id": format!("00000A{n:02}-0000-4000-8000-000000000001"), "name": "EQ", "manufacturer": "F", "identifier": "eq", "formatName": "AudioUnit", "isEnabled": true});
        p.as_object_mut().unwrap().extend(liens.as_object().unwrap().clone());
        p
    };
    let (g, d) = ("000000AA-0000-4000-8000-000000000001", "000000BB-0000-4000-8000-000000000001");
    let bac = json!({"fxBlock": {"linkID": d, "plugins": [plugin(json!({"linkGroupID": d}))]}});
    let bac = plugin(bac);
    let bloc =
        json!({"rack": {"voices": [[plugin(json!({"linkGroupID": g}))], [plugin(json!({"detachedLinkGroupID": g})), bac]]}});
    let bloc = plugin(bloc);
    let mut v = projet("format-31");
    v["items"][0]["plugins"] = json!([plugin(json!({"linkGroupID": g})), bloc]);
    v["items"][0]["automation"] = json!([]);
    let r = aller_retour(&v).to_string();
    assert!(!r.contains(g), "un lien manuel est resté");
    assert!(r.contains(&format!("\"linkGroupID\":\"{d}\"")));
}

// test_record_inputs_codable.swift, test_input_chains_codable.swift
#[test]
fn an_impossible_input_reads_as_absent_and_a_bad_chain_goes_alone() {
    let v = projet("complet");
    let entree = |e: Value| {
        let mut v = v.clone();
        v["items"][1]["recordInput"] = e;
        let doc = ouvrir(&v).0;
        pareils(&v, &aller_retour(&v)); // ignorée, mais gardée
        doc.items[1].record_input.as_ref().map(midi::Entree::cle)
    };
    assert_eq!(entree(json!({"first": 2, "count": 1})).as_deref(), Some("3"));
    assert_eq!(entree(json!({"first": 0, "count": 2})).as_deref(), Some("1-2"));
    assert_eq!(entree(json!({"first": 0, "count": 5})), None);
    assert_eq!(entree(json!({"first": -1, "count": 1})), None);

    let hote = "000000CC-0000-4000-8000-000000000001";
    let mut w = v.clone();
    w["inputChains"] = json!({"audio": {"3": {"hostID": hote, "plugins": [v["items"][0]["plugins"][0]]}, "4": {"nonsense": true}, "5": {"hostID": hote, "plugins": []}},
        "midi": {"k": {"hostID": hote, "input": {"id": "k", "name": "Keys"}, "plugins": "x"}}});
    let r = &aller_retour(&w)["inputChains"];
    assert_eq!(r["audio"].as_object().unwrap().keys().collect::<Vec<_>>(), ["3", "4"]); // la chaîne vide s'en va, l'illisible reste
    assert_eq!(r["midi"]["k"]["plugins"], "x");
}

// test_consolidate_format26.swift
#[test]
fn an_instance_keeps_its_own_mix() {
    let def = "000000DD-0000-4000-8000-000000000001";
    let mut v = projet("format-25");
    let clip = json!({"id": "000000DE-0000-4000-8000-000000000001", "startTime": 0, "duration": 4, "lane": 0, "volume": -12, "pan": -0.25, "isMuted": false,
        "definitionID": def, "independentAttrs": 3, "kind": {"type": "clip", "filePath": "samples/consolidate/kick.wav"}});
    v["items"].as_array_mut().unwrap().push(clip);
    v["objectDefinitions"] = json!([{"id": def, "name": "Kick", "wave": "kick.wav", "volume": -6, "pan": 0.3, "isMuted": true}]);
    let doc = ouvrir(&v).0;
    let o = doc.items.last().unwrap();
    assert_eq!((o.volume, o.pan, o.is_muted), (-12.0, -0.25, false));
    let d = &doc.object_definitions[0];
    assert_eq!((d.revision, d.was_group, d.root_is_content, d.depends_on.len()), (0, false, false, 0));
}

// test_plugin_id_uniqueness.swift, pour ce qui est de détecter
#[test]
fn a_plugin_id_carried_twice_is_told_and_left_as_it_is() {
    use objekat_modele::{doublons, montre::Mots};
    let mut v = projet("complet");
    let mots = Mots::de("fr");
    assert_eq!(doublons::chercher(&ouvrir(&v).0, &mots), []);
    v["stems"][0]["plugins"] = json!([v["items"][0]["plugins"][0]]);
    let d = doublons::chercher(&ouvrir(&v).0, &mots);
    assert_eq!(d.len(), 1);
    let lieux: Vec<_> = d[0].sites.iter().map(|s| (s.est_stem, s.chemin.as_str())).collect();
    assert_eq!(lieux, [(false, "items[0].plugins[0]"), (true, "stems[0].plugins[0]")]);
    let texte = doublons::rapport("/a b.objekat", &d);
    assert!(
        texte.contains("File: /a b.objekat\n") && texte.contains("   KEEP  object") && texte.contains("   FIX   stem \"Main\"")
    );
    pareils(&v, &aller_retour(&v));
}

/// Un groupe déplié pousse ce qui est sous lui ; fermé, ses enfants ne sont pas là.
#[test]
fn rows_open_under_an_open_group() {
    let objet = |n: u8, lane: i64, kind: Value| json!({"id": format!("000000{n:02}-0000-4000-8000-000000000001"), "startTime": 0, "duration": 1, "lane": lane, "volume": 0, "pan": 0, "kind": kind});
    let groupe = |ouvert: bool| {
        let enfants = json!([objet(2, 0, json!({"type": "aux"})), objet(3, 2, json!({"type": "aux"}))]);
        let items = json!([
            objet(1, 0, json!({"type": "group", "children": enfants, "isExpanded": ouvert})),
            objet(4, 1, json!({"type": "aux"}))
        ]);
        let doc = ouvrir(&json!({"version": FORMAT, "items": items})).0;
        objekat_modele::montre::lignes(&doc)
            .iter()
            .map(|l| (l.objet.id.to_string()[6..8].to_owned(), l.affichee, l.ouvre, l.profondeur))
            .collect::<Vec<_>>()
    };
    let attendu = |l: &[(&str, i64, i64, usize)]| l.iter().map(|(i, a, o, p)| (i.to_string(), *a, *o, *p)).collect::<Vec<_>>();
    assert_eq!(groupe(false), attendu(&[("01", 0, 0, 0), ("04", 1, 0, 0)]));
    assert_eq!(groupe(true), attendu(&[("01", 0, 4, 0), ("02", 1, 0, 1), ("03", 3, 0, 1), ("04", 5, 0, 0)]));
}

// Couverture : un champ oublié ici serait gardé sans bruit comme un inconnu, donc jamais compris.

/// Les clés d'un type Swift : celles de ses `CodingKeys` (la n-ième de ses listes).
fn cles_swift(fichier: &str, genre: &str, rang: usize) -> BTreeSet<String> {
    let texte = std::fs::read_to_string(racine().join("objekat").join(fichier)).unwrap();
    let debut = texte.find(&format!("{genre}:")).unwrap_or_else(|| panic!("{genre} dans {fichier}"));
    let mut reste = &texte[debut..];
    for _ in 0..=rang {
        reste = reste.split_once("CodingKey {").expect("CodingKeys").1;
    }
    let liste = reste.split_once('}').unwrap().0;
    let sans_notes: Vec<&str> = liste.lines().map(|l| l.split("//").next().unwrap()).collect();
    let cle = |c: &str| match c.split_once('=') {
        Some((_, mot)) => mot.trim().trim_matches('"').to_owned(),
        None => c.trim().to_owned(),
    };
    sans_notes.join(" ").split("case ").flat_map(|c| c.split(',')).map(cle).filter(|c| !c.is_empty()).collect()
}

#[test]
fn every_key_of_the_swift_app_is_known_here() {
    let objet = "SoundObject/SoundObject.swift";
    let marqueur = "SoundObject/Marker.swift";
    let entrees = "SoundObject/RecordInputs.swift";
    let toutes: [(&str, &str, usize, &[&[&str]]); 23] = [
        ("EditViewModel/EditViewModel+Types.swift", "struct ProjectDocument", 0, &[Document::CLES]),
        (objet, "struct SoundObject", 0, &[Clip::CLES, Groupe::CLES, Aux::CLES, Midi::CLES]),
        (objet, "struct SoundObject", 1, &[Objet::CLES]),
        (objet, "struct ObjectPlugin", 0, &[Plugin::CLES]),
        (objet, "struct AuxSend", 0, &[Envoi::CLES]),
        (objet, "struct MidiNote", 0, &[midi::Note::CLES]),
        (objet, "struct Stem", 0, &[Stem::CLES]),
        ("SoundObject/FXLink.swift", "struct FXLink", 0, &[Lien::CLES]),
        ("SoundObject/FXLink.swift", "struct FXLinkOutput", 0, &[SortieBac::CLES]),
        ("SoundObject/FXLink.swift", "struct FXLinkBlock", 0, &[Bac::CLES]),
        ("SoundObject/ConsolidateDefinition.swift", "struct ConsolidateDefinition", 0, &[Consolide::CLES]),
        ("SoundObject/Automation.swift", "enum ParamRef", 0, &[courbes::Cible::CLES]),
        ("SoundObject/FadeCurve.swift", "struct FadeCurve", 0, &[courbes::Fondu::CLES]),
        (marqueur, "struct Marker", 0, &[courbes::Marqueur::CLES]),
        (marqueur, "struct MarkerLane", 0, &[courbes::Rangee::CLES]),
        (marqueur, "struct TimelineComment", 0, &[courbes::Commentaire::CLES]),
        ("SoundObject/MidiExpressions.swift", "struct MidiExpressionLane", 0, &[midi::Expression::CLES]),
        (entrees, "struct RecordInputsConfig", 0, &[midi::ReglagesEntrees::CLES]),
        (entrees, "struct MidiInputRef", 0, &[midi::EntreeMidi::CLES]),
        ("SoundObject/InputChains.swift", "struct InputGroup", 0, &[midi::GroupeEntrees::CLES]),
        ("SoundObject/InputChains.swift", "struct InputChains", 0, &[midi::ChainesEntrees::CLES]),
        ("SoundObject/InputChains.swift", "struct MidiInputChain", 0, &[midi::ChaineMidi::CLES]),
        ("Shared/VideoTimeMap.swift", "struct VideoEffect", 0, &[EffetImage::CLES, EffetImage::GARDEES]),
    ];
    // Les formats 61 et 62 viennent de `main` ; le Swift de cette branche est resté au 60 (lot 2, L2-1).
    let d_apres = ["tempoMap", "ownTempo", "countedIn", "groupType", "instrumentSlots"];
    for (fichier, genre, rang, ici) in toutes {
        let ici = ici.iter().flat_map(|l| l.iter()).filter(|c| !d_apres.contains(c));
        let ici: BTreeSet<String> = ici.map(|c| c.to_string()).collect();
        assert_eq!(cles_swift(fichier, genre, rang), ici, "{genre}");
    }
}

/// Chaque clé connue est dans au moins un des projets d'essai : sans quoi les essais ci-dessus ne diraient rien d'elle.
#[test]
fn every_known_key_is_in_a_test_project() {
    fn cles(v: &Value, out: &mut BTreeSet<String>) {
        match v {
            Value::Object(o) => o.iter().for_each(|(k, v)| {
                out.insert(k.clone());
                cles(v, out);
            }),
            Value::Array(l) => l.iter().for_each(|v| cles(v, out)),
            _ => {}
        }
    }
    let mut la = BTreeSet::new();
    for n in ["complet", "format-25", "format-31", "format-42", "format-56", "format-61"] {
        cles(&projet(n), &mut la);
    }
    // Les trims du format 25 ont leur propre essai.
    la.extend(["chainInGainDb", "chainOutGainDb", "_readme"].map(String::from));
    let types: [&[&str]; 42] = [
        Document::CLES,
        Stem::CLES,
        ReglagesExport::CLES,
        ReglagesExport::GARDEES,
        Objet::CLES,
        Clip::CLES,
        Groupe::CLES,
        Aux::CLES,
        Midi::CLES,
        Plugin::CLES,
        Rack::CLES,
        Cle::CLES,
        Repere::CLES,
        ChoixCanal::CLES,
        Bac::CLES,
        SortieBac::CLES,
        Envoi::CLES,
        Longueur::CLES,
        SourceAra::CLES,
        Lien::CLES,
        Consolide::CLES,
        Dependance::CLES,
        courbes::Cible::CLES,
        courbes::Courbe::CLES,
        courbes::Point::CLES,
        courbes::Fondu::CLES,
        courbes::Marqueur::CLES,
        courbes::Rangee::CLES,
        courbes::Commentaire::CLES,
        midi::Note::CLES,
        midi::Expression::CLES,
        midi::RefSequence::CLES,
        midi::Sequence::CLES,
        midi::Entree::CLES,
        midi::EntreeMidi::CLES,
        midi::ReglagesEntrees::CLES,
        midi::ChainesEntrees::CLES,
        midi::ChaineAudio::CLES,
        midi::ChaineMidi::CLES,
        midi::GroupeEntrees::CLES,
        EffetImage::CLES,
        RackImage::CLES,
    ];
    let absentes: Vec<_> = types.into_iter().chain([Lut::CLES]).flatten().filter(|c| !la.contains(**c)).collect();
    assert!(absentes.is_empty(), "{absentes:?}");
}
