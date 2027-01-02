//! Le solo (`solo.*`). Noms, textes et réponses sont ceux de l'app Swift (`Commands+Solo.swift`).

use crate::commands::{Answer, done, identifiant};
use crate::objets::{cibles, impossible};
use crate::places::textes;
use crate::session::Session;
use objekat_api::{Code, Command, Error, Param, Params, Registry, Undo};
use objekat_edition::solo::{Ecoute, Solo};
use objekat_edition::{routes, zone};
use objekat_modele::Id;
use serde_json::{Value, json};
use std::collections::{BTreeSet, HashSet};

type R = Registry<Session>;

pub fn all() -> Vec<Command<Session>> {
    const ID: &[Param] = &[Param { name: "id", kind: "uuid", required: true, doc: "The object clicked." }];
    const STEM: &[Param] = &[Param { name: "id", kind: "uuid", required: true, doc: "The stem." }];
    vec![
        Command {
            name: "solo.get",
            summary: "The solo state: the confirmed and temporary roots, the soloed stems, the audible closure, and the windows a direct solo holds open.",
            params: &[],
            undo: Undo::None,
            run: |s, _, _| dire(s),
        },
        Command {
            name: "solo.set",
            summary: "Puts objects into the confirmed solo, or takes them out of it — the inspector's solo button, for several objects at once. A direct solo is heard whatever the mutes say, and past its groups' windows.",
            params: &[
                Param { name: "ids", kind: "array<uuid>", required: false, doc: "Target objects; default = current selection." },
                Param { name: "on", kind: "bool", required: false, doc: "true = soloed (default), false = un-soloed." },
            ],
            undo: Undo::None,
            run: garder,
        },
        Command {
            name: "solo.hold",
            summary: "Presses and holds the \"s\" key: opens the click-to-solo mode and lays the temporary layer from the selection. Release with solo.release.",
            params: &[],
            undo: Undo::None,
            run: tenir,
        },
        Command {
            name: "solo.click",
            summary: "A click on an object's body while \"s\" is held: brings it into or out of the listening. Taking the last one out leaves silence.",
            params: ID,
            undo: Undo::None,
            run: cliquer,
        },
        Command {
            name: "solo.stem",
            summary: "The solo of a stem. \"s\" held (solo.hold): what the digit does then, the stem is heard until solo.release. Otherwise the digit held, then \"s\": toggles its confirmed solo.",
            params: STEM,
            undo: Undo::None,
            run: stem,
        },
        Command {
            name: "solo.release",
            summary: "Releases the \"s\" key: lifts the temporary layer, the confirmed solo stays.",
            params: &[],
            undo: Undo::None,
            run: |s, _, _| {
                s.solo.relacher();
                dire(s)
            },
        },
        Command {
            name: "solo.clear",
            summary: "Turns every solo off, confirmed and temporary (what Esc does).",
            params: &[],
            undo: Undo::None,
            run: |s, _, _| {
                s.solo = Solo::default();
                dire(s)
            },
        },
        Command {
            name: "debug.export_keeps_solo",
            summary: "A file ignores the solo. `on: true` makes this instance's exports keep it: what a solo makes HEARD can then be read back from a file. Tests only.",
            params: &[Param { name: "on", kind: "bool", required: true, doc: "" }],
            undo: Undo::None,
            run: |s, _, p| {
                s.exports_keep_solo = p.bool("on")?;
                done(json!({"on": s.exports_keep_solo}))
            },
        },
    ]
}

/// Les listes sont triées : deux lectures du même état donnent les mêmes octets.
fn dire(s: &mut Session) -> Answer {
    let doc = &s.project.doc;
    let e = Ecoute::de(doc, &s.solo, &routes::envois_refuses(doc));
    let liste = |ids: &HashSet<Id>| -> Value {
        let mut v: Vec<Id> = ids.iter().copied().collect();
        v.sort();
        textes(&v).into()
    };
    done(
        json!({"active": e.actif, "confirmed": liste(&e.gardes), "stems": liste(&e.stems), "temporary_stems": liste(&e.stems_tenus),
        "temporary": e.tenus.as_ref().map(liste), "audible": liste(&e.entendus), "opened_windows": liste(&e.ouverts)}),
    )
}

fn garder(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (ids, oui) = (cibles(s, p)?, p.opt_bool("on")?.unwrap_or(true));
    ids.iter().for_each(|id| s.solo.garder(*id, oui));
    dire(s)
}

/// Ce qui est sur les lignes de la zone, sinon ce qui est choisi, sinon la ligne du curseur.
fn tenir(s: &mut Session, _: &R, _: &Params) -> Answer {
    let (doc, r) = (&s.project.doc, &s.project.reperes);
    let sur = |lignes: &BTreeSet<i64>| zone::sur_ces_lignes(doc, lignes, |_| true);
    let mut pris = r.zone.as_ref().map(|z| sur(&z.lignes)).unwrap_or_default();
    if pris.is_empty() {
        pris = s.project.selection.objets(doc);
    }
    if let (true, Some(ligne)) = (pris.is_empty(), r.ligne) {
        pris = sur(&BTreeSet::from([ligne]));
    }
    s.solo.tenir(pris.into_iter().collect());
    dire(s)
}

fn cliquer(s: &mut Session, _: &R, p: &Params) -> Answer {
    if !s.solo.touche {
        return Err(impossible("\"s\" is not held (solo.hold first)"));
    }
    let id = identifiant(p, "id")?;
    if s.project.doc.trouver(id).is_none() {
        return Err(Error::new(Code::NotFound, format!("no object {id}")));
    }
    s.solo.cliquer(id);
    dire(s)
}

fn stem(s: &mut Session, _: &R, p: &Params) -> Answer {
    let (id, _) = crate::stems::le_stem(s, p, "id")?;
    s.solo.stem(id);
    dire(s)
}
