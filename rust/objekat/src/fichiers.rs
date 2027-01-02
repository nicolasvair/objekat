//! Les fichiers du projet : importer un dossier, lâcher des fichiers, en lire un autre, retrouver ceux qui manquent. Noms, textes et
//! réponses de l'app Swift.

use crate::commands::{Answer, done, identifiant};
use crate::gestes::{mauvais, refus_motive};
use crate::objets::impossible;
use crate::places::{atelier, choix};
use crate::session::Session;
use objekat_api::{Code, Command, Error, Param, Params, Registry, Undo};
use objekat_edition::fichiers::{self, Dossier, Entree, Faute, Mode, SONS, Source, Substitution, Trouve, nom};
use objekat_edition::place::{Cibles, aimanter};
use objekat_edition::{Refus, tempo};
use objekat_modele::{Document, Genre, Id, Objet, montre};
use objekat_systeme::disques::lister;
use serde_json::{Value, json};
use std::collections::{HashMap, HashSet, VecDeque};
use std::path::Path;

type R = Registry<Session>;

/// Ce qu'un dossier importé garde, sur tous les systèmes : un fichier que celui-ci ne sait pas lire reste à sa place, muet.
const SONORES: [&str; 8] = ["wav", "aif", "aiff", "mp3", "m4a", "flac", "caf", "ogg"];
/// Fichiers mesurés à la fois.
const A_LA_FOIS: usize = 8;
/// Ce que la recherche dans un dossier ouvre au plus.
const DOSSIERS: usize = 4000;

pub fn all() -> Vec<Command<Session>> {
    const DE: Param = Param { name: "from", kind: "string", required: true, doc: "The path as the session names it." };
    vec![
        Command {
            name: "object.import_folder",
            summary: "Imports a FOLDER as one folded group named after it, the hierarchy kept: one lane per audio file and per sub-folder (each sub-folder a folded sub-group), always recursive, hidden files and packages ignored, folders with no audio left out. Returns the tree of ids.",
            params: &[
                Param { name: "path", kind: "string", required: true, doc: "Path of the folder." },
                Param {
                    name: "lane",
                    kind: "int",
                    required: false,
                    doc: "Target display lane (default 0). Inside an OPEN group's band, the group is laid in it, like a drop there.",
                },
                Param { name: "start", kind: "number", required: false, doc: "Start, in seconds (default 0)." },
                Param {
                    name: "mode",
                    kind: "string",
                    required: false,
                    doc: "'stacked' (default): same start, one lane per file and per sub-folder. 'sequential': one lane, end to end — the drop's ⌘.",
                },
            ],
            undo: Undo::Bus,
            run: importer,
        },
        Command {
            name: "debug.file_drop",
            summary: "DEBUG. The RELEASE of a file drop, with no mouse: files and folders, from the Finder or from the library alike. `lane` is the DISPLAY row under the cursor, `start` the instant (seconds; snapped only when `snap` is given), `mode` 'stacked' (default: one lane each) or 'sequential' (one lane, end to end). `insert_row` = let go in the GAP before that display row: the files are INSERTED there (the lanes below go down by the number of lanes the batch takes, nothing is overwritten); `lane` is then ignored. Answers `refused`, `insert` — `{group|null, lane, lane_before, count, boundary}`, or null when the insertion does not apply and the normal drop was done instead — and `placed`: each object laid down with its `lane` (in its own frame), its display `row`, its `start` and its `parent`. ONE undo point per call (none when refused).",
            params: &[
                Param {
                    name: "paths",
                    kind: "array<string>",
                    required: true,
                    doc: "Files and/or folders, in the order dropped.",
                },
                Param { name: "lane", kind: "int", required: false, doc: "Display row under the cursor (default 0)." },
                Param { name: "start", kind: "number", required: false, doc: "Start, in seconds (default 0)." },
                Param { name: "mode", kind: "string", required: false, doc: "'stacked' (default) or 'sequential'." },
                Param {
                    name: "snap",
                    kind: "bool",
                    required: false,
                    doc: "Snap `start` the way the release does (grid + marks), the project's snap forced to this value. Absent = `start` is taken as is.",
                },
                Param {
                    name: "insert_row",
                    kind: "int",
                    required: false,
                    doc: "Insert BEFORE this display row (the gap between two lanes) instead of dropping on a lane; `lane` is then ignored.",
                },
            ],
            undo: Undo::Handled,
            run: lacher,
        },
        Command {
            name: "object.replace_source",
            summary: "Points one clip at another file. The DELIBERATE gesture — 'I have re-edited that sound outside' — so it never propagates to anything else, and it works whether or not the current file is missing. Its window is fitted to the new file: the offset slides back if it is shorter, and the length is cut only if the file is shorter than the window itself. Refused on an instance of a consolidated object, which reads its definition's wave and would be put back at the next bake. A picture (the image of an imported video) is not ported yet.",
            params: &[
                Param { name: "id", kind: "uuid", required: true, doc: "Target clip." },
                Param { name: "path", kind: "string", required: true, doc: "Path to the file to read from now on." },
            ],
            undo: Undo::Handled,
            run: remplacer,
        },
        Command {
            name: "project.relink_path",
            summary: "Repairs a missing path: every object naming 'from' is rebuilt on 'to', in ONE undo point. With propagate=true, the prefix substitution this pair teaches is applied to the other missing paths as well, and ONLY to those it resolves onto a file that really exists — relinking onto the wrong file is worse than leaving it missing, since a missing file says so and a wrong one simply plays. Answers how many objects and how many paths were mended, the substitution learned (null if the pair teaches nothing generalisable), and what is still missing. See project.relink_preview to read all that before changing anything.",
            params: &[
                DE,
                Param { name: "to", kind: "string", required: true, doc: "The file to read it from now on." },
                Param {
                    name: "propagate",
                    kind: "bool",
                    required: false,
                    doc: "Also apply the learned substitution to the other missing paths it resolves (default false).",
                },
            ],
            undo: Undo::Handled,
            run: retrouver,
        },
        Command {
            name: "project.relink_preview",
            summary: "What repairing 'from' with 'to' would teach, and what else that would mend. Changes NOTHING and touches no undo: it returns the prefix substitution the pair teaches (null when nothing generalisable comes out of it) and the other MISSING paths it resolves onto a file that exists, each with where it would go and how many objects it carries.",
            params: &[DE, Param { name: "to", kind: "string", required: true, doc: "The file it would be read from." }],
            undo: Undo::None,
            run: prevoir,
        },
        Command {
            name: "project.relink_folder",
            summary: "Sweeps a folder and repairs every missing path whose FILE NAME is found in it, in ONE undo point. Homonyms are settled by the size recorded when the clip was laid down, best candidate first, and a path with no match is simply left missing. The walk is BOUNDED (eight levels below the folder, four thousand directories at most). Finding nothing is a legitimate answer, not an error.",
            params: &[Param { name: "folder", kind: "string", required: true, doc: "Folder to sweep." }],
            undo: Undo::Handled,
            run: fouiller,
        },
    ]
}

