//! Les commandes de l'app et du projet. Une commande est un adaptateur : elle lit ses paramètres et appelle la session.
//! Noms, textes et champs sont ceux de l'app Swift (`Commands+Core.swift`).

use crate::contenu::{self, raison};
use crate::language::{Text, say};
use crate::liens;
use crate::projet::{Chargement, Echec, Projet, fichier_choisi};
use crate::session::Session;
use crate::{
    clavier, commentaires, courbes, ecoute, envois, export, gestes, groupes, lacher, marques, objets, onglets, places, plugins,
    presse, stems, temps,
};
use objekat_api::{Code, Command, Error, Param, Params, Registry, Step, Undo};
use objekat_edition::divergences;
use objekat_modele::document::{FORMAT, Grille};
use objekat_modele::{Id, doublons, montre, notice};
use serde_json::{Value, json};
use std::path::{Path, PathBuf};

pub type Answer = Result<Step<Session>, Error>;

pub fn opt_identifiant(p: &Params, cle: &str) -> Result<Option<Id>, Error> {
    let lu = |t| Id::parse(t).ok_or_else(|| Error::new(Code::BadParams, format!("parameter '{cle}': invalid UUID ('{t}')")));
    p.opt_str(cle)?.map(lu).transpose()
}

pub fn identifiant(p: &Params, cle: &str) -> Result<Id, Error> {
    p.str(cle)?;
    Ok(opt_identifiant(p, cle)?.expect("lu juste au-dessus"))
}

pub fn done(value: Value) -> Answer {
    Ok(Step::Done(value))
}

