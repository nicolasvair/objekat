//! Après un geste, les envois et les clés qui ne peuvent plus passer : couper, ou reprendre le geste (M-MIX-21, 22).

use crate::language::{Text, say};
use crate::objets::impossible;
use crate::session::{Edit, Session};
use objekat_api::Error;
use objekat_edition::routes::{self, Raison, Route};
use objekat_modele::objet::Plugin;
use objekat_modele::{Document, Id};
use serde_json::json;

/// Une commande qui peut écrire vient de finir. Sans réponse à la question, elle est reprise, et c'est une erreur.
pub fn regler(s: &mut Session, ratee: bool) -> Result<(), Error> {
    let Some(Edit { before, modified, tab, cut_routes }) = s.edit.take() else { return Ok(()) };
    let meme_projet = tab == s.tab();
    let bilan = routes::juger(meme_projet.then_some(&before), &s.project.doc);
    let Some(q) = bilan.question else {
        routes::couper(&mut s.project.doc, &bilan.coupes);
        return Ok(());
    };
    let (titre, quoi) = if q.boucle { (Text::LoopTitle, Text::LoopInfo) } else { (Text::LostTitle, Text::LostInfo) };
    let mut lignes: Vec<String> = q.coupes.iter().map(|(r, raison)| ligne(s, r, *raison)).collect();
    lignes.sort();
    let texte = format!("{}\n\n{}", lignes.join("\n"), say(s.language, quoi, &[]));
    let reponse = match (cut_routes, s.dialog_policy) {
        // Une suite de commandes arrêtée en route a déjà son erreur : ce qu'elle a fait reste, et on le dit.
        _ if ratee => {
            s.notify(titre, texte);
            Some(true)
        }
        (Some(oui), _) => Some(oui),
        (None, "ask") => {
            s.record(titre, texte, "refused");
            None
        }
        (None, politique) => {
            let oui = politique == "assume_yes";
            s.record(titre, texte, if oui { "yes" } else { "no" });
            Some(oui)
        }
    };
    if reponse == Some(true) {
        routes::couper(&mut s.project.doc, &bilan.coupes);
        return Ok(());
    }
    s.project.reprendre(before);
    s.project.modifie = modified;
    eteindre_les_impossibles(s);
    if reponse.is_some() {
        return Ok(());
    }
    let question = "this command needs an answer, nothing was done: pass cut_routes: true to accept";
    Err(impossible(question).with(json!({"question": say(s.language, titre, &[])})))
}

/// Un projet qu'on vient de lire, ou de remettre comme il était : rien à demander. Ce n'est pas le modifier.
pub fn eteindre_les_impossibles(s: &mut Session) {
    let bilan = routes::juger(None, &s.project.doc);
    routes::couper(&mut s.project.doc, &bilan.coupes);
}

/// Pourquoi un envoi est refusé, pour une personne.
pub fn raison(langue: &str, r: Raison) -> String {
    let texte = match r {
        Raison::SourceInconnue | Raison::HoteInconnu => Text::SendUnknown,
        Raison::PasUnAux => Text::SendNotAux,
        Raison::Lui => Text::SendSelf,
        Raison::SourceAux => Text::KeyAux,
        Raison::AuxDescend => Text::SendDescends,
        Raison::SourceMain | Raison::SourceStem => Text::SendStem,
        Raison::Contient => Text::SendAncestor,
        Raison::AutreStem => Text::SendOutOfStem,
        Raison::Boucle => Text::SendCycle,
    };
    say(langue, texte, &[])
}

fn ligne(s: &Session, r: &Route, pourquoi: Raison) -> String {
    let doc = &s.project.doc;
    let nom = |id: Id| match doc.stems.iter().position(|s| s.id == id) {
        Some(0) => "Main".into(),
        Some(i) => doc.stems[i].name.clone(),
        None => doc.trouver(id).map_or("?".into(), |o| s.words.nom_montre(o, doc.record_inputs.as_ref())),
    };
    match r.plugin {
        None => say(s.language, Text::LineSend, &[&nom(r.source), &nom(r.hote), &raison(s.language, pourquoi)]),
        Some(p) => {
            let plugin = nom_du_plugin(doc, r.hote, p).unwrap_or("?".into());
            say(s.language, Text::LineKey, &[&nom(r.source), &plugin, &nom(r.hote)])
        }
    }
}