// Mesurer

/// Ce qu'un fichier dit de lui ; une erreur dit pourquoi il ne se lit pas.
pub fn mesurer(chemin: &str) -> Result<Source, String> {
    let p = Path::new(chemin);
    let f = objekat_son::fichiers::fiche(p)?;
    let taille = p.metadata().ok().and_then(|m| i64::try_from(m.len()).ok());
    Ok(Source { chemin: chemin.into(), duree: Some(f.images as f64 / f.frequence), canaux: f.canaux as u32, taille })
}

/// La même chose, d'un fichier qu'on pose de toute façon.
fn sonder(chemin: &str) -> Source {
    mesurer(chemin).unwrap_or_else(|_| {
        let taille = Path::new(chemin).metadata().ok().and_then(|m| i64::try_from(m.len()).ok());
        Source { chemin: chemin.into(), taille, ..Source::default() }
    })
}

fn sonder_tous(sources: &mut [&mut Source]) {
    let paquet = sources.len().div_ceil(A_LA_FOIS).max(1);
    std::thread::scope(|fils| {
        for part in sources.chunks_mut(paquet) {
            fils.spawn(move || part.iter_mut().for_each(|s| **s = sonder(&s.chemin)));
        }
    });
}

// Un dossier

fn sonore(nom: &str) -> bool {
    let fin = Path::new(nom).extension().unwrap_or_default().to_string_lossy().to_lowercase();
    SONORES.contains(&&*fin)
}

/// Le dossier, ses sons mesurés, et combien de dossiers trop profonds en avaient.
fn lire_le_dossier(chemin: &str) -> Result<(Dossier, usize), Faute> {
    let montrer = |d: &str| {
        let dedans = lister(Path::new(d)).ok()?.into_iter();
        Some(dedans.map(|e| Trouve { nom: e.nom, chemin: e.chemin.to_string_lossy().into(), dossier: e.dossier }).collect())
    };
    let (mut d, omis) = Dossier::lire(nom(chemin), chemin, &montrer, &sonore)?;
    sonder_tous(&mut d.sons_mut());
    Ok((d, omis))
}

