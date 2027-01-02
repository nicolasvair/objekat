//! Un fichier que le projet lit a changé sur le disque (M-PRJ-12) : il est relu sans rien demander, hors annulation, et le projet n'est
//! pas marqué modifié. Regardé à l'ouverture et au retour dans un onglet ; pendant la lecture ou un export, après.

use crate::commands::{Answer, done};
use crate::fichiers::mesurer;
use crate::session::Session;
use objekat_api::{Command, Param, Params, Registry, Undo};
use objekat_edition::{arbre, fichiers};
use serde_json::{Value, json};
use std::collections::{HashMap, HashSet};
use std::path::Path;
use std::time::{Duration, Instant, SystemTime};

/// Deux retours dans l'app plus proches que ça n'en font qu'un.
const REBOND: Duration = Duration::from_secs(2);

/// Ce qui dit qu'un fichier est resté le même. Sans date : on ne connaît que la taille notée dans le projet.
#[derive(Clone, Copy, PartialEq)]
pub struct Identite {
    taille: u64,
    date: Option<SystemTime>,
}

pub type Connus = HashMap<String, Identite>;

#[derive(Default)]
pub struct Modifies {
    /// Vus par n'importe quel projet de ce lancement : la lecture garde les sons de l'un à l'autre.
    vus: Connus,
    /// Un regard remis à plus tard.
    attend: bool,
    dernier: Option<Instant>,
    compte: Compte,
}

#[derive(Default)]
struct Compte {
    regards: u64,
    fichiers: u64,
    secondes: f64,
    relus: u64,
    relecture: f64,
    remis: u64,
}

fn identite(chemin: &str) -> Option<Identite> {
    let m = Path::new(chemin).metadata().ok().filter(|m| m.is_file())?;
    Some(Identite { taille: m.len(), date: m.modified().ok() })
}

/// Ce qui empêche de relire maintenant.
fn empeche(s: &Session) -> Option<&'static str> {
    if s.ecoute.joue { Some("transport") } else { s.export.is_some().then_some("export") }
}

/// Ce qu'on avait remis, si c'est le moment.
pub fn reprendre(s: &mut Session) {
    if s.modifies.attend && empeche(s).is_none() {
        regarder(s, "deferred");
    }
}