pub fn all() -> Vec<Command<Session>> {
    let mut all = vec![
        Command {
            name: "app.info",
            summary: "App version, current project, state of the audio engine.",
            params: &[],
            undo: Undo::None,
            run: info,
        },
        Command {
            name: "app.set_dialog_policy",
            summary: "Chooses what the app does when it has to ask a question or report \
                      something: 'ask' (the default) shows the modal to a HAND; a command never shows \
                      one, it answers invalid_state and says which parameter to pass. 'assume_yes' \
                      answers yes/continue, 'assume_no' answers no/cancel, for every question that \
                      follows.",
            params: &[Param { name: "policy", kind: "string", required: true, doc: "ask | assume_yes | assume_no" }],
            undo: Undo::None,
            run: set_dialog_policy,
        },
        Command {
            name: "app.dialogs",
            summary: "Returns the dialogues the policy settled without showing them — otherwise \
                      removing the modals would just replace a freeze with a silence.",
            params: &[Param {
                name: "clear",
                kind: "bool",
                required: false,
                doc: "Empty the journal after reading it (default false).",
            }],
            undo: Undo::None,
            run: dialogs,
        },
        Command {
            name: "project.new",
            summary: "Empties the current project and starts a fresh one (without confirmation).",
            params: &[],
            undo: Undo::None,
            run: new_project,
        },
        Command {
            name: "project.open",
            summary: "Opens a project manifest (`<name>.objekat`, or a legacy `<name>.json`). The contract is unchanged: by default this waits for the whole load (structure, plugins, stems) before answering, exactly as before the progress overlay existed. Pass `async: true` to get an immediate answer instead and follow the load with project.load_status / wait_idle — the only two commands (besides app.info and app.dialogs) that still answer while it runs; every other command answers invalid_state ('project loading'). A file already open in a tab is never opened twice: that tab is brought forward and reloaded from disk without confirmation ('already_open': true, 'reloaded': true).",
            params: &[
                Param { name: "path", kind: "string", required: true, doc: "Path to the project file." },
                Param {
                    name: "async",
                    kind: "bool",
                    required: false,
                    doc: "true = return immediately (default false: wait for completion).",
                },
                Param {
                    name: "repair_plugin_ids",
                    kind: "bool",
                    required: false,
                    doc: "true = give a fresh id to every plugin id carried by more than one entry, at load (the project then opens modified). false: the duplicates are left as they are and reported by project.load_status. Required for a file that has some.",
                },
            ],
            undo: Undo::None,
            run: open,
        },
        Command {
            name: "project.load_status",
            summary: "Progress of a project load — the only command (besides app.info, wait_idle and app.dialogs) that still answers while one runs. 'loading' false with no 'last_load' means nothing has been loaded (or attempted) yet this session.",
            params: &[],
            undo: Undo::None,
            run: load_status,
        },
        Command {
            name: "project.save",
            summary: "Saves into the active version. Fails if the project has never been saved.",
            params: &[],
            undo: Undo::None,
            run: save,
        },
        Command {
            name: "project.save_as",
            summary: "Saves the project to a given path (creating samples/ and waveforms/).",
            params: &[Param {
                name: "path",
                kind: "string",
                required: true,
                doc: "Path of the manifest, written AS GIVEN — `<name>.objekat` is what the app names a session, but no extension is imposed.",
            }],
            undo: Undo::None,
            run: save_as,
        },
        Command {
            name: "debug.save_menu",
            summary: "DEBUG. The menu's own Save, or with `path` what its Save As does once the panel has answered: the doors that must SAY a failure (@see app.dialogs), where project.save and project.save_as answer the script instead. Answers whether the project is clean.",
            params: &[Param { name: "path", kind: "string", required: false, doc: "The name chosen in the Save As panel." }],
            undo: Undo::None,
            run: save_menu,
        },
        Command {
            name: "project.get_state",
            summary: "The current session, serialised (the same document as the project file).",
            params: &[],
            undo: Undo::None,
            run: get_state,
        },
        Command {
            name: "project.schema",
            summary: "The session format's notice: what each field of a project manifest file stands for.",
            params: &[],
            undo: Undo::None,
            run: schema,
        },
        Command {
            name: "project.set_snap",
            summary: "Turns the snap on or off. It is the PROJECT's setting: it is saved with the file and restored on opening, so a session built off the grid reopens off the grid (a fresh project starts with it on). Read it back through project.get_state, field 'snapEnabled'.",
            params: &[Param { name: "enabled", kind: "bool", required: true, doc: "true = on the grid." }],
            undo: Undo::None,
            run: set_snap,
        },
        Command {
            name: "project.set_time_lock",
            summary: "Locks or frees time (the toolbar's padlock): locked, a move changes rows only (into / out of a group included) and keeps every start — the drag, a carried time selection, debug.move_drop; object.move with a 'start' is refused (invalid_state). Trims, fades, cuts, insert / delete time and paste are untouched. The PROJECT's setting like the snap: saved with the file (field 'timeLocked', written only when on), off in a fresh project.",
            params: &[Param { name: "locked", kind: "bool", required: true, doc: "true = moves are vertical only." }],
            undo: Undo::None,
            run: set_time_lock,
        },
        Command {
            name: "project.set_grid_mode",
            summary: "Sets the grid mode: 'time' (positions in seconds, a tempo change moves nothing) or 'bpm' (positions are musical, a tempo change stretches them). It is the PROJECT's setting, saved with the file (field 'gridMode' of project.get_state). Not undoable, no more than the interface's switch is.",
            params: &[Param { name: "mode", kind: "string", required: true, doc: "'time' or 'bpm' (case-insensitive)." }],
            undo: Undo::None,
            run: set_grid_mode,
        },
        Command {
            name: "project.missing_files",
            summary: "The source files the project names and cannot find, each with its reason ('absent', or 'volumeOffline' when the /Volumes drive is not mounted) and the number of objects referencing it. The PATH is the unit of a repair: mending one mends all its objects. Reads what the last scan found — it does NOT touch the disk; use project.rescan_missing to look again.",
            params: &[],
            undo: Undo::None,
            run: missing_files,
        },
        Command {
            name: "project.rescan_missing",
            summary: "Asks the disk again about every source file the project names, and returns the new totals (paths, and objects touched). This is the one command that reads the file system for this: it is what lets a script rename a wav and then watch the count change. Detail through project.missing_files.",
            params: &[],
            undo: Undo::None,
            run: rescan_missing,
        },
    ];
    all.extend(contenu::all());
    all.extend(gestes::all());
    all.extend(objets::all());
    all.extend(crate::fichiers::all());
    all.extend(crate::disques::all());
    all.extend(crate::modifies::all());
    all.extend(places::all());
    all.extend(groupes::all());
    all.extend(temps::all());
    all.extend(ecoute::all());
    all.extend(crate::cartes::all());
    all.extend(crate::solo::all());
    all.extend(crate::etages::all());
    all.extend(plugins::all());
    all.extend(crate::chaines::all());
    all.extend(crate::largeurs::all());
    all.extend(crate::mesures::all());
    all.extend(crate::inspection::all());
    all.extend(liens::all());
    all.extend(crate::instruments::all());
    all.extend(crate::temoins::all());
    all.extend(lacher::all());
    all.extend(presse::all());
    all.extend(marques::all());
    all.extend(commentaires::all());
    all.extend(onglets::all());
    all.extend(stems::all());
    all.extend(envois::all());
    all.extend(courbes::all());
    all.extend(clavier::all());
    all.extend(export::all());
    all
}