fn mode(p: &Params) -> Result<Mode, Error> {
    let dit = p.opt_str("mode")?.unwrap_or("stacked");
    let faute = format!("unknown mode '{dit}' (expected 'stacked' or 'sequential')");
    Ok(choix(p, "mode", &[("stacked", Mode::Empile), ("sequential", Mode::ALaSuite)], &faute)?.unwrap_or(Mode::Empile))
}

fn ou(p: &Params) -> Result<(i64, f64), Error> {
    Ok((p.opt_int("lane")?.unwrap_or(0).max(0), p.opt_num("start")?.unwrap_or(0.0).max(0.0)))
}

fn importer(s: &mut Session, _: &R, p: &Params) -> Answer {
    let chemin = p.str("path")?;
    let Ok(disque) = std::fs::metadata(chemin) else {
        return Err(Error::new(Code::NotFound, format!("folder not found: {chemin}")));
    };
    if !disque.is_dir() {
        return Err(mauvais(format!("not a folder: {chemin} (use object.add for a file)")));
    }
    let (mode, place) = (mode(p)?, ou(p)?);
    let (dossier, omis) = lire_le_dossier(chemin).map_err(|f| match f {
        Faute::TropDeSons(n) => mauvais(format!("too many audio files (more than {SONS}, stopped counting at {n}): {chemin}"))
            .with(json!({"max_files": SONS})),
        _ => impossible(&format!("no audio file in {chemin}")),
    })?;
    let sons = dossier.nombre();
    let entrees = [Entree::Dossier(dossier)];
    let (poses, _) = atelier(s, |a| fichiers::poser(a, &entrees, place, mode, None).map_err(refus_motive))?;
    let arbre = s.project.doc.trouver(poses[0]).map(|o| arbre(s, o)).unwrap_or_default();
    done(
        json!({"id": poses[0].to_string(), "parent": parent(&s.project.doc, poses[0]), "files": sons, "omitted_deep_folders": omis,
        "mode": if mode == Mode::Empile { "stacked" } else { "sequential" },
        "lane": arbre["lane"], "start": arbre["start"], "duration": arbre["duration"], "tree": arbre}),
    )
}

fn parent(doc: &Document, id: Id) -> Option<String> {
    objekat_edition::arbre::chemin(doc, id).iter().rev().nth(1).map(|g| g.id.to_string())
}

fn arbre(s: &Session, o: &Objet) -> Value {
    let mut v =
        json!({"id": o.id.to_string(), "name": s.words.nom(o), "lane": o.lane, "start": o.start_time, "duration": o.duration});
    match &o.kind {
        Genre::Groupe(g) => {
            let mut enfants: Vec<&Objet> = g.children.iter().map(|e| &**e).collect();
            enfants.sort_by(|a, b| a.lane.cmp(&b.lane).then(a.start_time.total_cmp(&b.start_time)));
            (v["kind"], v["expanded"]) = (json!("group"), json!(g.is_expanded));
            v["children"] = enfants.into_iter().map(|e| arbre(s, e)).collect();
        }
        Genre::Clip(c) => (v["kind"], v["path"]) = (json!("clip"), json!(c.file_path)),
        _ => v["kind"] = json!("other"),
    }
    v
}

