//! Les commandes du lot 0. Une commande est un adaptateur : elle lit ses paramètres et appelle la session.
//! Noms, textes et champs sont ceux de l'app Swift (`Commands+Core.swift`).

use crate::session::{Project, Session};
use objekat_api::{Code, Command, Error, Param, Params, Registry, Step, Undo};
use serde_json::{Value, json};

type Answer = Result<Step<Session>, Error>;

fn done(value: Value) -> Answer {
    Ok(Step::Done(value))
}

pub fn all() -> [Command<Session>; 5] {
    [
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
            name: "project.save_as",
            summary: "Saves the project to a given path (creating samples/ and waveforms/).",
            params: &[Param {
                name: "path",
                kind: "string",
                required: true,
                doc: "Path of the manifest, written AS GIVEN — `<name>.objekat` is what the app names a session, \
                      but no extension is imposed.",
            }],
            undo: Undo::None,
            run: save_as,
        },
    ]
}

fn info(s: &mut Session, _: &Registry<Session>, _: &Params) -> Answer {
    done(json!({
        "name": "objekat",
        "version": env!("CARGO_PKG_VERSION"),
        "build": option_env!("OBJEKAT_BUILD").unwrap_or("?"), // le nombre de commits, donné par la livraison
        "api_socket": s.address,
        "has_document": true,
        "records_recent_projects": s.records_recent,
        "language": s.language,
        "tab_count": 1,
        "active_tab": s.tab,
        "project_name": s.project.name,
        "project_path": s.project.path,
        "dirty": false, // rien ne modifie encore le projet (lot 2)
        "object_count": 0,
        // Pas de moteur avant le lot 3 : les champs y sont, et le disent.
        "engine_ready": false,
        "playing": false,
        "sample_rate": 0,
        "buffer_size": 0,
        "output_device": null,
        "audio_running": false,
    }))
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
    p.opt_bool("clear")?;
    // Rien ne pose encore de question : le journal est vide.
    done(json!({"dialogs": [], "count": 0, "policy": s.dialog_policy}))
}

fn new_project(s: &mut Session, _: &Registry<Session>, _: &Params) -> Answer {
    s.project = Project::empty(s.language);
    done(json!({"ok": true}))
}

fn save_as(s: &mut Session, _: &Registry<Session>, p: &Params) -> Answer {
    let given = p.str("path")?;
    let refused = |at: &str, e: std::io::Error| Error::new(Code::InvalidState, format!("could not write: {at} ({e})"));
    let path = std::path::absolute(given).map_err(|e| refused(given, e))?;
    s.project.save_as(&path).map_err(|e| refused(&path.to_string_lossy(), e))?;
    done(json!({"path": path, "name": s.project.name}))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::Path;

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
    fn a_save_that_fails_says_so() {
        let s = &mut Session::new("en", false, Path::new(""));
        for path in ["", "/"] {
            let e = ask(s, "project.save_as", json!({"path": path})).unwrap_err();
            assert_eq!(e.code, Code::InvalidState);
            assert!(e.message.starts_with("could not write: "), "{}", e.message);
        }
        assert_eq!(ask(s, "app.info", json!({})).unwrap()["project_path"], Value::Null);
    }
}
