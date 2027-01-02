//! Les onglets : un projet chacun, avec son curseur, sa sélection et son annulation (I-PRJ-02). Noms, textes et réponses sont ceux de
//! l'app Swift (`Commands+Tabs.swift`).

use crate::commands::{Answer, done, opt_identifiant, refuse, verifier_les_doublons};
use crate::gestes::mauvais;
use crate::objets::impossible;
use crate::session::Session;
use objekat_api::{Code, Command, Error, Param, Params, Registry, Undo};
use objekat_modele::Id;
use serde_json::{Value, json};

type R = Registry<Session>;

const ID: Param = Param { name: "id", kind: "string", required: false, doc: "The tab's id." };
const INDEX: Param = Param { name: "index", kind: "int", required: false, doc: "1-based position (tab.list order)." };

pub fn all() -> Vec<Command<Session>> {
    vec![
        Command {
            name: "tab.list",
            summary: "Lists the open project tabs, in order.",
            params: &[],
            undo: Undo::None,
            run: lister,
        },
        Command {
            name: "tab.new",
            summary: "Opens a new, empty project in its own tab and makes it active.",
            params: &[],
            undo: Undo::None,
            run: nouveau,
        },
        Command {
            name: "tab.select",
            summary: "Brings a tab to the front — by 'id' (from tab.list) or 1-based 'index'.",
            params: &[ID, INDEX],
            undo: Undo::None,
            run: montrer,
        },
        Command {
            name: "tab.move",
            summary: "Moves a tab — by 'id' or 1-based 'index' — to the 1-based position 'to' in the strip. The active tab stays active; only the order changes.",
            params: &[ID, INDEX, Param { name: "to", kind: "int", required: true, doc: "1-based position the tab ends up at." }],
            undo: Undo::None,
            run: deplacer,
        },
        Command {
            name: "tab.close",
            summary: "Closes a tab (the active one if 'id'/'index' is omitted). The last tab never closes. 'discard' (default false) must be true to close a tab carrying unsaved changes.",
            params: &[
                ID,
                INDEX,
                Param { name: "discard", kind: "bool", required: false, doc: "true = close even if modified (default false)." },
            ],
            undo: Undo::None,
            run: fermer,
        },
        Command {
            name: "tab.open",
            summary: "Opens a project file in a NEW tab. A file already open in a tab (the active one or another) is never opened twice: that tab is brought forward and RELOADED from disk, i.e. back to the state of the last save ('already_open': true, 'reloaded': true; the undo history starts over). If that tab has unsaved changes the reload is refused (invalid_state) unless 'discard' is true — nothing is switched or lost by a refusal. Plugin ids carried by more than one entry are left as they are unless `repair_plugin_ids` is true — no alert either way, even with an interface (@see project.open, project.load_status).",
            params: &[
                Param { name: "path", kind: "string", required: true, doc: "Path to the project file." },
                Param {
                    name: "discard",
                    kind: "bool",
                    required: false,
                    doc: "Reloading a tab that already holds the file throws away its unsaved changes (default false: refused if it has any).",
                },
                Param {
                    name: "repair_plugin_ids",
                    kind: "bool",
                    required: false,
                    doc: "true = give a fresh id to every duplicated plugin id at load (the project then opens modified). Required for such a file: without it, refused.",
                },
            ],
            undo: Undo::None,
            run: ouvrir,
        },
    ]
}

fn decrire(s: &Session, i: usize) -> Value {
    let p = s.tab_project(i);
    json!({
        "id": s.tabs[i].id.to_string(),
        "index": i + 1,
        "name": p.nom,
        "path": p.chemin,
        "dirty": p.modifie,
        "active": i == s.active,
        "work": null, // ce qui empêcherait de le fermer : rien avant les rendus
    })
}

/// L'onglet que `id` ou `index` désigne.
fn lequel(s: &Session, p: &Params) -> Result<usize, Error> {
    if p.opt_str("id")?.is_some() {
        let id: Option<Id> = opt_identifiant(p, "id").map_err(|_| mauvais("parameter 'id': invalid UUID"))?;
        return s.tabs.iter().position(|t| Some(t.id) == id).ok_or_else(|| Error::new(Code::NotFound, "no such tab"));
    }
    let n = s.tabs.len();
    match p.opt_int("index")? {
        Some(i) if i >= 1 && i as usize <= n => Ok(i as usize - 1),
        Some(_) => Err(mauvais(format!("parameter 'index': out of range (1...{n})"))),
        None => Err(mauvais("either 'id' or 'index' is required")),
    }
}

fn lister(s: &mut Session, _: &R, _: &Params) -> Answer {
    let tabs: Vec<Value> = (0..s.tabs.len()).map(|i| decrire(s, i)).collect();
    done(json!({"count": tabs.len(), "tabs": tabs}))
}