fn lacher(s: &mut Session, _: &R, p: &Params) -> Answer {
    let chemins: Option<Vec<&str>> = p.array("paths")?.iter().map(Value::as_str).collect();
    let chemins = chemins.ok_or_else(|| mauvais("parameter 'paths': a list of strings was expected"))?;
    if chemins.is_empty() {
        return Err(mauvais("'paths' is empty"));
    }
    let (mode, (ligne, mut debut)) = (mode(p)?, ou(p)?);
    let doc = &s.project.doc;
    if p.opt_bool("snap")? == Some(true) {
        let cibles = Cibles::montrees(doc, &HashSet::new());
        debut = aimanter(doc, tempo::cadre_du_projet(doc), &cibles, debut, None).debut.max(0.0);
    }
    let avant = p.opt_int("insert_row")?;
    let midi =
        |c: &str| matches!(&*Path::new(c).extension().unwrap_or_default().to_string_lossy().to_lowercase(), "mid" | "midi");
    if chemins.iter().any(|c| midi(c) && !Path::new(c).is_dir()) {
        return Err(impossible("MIDI files are not ported yet"));
    }
    let mut entrees = vec![];
    for c in &chemins {
        if !Path::new(c).is_dir() {
            entrees.push(Entree::Son(Source { chemin: (*c).into(), ..Source::default() }));
        } else if let Ok((d, _)) = lire_le_dossier(c) {
            entrees.push(Entree::Dossier(d));
        }
    }
    let mut seuls: Vec<&mut Source> =
        entrees.iter_mut().filter_map(|e| if let Entree::Son(s) = e { Some(s) } else { None }).collect();
    sonder_tous(&mut seuls);
    if entrees.is_empty() {
        return Err(impossible("nothing to drop (no readable file or audio folder)"));
    }
    let (poses, insertion) = atelier(s, |a| fichiers::poser(a, &entrees, (ligne, debut), mode, avant).map_err(refus_motive))?;
    let (doc, mots) = (&s.project.doc, &s.words);
    let rangees: HashMap<Id, i64> = montre::lignes(doc).iter().map(|l| (l.objet.id, l.affichee)).collect();
    let poses: Vec<Value> = poses
        .iter()
        .filter_map(|id| doc.trouver(*id))
        .map(|o| {
            json!({"id": o.id.to_string(), "name": mots.nom(o), "lane": o.lane, "row": rangees.get(&o.id), "start": o.start_time,
                "parent": parent(doc, o.id)})
        })
        .collect();
    let mut v = json!({"refused": false, "placed": poses});
    if avant.is_some() {
        v["insert"] = insertion.map_or(Value::Null, |i| crate::lacher::insertion(&i));
    }
    done(v)
}

// Lire un autre fichier

fn present(chemin: &str) -> Result<(), Error> {
    if Path::new(chemin).exists() { Ok(()) } else { Err(Error::new(Code::NotFound, format!("file not found: {chemin}"))) }
}

fn remplacer(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (id, chemin) = (identifiant(p, "id")?, p.str("path")?);
    let inconnu = || refus_motive(Refus::ClipInconnu(id));
    let avant = s.project.doc.trouver(id).filter(|o| o.clip().is_some()).ok_or_else(inconnu)?.clone();
    present(chemin)?;
    if avant.definition_id.is_some() {
        return Err(impossible("an instance of a consolidated object reads its definition's wave"));
    }
    if avant.est_image() {
        return Err(impossible("replacing a picture is not ported yet"));
    }
    if avant.clip().is_some_and(|c| c.file_path == chemin) {
        return Err(impossible(&format!("nothing to replace: the clip already reads {chemin}")));
    }
    let source = sonder(chemin);
    s.project.faire(|d| Ok::<_, Error>(objekat_edition::arbre::chaque(d, &[id], |o| _ = fichiers::relire(o, &source))))?;
    s.project.chercher_les_absents();
    let o = s.project.doc.trouver(id).ok_or_else(inconnu)?;
    let c = o.clip().ok_or_else(inconnu)?;
    let calee = o.duration != avant.duration || Some(c.source_offset) != avant.clip().map(|c| c.source_offset);
    done(json!({"id": id.to_string(), "file": c.file_path, "file_duration": c.file_duration, "duration": o.duration,
        "source_offset": c.source_offset, "clamped": calee, "missing": s.project.absents.contains_key(&c.file_path)}))
}

// Retrouver

/// Ce que la substitution retrouve parmi les absents, sauf `de` : où ils étaient, où ils sont.
fn retrouves(s: &Session, sub: &Substitution, de: &str) -> Vec<(String, String)> {
    let autres = s.project.absents.keys().filter(|c| *c != de);
    let la = |c: &String| sub.appliquer(c).filter(|n| n != c && Path::new(n).exists()).map(|n| (c.clone(), n));
    autres.filter_map(la).collect()
}