fn info(s: &mut Session, _: &Registry<Session>, _: &Params) -> Answer {
    let mut answer = json!({
        "name": "objekat",
        "version": env!("CARGO_PKG_VERSION"),
        "build": option_env!("OBJEKAT_BUILD").unwrap_or("?"), // le nombre de commits, donné par la livraison
        "api_socket": s.address,
        "has_document": true,
        "records_recent_projects": s.records_recent,
        "language": s.language,
        "tab_count": s.tabs.len(),
        "active_tab": s.tab().to_string(),
        "project_name": s.project.nom,
        "project_path": s.project.chemin,
        "dirty": s.project.modifie,
        "object_count": montre::lignes(&s.project.doc).len(),
    });
    let sound = s.ecoute.etat_de_la_carte();
    answer.as_object_mut().unwrap().extend(sound.as_object().cloned().unwrap_or_default());
    done(answer)
}

fn set_dialog_policy(s: &mut Session, _: &Registry<Session>, p: &Params) -> Answer {
    let raw = p.str("policy")?;
    s.dialog_policy = ["ask", "assume_yes", "assume_no"]
        .into_iter()
        .find(|k| *k == raw)
        .ok_or_else(|| Error::new(Code::BadParams, format!("unknown policy: '{raw}' (expected ask, assume_yes or assume_no)")))?;
    done(json!({"policy": s.dialog_policy}))
}

fn dialogs(s: &mut Session, _: &Registry<Session>, p: &Params) -> Answer {
    let clear = p.opt_bool("clear")?.unwrap_or(false);
    let answer = json!({"dialogs": s.dialogs, "count": s.dialogs.len(), "policy": s.dialog_policy});
    if clear {
        s.dialogs.clear();
    }
    done(answer)
}

fn new_project(s: &mut Session, _: &Registry<Session>, _: &Params) -> Answer {
    s.leaves_project();
    s.project = Projet::vide(s.language);
    s.leaves_chains();
    // Ce qu'on avait copié dans cet onglet part avec son projet.
    let here = s.tab();
    s.clipboard.take_if(|c| c.origin == Some(here));
    done(json!({"ok": true}))
}

pub fn refuse<T>(message: String) -> Result<T, Error> {
    Err(Error::new(Code::InvalidState, message))
}

/// Un chemin donné, toujours absolu, et jamais nettoyé de ses liens.
fn absolute(given: &str) -> Result<PathBuf, Error> {
    std::path::absolute(given).or_else(|e| refuse(format!("could not write: {given} ({e})")))
}