fn nouveau(s: &mut Session, _: &R, _: &Params) -> Answer {
    s.new_tab();
    done(decrire(s, s.active))
}

fn montrer(s: &mut Session, _: &R, p: &Params) -> Answer {
    let i = lequel(s, p)?;
    s.select_tab(i);
    done(decrire(s, i))
}

fn deplacer(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (i, vers, n) = (lequel(s, p)?, p.int("to")?, s.tabs.len());
    if vers < 1 || vers as usize > n {
        return Err(mauvais(format!("parameter 'to': out of range (1...{n})")));
    }
    let vers = vers as usize - 1;
    s.move_tab(i, vers);
    done(decrire(s, vers))
}

fn fermer(s: &mut Session, _: &R, p: &Params) -> Answer {
    let donne = p.opt_str("id")?.is_some() || p.0.contains_key("index");
    let i = if donne { lequel(s, p)? } else { s.active };
    let jeter = p.opt_bool("discard")?.unwrap_or(false);
    if s.tabs.len() == 1 {
        return Err(impossible("the last tab cannot be closed"));
    }
    if s.tab_project(i).modifie && !jeter {
        return Err(a_enregistrer());
    }
    s.close_tab(i);
    done(json!({"ok": true}))
}

fn a_enregistrer() -> Error {
    impossible("tab has unsaved changes — pass discard: true")
}

fn ouvrir(s: &mut Session, _: &R, p: &Params) -> Answer {
    let donne = p.str("path")?;
    let chemin = match std::path::absolute(donne) {
        Ok(c) if c.exists() => c,
        _ => return Err(Error::new(Code::NotFound, format!("file not found: {donne}"))),
    };
    let (reparer, jeter) = (p.opt_bool("repair_plugin_ids")?, p.opt_bool("discard")?.unwrap_or(false));
    let deja = s.tab_of(&chemin);
    if deja.is_some_and(|i| s.tab_project(i).modifie) && !jeter {
        return Err(a_enregistrer());
    }
    let lu = s.read(&chemin, reparer == Some(true));
    verifier_les_doublons(s, &lu.1, reparer)?;
    if let Err(pourquoi) = &lu.1.resultat {
        return refuse(format!("could not read the project: {pourquoi}"));
    }
    match deja {
        Some(i) => s.select_tab(i),
        None => s.new_tab(),
    }
    s.adopt(lu).map_err(|e| impossible(&e))?;
    let mut reponse = decrire(s, s.active);
    (reponse["already_open"], reponse["reloaded"]) = (deja.is_some().into(), deja.is_some().into());
    crate::plugins::quand_ils_sont_la(s, reponse)
}

#[cfg(test)]
mod tests {
    use super::*;
    use objekat_api::{Host, Step};
    use std::path::Path;

    fn session() -> Session {
        Session::new("en", false, Path::new(""))
    }

    /// Un pas d'annulation de plus : le tempo.
    fn pas(s: &mut Session, bpm: f64) {
        ask(s, "project.set_tempo", json!({"bpm": bpm})).unwrap();
    }

    fn bpm(s: &Session) -> f64 {
        objekat_edition::tempo::cadre_du_projet(&s.project.doc).noire(60.0)
    }

    fn ask(s: &mut Session, name: &str, params: Value) -> Result<Value, String> {
        match Registry::new(crate::commands::all()).execute(s, name, &Params::of(&json!({"params": params}))) {
            Ok(Step::Done(v)) => Ok(v),
            Ok(Step::Wait(_)) => panic!("{name} answers at once"),
            Err(e) => Err(e.message),
        }
    }

    /// Chaque onglet porte le nom de sa place d'origine.
    fn trois() -> Session {
        let mut s = session();
        s.project.nom = "a".into();
        for nom in ["b", "c"] {
            s.new_tab();
            s.project.nom = nom.into();
        }
        s
    }

    fn ordre(s: &Session) -> String {
        (0..s.tabs.len())
            .map(|i| s.tab_project(i).nom.clone() + if i == s.active { "*" } else { "" })
            .collect::<Vec<_>>()
            .join(" ")
    }