/// Chaque chemin de gauche se lit à droite, d'un seul pas d'annulation. Combien d'objets, et de chemins.
fn reparer(s: &mut Session, paires: &[(String, String)]) -> Result<(usize, usize), Error> {
    let mut sources: Vec<Source> = paires.iter().map(|(_, a)| Source { chemin: a.clone(), ..Source::default() }).collect();
    sonder_tous(&mut sources.iter_mut().collect::<Vec<_>>());
    let (mut objets, mut chemins) = (0, 0);
    s.project.faire(|d| {
        let mut doc = d.clone();
        for ((de, _), source) in paires.iter().zip(&sources) {
            let (neuf, n) = fichiers::remplacer(&doc, de, source);
            (doc, objets, chemins) = (neuf, objets + n, chemins + usize::from(n > 0));
        }
        Ok::<_, Error>(doc)
    })?;
    if objets > 0 {
        s.project.chercher_les_absents();
    }
    Ok((objets, chemins))
}

fn manquants(s: &Session, v: &mut Value) {
    let sons = s.project.sons();
    v["missing_paths"] = json!(s.project.absents.len());
    v["missing_objects"] = json!(s.project.absents.keys().filter_map(|c| sons.get(c.as_str())).sum::<usize>());
}

fn dite(sub: Option<&Substitution>) -> Value {
    sub.map_or(Value::Null, |s| json!({"from": s.de, "to": s.vers}))
}

fn retrouver(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (de, vers) = (p.str("from")?, p.str("to")?);
    present(vers)?;
    let sub = Substitution::apprise(de, vers);
    let mut paires = vec![(de.to_owned(), vers.to_owned())];
    if let (true, Some(sub)) = (p.opt_bool("propagate")?.unwrap_or(false), &sub) {
        paires.extend(retrouves(s, sub, de));
    }
    if de == vers || !s.project.sons().contains_key(de) {
        return Err(Error::new(Code::NotFound, format!("no object reads {de}")));
    }
    let (objets, chemins) = reparer(s, &paires)?;
    let mut v = json!({"objects": objets, "paths": chemins, "substitution": dite(sub.as_ref())});
    manquants(s, &mut v);
    done(v)
}

fn prevoir(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (de, vers) = (p.str("from")?, p.str("to")?);
    present(vers)?;
    let sub = Substitution::apprise(de, vers);
    let (trouves, sons) = (sub.as_ref().map_or(vec![], |sub| retrouves(s, sub, de)), s.project.sons());
    let combien = |c: &str| sons.get(c).copied().unwrap_or(0);
    let lignes: Vec<Value> = trouves.iter().map(|(c, n)| json!({"path": c, "new_path": n, "object_count": combien(c)})).collect();
    done(json!({"substitution": dite(sub.as_ref()), "resolves": lignes, "path_count": trouves.len(),
        "object_count": trouves.iter().map(|(c, _)| combien(c)).sum::<usize>()}))
}

/// Les homonymes de chaque nom voulu sous ce dossier, par nom sans casse. En largeur : le plus proche d'abord si l'on s'arrête en route.
fn homonymes(dossier: &str, voulus: &HashSet<String>) -> HashMap<String, Vec<(String, Option<i64>)>> {
    let (mut file, mut out) = (VecDeque::from([(Path::new(dossier).to_owned(), 0)]), HashMap::<_, Vec<_>>::new());
    for _ in 0..DOSSIERS {
        let Some((d, niveau)) = file.pop_front() else { break };
        for e in lister(&d).unwrap_or_default() {
            let nom = e.nom.to_lowercase();
            if e.dossier {
                file.extend((niveau < fichiers::NIVEAUX).then_some((e.chemin, niveau + 1)));
            } else if voulus.contains(&nom) {
                out.entry(nom).or_default().push((e.chemin.to_string_lossy().into(), i64::try_from(e.taille).ok()));
            }
        }
    }
    out
}

fn fouiller(s: &mut Session, _: &R, p: &Params) -> Answer {
    let dossier = p.str("folder")?;
    if !Path::new(dossier).is_dir() {
        return Err(Error::new(Code::NotFound, format!("folder not found: {dossier}")));
    }
    let absents: Vec<String> = s.project.absents.keys().cloned().collect();
    let trouves = homonymes(dossier, &absents.iter().map(|c| nom(c).to_lowercase()).collect());
    let doc = &s.project.doc;
    let paire = |c: &String| {
        let la = fichiers::le_plus_sur(trouves.get(&nom(c).to_lowercase())?, fichiers::taille_notee(doc, c))?;
        (la != c).then(|| (c.clone(), la.to_owned()))
    };
    let paires: Vec<_> = absents.iter().filter_map(paire).collect();
    let (objets, _) = reparer(s, &paires)?;
    let mut v = json!({"objects": objets, "paths": absents.len().saturating_sub(s.project.absents.len())});
    manquants(s, &mut v);
    done(v)
}
