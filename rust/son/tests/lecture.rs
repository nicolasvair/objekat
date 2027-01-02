//! La lecture, sans carte : chaque bloc est demandé dès que la séance est prête. Elle doit donner le son d'un export, quel que soit le bloc.

use objekat_modele::Document;
use objekat_son::fichiers::{Ecrivain, Format};
use objekat_son::lecture::{Lecteur, Reglage, Sortie};
use objekat_son::plan::{Contexte, Plan};
use objekat_son::plugins::{Registre, a_un_rendu};
use objekat_son::rendu::{BLOC, jouer};
use objekat_son::sons::Sons;
use serde_json::{Value, json};
use std::alloc::{GlobalAlloc, Layout, System};
use std::cell::Cell;
use std::path::PathBuf;
use std::sync::Arc;
use std::sync::atomic::{AtomicU32, Ordering::Relaxed};

const SR: f64 = 48_000.0;

// Compte ce que demande le fil de la carte.
struct Compteur;
thread_local!(static SUR_LA_CARTE: Cell<bool> = const { Cell::new(false) });
static DEMANDES: AtomicU32 = AtomicU32::new(0);

fn noter() {
    if SUR_LA_CARTE.try_with(Cell::get).unwrap_or(false) {
        DEMANDES.fetch_add(1, Relaxed);
    }
}

unsafe impl GlobalAlloc for Compteur {
    unsafe fn alloc(&self, l: Layout) -> *mut u8 {
        noter();
        unsafe { System.alloc(l) }
    }
    unsafe fn dealloc(&self, p: *mut u8, l: Layout) {
        noter();
        unsafe { System.dealloc(p, l) }
    }
}

#[global_allocator]
static COMPTEUR: Compteur = Compteur;

struct Dossier(PathBuf);

impl Dossier {
    /// Deux sons : l'un entier en mémoire, l'autre mono et à une autre fréquence.
    fn neuf(nom: &str) -> Self {
        let d = std::env::temp_dir().join(format!("objekat-lecture-{}-{nom}", std::process::id()));
        std::fs::create_dir_all(&d).unwrap();
        for (nom, sr, graine) in [("a.wav", SR, 1.0), ("b.wav", 44_100.0, 2.0)] {
            let sinus = |f: f64| (0..(4.0 * sr) as usize).map(|i| (0.3 * (i as f64 * f / sr).sin()) as f32).collect::<Vec<_>>();
            let (mut g, mut dr) = (sinus(1900.0 * graine), sinus(3100.0 * graine));
            assert!(Ecrivain::ouvrir(&d.join(nom), Format::Wav, sr, 24, 0).unwrap().ecrire(&mut g, &mut dr));
        }
        Self(d)
    }

    fn son(&self, k: u32) -> PathBuf {
        self.0.join(if k.is_multiple_of(2) { "a.wav" } else { "b.wav" })
    }
}