/// Un fichier où un identifiant de plugin sert deux fois ne s'ouvre pas sans réponse.
pub fn verifier_les_doublons(s: &Session, load: &Chargement, repair: Option<bool>) -> Result<(), Error> {
    let Some(seen) = load.resultat.as_ref().ok().filter(|o| !o.doublons.is_empty()) else { return Ok(()) };
    if repair.is_none() && s.dialog_policy == "ask" {
        return refuse(format!(
            "{} plugin id(s) of this file are carried twice: pass repair_plugin_ids: true (repair) or false (open it as it is)",
            seen.doublons.len()
        ));
    }
    Ok(())
}

fn open(s: &mut Session, _: &Registry<Session>, p: &Params) -> Answer {
    let given = p.str("path")?;
    let repair = p.opt_bool("repair_plugin_ids")?;
    let wait = !p.opt_bool("async")?.unwrap_or(false);
    let path = match std::path::absolute(given) {
        Ok(path) if path.exists() => path,
        _ => return Err(Error::new(Code::NotFound, format!("file not found: {given}"))),
    };
    let holder = s.tab_of(&path);
    let mut answer = match holder {
        Some(i) => json!({"already_open": true, "reloaded": true, "tab": s.tabs[i].id.to_string()}),
        None => json!({}),
    };
    // Dit avant de remplacer le projet en cours : le fichier est lu une fois, et gardé.
    let read = s.read(&path, repair == Some(true));
    verifier_les_doublons(s, &read.1, repair)?;
    if let Some(i) = holder {
        s.select_tab(i);
    }
    let opened = s.adopt(read);
    answer["path"] = given.into();
    if !wait {
        // Déjà fini, et `project.load_status` le dit.
        answer["status"] = "loading".into();
        return done(answer);
    }
    if let Err(why) = opened {
        return refuse(format!("could not read the project: {given} ({why})"));
    }
    answer["name"] = s.project.nom.as_str().into();
    answer["object_count"] = montre::lignes(&s.project.doc).len().into();
    plugins::quand_ils_sont_la(s, answer)
}

fn load_status(s: &mut Session, _: &Registry<Session>, _: &Params) -> Answer {
    let mut status = json!({"loading": false, "newer_format": s.project.plus_recent});
    let Some(load) = &s.last_load else { return done(status) };
    let path = load.chemin.display().to_string();
    let (doubles, repaired, sends, divergent, error) = match &load.resultat {
        Ok(seen) => (&seen.doublons[..], seen.repares, &seen.envois_changes[..], &seen.divergences[..], None),
        Err(why) => (&[][..], 0, &[][..], &[][..], Some(why)),
    };
    let site = |(i, s): (usize, &doublons::Site)| {
        json!({
            "host_id": s.hote.to_string(),
            "host_kind": if s.est_stem { "stem" } else { "object" },
            "host_name": s.nom_hote,
            "plugin_name": s.plugin,
            "fx_link": s.lien.as_ref().and_then(|l| l.1.as_ref()),
            "fx_link_id": s.lien.as_ref().map(|l| l.0.to_string()),
            "json_path": s.chemin,
            "keeps_id": i == 0,
        })
    };
    let listed = doubles
        .iter()
        .map(|d| json!({"id": d.id.to_string(), "sites": d.sites.iter().enumerate().map(site).collect::<Vec<_>>()}));
    status["last_load"] = json!({
        "success": error.is_none(),
        "cancelled": false,
        "duration_ms": load.duree.as_millis() as u64,
        "path": path,
        "repaired_plugin_ids": repaired,
        "sends_heard_differently": sends,
        "duplicate_plugin_id_count": doubles.len(),
        "plugin_id_report": (!doubles.is_empty()).then(|| doublons::rapport(&path, doubles)),
        "duplicate_plugin_ids": listed.collect::<Vec<_>>(),
        "fx_link_divergence_count": divergent.len(),
        "fx_link_divergences": divergent.iter().map(liens::dire_une_divergence).collect::<Vec<_>>(),
        "fx_link_divergence_report": (!divergent.is_empty()).then(|| divergences::rapport(&path, divergent)),
    });
    if let Some(why) = error {
        status["last_load"]["error"] = why.as_str().into();
    }
    done(status)
}