    #[test]
    fn a_move_changes_the_order_and_nothing_else() {
        // de, vers, l'ordre, l'onglet montré étant c
        for (de, vers, voulu) in
            [(1, 3, "b c* a"), (3, 1, "c* a b"), (2, 2, "a b c*"), (1, 2, "b a c*"), (3, 2, "a c* b"), (2, 1, "b a c*")]
        {
            let s = &mut trois();
            let r = ask(s, "tab.move", json!({"index": de, "to": vers})).unwrap();
            assert_eq!((ordre(s).as_str(), &r["index"]), (voulu, &json!(vers)), "{de} -> {vers}");
        }
        let s = &mut trois();
        assert_eq!(ask(s, "tab.move", json!({"index": 1, "to": 4})).unwrap_err(), "parameter 'to': out of range (1...3)");
        assert_eq!(ask(s, "tab.move", json!({"to": 1})).unwrap_err(), "either 'id' or 'index' is required");
        assert_eq!(ask(s, "tab.select", json!({"index": 0})).unwrap_err(), "parameter 'index': out of range (1...3)");
        assert_eq!(ask(s, "tab.select", json!({"id": "x"})).unwrap_err(), "parameter 'id': invalid UUID");
        assert_eq!(ask(s, "tab.select", json!({"id": crate::projet::id().to_string()})).unwrap_err(), "no such tab");
    }

    #[test]
    fn closing_shows_the_neighbour() {
        // montré, fermé, ce qui reste
        for (montre, ferme, voulu) in [(2, 2, "a c*"), (3, 3, "a b*"), (1, 3, "a* b"), (3, 1, "b c*"), (1, 1, "b* c")] {
            let s = &mut trois();
            ask(s, "tab.select", json!({"index": montre})).unwrap();
            ask(s, "tab.close", json!({"index": ferme})).unwrap();
            assert_eq!(ordre(s), voulu, "{montre} {ferme}");
        }
        let s = &mut trois();
        s.project.modifie = true;
        assert_eq!(ask(s, "tab.close", json!({})).unwrap_err(), "tab has unsaved changes — pass discard: true");
        for _ in 0..2 {
            ask(s, "tab.close", json!({"discard": true})).unwrap();
        }
        assert_eq!(ask(s, "tab.close", json!({"discard": true})).unwrap_err(), "the last tab cannot be closed");
    }

    #[test]
    fn each_tab_keeps_its_own_undo_and_cursor() {
        let s = &mut session();
        pas(s, 90.0);
        s.project.reperes.curseur = 7.0;
        ask(s, "tab.new", json!({})).unwrap();
        assert_eq!((s.project.reperes.curseur, ask(s, "edit.undo", json!({})).unwrap_err().as_str()), (0.0, "nothing to undo"));
        ask(s, "tab.select", json!({"index": 1})).unwrap();
        assert_eq!((s.project.reperes.curseur, bpm(s)), (7.0, 90.0));
        ask(s, "edit.undo", json!({})).unwrap();
        assert_eq!(bpm(s), 120.0);
    }

    /// Un lot qui change d'onglet laisse un pas dans chacun.
    #[test]
    fn a_batch_across_tabs_is_one_step_in_each() {
        let s = &mut session();
        s.batch_begins();
        for _ in 0..2 {
            pas(s, 80.0);
            pas(s, 90.0);
            ask(s, "tab.new", json!({})).unwrap();
        }
        s.batch_ends();
        for i in 1..=2 {
            ask(s, "tab.select", json!({"index": i})).unwrap();
            assert_eq!(bpm(s), 90.0);
            ask(s, "edit.undo", json!({})).unwrap();
            assert_eq!((bpm(s), s.project.historique.peut_annuler()), (120.0, false));
        }
    }

    #[test]
    fn a_file_is_open_in_one_tab_only() {
        let dossier = std::env::temp_dir().join(format!("objekat-{}", crate::projet::id()));
        let fichier = dossier.join("One.objekat");
        let s = &mut session();
        ask(s, "project.save_as", json!({"path": fichier})).unwrap();
        pas(s, 90.0);
        ask(s, "tab.new", json!({})).unwrap();
        let faute = ask(s, "project.save_as", json!({"path": fichier})).unwrap_err();
        assert!(faute.starts_with("already open in another tab: "), "{faute}");
        assert_eq!(ask(s, "tab.open", json!({"path": fichier})).unwrap_err(), "tab has unsaved changes — pass discard: true");
        assert_eq!(s.active, 1);
        let r = ask(s, "tab.open", json!({"path": fichier, "discard": true})).unwrap();
        assert_eq!(
            (&r["index"], &r["already_open"], &r["reloaded"], &r["dirty"]),
            (&json!(1), &json!(true), &json!(true), &json!(false))
        );
        assert_eq!(bpm(s), 120.0);
        ask(s, "tab.select", json!({"index": 2})).unwrap();
        let r = ask(s, "project.open", json!({"path": fichier})).unwrap();
        assert_eq!((&r["already_open"], r["tab"].as_str(), s.active), (&json!(true), Some(&*s.tabs[0].id.to_string()), 0));
        ask(s, "tab.close", json!({})).unwrap();
        let r = ask(s, "tab.open", json!({"path": fichier})).unwrap();
        assert_eq!((&r["already_open"], s.tabs.len()), (&json!(false), 2));
        std::fs::remove_dir_all(dossier).unwrap();
    }
}