impl Drop for Dossier {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

fn nom(i: u32) -> String {
    format!("{i:08X}-0000-4000-8000-{i:012X}")
}

const MAIN: u32 = 0xFFFF;
const STEM: u32 = 0xFFFE;

fn clip(d: &Dossier, i: u32, debut: f64, duree: f64) -> Value {
    json!({"id": nom(i), "startTime": debut, "duration": duree, "lane": i % 7, "volume": -6.0 + f64::from(i % 5), "pan": f64::from(i % 3) * 0.4 - 0.4,
        "fadeIn": 0.02, "fadeOut": 0.05,
        "kind": {"type": "clip", "filePath": d.son(i), "sourceOffset": 0.1, "fileDuration": 4.0, "speedRatio": if i % 4 == 3 { 1.25 } else { 1.0 }, "isReversed": i % 6 == 5}})
}

fn document(items: Vec<Value>) -> Document {
    let stem = |i, n: &str| json!({"id": nom(i), "name": n, "colorIndex": 0, "format": "stereo"});
    let texte = json!({"version": 62, "bpm": 120, "stems": [stem(MAIN, "Main"), stem(STEM, "Drums")], "items": items});
    Document::lire(texte.to_string().as_bytes()).unwrap()
}

/// Des objets, un groupe bouclé, un aux et un stem.
fn projet(d: &Dossier) -> Document {
    let mut items: Vec<Value> = (1..9).map(|i| clip(d, i, 0.17 * f64::from(i), 1.1)).collect();
    items[2]["stemID"] = json!(nom(STEM));
    items[3]["sends"] = json!([{"auxID": nom(40), "levelDb": -3.0, "enabled": true}]);
    items.push(
        json!({"id": nom(40), "startTime": 0, "duration": 3, "lane": 9, "volume": -2, "pan": 0.1, "kind": {"type": "aux"}}),
    );
    items.push(json!({"id": nom(50), "startTime": 1.0, "duration": 1.5, "lane": 8, "volume": 0, "pan": 0, "loopEnabled": true,
        "loopRangeStart": 0.0, "loopRangeEnd": 0.4, "kind": {"type": "group", "children": [clip(d, 51, 1.0, 0.3), clip(d, 52, 1.1, 0.3)]}}));
    document(items)
}

fn exporte(doc: &Document, de: i64, n: usize) -> [Vec<f32>; 2] {
    let contexte = Contexte { instances: Some(a_un_rendu(SR, BLOC)), ..Default::default() };
    let plan = Plan::de(doc, &Sons::default(), &contexte).unwrap();
    assert!(plan.laisses.is_empty() && plan.illisibles.is_empty(), "{:?}", plan.illisibles);
    let mut son = [vec![], vec![]];
    let rendre = |_: i64, g: &mut [f32], d: &mut [f32]| {
        son[0].extend_from_slice(g);
        son[1].extend_from_slice(d);
        true
    };
    assert!(jouer(Arc::new(plan), SR, de, n as i64, rendre));
    son
}

/// Une carte qui n'attend que la séance.
struct Banc {
    /// Comme dans l'app : ses instances durent d'un état du projet à l'autre.
    plugins: Registre,
    l: Lecteur,
    sortie: Sortie,
    bloc: usize,
    canaux: Vec<Vec<f32>>,
    complexe: bool,
}

impl Banc {
    fn neuf(bloc: usize, doc: &Document) -> Self {
        Self::sur(bloc, 1, false, doc)
    }

    fn sur(bloc: usize, paires: usize, complexe: bool, doc: &Document) -> Self {
        let (l, sortie) =
            Lecteur::nouveau(Reglage { frequence: SR, bloc, paires, fin: true }, Sons::default(), Arc::default(), || {});
        let mut b = Self { plugins: Registre::default(), l, sortie, bloc, canaux: vec![vec![0.0; bloc]; 2 * paires], complexe };
        b.suivre(doc);
        b.finir();
        b
    }

    fn suivre(&mut self, doc: &Document) {
        self.plugins.regler(SR, self.l.bloc_de_seance);
        self.plugins.suivre(doc);
        let (doc, complexe, jouees) = (doc.clone(), self.complexe, self.plugins.jouees());
        let instances: objekat_son::plan::Instances = Box::new(move |p, _| jouees.get(&p.id).cloned());
        self.l.suivre(move || (doc, Contexte { complexe, instances: Some(instances), ..Default::default() }));
    }

    fn tourner(&mut self, n: usize) {
        for _ in 0..n.div_ceil(self.bloc) {
            if self.l.mesures().horloge > 0 || self.l.a_jour() {
                assert!(self.sortie.attendre(), "the session stopped: {:?}", self.l.mesures());
            }
            let adresses: Vec<*mut f32> = self.canaux.iter_mut().map(|c| c.as_mut_ptr()).collect();
            SUR_LA_CARTE.set(true);
            unsafe { self.sortie.rappel(&adresses, self.bloc) };
            SUR_LA_CARTE.set(false);
        }
    }

    /// Jusqu'à ce que le dernier état donné s'entende.
    fn finir(&mut self) {
        let debut = std::time::Instant::now();
        while !self.l.a_jour() {
            self.tourner(self.bloc);
            std::thread::sleep(std::time::Duration::from_micros(200));
            assert!(debut.elapsed().as_secs() < 5, "never heard: {:?}", self.l.mesures());
        }
    }

    /// Ce que donne une lecture de `n` images depuis `de`.
    fn jouer(&mut self, de: f64, n: usize) -> [Vec<f32>; 2] {
        self.jouer_la_paire(0, de, n)
    }