/// La réponse d'un enregistrement raté.
fn not_written(path: &Path, why: &Echec) -> Answer {
    refuse(format!("could not write: {}{}", path.display(), why.api()))
}

fn save(s: &mut Session, _: &Registry<Session>, _: &Params) -> Answer {
    let Some(path) = s.project.chemin.clone() else {
        return refuse("project never saved — use project.save_as {path}".into());
    };
    s.capture();
    match s.project.enregistrer() {
        Ok(()) => done(json!({"path": s.project.chemin})), // où il est vraiment : il suit son dossier
        Err(why) => not_written(&path, &why),
    }
}

fn save_as(s: &mut Session, _: &Registry<Session>, p: &Params) -> Answer {
    let given = p.str("path")?;
    let path = absolute(given)?;
    if s.tab_of(&path).is_some_and(|i| i != s.active) {
        return refuse(format!("already open in another tab: {given}"));
    }
    s.capture();
    match s.project.enregistrer_sous(&path) {
        Ok(()) => done(json!({"path": path, "name": s.project.nom})),
        Err(why) => not_written(&path, &why),
    }
}

/// Le menu, lui, annonce son échec (M-PRJ-19).
fn save_menu(s: &mut Session, _: &Registry<Session>, p: &Params) -> Answer {
    s.capture();
    let saved = match p.opt_str("path")? {
        Some(given) => {
            let path = fichier_choisi(&absolute(given)?);
            if s.tab_of(&path).is_some_and(|i| i != s.active) {
                s.notify(Text::AlreadyOpen, say(s.language, Text::AlreadyOpenInfo, &[]));
                return done(json!({"saved": !s.project.modifie}));
            }
            s.project.enregistrer_sous(&path)
        }
        None if s.project.chemin.is_none() || s.project.plus_recent.is_some() => {
            return refuse("never saved: Save would open a panel".into());
        }
        None => s.project.enregistrer(),
    };
    if let Err(why) = saved {
        let info = why.annonce(s.language, &s.project.nom);
        s.notify(Text::SaveFailed, info);
    }
    done(json!({"saved": !s.project.modifie}))
}

fn get_state(s: &mut Session, _: &Registry<Session>, _: &Params) -> Answer {
    // Un projet peut être plus profond que ce que `serde_json` accepte d'office ; `valider` a déjà borné la profondeur.
    s.capture();
    let text = s.project.etat();
    let mut reader = serde_json::Deserializer::from_str(&text);
    reader.disable_recursion_limit();
    let state: Value = serde::Deserialize::deserialize(&mut reader)
        .map_err(|e| Error::new(Code::InternalError, format!("the session cannot be read back: {e}")))?;
    done(state)
}

fn schema(_: &mut Session, _: &Registry<Session>, _: &Params) -> Answer {
    done(json!({"version": FORMAT, "note": notice::lignes()}))
}

// Des réglages du projet : ils le marquent modifié, hors de l'annulation.

fn set_snap(s: &mut Session, _: &Registry<Session>, p: &Params) -> Answer {
    let on = p.bool("enabled")?;
    s.project.regler(|d| d.regler_aimant(on));
    done(json!({"snap": on}))
}

fn set_time_lock(s: &mut Session, _: &Registry<Session>, p: &Params) -> Answer {
    let locked = p.bool("locked")?;
    s.project.regler(|d| d.regler_verrou_du_temps(locked));
    done(json!({"locked": locked}))
}

fn set_grid_mode(s: &mut Session, _: &Registry<Session>, p: &Params) -> Answer {
    let given = p.str("mode")?;
    let mode = Grille::TOUS.iter().copied().find(|m| m.mot().eq_ignore_ascii_case(given));
    let mode = mode.ok_or_else(|| Error::new(Code::BadParams, format!("mode must be 'time' or 'bpm', got '{given}'")))?;
    if s.project.doc.grid_mode != mode {
        s.project.regler(|d| _ = d.regler_grille(mode));
    }
    done(json!({"grid_mode": mode.mot()}))
}

