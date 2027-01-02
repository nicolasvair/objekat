//! La lecture, sans carte : chaque bloc est demandé dès que la séance est prête. Elle doit donner le son d'un export, quel que soit le bloc.

use objekat_modele::Document;
use objekat_son::fichiers::{Ecrivain, Format};
use objekat_son::lecture::{Lecteur, Reglage, Sortie};
use objekat_son::plan::{Contexte, Plan};
use objekat_son::rendu::jouer;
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
    let plan = Plan::de(doc, &Sons::default(), &Contexte::default()).unwrap();
    assert!(plan.illisibles.is_empty(), "{:?}", plan.illisibles);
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
    l: Lecteur,
    sortie: Sortie,
    bloc: usize,
    canaux: [Vec<f32>; 2],
}

impl Banc {
    fn neuf(bloc: usize, doc: &Document) -> Self {
        let (l, sortie) = Lecteur::nouveau(Reglage { frequence: SR, bloc, paires: 1, fin: true }, Sons::default(), || {});
        let mut b = Self { l, sortie, bloc, canaux: [vec![0.0; bloc], vec![0.0; bloc]] };
        b.suivre(doc);
        b.finir();
        b
    }

    fn suivre(&mut self, doc: &Document) {
        let doc = doc.clone();
        self.l.suivre(|| (doc, Contexte::default()));
    }

    fn tourner(&mut self, n: usize) {
        for _ in 0..n.div_ceil(self.bloc) {
            if self.l.mesures().horloge > 0 || self.l.a_jour() {
                assert!(self.sortie.attendre(), "the session stopped: {:?}", self.l.mesures());
            }
            let adresses = [self.canaux[0].as_mut_ptr(), self.canaux[1].as_mut_ptr()];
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
        assert!(!self.l.joue(), "the tape waits for a start");
        self.l.enregistrer(0, 30.0);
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
