//! Un projet rendu de bout en bout : fichier lu, graphe, moteur, fichier écrit. Le même son que l'app Swift se vérifie sur Mac (meme_son.py).

use objekat_modele::Document;
use objekat_son::fichiers::{Ecrivain, Format, Lecteur};
use objekat_son::plan::{Contexte, Plan};
use objekat_son::rendu::{Demande, Echec, exporter};
use objekat_son::sons::Sons;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::sync::atomic::AtomicBool;

const SR: f64 = 48000.0;

struct Dossier(PathBuf);

impl Dossier {
    fn neuf(nom: &str) -> Self {
        let d = std::env::temp_dir().join(format!("objekat-son-{}-{nom}", std::process::id()));
        std::fs::create_dir_all(&d).unwrap();
        Self(d)
    }
}

impl Drop for Dossier {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

/// Trois sinus, sous la coupure du filtre de lecture : il passe toujours, et enlève ce qui est au-dessus de 23 kHz.
fn matiere(n: usize, graine: u32) -> Vec<f32> {
    let sinus = |i: usize, f: f64| (i as f64 * f * std::f64::consts::TAU / SR).sin();
    let un = |i| 0.15 * [220.0, 3_100.0, 15_000.0].map(|f| sinus(i, f + 7.0 * f64::from(graine))).iter().sum::<f64>();
    // Ce qu'un fichier de 24 bits rend tel quel : sous la moitié, JUCE arrondit juste.
    (0..n).map(|i| ((un(i) * 8_388_608.0).round() / 8_388_608.0) as f32).collect()
}

fn ecrire(f: &Path, format: Format, sons: &[Vec<f32>; 2]) {
    let [mut g, mut d] = sons.clone();
    assert!(Ecrivain::ouvrir(f, format, SR, 24, 0).unwrap().ecrire(&mut g, &mut d));
}

fn lire(f: &Path) -> [Vec<f32>; 2] {
    let mut l = Lecteur::ouvrir(f).unwrap();
    let n = l.fiche.images as usize;
    let (mut g, mut d) = (vec![0.0; n], vec![0.0; n]);
    assert!(l.lire(0, &mut [&mut g, &mut d]));
    [g, d]
}

/// Un son posé à `debut`, de `duree` secondes.
fn projet(son: &Path, debut: f64, duree: f64) -> Document {
    let n = |i: u32| format!("000000{i:02X}-0000-4000-8000-0000000000{i:02X}");
    let texte = serde_json::json!({"version": 62, "bpm": 120, "stems": [{"id": n(1), "name": "Main", "colorIndex": 0, "format": "stereo"}],
        "items": [{"id": n(2), "startTime": debut, "duration": duree, "lane": 0, "volume": 0, "pan": 0,
            "kind": {"type": "clip", "filePath": son, "sourceOffset": 0, "fileDuration": duree, "speedRatio": 1, "isReversed": false}}]});
    Document::lire(texte.to_string().as_bytes()).unwrap()
}

fn demande(a: f64, format: Format) -> Demande {
    Demande { de: 0.0, a, frequence: SR, format, bits: 24, tramage: false, queues: false }
}

fn rendre(doc: &Document, vers: &Path, d: &Demande) -> Result<(), Echec> {
    let plan = Plan::de(doc, &Sons::default(), &Contexte::default()).unwrap();
    assert_eq!((plan.noeuds.len(), plan.sons.len()), (2, 1), "the Main and its object, {:?}", plan.illisibles);
    exporter(Arc::new(plan), vers, d, &AtomicBool::new(false))
}

#[test]
fn a_bare_sound_goes_through_untouched() {
    let d = Dossier::neuf("nu");
    let source = [matiere(96_000, 1), matiere(96_000, 2)];
    for (format, nom) in [(Format::Wav, "wav"), (Format::Flac, "flac")] {
        let (son, rendu) = (d.0.join(format!("son.{nom}")), d.0.join(format!("rendu.{nom}")));
        ecrire(&son, format, &source);
        assert!(lire(&son) == source, "{nom}: written then read");
        rendre(&projet(&son, 0.5, 2.0), &rendu, &demande(3.0, format)).unwrap();
        let [g, dr] = lire(&rendu);
        assert_eq!(g.len(), 144_000);
        for (r, s) in [(&g, &source[0]), (&dr, &source[1])] {
            assert!(r[..24_000].iter().chain(&r[120_000..]).all(|x| *x == 0.0), "{nom}: silence around");
            // Le filtre prend la mesure du son sur quelques centaines d'images : les bords coupés net n'y sont pas comparables.
            let ecart = r[25_000..119_000].iter().zip(&s[1_000..95_000]).map(|(a, b)| (a - b).abs()).fold(0.0, f32::max);
            assert!(ecart < 1e-5, "{nom}: same samples, {ecart}");
        }
    }
}

#[test]
fn a_whole_project_stops_where_its_sound_does() {
    let d = Dossier::neuf("fin");
    let (son, rendu) = (d.0.join("son.wav"), d.0.join("rendu.wav"));
    let source = [matiere(48_000, 3), matiere(48_000, 4)];
    ecrire(&son, Format::Wav, &source);
    // L'objet continue après la fin de son fichier : ce silence est du contenu, il reste.
    for (duree, images) in [(1.0, 48_000), (1.25, 60_000)] {
        rendre(&projet(&son, 0.0, duree), &rendu, &Demande { queues: true, ..demande(duree, Format::Wav) }).unwrap();
        assert_eq!(lire(&rendu)[0].len(), images, "{duree} s");
    }
}

#[test]
fn a_stopped_render_leaves_no_file() {
    let d = Dossier::neuf("arret");
    let (son, rendu) = (d.0.join("son.wav"), d.0.join("rendu.wav"));
    ecrire(&son, Format::Wav, &[matiere(4800, 5), matiere(4800, 6)]);
    let plan = Plan::de(&projet(&son, 0.0, 0.1), &Sons::default(), &Contexte::default()).unwrap();
    let bilan = exporter(Arc::new(plan), &rendu, &demande(60.0, Format::Wav), &AtomicBool::new(true));
    assert_eq!(bilan, Err(Echec::Arrete));
    assert!(!rendu.exists());
}