fn missing_files(s: &mut Session, _: &Registry<Session>, _: &Params) -> Answer {
    let counts = s.project.sons();
    let count = |path: &String| counts.get(path.as_str()).copied().unwrap_or(0);
    let absents = &s.project.absents;
    let files: Vec<Value> =
        absents.iter().map(|(path, disk)| json!({"path": path, "reason": raison(*disk), "object_count": count(path)})).collect();
    done(json!({"files": files, "path_count": files.len(), "object_count": absents.keys().map(count).sum::<usize>()}))
}

fn rescan_missing(s: &mut Session, r: &Registry<Session>, p: &Params) -> Answer {
    s.project.chercher_les_absents();
    let Step::Done(mut answer) = missing_files(s, r, p)? else { unreachable!("missing_files answers at once") };
    answer.as_object_mut().expect("an object").remove("files");
    done(answer)
}

#[cfg(test)]
mod tests {
    use super::*;
    use objekat_api::Progress;

    fn ask(s: &mut Session, name: &str, params: Value) -> Result<Value, Error> {
        match Registry::new(all()).execute(s, name, &Params::of(&json!({"params": params})))? {
            Step::Done(v) => Ok(v),
            Step::Wait(_) => panic!("{name} answers at once"),
        }
    }

    /// Les champs d'`app.info` de l'app Swift (`Commands+Core.swift`), tous là et pas un de plus.
    #[test]
    fn info_has_the_fields_of_the_contract() {
        let v = ask(&mut Session::new("es", false, Path::new("/x.sock")), "app.info", json!({})).unwrap();
        let keys: Vec<_> = v.as_object().unwrap().keys().map(String::as_str).collect();
        assert_eq!(
            keys.join(" "),
            "active_tab api_socket audio_running buffer_size build dirty engine_ready has_document language name object_count \
             output_device playing project_name project_path records_recent_projects sample_rate tab_count version"
        );
        assert_eq!((&v["project_name"], &v["api_socket"]), (&json!("Sin título"), &json!("/x.sock")));
        assert_eq!((&v["records_recent_projects"], &v["project_path"]), (&json!(false), &Value::Null));
    }

    #[test]
    fn policy_is_kept_or_refused() {
        let s = &mut Session::new("en", false, Path::new(""));
        let e = ask(s, "app.set_dialog_policy", json!({"policy": "maybe"})).unwrap_err();
        assert_eq!(
            (e.code, e.message.as_str()),
            (Code::BadParams, "unknown policy: 'maybe' (expected ask, assume_yes or assume_no)")
        );
        ask(s, "app.set_dialog_policy", json!({"policy": "assume_no"})).unwrap();
        assert_eq!(ask(s, "app.dialogs", json!({})).unwrap(), json!({"dialogs": [], "count": 0, "policy": "assume_no"}));
        assert_eq!(ask(s, "app.dialogs", json!({"clear": 1})).unwrap_err().code, Code::BadParams);
    }

    #[test]
    fn a_batch_is_one_undo_step_and_a_limit_is_said() {
        let s = &mut Session::new("en", false, Path::new(""));
        let r = ask(s, "project.set_tempo", json!({"bpm": 900})).unwrap();
        assert_eq!((&r["tempo"], &r["changed"], &r["limited"]), (&json!(300.0), &json!(true), &json!({"bpm": 300.0})));
        ask(s, "edit.undo", json!({})).unwrap();

        let registry = Registry::new(all());
        let gestes = [90, 100].map(|b| json!({"cmd": "project.set_tempo", "params": {"bpm": b}}));
        let p = Params::of(&json!({"params": {"commands": gestes}}));
        let Ok(Step::Wait(mut lot)) = registry.execute(s, "batch", &p) else { panic!("batch waits") };
        let Progress::Done(Ok(r)) = lot.advance(s, &registry, std::time::Instant::now()) else { panic!("batch ends") };
        assert_eq!((&r["count"], &r["failed"]), (&json!(2), &json!(0)));
        assert_eq!(ask(s, "edit.undo", json!({})).unwrap(), json!({"can_undo": false, "can_redo": true}));
        assert_eq!(s.project.doc.carte().bpm_constant(), Some(120.0));
        assert_eq!(ask(s, "edit.undo", json!({})).unwrap_err().message, "nothing to undo");
        assert!(ask(s, "app.info", json!({})).unwrap()["dirty"] == true);
    }