pub fn regarder(s: &mut Session, raison: &str) -> Value {
    let mut dit = json!({"reason": raison, "scanned": 0, "changed": [], "reloaded_paths": [], "reloaded_objects": 0, "ara_skipped": 0,
        "unreadable": [], "deferred_by": null, "skipped": null});
    if let Some(quoi) = empeche(s) {
        (s.modifies.attend, s.modifies.compte.remis) = (true, s.modifies.compte.remis + 1);
        dit["deferred_by"] = json!(quoi);
        return dit;
    }
    let _ = s.project.suivre_le_dossier();
    if raison == "foreground" && s.modifies.dernier.is_some_and(|d| d.elapsed() < REBOND) {
        dit["skipped"] = json!("anti_bounce");
        return dit;
    }
    s.modifies.attend = false;
    // L'app écrit elle-même dans samples/sources, et les sons des consolidés.
    let a_nous = s.project.chemin.as_deref().and_then(Path::parent).map(|d| d.join("samples/sources"));
    let (mut chemins, mut pris, mut tailles) = (vec![], HashSet::new(), HashMap::new());
    s.project.doc.parcourir(&mut |o| {
        let Some(c) = o.clip().filter(|c| !c.file_path.is_empty() && o.definition_id.is_none() && !o.est_image()) else { return };
        if a_nous.as_ref().is_some_and(|d| Path::new(&c.file_path).starts_with(d)) {
            return;
        }
        if pris.insert(c.file_path.clone()) {
            chemins.push(c.file_path.clone());
        }
        if let Some(t) = o.file_size.and_then(|t| u64::try_from(t).ok()) {
            tailles.entry(c.file_path.clone()).or_insert(t);
        }
    });
    if chemins.is_empty() {
        dit["skipped"] = json!("no_files");
        return dit;
    }
    let debut = Instant::now();
    s.modifies.dernier = Some(debut);
    let la: Vec<(String, Identite)> = chemins.iter().filter_map(|c| Some((c.clone(), identite(c)?))).collect();
    let compte = &mut s.modifies.compte;
    (compte.regards, compte.fichiers) = (compte.regards + 1, compte.fichiers + chemins.len() as u64);
    compte.secondes += debut.elapsed().as_secs_f64();

    let debut = Instant::now();
    let (mut changes, mut relus, mut illisibles, mut objets, mut melodyne) = (vec![], vec![], vec![], 0, 0);
    for (chemin, neuf) in la {
        let note = || tailles.get(&chemin).map(|t| Identite { taille: *t, date: None });
        let avant = s.project.connus.get(&chemin).or_else(|| s.modifies.vus.get(&chemin)).copied().or_else(note);
        let change = avant.is_some_and(|a| a.taille != neuf.taille || (a.date.is_some() && a.date != neuf.date));
        if change {
            changes.push(chemin.clone());
            // Pris pendant qu'on l'écrit encore : on le reverra changé la fois suivante.
            let Ok(source) = mesurer(&chemin) else {
                illisibles.push(chemin);
                continue;
            };
            let mut ids = vec![];
            s.project.doc.parcourir(&mut |o| {
                if o.definition_id.is_none() && !o.est_image() && o.clip().is_some_and(|c| c.file_path == chemin) {
                    // Melodyne perdrait ses retouches.
                    if o.ara_source.is_some() { melodyne += 1 } else { ids.push(o.id) }
                }
            });
            s.ecoute.sons.oublier(&chemin);
            s.project.doc = arbre::chaque(&s.project.doc, &ids, |o| fichiers::recaler(o, &source));
            objets += ids.len();
            relus.push(chemin.clone());
        }
        s.project.connus.insert(chemin.clone(), neuf);
        s.modifies.vus.insert(chemin, neuf);
    }
    if !relus.is_empty() {
        s.modifies.compte.relus += relus.len() as u64;
        s.modifies.compte.relecture += debut.elapsed().as_secs_f64();
        s.ecoute.donne = None;
        s.moved_on_here();
    }
    (dit["scanned"], dit["changed"], dit["reloaded_paths"]) = (json!(chemins.len()), json!(changes), json!(relus));
    (dit["reloaded_objects"], dit["ara_skipped"], dit["unreadable"]) = (json!(objets), json!(melodyne), json!(illisibles));
    dit
}

pub fn all() -> Vec<Command<Session>> {
    vec![
        Command {
            name: "files.check_changes",
            summary: "Asks the disk whether any source file the project names has changed (size or modification time) since it was last seen, and reloads those that did — silently, once per path: the engine re-reads the file, every object on it is rebuilt with its window fitted to the new length. Outside the undo history, the project is not made dirty. Answers what it did; when the moment is not good (playback, an export) it answers `deferred_by` and redoes the scan when that clears. FOR TESTS: the app runs this itself on opening and on returning to a tab; counters in perf.waveforms (`file_change_*`).",
            params: &[Param {
                name: "reason",
                kind: "string",
                required: false,
                doc: "`api` (default) or `foreground` — the latter goes through the 2 s anti-bounce like the real trigger.",
            }],
            undo: Undo::None,
            run: |s, _, p| {
                let raison = if p.opt_str("reason")? == Some("foreground") { "foreground" } else { "api" };
                done(regarder(s, raison))
            },
        },
        Command {
            name: "perf.waveforms",
            summary: "The counters of the files found changed on disk (`file_change_*`). The waveforms' own come with the timeline's drawing.",
            params: &[Param { name: "reset", kind: "bool", required: false, doc: "Zero the counters first (default false)." }],
            undo: Undo::None,
            run: compter,
        },
        Command {
            name: "waveform.preload",
            summary: "Computes the waveforms of every file the project names. `available: false`: this instance draws none.",
            params: &[],
            undo: Undo::None,
            run: |_, _, _| done(json!({"available": false, "paths": 0})),
        },
    ]
}

fn compter(s: &mut Session, _: &Registry<Session>, p: &Params) -> Answer {
    if p.opt_bool("reset")? == Some(true) {
        s.modifies.compte = Compte::default();
    }
    let c = &s.modifies.compte;
    done(
        json!({"in_flight": 0, "file_change_scans": c.regards, "file_change_stats": c.fichiers, "file_change_stat_seconds": c.secondes,
        "file_change_reloads": c.relus, "file_change_reload_seconds": c.relecture, "file_change_deferred": c.remis}),
    )
}