    fn jouer_la_paire(&mut self, paire: usize, de: f64, n: usize) -> [Vec<f32>; 2] {
        assert!(!self.l.joue(), "the tape waits for a start");
        self.l.enregistrer(paire, 30.0);
        self.l.aller(de);
        self.l.jouer();
        while self.l.mesures().garde < n as i64 {
            self.tourner(4096);
        }
        self.l.arreter();
        self.tourner(8192);
        self.l.bande().map(|mut v| {
            v.truncate(n);
            v
        })
    }
}

fn pareils(a: &[Vec<f32>; 2], b: &[Vec<f32>; 2], quoi: &str) {
    for c in 0..2 {
        assert_eq!(a[c].len(), b[c].len(), "{quoi}");
        let faux = (0..a[c].len()).find(|i| a[c][*i].to_bits() != b[c][*i].to_bits());
        assert_eq!(faux.map(|i| (c, i, a[c][i], b[c][i])), None, "{quoi}: first difference");
    }
}

#[test]
fn playing_gives_the_sound_of_an_export_at_any_block() {
    let d = Dossier::neuf("blocs");
    let doc = projet(&d);
    for (de, n) in [(0.0, 130_000), (0.9, 60_000)] {
        let voulu = exporte(&doc, (de * SR) as i64, n);
        assert!(voulu[0].iter().any(|x| x.abs() > 0.2));
        for bloc in [64, 96, 256, 512, 1024] {
            let mut b = Banc::neuf(bloc, &doc);
            pareils(&b.jouer(de, n), &voulu, &format!("block {bloc} from {de}"));
            assert_eq!(b.l.mesures().manques, 0);
        }
    }
    assert_eq!(DEMANDES.load(Relaxed), 0, "the card's thread asked for memory");
}

#[test]
fn a_loop_comes_back_to_the_sample() {
    let d = Dossier::neuf("boucle");
    let doc = projet(&d);
    let mut b = Banc::neuf(128, &doc);
    let (a, z) = (24_000, 43_200);
    b.l.enregistrer(0, 30.0);
    b.l.aller(0.0);
    b.l.jouer();
    assert!(b.l.boucler(Some((a as f64 / SR, z as f64 / SR))));
    while b.l.mesures().garde < 100_000 {
        b.tourner(4096);
        assert!(b.l.tete() < z as i64);
    }
    let (lu, tout) = (b.l.bande(), exporte(&doc, 0, z));
    pareils(&lu.each_ref().map(|v| v[..z].to_vec()), &tout, "up to the end of the loop");
    // Au retour, un objet déjà commencé reprend en pleine matière ; passé ce moment, chaque tour est le même.
    let tour = |k: usize| lu.each_ref().map(|v| v[z + k * (z - a)..][..z - a].to_vec());
    pareils(&tour(1), &tour(0), "two turns");
    assert!(!b.l.boucler(Some((0.0, 0.1))), "a head past the end is not taken back");
}

#[test]
fn edited_while_it_plays_it_ends_up_as_if_opened_that_way() {
    let d = Dossier::neuf("gestes");
    let mut b = Banc::neuf(64, &projet(&d));
    b.l.aller(0.0);
    b.l.jouer();
    b.l.boucler(Some((0.0, 2.5)));
    let (mut graine, mut items) = (7u32, (1..9).map(|i| clip(&d, i, 0.17 * f64::from(i), 1.1)).collect::<Vec<_>>());
    let mut hasard = |n: u32| {
        graine = graine.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
        (graine >> 8) % n
    };
    for k in 0..1000 {
        let i = hasard(items.len() as u32) as usize;
        match hasard(6) {
            0 => items[i]["startTime"] = json!(f64::from(hasard(2000)) / 1000.0),
            1 => items[i]["volume"] = json!(f64::from(hasard(12)) - 10.0),
            2 => items[i]["isMuted"] = json!(hasard(2) == 0),
            3 if items.len() > 3 => _ = items.remove(i),
            4 => items.push(clip(&d, 100 + k, f64::from(hasard(2000)) / 1000.0, 0.6)),
            _ => items[i]["duration"] = json!(0.2 + f64::from(hasard(1000)) / 1000.0),
        }
        b.suivre(&document(items.clone()));
        b.tourner(hasard(1000) as usize);
    }
    b.finir();
    assert!(b.l.joue() && b.l.mesures().editions > 100, "{:?}", b.l.mesures());
    b.l.boucler(None);
    b.l.arreter();
    b.tourner(8192);
    let voulu = exporte(&document(items), 0, 120_000);
    pareils(&b.jouer(0.0, 120_000), &voulu, "after the edits");
    assert_eq!(DEMANDES.load(Relaxed), 0, "the card's thread asked for memory");
}

#[test]
fn an_edit_elsewhere_leaves_a_sound_alone() {
    let d = Dossier::neuf("ailleurs");
    let seul = vec![clip(&d, 2, 0.0, 3.5)];
    let voulu = exporte(&document(seul.clone()), 0, 96_000);
    let mut b = Banc::neuf(64, &document(seul.clone()));
    b.l.enregistrer(0, 30.0);
    b.l.aller(0.0);
    b.l.jouer();
    for k in 0..40 {
        // Loin après : rien de tout ça ne s'entend.
        let plus = (0..k % 5).map(|i| clip(&d, 200 + i, 20.0 + f64::from(k), 1.0));
        b.suivre(&document(seul.iter().cloned().chain(plus).collect()));
        // À la vitesse d'une carte, ou presque : chaque état a le temps d'arriver, même sur une machine lente.
        while !b.l.a_jour() && b.l.mesures().garde < 90_000 {
            b.tourner(64);
            std::thread::sleep(std::time::Duration::from_millis(1));
        }
    }
    while b.l.mesures().garde < 96_000 {
        b.tourner(4096);
    }
    pareils(&b.l.bande().map(|v| v[..96_000].to_vec()), &voulu, "untouched");
    assert!(b.l.mesures().editions > 5, "{:?}", b.l.mesures());
}

/// Le stem et le Main, chacun sa sortie et sa latence ; un objet du stem envoie aussi vers un aux du Main.
fn sortis(d: &Dossier, main: (Value, i64), stem: (Value, i64)) -> Document {
    let mut items: Vec<Value> = (1..9).map(|i| clip(d, i, 0.17 * f64::from(i), 1.1)).collect();
    for i in [1, 2, 5] {
        items[i]["stemID"] = json!(nom(STEM));
    }
    items[2]["sends"] = json!([{"auxID": nom(40), "levelDb": -3.0, "enabled": true}]);
    items.push(
        json!({"id": nom(40), "startTime": 0, "duration": 3, "lane": 9, "volume": -2, "pan": 0.1, "kind": {"type": "aux"}}),
    );
    let bus = |i, n: &str, (paire, latence): (Value, i64)| {
        json!({"id": nom(i), "name": n, "colorIndex": 0, "format": "stereo", "routeToMain": paire == "main" || i == MAIN,
            "outputPair": if paire.is_number() { paire } else { Value::Null }, "latency": latence})
    };
    let texte = json!({"version": 62, "bpm": 120, "stems": [bus(MAIN, "Main", main), bus(STEM, "Drums", stem)], "items": items});
    Document::lire(texte.to_string().as_bytes()).unwrap()
}

fn ecart(a: &[Vec<f32>; 2], b: &[Vec<f32>; 2]) -> f32 {
    a.iter().zip(b).flat_map(|(a, b)| a.iter().zip(b)).map(|(a, b)| (a - b).abs()).fold(0.0, f32::max)
}

#[test]
fn outputs_and_latencies_move_no_sample() {
    let d = Dossier::neuf("etages");
    let deux = |b: &mut Banc, n| [0, 1].map(|k| b.jouer_la_paire(k, 0.0, n));
    let n = 60_000;
    let voulu = deux(&mut Banc::sur(64, 2, false, &sortis(&d, (json!(0), 512), (json!(1), 512))), n);
    assert!(voulu.iter().all(|p| p[0].iter().any(|x| x.abs() > 0.1)));
    for (main, stem) in [(64, 2048), (2048, 0), (256, 1024), (512, 512)] {
        let mut b = Banc::sur(64, 2, true, &sortis(&d, (json!(0), main), (json!(1), stem)));
        for (k, p) in deux(&mut b, n).iter().enumerate() {
            // Un son relu à une autre fréquence compte sa place depuis le début du bloc : d'un bloc à l'autre, le dernier bit peut changer.
            let ecart = ecart(p, &voulu[k]);
            assert!(ecart < 1e-6, "Main {main}, stem {stem}, pair {k}: {ecart}");
        }
        assert_eq!(b.l.mesures().manques, 0);
        // La paire que la carte n'a pas : le stem se tait, le Main garde la sienne.
        let mut b = Banc::sur(64, 1, true, &sortis(&d, (json!(3), main), (json!(1), stem)));
        let ecart = ecart(&b.jouer(0.0, n), &voulu[0]);
        assert!(ecart < 1e-6, "a pair the card does not have: {ecart}");
    }
    let tout = exporte(&sortis(&d, (json!(0), 512), (json!("main"), 512)), 0, n);
    pareils(&exporte(&sortis(&d, (json!(0), 64), (json!(1), 2048)), 0, n), &tout, "an export keeps every stem");
    assert_eq!(DEMANDES.load(Relaxed), 0, "the card's thread asked for memory");
}

#[test]
fn outputs_and_latencies_changed_while_it_plays() {
    let d = Dossier::neuf("bascules");
    let choix = |k: u32| [json!("main"), json!(0), json!(1), Value::Null][k as usize].clone();
    let (mut b, mut graine) = (Banc::sur(64, 2, false, &sortis(&d, (json!(0), 512), (json!("main"), 512))), 5u32);
    let mut hasard = |n: u32| {
        graine = graine.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
        (graine >> 8) % n
    };
    b.l.aller(0.0);
    b.l.jouer();
    b.l.boucler(Some((0.0, 2.5)));
    let (mut doc, mut avant) = (None, 0);
    for k in 0..200 {
        b.complexe = hasard(4) > 0;
        let latence = |n| if n == 0 { 0 } else { 32i64 << n };
        let (main, stem) = ((json!(hasard(2)), latence(hasard(7))), (choix(hasard(4)), latence(hasard(7))));
        let neuf = sortis(&d, main, stem);
        b.suivre(&neuf);
        doc = Some(neuf);
        if k % 3 == 0 {
            b.finir();
        }
        b.tourner(hasard(3000) as usize);
        let m = b.l.mesures();
        assert!(m.horloge > avant && b.l.joue());
        avant = m.horloge;
    }
    b.finir();
    let m = b.l.mesures();
    assert!(m.sauts > 20 && m.editions > 20 && m.manques == 0, "{m:?}");
    b.l.boucler(None);
    b.l.arreter();
    b.tourner(8192);
    let doc = doc.unwrap();
    let mut neuf = Banc::sur(64, 2, b.complexe, &doc);
    for k in 0..2 {
        pareils(&b.jouer_la_paire(k, 0.0, 60_000), &neuf.jouer_la_paire(k, 0.0, 60_000), "after the changes");
    }
    assert_eq!(DEMANDES.load(Relaxed), 0, "the card's thread asked for memory");
}

#[test]
fn a_silent_stop_sleeps_and_any_gesture_wakes_it() {
    let d = Dossier::neuf("sommeil");
    let doc = projet(&d);
    let voulu = exporte(&doc, 0, 60_000);
    let mut b = Banc::neuf(128, &doc);
    for _ in 0..3 {
        b.tourner(2 * SR as usize + 8192);
        // La carte va ici bien plus vite que le temps : la séance s'endort un peu après.
        let (debut, mut avant) = (std::time::Instant::now(), -1);
        while std::mem::replace(&mut avant, b.l.mesures().horloge) != avant {
            b.tourner(8192);
            std::thread::sleep(std::time::Duration::from_millis(2));
            assert!(debut.elapsed().as_secs() < 5, "never sleeps");
        }
        pareils(&b.jouer(0.0, 60_000), &voulu, "after a sleep");
        b.tourner(2 * SR as usize + 8192);
        b.suivre(&doc);
        b.finir();
    }
}

/// Un effet d'Objekat ; `etat` : ses attributs.
fn effet(i: u32, quoi: &str, etat: &str) -> Value {
    json!({"id": nom(i), "name": quoi, "manufacturer": "", "identifier": quoi, "formatName": "TracktionInternal", "isEnabled": true,
        "stateXML": format!("<PLUGIN type=\"{quoi}\" {etat}/>")})
}

fn courbe(plugin: u32, reglage: &str, points: &[(f64, f64)]) -> Value {
    let points: Vec<Value> = points.iter().map(|(t, v)| json!({"t": t, "v": v, "c": 0.3})).collect();
    json!({"param": {"type": "plugin", "pluginKey": nom(plugin), "paramID": reglage}, "points": points})
}

/// Des plugins partout où il peut y en avoir, des retards et des courbes compris.
fn garni(d: &Dossier) -> Document {
    let mut items: Vec<Value> = (1..6).map(|i| clip(d, i, 0.17 * f64::from(i), 1.1)).collect();
    items[0]["plugins"] =
        json!([effet(1001, "4bandEq", "loFreq=\"200\" loGain=\"9\""), effet(1002, "latencyTester", "time=\"0.0213\"")]);
    items[1]["plugins"] = json!([effet(1003, "latencyTester", "time=\"0.01\""), effet(1004, "lowpass", "frequency=\"900\"")]);
    items[1]["automation"] = json!([courbe(1004, "frequency", &[(0.0, 300.0), (1.0, 9000.0)])]);
    items[2]["stemID"] = json!(nom(STEM));
    items[3]["sends"] = json!([{"auxID": nom(40), "levelDb": -3.0, "enabled": true, "plugins": [effet(1005, "lowpass", "")]}]);
    let voies =
        json!({"voices": [[effet(1007, "latencyTester", "time=\"0.003\"")], [effet(1008, "4bandEq", "midGain1=\"-9\"")]]});
    items[4]["plugins"] =
        json!([{"id": nom(1006), "name": "//", "manufacturer": "", "identifier": "", "formatName": "", "rack": voies}]);
    items
        .push(json!({"id": nom(40), "startTime": 0, "duration": 3, "lane": 9, "volume": -2, "pan": 0.1, "kind": {"type": "aux"},
        "plugins": [effet(1009, "delay", "length=\"60\"")]}));
    items.push(json!({"id": nom(50), "startTime": 1.0, "duration": 1.5, "lane": 8, "volume": 0, "pan": 0, "loopEnabled": true,
        "loopRangeStart": 0.0, "loopRangeEnd": 0.4, "plugins": [effet(1010, "lowpass", "")],
        "automation": [courbe(1010, "frequency", &[(0.0, 8000.0), (1.4, 200.0)])],
        "kind": {"type": "group", "children": [clip(d, 51, 1.0, 0.3), clip(d, 52, 1.1, 0.3)]}}));
    document(items)
}

/// Un compresseur mené par `source`.
fn mene(i: u32, source: u32) -> Value {
    let mut c = effet(i, "compressor", "threshold=\"0.01\" ratio=\"0.95\" attack=\"1\" release=\"40\"");
    c["sidechain"] = json!({"sourceID": nom(source)});
    c
}

/// Des clés dans tous les sens : d'un objet, d'un stem à l'autre, de ce qui a du retard vers ce qui n'en a pas, depuis une branche.
fn a_cles(d: &Dossier) -> Document {
    let mut items: Vec<Value> = (1..6).map(|i| clip(d, i, 0.17 * f64::from(i), 1.1)).collect();
    items[0]["plugins"] = json!([mene(1101, 2), mene(1102, 3)]);
    items[1]["plugins"] = json!([effet(1103, "latencyTester", "time=\"0.0213\"")]);
    items[2]["stemID"] = json!(nom(STEM));
    items[2]["plugins"] = json!([effet(1104, "latencyTester", "time=\"0.004\""), mene(1105, 4), mene(1106, 4)]);
    let voies = json!({"voices": [[mene(1108, STEM)], [effet(1109, "latencyTester", "time=\"0.007\"")]]});
    items[4]["plugins"] =
        json!([{"id": nom(1107), "name": "//", "manufacturer": "", "identifier": "", "formatName": "", "rack": voies}]);
    document(items)
}

#[test]
fn keys_play_like_in_an_export() {
    let d = Dossier::neuf("cles");
    let (doc, n) = (a_cles(&d), 90_000);
    let voulu = exporte(&doc, 0, n);
    let mut sans = doc.clone();
    sans.items.iter_mut().for_each(|o| {
        std::sync::Arc::make_mut(o).plugins.iter_mut().for_each(|p| p.sidechain = None);
    });
    assert!(ecart(&exporte(&sans, 0, n), &voulu) > 0.01, "the keys are heard");
    for bloc in [64, 1024] {
        pareils(&Banc::neuf(bloc, &doc).jouer(0.0, n), &voulu, &format!("block {bloc}"));
    }
    // D'un étage à l'autre, par un anneau.
    assert!(ecart(&Banc::sur(64, 1, true, &doc).jouer(0.0, n), &voulu) < 1e-5);
}

#[test]
fn plugins_play_like_in_an_export() {
    let d = Dossier::neuf("plugins");
    let (doc, n) = (garni(&d), 130_000);
    let voulu = exporte(&doc, 0, n);
    assert!(voulu[0].iter().any(|x| x.abs() > 0.1));
    for bloc in [64, 480, 1024] {
        let mut b = Banc::neuf(bloc, &doc);
        pareils(&b.jouer(0.0, n), &voulu, &format!("block {bloc}"));
        assert_eq!(b.l.mesures().manques, 0);
    }
    // Chaque bus à son bloc, plus gros que celui de la carte ou plus petit : des images bougent d'un cheveu, aucune ne se déplace.
    let mut b = Banc::sur(64, 1, true, &doc);
    assert!(ecart(&b.jouer(0.0, n), &voulu) < 1e-5);
}

#[test]
fn plugins_edited_while_they_play() {
    let d = Dossier::neuf("plugins-gestes");
    let mut graine = 11u32;
    let mut hasard = |n: u32| {
        graine = graine.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
        (graine >> 8) % n
    };
    let mut items: Vec<Value> = (1..6).map(|i| clip(&d, i, 0.2 * f64::from(i), 1.1)).collect();
    items.iter_mut().for_each(|o| (o["plugins"], o["automation"]) = (json!([]), json!([])));
    let mut b = Banc::neuf(64, &document(items.clone()));
    b.l.aller(0.0);
    b.l.jouer();
    b.l.boucler(Some((0.0, 2.0)));
    for k in 0..600 {
        let (o, f) = (&mut items[hasard(5) as usize], f64::from(200 + hasard(5000)));
        let la = o["plugins"].as_array().unwrap().len() as u32;
        match hasard(8) {
            6 if la < 4 => o["plugins"].as_array_mut().unwrap().push(mene(3000 + k, 1 + hasard(5))),
            0 if la < 4 => {
                let (quoi, etat) = match hasard(4) {
                    0 => ("latencyTester", format!("time=\"{}\"", f / 400_000.0)),
                    1 => ("4bandEq", format!("midFreq1=\"{f}\" midGain1=\"-9\"")),
                    _ => ("lowpass", format!("frequency=\"{f}\"")),
                };
                o["plugins"].as_array_mut().unwrap().push(effet(2000 + k, quoi, &etat));
            }
            1 if la > 0 => _ = o["plugins"].as_array_mut().unwrap().remove(hasard(la) as usize),
            2 if la > 0 => {
                let p = &mut o["plugins"][hasard(la) as usize];
                p["isEnabled"] = json!(p["isEnabled"] == false);
            }
            // Un autre réglage, et pour un retard une autre latence.
            3 if la > 0 => {
                let p = &mut o["plugins"][hasard(la) as usize];
                let quoi = p["identifier"].as_str().unwrap().to_owned();
                p["stateXML"] =
                    json!(format!("<PLUGIN type=\"{quoi}\" frequency=\"{f}\" time=\"{}\" loGain=\"5\"/>", f / 400_000.0));
            }
            4 if la > 0 => {
                let id = o["plugins"][hasard(la) as usize]["id"].as_str().unwrap().to_owned();
                let i = u32::from_str_radix(&id[..8], 16).unwrap();
                o["automation"] = json!([courbe(i, "frequency", &[(0.0, f), (0.8, 5000.0)])]);
            }
            5 => o["automation"] = json!([]),
            _ => o["startTime"] = json!(f / 4000.0),
        }
        b.suivre(&document(items.clone()));
        b.tourner(hasard(1000) as usize);
    }
    b.finir();
    assert!(b.l.joue() && b.l.mesures().editions > 50, "{:?}", b.l.mesures());
    b.l.boucler(None);
    b.l.arreter();
    b.tourner(16384);
    // Un compresseur garde son enveloppe d'un arrêt à l'autre : au bit près, sans eux.
    let doc = document(items.clone());
    assert!(ecart(&b.jouer(0.0, 100_000), &exporte(&doc, 0, 100_000)) < 1e-2, "with the keys");
    items.iter_mut().for_each(|o| o["plugins"].as_array_mut().unwrap().retain(|p| p["identifier"] != "compressor"));
    let doc = document(items);
    b.suivre(&doc);
    b.finir();
    pareils(&b.jouer(0.0, 100_000), &exporte(&doc, 0, 100_000), "after the edits");
    assert_eq!(DEMANDES.load(Relaxed), 0, "the card's thread asked for memory");
}