    #[test]
    fn a_save_that_fails_says_so() {
        let s = &mut Session::new("en", false, Path::new(""));
        for path in ["", "/"] {
            let e = ask(s, "project.save_as", json!({"path": path})).unwrap_err();
            assert_eq!(e.code, Code::InvalidState);
            assert!(e.message.starts_with("could not write: "), "{}", e.message);
        }
        assert_eq!(ask(s, "app.info", json!({})).unwrap()["project_path"], Value::Null);
    }

    /// Un fichier d'essai, ouvert par l'API ; l'app Swift répond pareil (`tools/portage/aller_retour.py`).
    #[test]
    fn a_project_is_opened_refused_or_kept() {
        let root = std::env::temp_dir().join(format!("objekat-{}", crate::projet::id()));
        std::fs::create_dir_all(&root).unwrap();
        let whole = concat!(env!("CARGO_MANIFEST_DIR"), "/../../tools/fixtures/projets/complet.objekat");
        let mut doc: Value = serde_json::from_slice(&std::fs::read(whole).unwrap()).unwrap();
        let (good, twice, bad) = (root.join("good.objekat"), root.join("twice.objekat"), root.join("bad.objekat"));
        std::fs::write(&good, doc.to_string()).unwrap();
        doc["stems"][0]["plugins"] = json!([doc["items"][0]["plugins"][0]]);
        std::fs::write(&twice, doc.to_string()).unwrap();
        std::fs::write(&bad, "{").unwrap();

        let s = &mut Session::new("en", false, Path::new(""));
        assert_eq!(ask(s, "project.load_status", json!({})).unwrap(), json!({"loading": false, "newer_format": null}));
        let open = ask(s, "project.open", json!({"path": good})).unwrap();
        assert_eq!((&open["name"], open.get("already_open")), (&json!("good"), None));
        assert_eq!(ask(s, "project.open", json!({"path": good})).unwrap()["already_open"], true);

        // Deux fois le même identifiant : refusé sans réponse, sans toucher au projet ouvert.
        let e = ask(s, "project.open", json!({"path": twice})).unwrap_err();
        assert!(e.message.starts_with("1 plugin id(s) of this file are carried twice: pass repair_plugin_ids"), "{}", e.message);
        assert_eq!(ask(s, "app.info", json!({})).unwrap()["project_name"], "good");
        ask(s, "project.open", json!({"path": twice, "repair_plugin_ids": true})).unwrap();
        let load = ask(s, "project.load_status", json!({})).unwrap()["last_load"].clone();
        assert_eq!((&load["repaired_plugin_ids"], &load["duplicate_plugin_id_count"]), (&json!(1), &json!(1)));
        assert_eq!(ask(s, "debug.plugin_id_audit", json!({})).unwrap()["count"], 0);
        assert!(s.project.modifie);
        ask(s, "project.open", json!({"path": twice, "repair_plugin_ids": false})).unwrap();
        assert_eq!(ask(s, "project.load_status", json!({})).unwrap()["last_load"]["duplicate_plugin_id_count"], 1);

        let e = ask(s, "project.open", json!({"path": bad})).unwrap_err();
        assert!(e.code == Code::InvalidState && e.message.starts_with("could not read the project: "), "{}", e.message);
        assert_eq!(ask(s, "project.open", json!({"path": bad, "async": true})).unwrap()["status"], "loading");
        assert_eq!(ask(s, "project.load_status", json!({})).unwrap()["last_load"]["success"], false);
        assert_eq!(ask(s, "project.open", json!({"path": root.join("no")})).unwrap_err().code, Code::NotFound);
        assert_eq!(ask(s, "app.info", json!({})).unwrap()["project_name"], "twice");

        // Les réglages du projet le salissent ; l'enregistrer le rend propre.
        assert_eq!(ask(s, "project.set_grid_mode", json!({"mode": "BPM"})).unwrap()["grid_mode"], "BPM");
        assert_eq!(
            ask(s, "project.set_grid_mode", json!({"mode": "x"})).unwrap_err().message,
            "mode must be 'time' or 'bpm', got 'x'"
        );
        ask(s, "project.set_time_lock", json!({"locked": true})).unwrap();
        assert_eq!(ask(s, "app.info", json!({})).unwrap()["dirty"], true);
        ask(s, "project.save", json!({})).unwrap();
        let state = ask(s, "project.get_state", json!({})).unwrap();
        assert_eq!((&state["timeLocked"], &state["gridMode"]), (&json!(true), &json!("BPM")));
        assert_eq!(ask(s, "app.info", json!({})).unwrap()["dirty"], false);

        let gone = "00000000-0000-4000-8000-00000000FFFF";
        assert_eq!(ask(s, "object.get", json!({"id": gone})).unwrap_err().message, format!("unknown object: {gone}"));
        assert_eq!(ask(s, "object.get", json!({"id": "x"})).unwrap_err().message, "parameter 'id': invalid UUID ('x')");
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn an_object_is_laid_set_removed_and_brought_back() {
        let s = &mut Session::new("en", false, Path::new(""));
        let bip = concat!(env!("CARGO_MANIFEST_DIR"), "/../../tools/fixtures/bip.wav");
        let o = ask(s, "object.add", json!({"path": bip, "lane": 3, "start": -1, "name": "Bip"})).unwrap();
        assert_eq!((&o["lane"], &o["start"], &o["parent"]), (&json!(3), &json!(0.0), &Value::Null));
        ask(s, "selection.set", json!({"ids": o["id"]})).unwrap();
        let r = ask(s, "object.set_gain", json!({"db": 90})).unwrap();
        assert_eq!((&r["count"], &r["limited"]["db"]), (&json!(1), &json!(40.0)));
        assert_eq!(ask(s, "selection.delete", json!({})).unwrap()["objects_after"], 0);
        assert_eq!(ask(s, "object.set_mute", json!({})).unwrap_err().message, "no target object");
        ask(s, "edit.undo", json!({})).unwrap();
        let vu = ask(s, "object.get", json!({"id": o["id"]})).unwrap();
        assert_eq!((&vu["name"], &vu["volume_db"]), (&json!("Bip"), &json!(40.0)));

        // Déplacer, rogner, couper : la sélection suit le plus court morceau (M-EDI-14).
        ask(s, "selection.set", json!({"ids": o["id"]})).unwrap();
        ask(s, "object.move", json!({"id": o["id"], "start": 2})).unwrap();
        let r = ask(s, "object.trim", json!({"id": o["id"], "start": 2, "duration": 90})).unwrap();
        assert_eq!((&r["duration"], &r["limited"]), (&json!(90.0), &Value::Null));
        let r = ask(s, "object.split_at", json!({"seconds": 91})).unwrap();
        assert_eq!((&r["count"], &r["selection"][0]), (&json!(2), &r["ids"][1]));
        let e = ask(s, "object.split_at", json!({"seconds": 3, "keep": "both"})).unwrap_err();
        assert_eq!((e.code, e.message.as_str()), (Code::BadParams, "'keep': 'left' or 'right' was expected"));

        // Ce qui ne se lit pas encore est refusé, et dit pourquoi.
        let e = ask(s, "object.add", json!({"path": concat!(env!("CARGO_MANIFEST_DIR"), "/Cargo.toml")}));
        assert!(e.unwrap_err().message.starts_with("cannot read Cargo.toml: empty, damaged, or not a sound this system reads: "));
        let e = ask(s, "object.add", json!({"path": "/nulle/part.wav"})).unwrap_err();
        assert_eq!((e.code, e.message.as_str()), (Code::NotFound, "file not found: /nulle/part.wav"));
    }
}