fn nom_du_plugin(doc: &Document, hote: Id, plugin: Id) -> Option<String> {
    let mut nom = None;
    let mut voir = |p: &Plugin| {
        if p.id == plugin {
            nom = Some(p.name.clone());
        }
    };
    if let Some(s) = doc.stems.iter().find(|s| s.id == hote) {
        Plugin::parcourir(&s.plugins, &mut voir);
    } else if let Some(o) = doc.trouver(hote) {
        let chaines = [&o.plugins, o.instruments()].into_iter().chain(o.sends.iter().map(|e| &e.plugins));
        chaines.for_each(|c| Plugin::parcourir(c, &mut voir));
    }
    nom
}

#[cfg(test)]
mod tests {
    use crate::session::Session;
    use objekat_api::{Error, Params, Registry, Step};
    use serde_json::{Value, json};
    use std::path::Path;

    fn ask(s: &mut Session, name: &str, params: Value) -> Result<Value, Error> {
        match Registry::new(crate::commands::all()).execute(s, name, &Params::of(&json!({"params": params})))? {
            Step::Done(v) => Ok(v),
            Step::Wait(_) => panic!("{name} answers at once"),
        }
    }

    /// Changer un aux de stem coupe ce qui lui vient d'ailleurs : sans réponse, rien ne s'est passé.
    #[test]
    fn a_gesture_that_cuts_a_send_waits_for_an_answer() {
        let s = &mut Session::new("en", false, Path::new(""));
        let aux =
            |s: &mut Session, lane: i64| ask(s, "aux.create", json!({"start": 0, "end": 4, "lane": lane})).unwrap()["id"].clone();
        let (de, vers) = (aux(s, 0), aux(s, 1));
        let stem = ask(s, "stem.add", json!({"name": "Or"})).unwrap()["id"].clone();
        ask(s, "send.create", json!({"id": de, "aux": vers})).unwrap();
        ask(s, "send.set_level", json!({"id": de, "aux": vers, "db": -6})).unwrap();
        ask(s, "stem.rename", json!({"id": stem, "name": "Argent"})).unwrap();
        ask(s, "edit.undo", json!({})).unwrap();
        s.project.modifie = false;
        let (avant, pas) = (s.project.doc.texte(), s.project.historique.profondeur());

        let demande = |s: &mut Session, plus: Value| {
            let mut p = json!({"stem": stem, "ids": [vers]});
            p.as_object_mut().unwrap().extend(plus.as_object().unwrap().clone());
            ask(s, "stem.assign", p)
        };
        let e = demande(s, json!({})).unwrap_err();
        assert!(e.message.contains("cut_routes: true"), "{}", e.message);
        demande(s, json!({"cut_routes": false})).unwrap();
        assert_eq!((s.project.doc.texte(), s.project.historique.profondeur()), (avant, pas));
        assert!(!s.project.modifie && s.project.historique.peut_refaire());
        assert_eq!(s.dialogs.len(), 1);

        demande(s, json!({"cut_routes": true})).unwrap();
        let envoi = |s: &mut Session| ask(s, "send.list", json!({"id": de})).unwrap()["sends"][0].clone();
        let coupe = envoi(s);
        assert_eq!((&coupe["status"], &coupe["refusal"]), (&json!("refused"), &json!("outOfStem")));
        ask(s, "edit.undo", json!({})).unwrap();
        assert_eq!(envoi(s)["status"], "active", "le geste et sa coupe font un seul pas");
    }

    /// Un aux posé gagne sur ce qu'il recouvre (M-EDI-09).
    #[test]
    fn a_new_aux_wins_over_what_it_covers() {
        let s = &mut Session::new("en", false, Path::new(""));
        for (start, end) in [(0, 4), (3, 6)] {
            ask(s, "aux.create", json!({"start": start, "end": end})).unwrap();
        }
        let durees: Vec<f64> = s.project.doc.items.iter().map(|o| o.duration).collect();
        assert_eq!(durees, [3.0, 3.0]);
    }
}
